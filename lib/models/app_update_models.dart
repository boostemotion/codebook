class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.version,
    required this.pageUrl,
    this.title,
    this.publishedAt,
    this.assetName,
    this.assetUrl,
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
}
