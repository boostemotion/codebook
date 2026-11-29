enum VpsUpdatePhase { idle, checking, upToDate, updateAvailable, failed }

class VpsReleaseInfo {
  const VpsReleaseInfo({
    required this.tagName,
    required this.version,
    required this.pageUrl,
    this.publishedAt,
  });

  final String tagName;
  final String version;
  final String pageUrl;
  final DateTime? publishedAt;
}

class VpsUpdateState {
  const VpsUpdateState({
    required this.phase,
    this.serverVersion,
    this.latestVersion,
    this.releaseUrl,
    this.error,
    this.checkedAt,
  });

  static const idle = VpsUpdateState(phase: VpsUpdatePhase.idle);

  final VpsUpdatePhase phase;
  final String? serverVersion;
  final String? latestVersion;
  final String? releaseUrl;
  final String? error;
  final DateTime? checkedAt;

  bool get isChecking => phase == VpsUpdatePhase.checking;
  bool get hasUpdate => phase == VpsUpdatePhase.updateAvailable;
}

int? compareSemanticVersions(String left, String right) {
  final leftVersion = _SemanticVersion.tryParse(left);
  final rightVersion = _SemanticVersion.tryParse(right);
  if (leftVersion == null || rightVersion == null) {
    return null;
  }
  return leftVersion.compareTo(rightVersion);
}

class _SemanticVersion implements Comparable<_SemanticVersion> {
  const _SemanticVersion(this.major, this.minor, this.patch);

  final int major;
  final int minor;
  final int patch;

  static final RegExp _pattern = RegExp(
    r'^[vV]?(\d+)\.(\d+)\.(\d+)(?:[-+].*)?$',
  );

  static _SemanticVersion? tryParse(String value) {
    final match = _pattern.firstMatch(value.trim());
    if (match == null) {
      return null;
    }
    return _SemanticVersion(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    );
  }

  @override
  int compareTo(_SemanticVersion other) {
    if (major != other.major) {
      return major.compareTo(other.major);
    }
    if (minor != other.minor) {
      return minor.compareTo(other.minor);
    }
    return patch.compareTo(other.patch);
  }
}
