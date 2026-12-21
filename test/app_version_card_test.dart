import 'dart:async';

import 'package:cipherbook/models/app_update_models.dart';
import 'package:cipherbook/presentation/theme/cipherbook_visual_tokens.dart';
import 'package:cipherbook/presentation/tools/app_version_card.dart';
import 'package:cipherbook/services/app_release_service.dart';
import 'package:cipherbook/services/app_version_service.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_shell/prism_shell.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  testWidgets('checks GitHub and opens an available application release', (
    tester,
  ) async {
    Uri? openedUri;
    await tester.pumpWidget(
      PrismApp(
        themeMode: ThemeMode.dark,
        darkTheme: cipherbookPrismTheme(
          const ShellSettings(liquidGlass: false),
          Brightness.dark,
        ),
        home: Center(
          child: SizedBox(
            width: 760,
            child: CipherbookAppVersionCard(
              versionProvider: const _FakeVersionProvider('1.6.11'),
              releaseProvider: const _FakeReleaseProvider(
                AppReleaseInfo(
                  tagName: 'v1.6.12',
                  version: '1.6.12',
                  pageUrl:
                      'https://github.com/boostemotion/codebook/releases/tag/v1.6.12',
                ),
              ),
              launchRelease: (uri) async {
                openedUri = uri;
                return true;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('v1.6.11'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('prism-tools-check-update')));
    await tester.pumpAndSettle();

    expect(_FakeReleaseProvider.requestedPlatform, defaultTargetPlatform);
    expect(find.text('v1.6.12 可用'), findsOneWidget);
    expect(find.text('查看更新'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('prism-tools-check-update')));
    await tester.pumpAndSettle();

    expect(
      openedUri,
      Uri.parse(
        'https://github.com/boostemotion/codebook/releases/tag/v1.6.12',
      ),
    );
  });

  testWidgets('shows a retryable error when the release cannot be opened', (
    tester,
  ) async {
    await tester.pumpWidget(
      PrismApp(
        themeMode: ThemeMode.dark,
        darkTheme: cipherbookPrismTheme(
          const ShellSettings(liquidGlass: false),
          Brightness.dark,
        ),
        home: Center(
          child: SizedBox(
            width: 760,
            child: CipherbookAppVersionCard(
              versionProvider: const _FakeVersionProvider('1.6.11'),
              releaseProvider: const _FakeReleaseProvider(
                AppReleaseInfo(
                  tagName: 'v1.6.12',
                  version: '1.6.12',
                  pageUrl:
                      'https://github.com/boostemotion/codebook/releases/tag/v1.6.12',
                ),
              ),
              launchRelease: (_) async => false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('prism-tools-check-update')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('prism-tools-check-update')));
    await tester.pumpAndSettle();

    expect(find.text('无法打开 GitHub Release。'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
  });

  testWidgets('shows an accurate empty state when no release is eligible', (
    tester,
  ) async {
    await _pumpCard(tester, const _FakeReleaseProvider(null));

    await tester.tap(find.byKey(const ValueKey('prism-tools-check-update')));
    await tester.pumpAndSettle();

    expect(find.text('暂无适用于本平台的稳定应用 Release'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
  });

  testWidgets('shows the rate-limit message, not a bare status code', (
    tester,
  ) async {
    await _pumpCard(
      tester,
      const _FakeReleaseProvider(
        null,
        error: AppReleaseException('GitHub 更新接口暂时限流，请稍后再试。'),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('prism-tools-check-update')));
    await tester.pumpAndSettle();

    expect(find.textContaining('限流'), findsOneWidget);
    expect(find.textContaining('403'), findsNothing);
    expect(find.text('检查更新'), findsOneWidget);
  });

  testWidgets('does not issue a duplicate request while checking', (
    tester,
  ) async {
    final gate = Completer<void>();
    _FakeReleaseProvider.callCount = 0;
    await _pumpCard(tester, _FakeReleaseProvider(null, gate: gate));

    await tester.tap(find.byKey(const ValueKey('prism-tools-check-update')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('prism-tools-check-update')));
    await tester.pump();
    expect(_FakeReleaseProvider.callCount, 1);

    gate.complete();
    await tester.pumpAndSettle();
    expect(_FakeReleaseProvider.callCount, 1);
    expect(find.text('暂无适用于本平台的稳定应用 Release'), findsOneWidget);
  });
}

Future<void> _pumpCard(
  WidgetTester tester,
  AppReleaseProvider releaseProvider,
) async {
  await tester.pumpWidget(
    PrismApp(
      themeMode: ThemeMode.dark,
      darkTheme: cipherbookPrismTheme(
        const ShellSettings(liquidGlass: false),
        Brightness.dark,
      ),
      home: Center(
        child: SizedBox(
          width: 760,
          child: CipherbookAppVersionCard(
            versionProvider: const _FakeVersionProvider('1.6.13'),
            releaseProvider: releaseProvider,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _FakeVersionProvider implements AppVersionProvider {
  const _FakeVersionProvider(this.version);

  final String version;

  @override
  Future<String> getCurrentVersion() async => version;
}

class _FakeReleaseProvider implements AppReleaseProvider {
  const _FakeReleaseProvider(this.release, {this.error, this.gate});

  final AppReleaseInfo? release;
  final Object? error;
  final Completer<void>? gate;

  static TargetPlatform? requestedPlatform;
  static int callCount = 0;

  @override
  Future<AppReleaseInfo?> latestStableRelease({
    TargetPlatform? platform,
  }) async {
    requestedPlatform = platform;
    callCount++;
    await gate?.future;
    if (error != null) {
      throw error!;
    }
    return release;
  }
}
