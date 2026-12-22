import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../../models/remote_sync_models.dart';
import '../../models/vps_update_models.dart';
import '../../services/device_identity_service.dart';
import '../../state/vault_controller.dart';
import '../theme/cipherbook_glyphs.dart';
import '../theme/cipherbook_visual_tokens.dart';

class CipherbookRemoteSyncPanel extends StatelessWidget {
  const CipherbookRemoteSyncPanel({
    super.key,
    required this.controller,
    required this.busy,
    this.deviceIdentityService = const MethodChannelDeviceIdentityService(),
  });

  final VaultController controller;
  final bool busy;
  final DeviceIdentityService deviceIdentityService;

  @override
  Widget build(BuildContext context) {
    final account = controller.remoteSyncAccount;
    return Card(
      key: const ValueKey('prism-remote-sync'),
      inert: true,
      shape: AppShape.all(
        CipherbookVisualTokens.radiusPanel,
      ).copyWith(side: CipherbookVisualTokens.borderSide),
      padding: const EdgeInsets.all(CipherbookVisualTokens.space20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'VPS 远程同步',
                      style: AppTextStyle.headline.of(
                        context,
                        emphasized: true,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      account == null
                          ? '跨网络连接 Windows 和 Android'
                          : account.deviceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(
                            color: context.colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: CipherbookVisualTokens.space12),
              Text(
                account == null
                    ? '未配置'
                    : controller.remoteSyncReady
                    ? '可用'
                    : '待解锁',
                style: AppTextStyle.footnote
                    .of(context, emphasized: true)
                    .copyWith(
                      color: account == null
                          ? context.colorScheme.onSurfaceVariant
                          : controller.remoteSyncReady
                          ? CipherbookVisualTokens.success
                          : CipherbookVisualTokens.warning,
                    ),
              ),
            ],
          ),
          if (account == null)
            _RemoteSyncSetupActions(
              controller: controller,
              busy: busy,
              deviceIdentityService: deviceIdentityService,
            )
          else
            _RemoteSyncConfiguredBody(
              controller: controller,
              account: account,
              busy: busy,
            ),
        ],
      ),
    );
  }
}

class _RemoteSyncSetupActions extends StatelessWidget {
  const _RemoteSyncSetupActions({
    required this.controller,
    required this.busy,
    required this.deviceIdentityService,
  });

  final VaultController controller;
  final bool busy;
  final DeviceIdentityService deviceIdentityService;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: CipherbookVisualTokens.space12),
        Text(
          '已有同步请直接手动加入；只有第一台设备需要新建同步账号。',
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: context.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: CipherbookVisualTokens.space16),
        Wrap(
          spacing: CipherbookVisualTokens.space8,
          runSpacing: CipherbookVisualTokens.space8,
          children: [
            FilledButton.icon(
              key: const ValueKey('prism-remote-sync-join'),
              onPressed: busy
                  ? null
                  : () => unawaited(
                      _showRemoteSetupDialog(
                        context,
                        controller: controller,
                        deviceIdentityService: deviceIdentityService,
                        mode: _RemoteSetupMode.join,
                      ),
                    ),
              icon: const GlyphIcon(VaultGlyphs.sync, size: 16),
              label: const Text('手动加入已有同步'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('prism-remote-sync-create'),
              onPressed: busy
                  ? null
                  : () => unawaited(
                      _showRemoteSetupDialog(
                        context,
                        controller: controller,
                        deviceIdentityService: deviceIdentityService,
                        mode: _RemoteSetupMode.create,
                      ),
                    ),
              icon: const GlyphIcon(VaultGlyphs.add, size: 16),
              label: const Text('新建同步账号'),
            ),
          ],
        ),
      ],
    );
  }
}

class _RemoteSyncConfiguredBody extends StatelessWidget {
  const _RemoteSyncConfiguredBody({
    required this.controller,
    required this.account,
    required this.busy,
  });

  final VaultController controller;
  final RemoteSyncAccount account;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final lastResult = controller.remoteSyncLastResult;
    final error = controller.remoteSyncError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: CipherbookVisualTokens.space16),
        _RemoteSyncSummary(
          controller: controller,
          account: account,
          busy: busy,
        ),
        if (lastResult != null && !controller.remoteSyncReady) ...[
          const SizedBox(height: CipherbookVisualTokens.space12),
          _RemoteSyncNotice(
            text: _lastResultText(lastResult),
            color: colorScheme.onSurfaceVariant,
          ),
        ],
        if (error != null && error.isNotEmpty) ...[
          const SizedBox(height: CipherbookVisualTokens.space12),
          _RemoteSyncNotice(
            text: '$error\n本地密码库仍可正常使用。',
            color: CipherbookVisualTokens.warning,
          ),
        ],
      ],
    );
  }

  String _lastResultText(RemoteSyncResult result) {
    if (result.localUpdated && result.uploaded) {
      return '已合并其他设备更新并上传最新版本。';
    }
    if (result.localUpdated) {
      return '已合并其他设备的更新。';
    }
    if (result.uploaded) {
      return '本机更新已上传。';
    }
    return '当前已是最新版本。';
  }
}

class _RemoteSyncSummary extends StatelessWidget {
  const _RemoteSyncSummary({
    required this.controller,
    required this.account,
    required this.busy,
  });

  final VaultController controller;
  final RemoteSyncAccount account;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('prism-remote-sync-summary'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: CipherbookVisualTokens.surfaceMuted,
        borderRadius: CipherbookVisualTokens.controlRadius,
        border: Border.fromBorderSide(CipherbookVisualTokens.borderSide),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _CopyableRemoteSyncInfoLine(
            key: const ValueKey('prism-remote-sync-address'),
            icon: VaultGlyphs.vault,
            label: account.baseUri.toString(),
            semanticsLabel: 'VPS 配对地址',
          ),
          const _RemoteSyncDivider(),
          _RemoteSyncInfoLine(
            key: const ValueKey('prism-remote-sync-device'),
            icon: VaultGlyphs.dashboard,
            label:
                '${account.deviceName} · 版本 ${account.progress.revision} · 信封 ${account.keyEnvelope.envelopeRevision}',
          ),
          const _RemoteSyncDivider(),
          _VpsUpdateStatusLine(
            key: const ValueKey('prism-remote-sync-update'),
            state: controller.vpsUpdateState,
            onCheck: () => unawaited(controller.checkVpsUpdate()),
          ),
          const _RemoteSyncDivider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              CipherbookVisualTokens.space12,
              CipherbookVisualTokens.space8,
              CipherbookVisualTokens.space8,
              CipherbookVisualTokens.space8,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final autoSync = _RemoteSyncAutoToggle(
                  controller: controller,
                  busy: busy,
                );
                final actions = _RemoteSyncActions(
                  controller: controller,
                  busy: busy,
                  compact: constraints.maxWidth < 560,
                );
                if (constraints.maxWidth < 560) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(alignment: Alignment.centerLeft, child: autoSync),
                      const SizedBox(height: CipherbookVisualTokens.space8),
                      actions,
                    ],
                  );
                }
                return Row(
                  children: [
                    autoSync,
                    const SizedBox(width: CipherbookVisualTokens.space16),
                    Expanded(child: actions),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RemoteSyncDivider extends StatelessWidget {
  const _RemoteSyncDivider();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 1,
      child: ColoredBox(color: CipherbookVisualTokens.border),
    );
  }
}

class _RemoteSyncAutoToggle extends StatelessWidget {
  const _RemoteSyncAutoToggle({required this.controller, required this.busy});

  final VaultController controller;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const GlyphIcon(VaultGlyphs.sync, size: 16),
        const SizedBox(width: CipherbookVisualTokens.space8),
        Text('自动同步', style: AppTextStyle.subheadline.of(context)),
        const SizedBox(width: CipherbookVisualTokens.space4),
        Switch(
          key: const ValueKey('prism-remote-sync-auto'),
          value: controller.remoteSyncAutoSyncEnabled,
          semanticLabel: '自动同步',
          onChanged: busy
              ? null
              : (value) {
                  unawaited(controller.setRemoteSyncAutoSyncEnabled(value));
                },
        ),
      ],
    );
  }
}

class _RemoteSyncActions extends StatelessWidget {
  const _RemoteSyncActions({
    required this.controller,
    required this.busy,
    required this.compact,
  });

  final VaultController controller;
  final bool busy;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final primary = controller.remoteSyncReady
        ? FilledButton.icon(
            key: const ValueKey('prism-remote-sync-now'),
            onPressed: busy ? null : () => unawaited(controller.syncRemote()),
            icon: const GlyphIcon(VaultGlyphs.sync, size: 16),
            label: const Text('立即同步'),
          )
        : FilledButton.icon(
            key: const ValueKey('prism-remote-sync-unlock'),
            onPressed: busy
                ? null
                : () => unawaited(_showRemoteUnlockDialog(context, controller)),
            icon: const GlyphIcon(VaultGlyphs.shield, size: 16),
            label: const Text('解锁同步'),
          );
    final pairing = OutlinedButton.icon(
      key: const ValueKey('prism-remote-sync-pairing'),
      onPressed: busy
          ? null
          : () => unawaited(_showRemotePairingCode(context, controller)),
      icon: const GlyphIcon(VaultGlyphs.sync, size: 16),
      label: const Text('配对码'),
    );
    final devices = OutlinedButton.icon(
      key: const ValueKey('prism-remote-sync-devices'),
      onPressed: busy
          ? null
          : () => unawaited(_showRemoteDevicesDialog(context, controller)),
      icon: const GlyphIcon(VaultGlyphs.dashboard, size: 16),
      label: const Text('设备'),
    );

    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          primary,
          const SizedBox(height: CipherbookVisualTokens.space8),
          Row(
            children: [
              Expanded(child: pairing),
              const SizedBox(width: CipherbookVisualTokens.space8),
              Expanded(child: devices),
            ],
          ),
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: primary),
        const SizedBox(width: CipherbookVisualTokens.space8),
        Expanded(child: pairing),
        const SizedBox(width: CipherbookVisualTokens.space8),
        Expanded(child: devices),
      ],
    );
  }
}

/// Asks for the vault master password before a paired device is removed.
/// Returns the entered password (never logged or persisted here; the
/// controller verifies it against the unlocked session and calls the
/// remote revoke only on success), or null when cancelled.
Future<String?> _promptPasswordToRemoveDevice(
  BuildContext context,
  RemoteSyncDevice device,
) {
  return showFloatingDialog<String>(
    context: context,
    child: _RemoveDevicePasswordDialog(device: device),
  );
}

class _RemoveDevicePasswordDialog extends StatefulWidget {
  const _RemoveDevicePasswordDialog({required this.device});

  final RemoteSyncDevice device;

  @override
  State<_RemoveDevicePasswordDialog> createState() =>
      _RemoveDevicePasswordDialogState();
}

class _RemoveDevicePasswordDialogState
    extends State<_RemoveDevicePasswordDialog> {
  final _passwordController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  void _submit() {
    if (_passwordController.text.isEmpty) {
      setState(() {
        _error = '请输入主密码。';
      });
      return;
    }
    Navigator.of(context).pop(_passwordController.text);
  }

  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    return AlertDialog(
      key: ValueKey('prism-paired-device-remove-dialog-${device.id}'),
      title: '移除已配对设备？',
      hasFields: true,
      destructive: false,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('prism-paired-device-remove-confirm'),
          style: const ButtonStyle(
            backgroundColor: WidgetStatePropertyAll(
              CipherbookVisualTokens.danger,
            ),
            foregroundColor: WidgetStatePropertyAll(
              CipherbookVisualTokens.textPrimary,
            ),
          ),
          onPressed: _submit,
          child: const Text('移除'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '“${device.name}”将失去同步权限，需要重新配对才能连接。'
            '移除前需要输入当前密码库主密码验证身份。',
          ),
          const SizedBox(height: CipherbookVisualTokens.space12),
          TextField(
            key: const ValueKey('prism-paired-device-remove-password'),
            controller: _passwordController,
            obscureText: true,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(hintText: '主密码'),
          ),
          if (_error != null) ...[
            const SizedBox(height: CipherbookVisualTokens.space8),
            Text(
              _error!,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: CipherbookVisualTokens.danger),
            ),
          ],
        ],
      ),
    );
  }
}

class CipherbookPairedDevicesPanel extends StatefulWidget {
  const CipherbookPairedDevicesPanel({
    super.key,
    required this.controller,
    this.deviceIdentityService = const MethodChannelDeviceIdentityService(),
  });

  final VaultController controller;
  final DeviceIdentityService deviceIdentityService;

  @override
  State<CipherbookPairedDevicesPanel> createState() =>
      _CipherbookPairedDevicesPanelState();
}

class _CipherbookPairedDevicesPanelState
    extends State<CipherbookPairedDevicesPanel> {
  List<RemoteSyncDevice>? _devices;
  bool _loading = false;
  String? _error;
  String? _notice;
  String? _removingId;
  late bool _wasRemoteReady;
  late int _remoteCompletionRevision;
  int _loadRequest = 0;

  @override
  void initState() {
    super.initState();
    _wasRemoteReady = widget.controller.remoteSyncReady;
    _remoteCompletionRevision = widget.controller.remoteSyncCompletionRevision;
    widget.controller.addListener(_handleControllerChanged);
    if (_wasRemoteReady) {
      _loading = true;
      unawaited(_load(showSpinner: false));
    }
  }

  @override
  void didUpdateWidget(CipherbookPairedDevicesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) {
      return;
    }
    oldWidget.controller.removeListener(_handleControllerChanged);
    widget.controller.addListener(_handleControllerChanged);
    _devices = null;
    _error = null;
    _notice = null;
    _removingId = null;
    _loadRequest++;
    _wasRemoteReady = widget.controller.remoteSyncReady;
    _remoteCompletionRevision = widget.controller.remoteSyncCompletionRevision;
    _loading = _wasRemoteReady;
    if (_wasRemoteReady) {
      unawaited(_load(showSpinner: false));
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerChanged);
    super.dispose();
  }

  void _handleControllerChanged() {
    if (!mounted) {
      return;
    }
    final ready = widget.controller.remoteSyncReady;
    final completionRevision = widget.controller.remoteSyncCompletionRevision;
    final becameReady = ready && !_wasRemoteReady;
    final completedSync =
        ready && completionRevision != _remoteCompletionRevision;
    final becameLocked = !ready && _wasRemoteReady;
    _wasRemoteReady = ready;
    _remoteCompletionRevision = completionRevision;

    if (becameReady || completedSync) {
      unawaited(_load(showSpinner: _devices == null));
      return;
    }
    if (becameLocked) {
      _loadRequest++;
      setState(() {
        _devices = null;
        _loading = false;
        _error = null;
        _notice = null;
        _removingId = null;
      });
    }
  }

  Future<void> _load({bool showSpinner = true}) async {
    if (!mounted || !widget.controller.remoteSyncReady) {
      return;
    }
    final request = ++_loadRequest;
    if (showSpinner) {
      setState(() {
        _loading = true;
        _error = null;
        _notice = null;
      });
    }
    try {
      final currentName = await widget.deviceIdentityService.getDeviceName();
      if (mounted && widget.controller.remoteSyncReady) {
        await widget.controller.refreshRemoteDeviceName(currentName);
      }
    } on Object {
      // Naming is best effort; device listing must still work.
    }
    final devices = await widget.controller.listRemoteDevices();
    if (!mounted || request != _loadRequest) {
      return;
    }
    if (!widget.controller.remoteSyncReady) {
      setState(() {
        _devices = null;
        _loading = false;
      });
      return;
    }
    setState(() {
      _loading = false;
      if (devices != null) {
        _devices = devices
            .where((device) => device.status == 'active')
            .toList(growable: false);
        _error = null;
      } else {
        _error =
            widget.controller.remoteSyncError ??
            widget.controller.message ??
            '无法读取已配对设备。';
      }
    });
  }

  Future<void> _requestRemove(RemoteSyncDevice device) async {
    if (_removingId != null) {
      return;
    }
    final password = await _promptPasswordToRemoveDevice(context, device);
    if (!mounted || password == null) {
      return;
    }

    setState(() {
      _removingId = device.id;
      _error = null;
      _notice = null;
    });
    final result = await widget.controller.revokeRemoteDevice(
      deviceId: device.id,
      password: password,
    );
    if (!mounted) {
      return;
    }
    if (!result.succeeded) {
      setState(() {
        _removingId = null;
        _error =
            result.error?.toString() ??
            widget.controller.remoteSyncError ??
            '移除配对设备失败。';
      });
      return;
    }
    setState(() {
      _removingId = null;
      _devices = _devices
          ?.where((candidate) => candidate.id != device.id)
          .toList(growable: false);
      _notice = '已移除 ${device.name}。';
    });
  }

  @override
  Widget build(BuildContext context) {
    final ready = widget.controller.remoteSyncReady;
    final devices = _devices;
    final busy = _loading || _removingId != null;
    final currentDeviceId = widget.controller.remoteSyncAccount?.deviceId;
    return Card(
      key: const ValueKey('prism-paired-devices'),
      inert: true,
      shape: AppShape.all(
        CipherbookVisualTokens.radiusPanel,
      ).copyWith(side: CipherbookVisualTokens.borderSide),
      padding: const EdgeInsets.all(CipherbookVisualTokens.space20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                '已配对设备',
                style: AppTextStyle.headline.of(context, emphasized: true),
              ),
              const Spacer(),
              if (ready && devices != null)
                Text(
                  '${devices.length}',
                  style: AppTextStyle.footnote
                      .of(context, emphasized: true)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
              if (ready) ...[
                const SizedBox(width: CipherbookVisualTokens.space4),
                IconButton(
                  key: const ValueKey('prism-paired-devices-refresh'),
                  tooltip: '刷新已配对设备',
                  onPressed: busy ? null : () => unawaited(_load()),
                  icon: _loading
                      ? const ActivityIndicator(
                          size: 18,
                          semanticLabel: '正在刷新设备',
                        )
                      : const GlyphIcon(VaultGlyphs.sync, size: 18),
                ),
              ],
            ],
          ),
          const SizedBox(height: CipherbookVisualTokens.space12),
          if (!ready)
            _PairedDevicesLockedState(controller: widget.controller)
          else if (devices == null && _loading)
            const Padding(
              padding: EdgeInsets.symmetric(
                vertical: CipherbookVisualTokens.space24,
              ),
              child: Center(
                child: ActivityIndicator(size: 28, semanticLabel: '正在读取已配对设备'),
              ),
            )
          else if (devices == null)
            _PairedDevicesErrorState(error: _error, onRetry: () => _load())
          else if (devices.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(
                vertical: CipherbookVisualTokens.space24,
              ),
              child: Text(
                '暂无已配对设备',
                textAlign: TextAlign.center,
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            )
          else
            Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: CipherbookVisualTokens.surfaceMuted,
                borderRadius: CipherbookVisualTokens.controlRadius,
                border: Border.fromBorderSide(
                  CipherbookVisualTokens.borderSide,
                ),
              ),
              child: Column(
                children: [
                  for (final (index, device) in devices.indexed) ...[
                    if (index > 0)
                      const SizedBox(
                        height: 1,
                        child: ColoredBox(color: CipherbookVisualTokens.border),
                      ),
                    _PairedDeviceRow(
                      device: device,
                      current: device.id == currentDeviceId,
                      removing: _removingId == device.id,
                      busy: _removingId != null,
                      onRemove: device.id == currentDeviceId
                          ? null
                          : () => unawaited(_requestRemove(device)),
                    ),
                  ],
                ],
              ),
            ),
          if (_error != null && devices != null) ...[
            const SizedBox(height: CipherbookVisualTokens.space12),
            _RemoteSyncNotice(
              text: _error!,
              color: CipherbookVisualTokens.danger,
            ),
          ],
          if (_notice != null) ...[
            const SizedBox(height: CipherbookVisualTokens.space12),
            _RemoteSyncNotice(
              text: _notice!,
              color: CipherbookVisualTokens.success,
            ),
          ],
        ],
      ),
    );
  }
}

class _PairedDevicesLockedState extends StatelessWidget {
  const _PairedDevicesLockedState({required this.controller});

  final VaultController controller;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            '解锁 VPS 同步后可查看和管理设备。',
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          ),
        ),
        const SizedBox(width: CipherbookVisualTokens.space12),
        FilledButton.icon(
          key: const ValueKey('prism-paired-devices-unlock'),
          onPressed: () =>
              unawaited(_showRemoteUnlockDialog(context, controller)),
          icon: const GlyphIcon(VaultGlyphs.shield, size: 16),
          label: const Text('解锁同步'),
        ),
      ],
    );
  }
}

class _PairedDevicesErrorState extends StatelessWidget {
  const _PairedDevicesErrorState({required this.error, required this.onRetry});

  final String? error;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            error ?? '无法读取已配对设备。',
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: CipherbookVisualTokens.danger),
          ),
        ),
        const SizedBox(width: CipherbookVisualTokens.space12),
        TextButton(
          key: const ValueKey('prism-paired-devices-retry'),
          onPressed: () => unawaited(onRetry()),
          child: const Text('重试'),
        ),
      ],
    );
  }
}

class _PairedDeviceRow extends StatelessWidget {
  const _PairedDeviceRow({
    required this.device,
    required this.current,
    required this.removing,
    required this.busy,
    required this.onRemove,
  });

  final RemoteSyncDevice device;
  final bool current;
  final bool removing;
  final bool busy;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Padding(
      key: ValueKey('prism-paired-device-${device.id}'),
      padding: const EdgeInsets.symmetric(
        horizontal: CipherbookVisualTokens.space12,
        vertical: CipherbookVisualTokens.space8,
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: CipherbookVisualTokens.surfaceRaised,
              borderRadius: BorderRadius.circular(
                CipherbookVisualTokens.radiusAvatar,
              ),
            ),
            child: const Center(
              child: GlyphIcon(VaultGlyphs.dashboard, size: 18),
            ),
          ),
          const SizedBox(width: CipherbookVisualTokens.space12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  device.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context, emphasized: true),
                ),
                const SizedBox(height: 2),
                Text(
                  current
                      ? '当前设备'
                      : '最近在线 ${_formatDeviceLastSeen(device.lastSeenAt)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(
                        color: current
                            ? CipherbookVisualTokens.accent
                            : colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
          if (onRemove != null) ...[
            const SizedBox(width: CipherbookVisualTokens.space8),
            OutlinedButton.icon(
              key: ValueKey('prism-paired-device-remove-${device.id}'),
              style: ButtonStyle(
                foregroundColor: const WidgetStatePropertyAll(
                  CipherbookVisualTokens.danger,
                ),
                side: WidgetStatePropertyAll(
                  BorderSide(
                    color: CipherbookVisualTokens.danger.withValues(alpha: 0.5),
                  ),
                ),
                minimumSize: const Size(
                  0,
                  CipherbookVisualTokens.controlHeight,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: CipherbookVisualTokens.space12,
                ),
                tapTargetSize: TapTargetSize.shrinkWrap,
              ),
              onPressed: busy || removing ? null : onRemove,
              icon: const GlyphIcon(VaultGlyphs.delete, size: 16),
              label: Text(removing ? '移除中' : '移除'),
            ),
          ],
        ],
      ),
    );
  }
}

String _formatDeviceLastSeen(DateTime value) {
  final local = value.toLocal();
  final now = DateTime.now();
  final difference = now.difference(local);
  if (!difference.isNegative && difference.inMinutes < 1) {
    return '刚刚';
  }
  if (!difference.isNegative && difference.inHours < 1) {
    return '${difference.inMinutes} 分钟前';
  }
  if (!difference.isNegative && difference.inHours < 24) {
    return '${difference.inHours} 小时前';
  }
  final month = local.month.toString().padLeft(2, '0');
  final day = local.day.toString().padLeft(2, '0');
  final hour = local.hour.toString().padLeft(2, '0');
  final minute = local.minute.toString().padLeft(2, '0');
  return '$month-$day $hour:$minute';
}

class _VpsUpdateStatusLine extends StatelessWidget {
  const _VpsUpdateStatusLine({
    super.key,
    required this.state,
    required this.onCheck,
  });

  final VpsUpdateState state;
  final VoidCallback onCheck;

  @override
  Widget build(BuildContext context) {
    final (label, color) = _labelAndColor(context);
    final status = SizedBox(
      height: CipherbookVisualTokens.controlHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: CipherbookVisualTokens.space12,
        ),
        child: Row(
          children: [
            GlyphIcon(
              state.hasUpdate ? VaultGlyphs.sync : VaultGlyphs.shield,
              size: 16,
            ),
            const SizedBox(width: CipherbookVisualTokens.space8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.footnote.of(context).copyWith(color: color),
              ),
            ),
            const SizedBox(width: CipherbookVisualTokens.space8),
            TextButton.icon(
              key: const ValueKey('prism-remote-sync-check-update'),
              style: ButtonStyle(
                foregroundColor: WidgetStatePropertyAll(
                  state.hasUpdate
                      ? CipherbookVisualTokens.warning
                      : context.colorScheme.onSurfaceVariant,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: CipherbookVisualTokens.space8,
                ),
                minimumSize: const Size(
                  0,
                  CipherbookVisualTokens.controlHeight,
                ),
              ),
              onPressed: state.isChecking ? null : onCheck,
              icon: const GlyphIcon(VaultGlyphs.sync, size: 16),
              label: Text(state.isChecking ? '检测中' : '检测更新'),
            ),
          ],
        ),
      ),
    );
    final detail = state.error ?? state.releaseUrl;
    if (detail == null || detail.isEmpty) {
      return status;
    }
    return Tooltip(message: detail, child: status);
  }

  (String, Color) _labelAndColor(BuildContext context) {
    final colorScheme = context.colorScheme;
    return switch (state.phase) {
      VpsUpdatePhase.idle => ('服务端版本尚未检测', colorScheme.onSurfaceVariant),
      VpsUpdatePhase.checking => ('正在读取服务端版本…', colorScheme.onSurfaceVariant),
      VpsUpdatePhase.upToDate => (
        '服务端 ${state.serverVersion} · 已是最新',
        CipherbookVisualTokens.success,
      ),
      VpsUpdatePhase.updateAvailable => (
        '服务端 ${state.serverVersion} · 可升级到 ${state.latestVersion}',
        CipherbookVisualTokens.warning,
      ),
      VpsUpdatePhase.failed => (
        state.serverVersion == null
            ? '服务端更新检测失败'
            : '服务端 ${state.serverVersion} · 更新检测失败',
        CipherbookVisualTokens.danger,
      ),
    };
  }
}

class _CopyableRemoteSyncInfoLine extends StatefulWidget {
  const _CopyableRemoteSyncInfoLine({
    super.key,
    required this.icon,
    required this.label,
    required this.semanticsLabel,
  });

  final Glyph icon;
  final String label;
  final String semanticsLabel;

  @override
  State<_CopyableRemoteSyncInfoLine> createState() =>
      _CopyableRemoteSyncInfoLineState();
}

class _CopyableRemoteSyncInfoLineState
    extends State<_CopyableRemoteSyncInfoLine> {
  Timer? _feedbackTimer;
  bool _copied = false;

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.label));
    } on PlatformException {
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _copied = true;
    });
    _feedbackTimer?.cancel();
    _feedbackTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) {
        setState(() {
          _copied = false;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final feedbackColor = _copied
        ? CipherbookVisualTokens.success
        : colorScheme.onSurfaceVariant;
    return Semantics(
      button: true,
      label: '${widget.semanticsLabel}，点击复制',
      value: _copied ? '已复制' : null,
      child: PressSurface(
        fill: _copied
            ? CipherbookVisualTokens.accentSoft
            : const Color(0x00000000),
        shape: AppShape.all(0),
        foreground: feedbackColor,
        padding: const EdgeInsets.symmetric(
          horizontal: CipherbookVisualTokens.space12,
          vertical: CipherbookVisualTokens.space8,
        ),
        minimum: const BoxConstraints(
          minHeight: CipherbookVisualTokens.controlHeight,
        ),
        tapTarget: const Size.square(CipherbookVisualTokens.controlHeight),
        onPressed: _copy,
        child: Row(
          children: [
            GlyphIcon(widget.icon, size: 16),
            const SizedBox(width: CipherbookVisualTokens.space8),
            Expanded(
              child: Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: CipherbookVisualTokens.space8),
            SizedBox(
              width: 48,
              child: AnimatedSwitcher(
                duration: CipherbookVisualTokens.motionFast,
                child: Text(
                  _copied ? '已复制' : '复制',
                  key: ValueKey(_copied),
                  textAlign: TextAlign.end,
                  style: AppTextStyle.footnote
                      .of(context, emphasized: _copied)
                      .copyWith(color: feedbackColor),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RemoteSyncInfoLine extends StatelessWidget {
  const _RemoteSyncInfoLine({
    super.key,
    required this.icon,
    required this.label,
  });

  final Glyph icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: CipherbookVisualTokens.controlHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: CipherbookVisualTokens.space12,
        ),
        child: Row(
          children: [
            GlyphIcon(icon, size: 16),
            const SizedBox(width: CipherbookVisualTokens.space8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RemoteSyncNotice extends StatelessWidget {
  const _RemoteSyncNotice({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.only(left: CipherbookVisualTokens.space8),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: color, width: 2)),
      ),
      child: Text(
        text,
        style: AppTextStyle.footnote.of(context).copyWith(color: color),
      ),
    );
  }
}

enum _RemoteSetupMode { create, join }

Future<void> _showRemoteSetupDialog(
  BuildContext context, {
  required VaultController controller,
  required DeviceIdentityService deviceIdentityService,
  required _RemoteSetupMode mode,
}) {
  return showFloatingDialog<void>(
    context: context,
    child: _RemoteSetupDialog(
      controller: controller,
      deviceIdentityService: deviceIdentityService,
      mode: mode,
    ),
  );
}

class _RemoteSetupDialog extends StatefulWidget {
  const _RemoteSetupDialog({
    required this.controller,
    required this.deviceIdentityService,
    required this.mode,
  });

  final VaultController controller;
  final DeviceIdentityService deviceIdentityService;
  final _RemoteSetupMode mode;

  @override
  State<_RemoteSetupDialog> createState() => _RemoteSetupDialogState();
}

class _RemoteSetupDialogState extends State<_RemoteSetupDialog> {
  late final TextEditingController _serverController;
  late final TextEditingController _displayNameController;
  late final TextEditingController _passwordController;
  late final TextEditingController _bootstrapController;
  late final TextEditingController _pairingController;
  String? _deviceName;
  bool _loadingDeviceName = true;
  bool _submitting = false;
  String? _error;

  bool get _creating => widget.mode == _RemoteSetupMode.create;

  @override
  void initState() {
    super.initState();
    _serverController = TextEditingController(text: 'https://');
    _displayNameController = TextEditingController(text: '我的密码库');
    _passwordController = TextEditingController();
    _bootstrapController = TextEditingController();
    _pairingController = TextEditingController();
    unawaited(_loadDeviceName());
  }

  @override
  void dispose() {
    _serverController.dispose();
    _displayNameController.dispose();
    _passwordController.dispose();
    _bootstrapController.dispose();
    _pairingController.dispose();
    super.dispose();
  }

  Future<void> _loadDeviceName() async {
    var deviceName = fallbackDeviceName();
    try {
      final resolved = await widget.deviceIdentityService.getDeviceName();
      deviceName = normalizeDeviceName(resolved) ?? deviceName;
    } catch (_) {
      // The fallback keeps setup usable if a platform channel is unavailable.
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _deviceName = deviceName;
      _loadingDeviceName = false;
    });
  }

  Future<void> _submit() async {
    final serverText = _serverController.text.trim();
    final serverUri = Uri.tryParse(serverText);
    final deviceName = _deviceName;
    final password = _passwordController.text;
    if (serverUri == null || !serverUri.hasScheme || serverUri.host.isEmpty) {
      _setError('请输入完整的服务器地址。');
      return;
    }
    if (deviceName == null || deviceName.isEmpty) {
      _setError('正在读取本机名称，请稍后再试。');
      return;
    }
    if (password.trim().isEmpty) {
      _setError('请输入密码库主密码。');
      return;
    }
    if (_creating && _bootstrapController.text.trim().isEmpty) {
      _setError('请输入服务器初始化凭据。');
      return;
    }
    if (!_creating && _pairingController.text.trim().isEmpty) {
      _setError('请输入配对码。');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final result = _creating
        ? await widget.controller.configureRemoteSync(
            baseUri: serverUri,
            bootstrapToken: _bootstrapController.text,
            password: password,
            displayName: _displayNameController.text,
            deviceName: deviceName,
          )
        : await widget.controller.pairRemoteSync(
            baseUri: serverUri,
            pairingCode: _pairingController.text,
            password: password,
            deviceName: deviceName,
          );
    if (!mounted) {
      return;
    }
    if (result.succeeded) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _submitting = false;
      _error =
          result.error?.toString() ??
          widget.controller.message ??
          '连接服务器失败，本地密码库仍可正常使用。';
    });
  }

  void _setError(String message) {
    setState(() {
      _error = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: ValueKey(
        _creating ? 'prism-remote-setup-create' : 'prism-remote-setup-join',
      ),
      title: _creating ? '创建 VPS 同步账号' : '加入已有 VPS 同步',
      hasFields: true,
      destructive: false,
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('prism-remote-setup-submit'),
          onPressed: _submitting || _loadingDeviceName
              ? null
              : () => unawaited(_submit()),
          child: Text(_submitting ? '连接中…' : (_creating ? '创建并上传' : '配对并同步')),
        ),
      ],
      child: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _RemoteDeviceIdentityLine(
              deviceName: _deviceName,
              loading: _loadingDeviceName,
            ),
            const SizedBox(height: CipherbookVisualTokens.space8),
            if (!_creating) ...[
              Text(
                '先在已配置设备生成配对码，再在这里加入。',
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: CipherbookVisualTokens.space8),
            ],
            TextField(
              key: const ValueKey('prism-remote-server'),
              controller: _serverController,
              enabled: !_submitting,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
              autocorrect: false,
              decoration: const InputDecoration(hintText: '服务器地址'),
            ),
            const SizedBox(height: CipherbookVisualTokens.space8),
            if (_creating)
              TextField(
                key: const ValueKey('prism-remote-display-name'),
                controller: _displayNameController,
                enabled: !_submitting,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(hintText: '密码库名称'),
              ),
            if (_creating)
              const SizedBox(height: CipherbookVisualTokens.space8),
            if (!_creating) ...[
              TextField(
                key: const ValueKey('prism-remote-pairing-code'),
                controller: _pairingController,
                enabled: !_submitting,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                decoration: const InputDecoration(hintText: '配对码'),
              ),
              const SizedBox(height: CipherbookVisualTokens.space8),
            ],
            TextField(
              key: const ValueKey('prism-remote-password'),
              controller: _passwordController,
              enabled: !_submitting,
              obscureText: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) {
                if (!_submitting) {
                  unawaited(_submit());
                }
              },
              decoration: const InputDecoration(hintText: '主密码'),
            ),
            if (_creating) ...[
              const SizedBox(height: CipherbookVisualTokens.space8),
              TextField(
                key: const ValueKey('prism-remote-bootstrap'),
                controller: _bootstrapController,
                enabled: !_submitting,
                obscureText: true,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) {
                  if (!_submitting) {
                    unawaited(_submit());
                  }
                },
                decoration: const InputDecoration(hintText: '服务器初始化凭据'),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: CipherbookVisualTokens.space8),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _error!,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: CipherbookVisualTokens.danger),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RemoteDeviceIdentityLine extends StatelessWidget {
  const _RemoteDeviceIdentityLine({
    required this.deviceName,
    required this.loading,
  });

  final String? deviceName;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('prism-remote-device-identity'),
      padding: const EdgeInsets.symmetric(
        horizontal: CipherbookVisualTokens.space12,
        vertical: CipherbookVisualTokens.space8,
      ),
      decoration: BoxDecoration(
        color: CipherbookVisualTokens.surfaceMuted,
        borderRadius: CipherbookVisualTokens.controlRadius,
        border: Border.fromBorderSide(CipherbookVisualTokens.borderSide),
      ),
      child: Row(
        children: [
          const GlyphIcon(VaultGlyphs.dashboard, size: 16),
          const SizedBox(width: CipherbookVisualTokens.space8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本机设备',
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
                Text(
                  loading ? '正在读取…' : (deviceName ?? '暂不可用'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context, emphasized: true),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> _showRemoteUnlockDialog(
  BuildContext context,
  VaultController controller,
) {
  return showFloatingDialog<void>(
    context: context,
    child: _RemoteUnlockDialog(controller: controller),
  );
}

class _RemoteUnlockDialog extends StatefulWidget {
  const _RemoteUnlockDialog({required this.controller});

  final VaultController controller;

  @override
  State<_RemoteUnlockDialog> createState() => _RemoteUnlockDialogState();
}

class _RemoteUnlockDialogState extends State<_RemoteUnlockDialog> {
  final TextEditingController _passwordController = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_passwordController.text.trim().isEmpty) {
      setState(() {
        _error = '请输入 VPS 同步主密码。';
      });
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final result = await widget.controller.unlockRemoteSync(
      _passwordController.text,
    );
    if (!mounted) {
      return;
    }
    if (result.succeeded) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _submitting = false;
      _error =
          result.error?.toString() ?? widget.controller.message ?? '同步密钥解锁失败。';
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('prism-remote-unlock-dialog'),
      title: '解锁 VPS 同步',
      hasFields: true,
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('prism-remote-unlock-submit'),
          onPressed: _submitting ? null : () => unawaited(_submit()),
          child: Text(_submitting ? '解锁中…' : '解锁'),
        ),
      ],
      child: SizedBox(
        width: 360,
        child: TextField(
          key: const ValueKey('prism-remote-unlock-password'),
          controller: _passwordController,
          autofocus: true,
          enabled: !_submitting,
          obscureText: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) {
            if (!_submitting) {
              unawaited(_submit());
            }
          },
          decoration: InputDecoration(hintText: '主密码', errorText: _error),
        ),
      ),
    );
  }
}

Future<void> _showRemotePairingCode(
  BuildContext context,
  VaultController controller,
) async {
  final pairing = await controller.createRemotePairingCode();
  if (!context.mounted) {
    return;
  }
  if (pairing == null) {
    await showFloatingDialog<void>(
      context: context,
      child: AlertDialog(
        title: '生成配对码失败',
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
        child: Text(
          controller.remoteSyncError ?? controller.message ?? '服务器没有返回配对码。',
        ),
      ),
    );
    return;
  }
  await showFloatingDialog<void>(
    context: context,
    child: _RemotePairingDialog(
      pairing: pairing,
      serverAddress: controller.remoteSyncAccount?.baseUri.toString() ?? '',
    ),
  );
}

class _RemotePairingDialog extends StatefulWidget {
  const _RemotePairingDialog({
    required this.pairing,
    required this.serverAddress,
  });

  final RemoteSyncPairing pairing;
  final String serverAddress;

  @override
  State<_RemotePairingDialog> createState() => _RemotePairingDialogState();
}

class _RemotePairingDialogState extends State<_RemotePairingDialog> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.pairing.code));
    if (!mounted) {
      return;
    }
    setState(() {
      _copied = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('prism-remote-pairing-dialog'),
      title: '配对码',
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        OutlinedButton(onPressed: _copy, child: Text(_copied ? '已复制' : '复制')),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.serverAddress.isNotEmpty) ...[
            _CopyableRemoteSyncInfoLine(
              key: const ValueKey('prism-remote-pairing-address'),
              icon: VaultGlyphs.vault,
              label: widget.serverAddress,
              semanticsLabel: 'VPS 配对地址',
            ),
            const SizedBox(height: CipherbookVisualTokens.space12),
          ],
          SelectableText(
            widget.pairing.code,
            textAlign: TextAlign.center,
            style: AppTextStyle.headline.of(context, emphasized: true),
          ),
          const SizedBox(height: CipherbookVisualTokens.space8),
          Text(
            '10 分钟内有效，只能使用一次。',
            textAlign: TextAlign.center,
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

Future<void> _showRemoteDevicesDialog(
  BuildContext context,
  VaultController controller,
) {
  return showFloatingDialog<void>(
    context: context,
    child: _RemoteDevicesDialog(controller: controller),
  );
}

class _RemoteDevicesDialog extends StatefulWidget {
  const _RemoteDevicesDialog({required this.controller});

  final VaultController controller;

  @override
  State<_RemoteDevicesDialog> createState() => _RemoteDevicesDialogState();
}

class _RemoteDevicesDialogState extends State<_RemoteDevicesDialog> {
  List<RemoteSyncDevice>? _devices;
  bool _loading = true;
  String? _error;
  String? _revokingId;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final devices = await widget.controller.listRemoteDevices();
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = false;
      _devices = devices;
      _error = devices == null
          ? widget.controller.remoteSyncError ??
                widget.controller.message ??
                '无法读取设备列表。'
          : null;
    });
  }

  Future<void> _revoke(RemoteSyncDevice device) async {
    final password = await _promptPasswordToRemoveDevice(context, device);
    if (!mounted || password == null) {
      return;
    }
    setState(() {
      _revokingId = device.id;
      _error = null;
    });
    final result = await widget.controller.revokeRemoteDevice(
      deviceId: device.id,
      password: password,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _revokingId = null;
      _error = result.succeeded
          ? null
          : result.error?.toString() ??
                widget.controller.remoteSyncError ??
                '移除配对设备失败。';
    });
    if (result.succeeded) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentDeviceId = widget.controller.remoteSyncAccount?.deviceId;
    return AlertDialog(
      key: const ValueKey('prism-remote-devices-dialog'),
      title: '同步设备',
      padding: const EdgeInsets.fromLTRB(
        CipherbookVisualTokens.space24,
        CipherbookVisualTokens.space12,
        CipherbookVisualTokens.space24,
        CipherbookVisualTokens.space16,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
      child: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(CipherbookVisualTokens.space24),
                child: Center(
                  child: ActivityIndicator(size: 28, semanticLabel: '正在读取设备'),
                ),
              )
            else if (_error != null)
              Text(
                _error!,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: CipherbookVisualTokens.danger),
              )
            else ...[
              if (_devices == null || _devices!.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: CipherbookVisualTokens.space16,
                  ),
                  child: Text(
                    '暂无设备',
                    textAlign: TextAlign.center,
                    style: AppTextStyle.subheadline
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                )
              else
                for (final device in _devices!) ...[
                  _RemoteDeviceRow(
                    device: device,
                    current: device.id == currentDeviceId,
                    busy: _revokingId != null,
                    onRevoke:
                        device.id == currentDeviceId ||
                            device.status != 'active'
                        ? null
                        : () => unawaited(_revoke(device)),
                  ),
                  if (device != _devices!.last)
                    const SizedBox(height: CipherbookVisualTokens.space4),
                ],
            ],
          ],
        ),
      ),
    );
  }
}

class _RemoteDeviceRow extends StatelessWidget {
  const _RemoteDeviceRow({
    required this.device,
    required this.current,
    required this.busy,
    required this.onRevoke,
  });

  final RemoteSyncDevice device;
  final bool current;
  final bool busy;
  final VoidCallback? onRevoke;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: CipherbookVisualTokens.space12,
        vertical: CipherbookVisualTokens.space8,
      ),
      decoration: BoxDecoration(
        color: context.colorScheme.surfaceContainerLow,
        borderRadius: CipherbookVisualTokens.controlRadius,
        border: Border.all(color: context.colorScheme.outlineVariant),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  device.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline.of(context, emphasized: true),
                ),
                Text(
                  current
                      ? '当前设备'
                      : (device.status == 'active' ? '已授权' : '已撤销'),
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (onRevoke != null)
            TextButton(
              onPressed: busy ? null : onRevoke,
              child: const Text('移除'),
            ),
        ],
      ),
    );
  }
}
