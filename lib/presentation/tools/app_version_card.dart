import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/app_update_models.dart';
import '../../models/vps_update_models.dart';
import '../../services/app_release_service.dart';
import '../../services/app_update_download_service.dart';
import '../../services/app_update_installer.dart';
import '../../services/app_version_service.dart';
import '../theme/cipherbook_visual_tokens.dart';

typedef ReleaseLauncher = Future<bool> Function(Uri uri);

class CipherbookAppVersionCard extends StatefulWidget {
  const CipherbookAppVersionCard({
    super.key,
    this.versionProvider = const AppVersionService(),
    this.releaseProvider = const AppReleaseService(),
    this.launchRelease,
    this.updateDownloader,
    this.updateInstaller,
  });

  final AppVersionProvider versionProvider;
  final AppReleaseProvider releaseProvider;
  final ReleaseLauncher? launchRelease;
  final AppUpdateDownloader? updateDownloader;
  final AppUpdateInstaller? updateInstaller;

  @override
  State<CipherbookAppVersionCard> createState() =>
      _CipherbookAppVersionCardState();
}

enum _UpdatePhase {
  loadingVersion,
  idle,
  checking,
  upToDate,
  available,
  none,
  failed,
}

class _CipherbookAppVersionCardState extends State<CipherbookAppVersionCard> {
  late final AppUpdateDownloader _downloader =
      widget.updateDownloader ?? AppUpdateDownloadService();
  late final AppUpdateInstaller _installer =
      widget.updateInstaller ?? const MethodChannelAppUpdateInstaller();
  String? _version;
  AppReleaseInfo? _release;
  _UpdatePhase _phase = _UpdatePhase.loadingVersion;
  String? _error;
  File? _downloadedFile;
  String? _downloadError;
  String? _notice;
  double? _downloadProgress;
  bool _downloading = false;
  bool _installing = false;
  AppUpdateCancellationToken? _cancellationToken;

  /// In-app download + verified install exists only where the platform has
  /// a sideload-style installer: Android APK and Windows setup EXE. iOS
  /// keeps the release-page flow (re-signing happens outside the app).
  bool get _supportsInAppUpdate =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.windows;

  bool get _canDownloadUpdate =>
      _supportsInAppUpdate && _release?.assetUrl != null;

  bool get _canCheck =>
      _version != null &&
      _phase != _UpdatePhase.checking &&
      _phase != _UpdatePhase.loadingVersion;

  @override
  void initState() {
    super.initState();
    unawaited(_loadVersion());
  }

  Future<void> _loadVersion() async {
    try {
      final version = await widget.versionProvider.getCurrentVersion();
      if (!mounted) {
        return;
      }
      setState(() {
        _version = version;
        _phase = _UpdatePhase.idle;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _phase = _UpdatePhase.failed;
        _error = '$error';
      });
    }
  }

  Future<void> _checkForUpdates() async {
    final version = _version;
    if (version == null || _phase == _UpdatePhase.checking) {
      return;
    }
    setState(() {
      _phase = _UpdatePhase.checking;
      _error = null;
      _downloadedFile = null;
      _downloadError = null;
      _notice = null;
      _downloadProgress = null;
    });
    try {
      final release = await widget.releaseProvider.latestStableRelease(
        platform: defaultTargetPlatform,
      );
      if (!mounted) {
        return;
      }
      if (release == null) {
        setState(() {
          _release = null;
          _phase = _UpdatePhase.none;
        });
        return;
      }
      final comparison = compareSemanticVersions(version, release.version);
      setState(() {
        _release = release;
        _phase = comparison != null && comparison < 0
            ? _UpdatePhase.available
            : _UpdatePhase.upToDate;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _phase = _UpdatePhase.failed;
        _error = '$error';
      });
    }
  }

  Future<void> _startDownload() async {
    final release = _release;
    if (release == null || _downloading || _installing) {
      return;
    }
    final token = AppUpdateCancellationToken();
    setState(() {
      _cancellationToken = token;
      _downloading = true;
      _downloadedFile = null;
      _downloadError = null;
      _notice = null;
      _downloadProgress = null;
    });
    try {
      final file = await _downloader.downloadVerifiedUpdate(
        release,
        cancellationToken: token,
        onProgress: (received, total) {
          if (!mounted) {
            return;
          }
          setState(() {
            _downloadProgress = total == null || total <= 0
                ? null
                : received / total;
          });
        },
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _downloading = false;
        _downloadedFile = file;
        _downloadProgress = 1;
      });
    } on AppUpdateDownloadCancelled {
      if (!mounted) {
        return;
      }
      setState(() {
        _downloading = false;
        _downloadProgress = null;
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _downloading = false;
        _downloadProgress = null;
        _downloadError = error is AppUpdateDownloadException
            ? error.message
            : '$error';
      });
    }
  }

  Future<void> _installDownloadedUpdate() async {
    final file = _downloadedFile;
    if (file == null || _downloading || _installing) {
      return;
    }
    setState(() {
      _installing = true;
      _downloadError = null;
    });
    try {
      await _installer.openInstaller(file);
      if (!mounted) {
        return;
      }
      setState(() {
        _installing = false;
        _notice = '已打开系统安装程序，请按系统提示完成安装。安装包已通过 SHA-256 校验。';
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _installing = false;
        _downloadError = error is AppUpdateException ? error.message : '$error';
      });
    }
  }

  Future<void> _openRelease() async {
    final release = _release;
    if (release == null) {
      return;
    }
    final uri = Uri.tryParse(release.pageUrl);
    if (uri == null) {
      setState(() {
        _phase = _UpdatePhase.failed;
        _error = 'GitHub Release 地址无效。';
      });
      return;
    }
    var opened = false;
    try {
      opened =
          await (widget.launchRelease ??
              (uri) =>
                  launchUrl(uri, mode: LaunchMode.externalApplication))(uri);
    } catch (_) {
      opened = false;
    }
    if (!mounted || opened) {
      return;
    }
    setState(() {
      _phase = _UpdatePhase.failed;
      _error = '无法打开 GitHub Release。';
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final (status, statusColor) = _status(context);
    final checking = _phase == _UpdatePhase.checking;
    final available = _phase == _UpdatePhase.available;
    return Card(
      key: const ValueKey('prism-tools-app-version'),
      inert: true,
      shape: AppShape.all(
        CipherbookVisualTokens.radiusControl,
      ).copyWith(side: CipherbookVisualTokens.borderSide),
      padding: const EdgeInsets.symmetric(
        horizontal: CipherbookVisualTokens.space12,
        vertical: CipherbookVisualTokens.space12,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '当前版本',
                      style: AppTextStyle.subheadline.of(
                        context,
                        emphasized: true,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: statusColor),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: CipherbookVisualTokens.space8),
              Text(
                _version == null ? '—' : 'v$_version',
                style: AppTextStyle.subheadline
                    .of(context, emphasized: true)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
              const SizedBox(width: CipherbookVisualTokens.space8),
              SizedBox(
                height: CipherbookVisualTokens.controlHeight,
                child: TextButton(
                  key: const ValueKey('prism-tools-check-update'),
                  onPressed: checking || _installing
                      ? null
                      : _downloading
                      ? () => _cancellationToken?.cancel()
                      : available
                      ? _canDownloadUpdate
                            ? _downloadedFile != null
                                  ? _installDownloadedUpdate
                                  : _startDownload
                            : _openRelease
                      : _canCheck
                      ? _checkForUpdates
                      : null,
                  child: checking
                      ? const ActivityIndicator(
                          size: 16,
                          semanticLabel: '正在检查 GitHub 更新',
                        )
                      : _installing
                      ? const ActivityIndicator(
                          size: 16,
                          semanticLabel: '正在打开系统安装程序',
                        )
                      : Text(
                          _downloading
                              ? '取消'
                              : available
                              ? _canDownloadUpdate
                                    ? _downloadedFile != null
                                          ? '安装更新'
                                          : '下载更新'
                                    : '查看更新'
                              : '检查更新',
                        ),
                ),
              ),
            ],
          ),
          if (available && _canDownloadUpdate)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const ValueKey('prism-tools-open-release-page'),
                onPressed: _downloading ? null : _openRelease,
                child: const Text('在 GitHub 页面查看'),
              ),
            ),
        ],
      ),
    );
  }

  (String, Color) _status(BuildContext context) {
    final muted = context.colorScheme.onSurfaceVariant;
    return switch (_phase) {
      _UpdatePhase.loadingVersion => ('正在读取版本…', muted),
      _UpdatePhase.idle => ('检查 GitHub Release', muted),
      _UpdatePhase.checking => ('正在检查 GitHub…', muted),
      _UpdatePhase.upToDate => ('已是最新', CipherbookVisualTokens.success),
      _UpdatePhase.available => _availableStatus(context, muted),
      _UpdatePhase.none => ('暂无适用于本平台的稳定应用 Release', muted),
      _UpdatePhase.failed => (
        _error ?? '版本检测失败，可重试',
        CipherbookVisualTokens.danger,
      ),
    };
  }

  (String, Color) _availableStatus(BuildContext context, Color muted) {
    if (_downloadError != null) {
      return (_downloadError!, CipherbookVisualTokens.danger);
    }
    if (_downloading) {
      final progress = _downloadProgress;
      return (
        progress == null ? '正在下载更新…' : '正在下载更新… ${(progress * 100).round()}%',
        muted,
      );
    }
    if (_notice != null) {
      return (_notice!, CipherbookVisualTokens.success);
    }
    if (_downloadedFile != null) {
      final windowsNote = defaultTargetPlatform == TargetPlatform.windows
          ? '安装程序可能未做数字签名，Windows 会显示未知发布者提示，请确认后继续。'
          : '系统安装程序会再次校验签名一致性。';
      return (
        '更新已下载并通过 SHA-256 校验。$windowsNote',
        CipherbookVisualTokens.success,
      );
    }
    return ('${_release?.tagName ?? '新版本'} 可用', CipherbookVisualTokens.warning);
  }
}
