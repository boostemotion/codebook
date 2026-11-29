import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

typedef BrowserExtensionLaunchUrl =
    Future<bool> Function(Uri uri, LaunchMode mode);

class BrowserExtensionInstallService {
  const BrowserExtensionInstallService({
    this.installUri,
    this.launch = _launchExternal,
  });

  static const defaultInstallUrl = String.fromEnvironment(
    'CIPHERBOOK_BROWSER_EXTENSION_URL',
    defaultValue: 'https://chromewebstore.google.com/search/cipherbook',
  );

  final Uri? installUri;
  final BrowserExtensionLaunchUrl launch;

  bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  Future<bool> openInstallPage() async {
    if (!isSupported) {
      return false;
    }
    final uri = installUri ?? Uri.tryParse(defaultInstallUrl);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return false;
    }
    return launch(uri, LaunchMode.externalApplication);
  }

  static Future<bool> _launchExternal(Uri uri, LaunchMode mode) {
    return launchUrl(uri, mode: mode);
  }
}
