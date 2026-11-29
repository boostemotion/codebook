import 'package:cipherbook/services/browser_extension_install_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher/url_launcher.dart';

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  test('opens the configured HTTPS extension page on Windows', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    Uri? launchedUri;
    LaunchMode? launchMode;
    final service = BrowserExtensionInstallService(
      installUri: Uri.parse('https://example.test/cipherbook-extension'),
      launch: (uri, mode) async {
        launchedUri = uri;
        launchMode = mode;
        return true;
      },
    );

    expect(service.isSupported, isTrue);
    expect(await service.openInstallPage(), isTrue);
    expect(launchedUri, Uri.parse('https://example.test/cipherbook-extension'));
    expect(launchMode, LaunchMode.externalApplication);
  });

  test('does not launch outside Windows', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    var launched = false;
    final service = BrowserExtensionInstallService(
      launch: (_, _) async {
        launched = true;
        return true;
      },
    );

    expect(service.isSupported, isFalse);
    expect(await service.openInstallPage(), isFalse);
    expect(launched, isFalse);
  });

  test('rejects non-HTTPS install pages', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    var launched = false;
    final service = BrowserExtensionInstallService(
      installUri: Uri.parse('http://example.test/install'),
      launch: (_, _) async {
        launched = true;
        return true;
      },
    );

    expect(await service.openInstallPage(), isFalse);
    expect(launched, isFalse);
  });
}
