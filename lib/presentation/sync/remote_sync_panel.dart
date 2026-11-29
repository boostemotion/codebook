import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../../models/remote_sync_models.dart';
import '../../models/vps_update_models.dart';
import '../../state/vault_controller.dart';
import '../theme/cipherbook_glyphs.dart';
import '../theme/cipherbook_visual_tokens.dart';

class CipherbookRemoteSyncPanel extends StatelessWidget {
  const CipherbookRemoteSyncPanel({
    super.key,
    required this.controller,
    required this.busy,
  });

  final VaultController controller;
  final bool busy;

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
            _RemoteSyncSetupActions(controller: controller, busy: busy)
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
  const _RemoteSyncSetupActions({required this.controller, required this.busy});

  final VaultController controller;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: CipherbookVisualTokens.space12),
        Text(
          '在任意一台已解锁设备创建同步账号，其他设备用配对码加入。',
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
              key: const ValueKey('prism-remote-sync-create'),
              onPressed: busy
                  ? null
                  : () => unawaited(
                      _showRemoteSetupDialog(
                        context,
                        controller: controller,
                        mode: _RemoteSetupMode.create,
                      ),
                    ),
              icon: const GlyphIcon(VaultGlyphs.add, size: 16),
              label: const Text('创建账号'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('prism-remote-sync-join'),
              onPressed: busy
                  ? null
                  : () => unawaited(
                      _showRemoteSetupDialog(
                        context,
                        controller: controller,
                        mode: _RemoteSetupMode.join,
                      ),
                    ),
              icon: const GlyphIcon(VaultGlyphs.sync, size: 16),
              label: const Text('加入设备'),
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
        const SizedBox(height: CipherbookVisualTokens.space12),
        _RemoteSyncInfoLine(
          icon: VaultGlyphs.vault,
          label: account.baseUri.toString(),
        ),
        const SizedBox(height: CipherbookVisualTokens.space4),
        _RemoteSyncInfoLine(
          icon: VaultGlyphs.dashboard,
          label:
              '${account.deviceName} · 版本 ${account.progress.revision} · 信封 ${account.keyEnvelope.envelopeRevision}',
        ),
        const SizedBox(height: CipherbookVisualTokens.space8),
        _VpsUpdateStatusLine(
          state: controller.vpsUpdateState,
          onCheck: () => unawaited(controller.checkVpsUpdate()),
        ),
        if (lastResult != null && !controller.remoteSyncReady) ...[
          const SizedBox(height: CipherbookVisualTokens.space8),
          _RemoteSyncNotice(
            text: _lastResultText(lastResult),
            color: colorScheme.onSurfaceVariant,
          ),
        ],
        if (error != null && error.isNotEmpty) ...[
          const SizedBox(height: CipherbookVisualTokens.space8),
          _RemoteSyncNotice(
            text: '$error\n本地密码库仍可正常使用。',
            color: CipherbookVisualTokens.warning,
          ),
        ],
        const SizedBox(height: CipherbookVisualTokens.space16),
        Wrap(
          spacing: CipherbookVisualTokens.space8,
          runSpacing: CipherbookVisualTokens.space8,
          alignment: WrapAlignment.end,
          children: [
            if (!controller.remoteSyncReady)
              FilledButton.icon(
                key: const ValueKey('prism-remote-sync-unlock'),
                onPressed: busy
                    ? null
                    : () => unawaited(
                        _showRemoteUnlockDialog(context, controller),
                      ),
                icon: const GlyphIcon(VaultGlyphs.shield, size: 16),
                label: const Text('解锁同步'),
              )
            else
              FilledButton.icon(
                key: const ValueKey('prism-remote-sync-now'),
                onPressed: busy
                    ? null
                    : () => unawaited(controller.syncRemote()),
                icon: const GlyphIcon(VaultGlyphs.sync, size: 16),
                label: const Text('立即同步'),
              ),
            OutlinedButton.icon(
              key: const ValueKey('prism-remote-sync-pairing'),
              onPressed: busy
                  ? null
                  : () =>
                        unawaited(_showRemotePairingCode(context, controller)),
              icon: const GlyphIcon(VaultGlyphs.sync, size: 16),
              label: const Text('配对码'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('prism-remote-sync-devices'),
              onPressed: busy
                  ? null
                  : () => unawaited(
                      _showRemoteDevicesDialog(context, controller),
                    ),
              icon: const GlyphIcon(VaultGlyphs.dashboard, size: 16),
              label: const Text('设备'),
            ),
          ],
        ),
        const SizedBox(height: CipherbookVisualTokens.space12),
        Row(
          children: [
            Expanded(
              child: Text('自动同步', style: AppTextStyle.subheadline.of(context)),
            ),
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
        ),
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

class _VpsUpdateStatusLine extends StatelessWidget {
  const _VpsUpdateStatusLine({required this.state, required this.onCheck});

  final VpsUpdateState state;
  final VoidCallback onCheck;

  @override
  Widget build(BuildContext context) {
    final (label, color) = _labelAndColor(context);
    final status = Row(
      children: [
        GlyphIcon(
          state.hasUpdate ? VaultGlyphs.sync : VaultGlyphs.shield,
          size: 15,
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
          onPressed: state.isChecking ? null : onCheck,
          icon: const GlyphIcon(VaultGlyphs.sync, size: 15),
          label: Text(state.isChecking ? '检测中' : '检测更新'),
        ),
      ],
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

class _RemoteSyncInfoLine extends StatelessWidget {
  const _RemoteSyncInfoLine({required this.icon, required this.label});

  final Glyph icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        GlyphIcon(icon, size: 15),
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
  required _RemoteSetupMode mode,
}) {
  return showFloatingDialog<void>(
    context: context,
    child: _RemoteSetupDialog(controller: controller, mode: mode),
  );
}

class _RemoteSetupDialog extends StatefulWidget {
  const _RemoteSetupDialog({required this.controller, required this.mode});

  final VaultController controller;
  final _RemoteSetupMode mode;

  @override
  State<_RemoteSetupDialog> createState() => _RemoteSetupDialogState();
}

class _RemoteSetupDialogState extends State<_RemoteSetupDialog> {
  late final TextEditingController _serverController;
  late final TextEditingController _displayNameController;
  late final TextEditingController _deviceNameController;
  late final TextEditingController _passwordController;
  late final TextEditingController _bootstrapController;
  late final TextEditingController _pairingController;
  bool _submitting = false;
  String? _error;

  bool get _creating => widget.mode == _RemoteSetupMode.create;

  @override
  void initState() {
    super.initState();
    _serverController = TextEditingController(text: 'https://');
    _displayNameController = TextEditingController(text: '我的密码库');
    _deviceNameController = TextEditingController(text: _defaultDeviceName());
    _passwordController = TextEditingController();
    _bootstrapController = TextEditingController();
    _pairingController = TextEditingController();
  }

  @override
  void dispose() {
    _serverController.dispose();
    _displayNameController.dispose();
    _deviceNameController.dispose();
    _passwordController.dispose();
    _bootstrapController.dispose();
    _pairingController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final serverText = _serverController.text.trim();
    final serverUri = Uri.tryParse(serverText);
    final deviceName = _deviceNameController.text.trim();
    final password = _passwordController.text;
    if (serverUri == null || !serverUri.hasScheme || serverUri.host.isEmpty) {
      _setError('请输入完整的服务器地址。');
      return;
    }
    if (deviceName.isEmpty) {
      _setError('请输入设备名称。');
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
      title: _creating ? '创建 VPS 同步账号' : '加入 VPS 同步',
      hasFields: true,
      destructive: false,
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('prism-remote-setup-submit'),
          onPressed: _submitting ? null : () => unawaited(_submit()),
          child: Text(_submitting ? '连接中…' : (_creating ? '创建并上传' : '配对并同步')),
        ),
      ],
      child: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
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
            TextField(
              key: const ValueKey('prism-remote-device-name'),
              controller: _deviceNameController,
              enabled: !_submitting,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(hintText: '设备名称'),
            ),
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
    child: _RemotePairingDialog(pairing: pairing),
  );
}

class _RemotePairingDialog extends StatefulWidget {
  const _RemotePairingDialog({required this.pairing});

  final RemoteSyncPairing pairing;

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
    setState(() {
      _revokingId = device.id;
      _error = null;
    });
    final result = await widget.controller.revokeRemoteDevice(device.id);
    if (!mounted) {
      return;
    }
    setState(() {
      _revokingId = null;
      _error = result.succeeded
          ? null
          : result.error?.toString() ??
                widget.controller.remoteSyncError ??
                '撤销设备失败。';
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
              child: const Text('撤销'),
            ),
        ],
      ),
    );
  }
}

String _defaultDeviceName() {
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return 'Android';
    case TargetPlatform.windows:
      return 'Windows';
    case TargetPlatform.iOS:
      return 'iPhone';
    case TargetPlatform.macOS:
      return 'Mac';
    case TargetPlatform.linux:
      return 'Linux';
    case TargetPlatform.fuchsia:
      return 'Cipherbook';
  }
}
