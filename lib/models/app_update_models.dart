class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.version,
    required this.pageUrl,
    this.title,
    this.publishedAt,
  });

  final String tagName;
  final String version;
  final String pageUrl;
  final String? title;
  final DateTime? publishedAt;
}
