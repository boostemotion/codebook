#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(mktemp -d "${TMPDIR:-/tmp}/cipherbookd-update-test.XXXXXX")
trap 'rm -rf -- "$ROOT"' EXIT

readonly UPDATE_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/update-cipherbookd.sh"
readonly FAKE_BIN="$ROOT/fake-bin"
readonly INSTALL_DIR="$ROOT/install"
readonly DATA_DIR="$ROOT/data"
readonly BACKUP_DIR="$ROOT/backups"
readonly ASSET_DIR="$ROOT/assets"
readonly STATE_DIR="$ROOT/state"

mkdir -p \
    "$FAKE_BIN" \
    "$INSTALL_DIR" \
    "$DATA_DIR" \
    "$BACKUP_DIR" \
    "$ASSET_DIR" \
    "$STATE_DIR"

cat >"$FAKE_BIN/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
output=''
for ((index = 1; index <= $#; index++)); do
    value=${!index}
    if [[ $value == '--output' ]]; then
        next=$((index + 1))
        output=${!next}
    fi
done
url=${!#}
if [[ $url == *healthz ]]; then
    [[ $(cat "$FAKE_STATE_DIR/active") == 1 ]] || exit 7
    version=$("$FAKE_INSTALL_DIR/cipherbookd" -version | awk 'NF {print $NF}')
    printf '{"status":"ok","version":"%s"}\n' "$version" >"$output"
    exit 0
fi
if [[ $url == *api.github.com* ]]; then
    cp "$FAKE_ASSET_DIR/releases.json" "$output"
    exit 0
fi
cp "$FAKE_ASSET_DIR/${url##*/}" "$output"
EOF

cat >"$FAKE_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
action=$1
shift
case "$action" in
    is-active)
        [[ $(cat "$FAKE_STATE_DIR/active") == 1 ]]
        ;;
    stop)
        printf '0\n' >"$FAKE_STATE_DIR/active"
        ;;
    start)
        if [[ -f $FAKE_STATE_DIR/fail-next-start ]]; then
            printf 'migrated-during-failed-update\n' >"$FAKE_DATA_DIR/migrated.txt"
            rm -f -- "$FAKE_STATE_DIR/fail-next-start"
            exit 1
        fi
        printf '1\n' >"$FAKE_STATE_DIR/active"
        ;;
    *)
        exit 2
        ;;
esac
EOF

cat >"$FAKE_BIN/install" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
directory=false
mode=0755
while (($# > 0)); do
    case "$1" in
        -d)
            directory=true
            shift
            ;;
        -m)
            mode=$2
            shift 2
            ;;
        -o | -g)
            shift 2
            ;;
        --)
            shift
            break
            ;;
        -*)
            shift
            ;;
        *)
            break
            ;;
    esac
done
if [[ $directory == true ]]; then
    mkdir -p -- "$1"
    chmod "$mode" "$1"
else
    cp -- "$1" "$2"
    chmod "$mode" "$2"
fi
EOF

cat >"$FAKE_BIN/uname" <<'EOF'
#!/usr/bin/env bash
cat "$FAKE_STATE_DIR/arch"
EOF

cat >"$FAKE_BIN/true" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

chmod +x "$FAKE_BIN"/*
printf '1\n' >"$STATE_DIR/active"
printf 'x86_64\n' >"$STATE_DIR/arch"
printf 'old-data\n' >"$DATA_DIR/data.txt"

write_binary() {
    local path=$1 version=$2
    cat >"$path" <<EOF
#!/usr/bin/env bash
printf 'cipherbookd $version\\n'
EOF
    chmod +x "$path"
}

write_release() {
    write_binary "$ASSET_DIR/cipherbookd-linux-amd64" '0.2.0'
    (
        cd "$ASSET_DIR"
        sha256sum cipherbookd-linux-amd64 >SHA256SUMS
    )
}

run_updater() {
    env \
        CIPHERBOOK_ALLOW_NON_ROOT=1 \
        CIPHERBOOK_INSTALL_DIR="$INSTALL_DIR" \
        CIPHERBOOK_DATA_DIR="$DATA_DIR" \
        CIPHERBOOK_BACKUP_DIR="$BACKUP_DIR" \
        CIPHERBOOK_UPDATE_LOCK_DIR="$ROOT/lock/update" \
        CIPHERBOOK_ASSET_BASE_URL='fake://releases' \
        CIPHERBOOK_CURL_BIN="$FAKE_BIN/curl" \
        CIPHERBOOK_SYSTEMCTL_BIN="$FAKE_BIN/systemctl" \
        CIPHERBOOK_INSTALL_BIN="$FAKE_BIN/install" \
        CIPHERBOOK_UNAME_BIN="$FAKE_BIN/uname" \
        CIPHERBOOK_SLEEP_BIN="$FAKE_BIN/true" \
        CIPHERBOOK_HEALTH_ATTEMPTS=2 \
        FAKE_ASSET_DIR="$ASSET_DIR" \
        FAKE_INSTALL_DIR="$INSTALL_DIR" \
        FAKE_DATA_DIR="$DATA_DIR" \
        FAKE_STATE_DIR="$STATE_DIR" \
        bash "$UPDATE_SCRIPT" "$@"
}

write_binary "$INSTALL_DIR/cipherbookd" '0.1.0'
write_release
cat >"$ASSET_DIR/releases.json" <<'EOF'
[
  {"tag_name": "v1.6.7"},
  {"tag_name": "vps-v0.2.0"},
  {"tag_name": "vps-v0.10.0"}
]
EOF

run_updater --check >"$ROOT/check.log" 2>&1
grep -q 'update available: 0.1.0 -> 0.10.0' "$ROOT/check.log"

# A corrupted download must stop before the service is touched.
printf 'corrupted\n' >"$ASSET_DIR/cipherbookd-linux-amd64"
if run_updater --yes --tag vps-v0.2.0 >"$ROOT/checksum.log" 2>&1; then
    echo 'checksum failure test unexpectedly succeeded' >&2
    cat "$ROOT/checksum.log" >&2
    exit 1
fi
grep -q 'SHA-256 verification failed' "$ROOT/checksum.log"
[[ $(cat "$STATE_DIR/active") == 1 ]]
[[ $("$INSTALL_DIR/cipherbookd" -version) == 'cipherbookd 0.1.0' ]]

# A failed first start must restore both the old binary and the data backup.
write_release
touch "$STATE_DIR/fail-next-start"
if run_updater --yes --tag vps-v0.2.0 >"$ROOT/rollback.log" 2>&1; then
    echo 'rollback test unexpectedly succeeded' >&2
    cat "$ROOT/rollback.log" >&2
    exit 1
fi
if ! grep -q 'rollback completed' "$ROOT/rollback.log"; then
    cat "$ROOT/rollback.log" >&2
    exit 1
fi
[[ $(cat "$STATE_DIR/active") == 1 ]]
[[ $("$INSTALL_DIR/cipherbookd" -version) == 'cipherbookd 0.1.0' ]]
[[ $(cat "$DATA_DIR/data.txt") == old-data ]]
[[ ! -e $DATA_DIR/migrated.txt ]]

# A normal update replaces the binary, preserves data, and keeps backups.
write_release
run_updater --yes --tag vps-v0.2.0 >"$ROOT/success.log" 2>&1
[[ $("$INSTALL_DIR/cipherbookd" -version) == 'cipherbookd 0.2.0' ]]
[[ $(cat "$DATA_DIR/data.txt") == old-data ]]
[[ $(cat "$STATE_DIR/active") == 1 ]]
find "$BACKUP_DIR" -maxdepth 1 -name 'cipherbookd-0.1.0-*' | grep -q .
find "$BACKUP_DIR" -maxdepth 1 -name 'data-0.1.0-*.tar.gz' | grep -q .

# ARM64 hosts select the matching release asset.
write_binary "$ASSET_DIR/cipherbookd-linux-arm64" '0.3.0'
(
    cd "$ASSET_DIR"
    sha256sum cipherbookd-linux-arm64 >SHA256SUMS
)
printf 'aarch64\n' >"$STATE_DIR/arch"
run_updater --yes --tag vps-v0.3.0 >"$ROOT/arm64.log" 2>&1
[[ $("$INSTALL_DIR/cipherbookd" -version) == 'cipherbookd 0.3.0' ]]

echo 'update script tests passed'
