class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.version,
    required this.pageUrl,
    this.title,
    this.publishedAt,
    this.assetName,
    this.assetUrl,
    this.assetDigest,
    this.checksumManifestUrl,
  });

  final String tagName;
  final String version;
  final String pageUrl;
  final String? title;
  final DateTime? publishedAt;

  /// Name of the release asset matched to the current platform
  /// (`.apk` on Android, `.exe` on Windows, `.ipa` on iOS).
  final String? assetName;

  /// Direct download URL of [assetName], when the API provided one.
  final String? assetUrl;

  /// Lowercase hex SHA-256 of [assetName] from the GitHub asset `digest`
  /// field, when provided. Updates without any verifiable checksum are
  /// rejected by the download service (fail closed).
  final String? assetDigest;

  /// Download URL of the release's `SHA256SUMS` manifest asset, used to
  /// resolve the expected digest when [assetDigest] is absent.
  final String? checksumManifestUrl;
}
