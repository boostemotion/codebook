#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

readonly SCRIPT_NAME='cipherbookd-update'
readonly DEFAULT_REPOSITORY='boostemotion/codebook'
readonly DEFAULT_INSTALL_DIR='/opt/cipherbook'
readonly DEFAULT_DATA_DIR='/var/lib/cipherbook'
readonly DEFAULT_BACKUP_DIR='/var/backups/cipherbook'
readonly DEFAULT_SERVICE='cipherbookd'
readonly DEFAULT_HEALTH_URL='http://127.0.0.1:8787/healthz'

REPOSITORY=${CIPHERBOOK_UPDATE_REPOSITORY:-$DEFAULT_REPOSITORY}
INSTALL_DIR=${CIPHERBOOK_INSTALL_DIR:-$DEFAULT_INSTALL_DIR}
DATA_DIR=${CIPHERBOOK_DATA_DIR:-$DEFAULT_DATA_DIR}
BACKUP_DIR=${CIPHERBOOK_BACKUP_DIR:-$DEFAULT_BACKUP_DIR}
SERVICE_NAME=${CIPHERBOOK_SERVICE_NAME:-$DEFAULT_SERVICE}
HEALTH_URL=${CIPHERBOOK_HEALTH_URL:-$DEFAULT_HEALTH_URL}
LOCK_DIR=${CIPHERBOOK_UPDATE_LOCK_DIR:-/run/lock/cipherbookd-update.lock}
CURL_BIN=${CIPHERBOOK_CURL_BIN:-curl}
SYSTEMCTL_BIN=${CIPHERBOOK_SYSTEMCTL_BIN:-systemctl}
SHA256SUM_BIN=${CIPHERBOOK_SHA256SUM_BIN:-sha256sum}
TAR_BIN=${CIPHERBOOK_TAR_BIN:-tar}
INSTALL_BIN=${CIPHERBOOK_INSTALL_BIN:-install}
UNAME_BIN=${CIPHERBOOK_UNAME_BIN:-uname}
SLEEP_BIN=${CIPHERBOOK_SLEEP_BIN:-sleep}
HEALTH_ATTEMPTS=${CIPHERBOOK_HEALTH_ATTEMPTS:-30}

TAG=''
CHECK_ONLY=false
ASSUME_YES=false
TMP_DIR=''
LOCK_HELD=false
UPDATE_STARTED=false
ROLLBACK_BINARY=''
ROLLBACK_DATA=''
ROLLBACK_STAMP=''

log() {
    printf '[cipherbookd-update] %s\n' "$*"
}

warn() {
    printf '[cipherbookd-update] warning: %s\n' "$*" >&2
}

die() {
    printf '[cipherbookd-update] error: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: cipherbookd-update [options]

Options:
  --check              Show the installed and latest GitHub versions without upgrading.
  --yes                Upgrade without an interactive confirmation prompt.
  --tag vps-vX.Y.Z     Install a specific VPS release instead of the latest one.
  --repo OWNER/REPO    Read releases from a fork. Default: boostemotion/codebook.
  -h, --help           Show this help.

The default update flow downloads the matching Linux binary and SHA256SUMS from
GitHub Releases, verifies the checksum, backs up the binary and data directory,
replaces the binary atomically, restarts systemd, and rolls back on failure.
EOF
}

cleanup() {
    local exit_code=$?
    if [[ $LOCK_HELD == true ]]; then
        rm -f -- "$LOCK_DIR/pid"
        rmdir -- "$LOCK_DIR" 2>/dev/null || true
        LOCK_HELD=false
    fi
    if [[ -n $TMP_DIR && -d $TMP_DIR ]]; then
        case "$TMP_DIR" in
            "${TMPDIR:-/tmp}"/cipherbookd-update.*)
                rm -rf -- "$TMP_DIR"
                ;;
            *)
                warn "refusing to remove unexpected temporary path: $TMP_DIR"
                ;;
        esac
    fi
    exit "$exit_code"
}

trap cleanup EXIT

require_command() {
    local command_name=$1
    if [[ $command_name == */* ]]; then
        [[ -x $command_name ]] || die "required executable not found: $command_name"
        return
    fi
    command -v "$command_name" >/dev/null 2>&1 || die "required command not found: $command_name"
}

validate_absolute_path() {
    local path=$1 label=$2
    [[ $path == /* ]] || die "$label must be an absolute path: $path"
    [[ $path != '/' ]] || die "$label cannot be /"
}

validate_layout() {
    validate_absolute_path "$INSTALL_DIR" 'install directory'
    validate_absolute_path "$DATA_DIR" 'data directory'
    validate_absolute_path "$BACKUP_DIR" 'backup directory'
    validate_absolute_path "$LOCK_DIR" 'lock directory'
    [[ $INSTALL_DIR != "$DATA_DIR" ]] || die 'install and data directories must differ'
    [[ $DATA_DIR != "$(dirname "$DATA_DIR")" ]] || die 'data directory is too broad'
    [[ $HEALTH_URL == http://* || $HEALTH_URL == https://* ]] ||
        die "health URL must use HTTP or HTTPS: $HEALTH_URL"
}

acquire_lock() {
    local parent
    parent=$(dirname "$LOCK_DIR")
    mkdir -p -- "$parent"
    if ! mkdir -- "$LOCK_DIR" 2>/dev/null; then
        local owner_pid=''
        if [[ -f $LOCK_DIR/pid ]]; then
            owner_pid=$(cat -- "$LOCK_DIR/pid" 2>/dev/null || true)
        fi
        if [[ $owner_pid =~ ^[0-9]+$ ]] && kill -0 "$owner_pid" 2>/dev/null; then
            die "another update is already running (pid $owner_pid)"
        fi
        warn 'removing a stale update lock'
        rm -f -- "$LOCK_DIR/pid"
        rmdir -- "$LOCK_DIR" 2>/dev/null ||
            die "cannot remove stale update lock: $LOCK_DIR"
        mkdir -- "$LOCK_DIR" || die "cannot acquire update lock: $LOCK_DIR"
    fi
    printf '%s\n' "$$" >"$LOCK_DIR/pid"
    LOCK_HELD=true
}

curl_download() {
    local url=$1 destination=$2
    local args=(
        --fail
        --silent
        --show-error
        --location
        --connect-timeout 10
        --max-time 120
        --retry 2
        --retry-delay 2
        --user-agent 'cipherbookd-updater'
        --output "$destination"
    )
    if [[ -n ${GITHUB_TOKEN:-} ]]; then
        args+=(-H "Authorization: Bearer $GITHUB_TOKEN")
    fi
    "$CURL_BIN" "${args[@]}" "$url"
}

curl_health() {
    local destination=$1
    "$CURL_BIN" \
        --fail \
        --silent \
        --show-error \
        --connect-timeout 2 \
        --max-time 5 \
        --output "$destination" \
        "$HEALTH_URL"
}

normalize_tag() {
    local value=$1
    if [[ $value != vps-v* ]]; then
        value="vps-v${value#v}"
    fi
    [[ $value =~ ^vps-v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] ||
        die "invalid VPS release tag: $1"
    printf '%s\n' "$value"
}

latest_tag_from_github() {
    local response_file=$1
    local api_url="https://api.github.com/repos/$REPOSITORY/releases?per_page=50"
    local args=(
        --fail
        --silent
        --show-error
        --location
        --connect-timeout 10
        --max-time 30
        --retry 2
        --retry-delay 2
        --user-agent 'cipherbookd-updater'
        --header 'Accept: application/vnd.github+json'
        --header 'X-GitHub-Api-Version: 2022-11-28'
        --output "$response_file"
    )
    if [[ -n ${GITHUB_TOKEN:-} ]]; then
        args+=(-H "Authorization: Bearer $GITHUB_TOKEN")
    fi
    "$CURL_BIN" "${args[@]}" "$api_url"
    local tags_file="$response_file.tags"
    grep -Eo 'vps-v[0-9]+\.[0-9]+\.[0-9]+' "$response_file" >"$tags_file" || true
    if [[ -s $tags_file ]]; then
        sort -V "$tags_file" | tail -n1
    fi
}

current_version() {
    local binary_version=''
    if [[ -x $INSTALL_DIR/cipherbookd ]]; then
        binary_version=$("$INSTALL_DIR/cipherbookd" -version 2>/dev/null | awk 'NF {print $NF}' || true)
    fi
    if [[ $binary_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        printf '%s\n' "$binary_version"
        return
    fi

    local health_file="$TMP_DIR/current-health.json"
    if curl_health "$health_file"; then
        local health_version
        health_version=$(
            grep -Eo '"version"[[:space:]]*:[[:space:]]*"[^"]+"' "$health_file" |
                head -n1 |
                sed -E 's/.*"([^"]+)"$/\1/' || true
        )
        if [[ $health_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            printf '%s\n' "$health_version"
            return
        fi
    fi
    printf 'unknown\n'
}

version_compare() {
    local left=$1 right=$2
    [[ $left =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || return 2
    local left_major=$((10#${BASH_REMATCH[1]}))
    local left_minor=$((10#${BASH_REMATCH[2]}))
    local left_patch=$((10#${BASH_REMATCH[3]}))
    [[ $right =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || return 2
    local right_major=$((10#${BASH_REMATCH[1]}))
    local right_minor=$((10#${BASH_REMATCH[2]}))
    local right_patch=$((10#${BASH_REMATCH[3]}))
    if ((left_major != right_major)); then
        ((left_major > right_major)) && printf '1\n' || printf '%s\n' '-1'
        return 0
    fi
    if ((left_minor != right_minor)); then
        ((left_minor > right_minor)) && printf '1\n' || printf '%s\n' '-1'
        return 0
    fi
    if ((left_patch != right_patch)); then
        ((left_patch > right_patch)) && printf '1\n' || printf '%s\n' '-1'
        return 0
    fi
    printf '0\n'
}

detect_architecture() {
    local machine
    machine=$("$UNAME_BIN" -m)
    case "$machine" in
        x86_64 | amd64)
            printf 'amd64\n'
            ;;
        aarch64 | arm64)
            printf 'arm64\n'
            ;;
        *)
            die "unsupported CPU architecture: $machine"
            ;;
    esac
}

health_reports_version() {
    local expected_version=$1 health_file=$2
    curl_health "$health_file" || return 1
    grep -Eq "\"version\"[[:space:]]*:[[:space:]]*\"${expected_version//./\\.}\"" "$health_file"
}

service_is_active() {
    "$SYSTEMCTL_BIN" is-active --quiet "$SERVICE_NAME"
}

stop_service() {
    "$SYSTEMCTL_BIN" stop "$SERVICE_NAME"
}

start_service() {
    "$SYSTEMCTL_BIN" start "$SERVICE_NAME"
}

wait_for_health() {
    local expected_version=$1
    local health_file="$TMP_DIR/health-after-update.json"
    local attempt
    for ((attempt = 1; attempt <= HEALTH_ATTEMPTS; attempt++)); do
        if health_reports_version "$expected_version" "$health_file"; then
            return 0
        fi
        "$SLEEP_BIN" 1
    done
    return 1
}

rollback() {
    warn "update failed; rolling back $SERVICE_NAME"
    stop_service >/dev/null 2>&1 || true

    if [[ -n $ROLLBACK_DATA && -f $ROLLBACK_DATA ]]; then
        local failed_data="${DATA_DIR}.failed-update-${ROLLBACK_STAMP}"
        if [[ -e $failed_data ]]; then
            failed_data="${failed_data}-$$"
        fi
        if [[ -d $DATA_DIR ]] && ! mv -- "$DATA_DIR" "$failed_data"; then
            warn "could not preserve the failed data directory at $failed_data"
            return 1
        fi
        mkdir -p -- "$(dirname "$DATA_DIR")"
        if ! "$TAR_BIN" --extract --gzip --file "$ROLLBACK_DATA" --directory "$(dirname "$DATA_DIR")"; then
            warn "data restore failed; inspect $failed_data"
            return 1
        fi
        warn "data restored from $ROLLBACK_DATA"
    else
        warn 'data backup was not created; the data directory was not replaced'
    fi

    if [[ -n $ROLLBACK_BINARY && -f $ROLLBACK_BINARY ]]; then
        "$INSTALL_BIN" -o root -g root -m 0755 "$ROLLBACK_BINARY" "$INSTALL_DIR/cipherbookd" ||
            return 1
        warn "binary restored from $ROLLBACK_BINARY"
    fi
    if ! start_service; then
        warn "could not restart $SERVICE_NAME after rollback"
        return 1
    fi
    if [[ $INSTALLED_VERSION != unknown ]] && wait_for_health "$INSTALLED_VERSION"; then
        warn "rollback completed; service is running again"
    elif [[ $INSTALLED_VERSION == unknown ]] && service_is_active; then
        warn "rollback completed; service is running again"
    else
        warn "rollback restored the files, but the old service did not pass the health check"
        return 1
    fi
}

handle_update_error() {
    local exit_code=$?
    trap - ERR
    set +e
    if [[ $UPDATE_STARTED == true ]]; then
        rollback
    fi
    exit "$exit_code"
}

trap handle_update_error ERR

while (($# > 0)); do
    case "$1" in
        --check)
            CHECK_ONLY=true
            shift
            ;;
        --yes | -y)
            ASSUME_YES=true
            shift
            ;;
        --tag)
            (($# >= 2)) || die '--tag requires a value'
            TAG=$(normalize_tag "$2")
            shift 2
            ;;
        --repo)
            (($# >= 2)) || die '--repo requires OWNER/REPO'
            REPOSITORY=$2
            shift 2
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            die "unknown argument: $1 (use --help)"
            ;;
    esac
done

[[ $REPOSITORY =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
    die "invalid GitHub repository: $REPOSITORY"
[[ $SERVICE_NAME =~ ^[A-Za-z0-9_.@-]+$ ]] || die "invalid systemd service name"
[[ $HEALTH_ATTEMPTS =~ ^[1-9][0-9]*$ ]] || die 'CIPHERBOOK_HEALTH_ATTEMPTS must be positive'
validate_layout

if [[ ${CIPHERBOOK_ALLOW_NON_ROOT:-0} != 1 ]] && [[ $(id -u) -ne 0 ]]; then
    die 'run this updater as root, for example: sudo cipherbookd-update'
fi

require_command "$CURL_BIN"
require_command "$SYSTEMCTL_BIN"
require_command "$SHA256SUM_BIN"
require_command "$TAR_BIN"
require_command "$INSTALL_BIN"
require_command "$UNAME_BIN"
require_command mktemp

TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/cipherbookd-update.XXXXXX")
acquire_lock

[[ -f $INSTALL_DIR/cipherbookd ]] || die "cipherbookd is not installed at $INSTALL_DIR/cipherbookd"
[[ -d $DATA_DIR ]] || die "Cipherbook data directory does not exist: $DATA_DIR"

if [[ -z $TAG ]]; then
    TAG=$(latest_tag_from_github "$TMP_DIR/releases.json")
    [[ -n $TAG ]] || die "no vps-vX.Y.Z release was found in github.com/$REPOSITORY"
fi
VERSION=${TAG#vps-v}
INSTALLED_VERSION=$(current_version)

log "installed version: $INSTALLED_VERSION"
log "latest version:    $VERSION"

if [[ $INSTALLED_VERSION == "$VERSION" ]]; then
    log 'already up to date'
    exit 0
fi
if [[ $INSTALLED_VERSION != unknown ]]; then
    comparison=$(version_compare "$VERSION" "$INSTALLED_VERSION")
    if [[ $comparison == 0 || $comparison == -1 ]]; then
        log "installed version is already current or newer"
        exit 0
    fi
fi

if [[ $CHECK_ONLY == true ]]; then
    service_is_active || warn "$SERVICE_NAME is not currently running"
    log "update available: $INSTALLED_VERSION -> $VERSION"
    exit 0
fi

service_is_active || die "$SERVICE_NAME must be running before an update"

if [[ $ASSUME_YES != true ]]; then
    printf 'Upgrade cipherbookd from %s to %s now? [y/N] ' "$INSTALLED_VERSION" "$VERSION"
    read -r answer
    [[ $answer =~ ^[yY]([eE][sS])?$ ]] || die 'update cancelled'
fi

ARCH=$(detect_architecture)
ASSET="cipherbookd-linux-$ARCH"
ASSET_BASE_URL=${CIPHERBOOK_ASSET_BASE_URL:-"https://github.com/$REPOSITORY/releases/download/$TAG"}

log "downloading $ASSET ($TAG)"
curl_download "$ASSET_BASE_URL/$ASSET" "$TMP_DIR/$ASSET"
curl_download "$ASSET_BASE_URL/SHA256SUMS" "$TMP_DIR/SHA256SUMS"

EXPECTED_HASH=$(
    awk -v asset="$ASSET" '$2 == asset || $2 == "*" asset {print tolower($1); exit}' \
        "$TMP_DIR/SHA256SUMS"
)
[[ $EXPECTED_HASH =~ ^[0-9a-f]{64}$ ]] || die "SHA256SUMS does not contain a valid hash for $ASSET"
ACTUAL_HASH=$("$SHA256SUM_BIN" "$TMP_DIR/$ASSET" | awk '{print tolower($1)}')
[[ $ACTUAL_HASH == "$EXPECTED_HASH" ]] || die "SHA-256 verification failed for $ASSET"
log 'SHA-256 verified'

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
BACKUP_BINARY="$BACKUP_DIR/cipherbookd-$INSTALLED_VERSION-$STAMP"
BACKUP_DATA="$BACKUP_DIR/data-$INSTALLED_VERSION-$STAMP.tar.gz"
"$INSTALL_BIN" -d -o root -g root -m 0700 "$BACKUP_DIR"

log "backing up binary to $BACKUP_BINARY"
"$INSTALL_BIN" -o root -g root -m 0755 "$INSTALL_DIR/cipherbookd" "$BACKUP_BINARY"

ROLLBACK_BINARY=$BACKUP_BINARY
ROLLBACK_STAMP=$STAMP
UPDATE_STARTED=true

log "stopping $SERVICE_NAME"
stop_service

log "backing up data to $BACKUP_DATA"
"$TAR_BIN" \
    --create \
    --gzip \
    --file "$BACKUP_DATA" \
    --directory "$(dirname "$DATA_DIR")" \
    "$(basename "$DATA_DIR")"
ROLLBACK_DATA=$BACKUP_DATA

NEXT_BINARY="$INSTALL_DIR/.cipherbookd.next.$$"
"$INSTALL_BIN" -o root -g root -m 0755 "$TMP_DIR/$ASSET" "$NEXT_BINARY"
mv -f -- "$NEXT_BINARY" "$INSTALL_DIR/cipherbookd"

log "starting $SERVICE_NAME on version $VERSION"
if ! start_service || ! wait_for_health "$VERSION"; then
    set +e
    rollback
    rollback_status=$?
    set -e
    UPDATE_STARTED=false
    if ((rollback_status != 0)); then
        die "update to $VERSION failed and rollback needs manual inspection"
    fi
    die "update to $VERSION failed; rollback restored the previous version"
fi

UPDATE_STARTED=false
log "updated successfully: $INSTALLED_VERSION -> $VERSION"
log "binary backup: $BACKUP_BINARY"
log "data backup:   $BACKUP_DATA"
