import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../../state/vault_controller.dart';
import '../theme/cipherbook_visual_tokens.dart';

/// Shows the quick-unlock settings dialog (enable / disable / cold-start
/// allowance). On iOS this is the Face ID （面容识别） entry point; it is
/// presented from the tools page and as a one-time prompt right after the
/// first master-password unlock of a launch. Callers gate the iOS-only
/// presentation; Android/Windows keep their existing status-only card.
Future<void> showQuickUnlockSettingsDialog(
  BuildContext context,
  VaultController controller, {
  bool firstUnlockPrompt = false,
}) {
  return showFloatingDialog<void>(
    context: context,
    child: _QuickUnlockSettingsDialog(
      controller: controller,
      firstUnlockPrompt: firstUnlockPrompt,
    ),
  );
}

class _QuickUnlockSettingsDialog extends StatefulWidget {
  const _QuickUnlockSettingsDialog({
    required this.controller,
    required this.firstUnlockPrompt,
  });

  final VaultController controller;
  final bool firstUnlockPrompt;

  @override
  State<_QuickUnlockSettingsDialog> createState() =>
      _QuickUnlockSettingsDialogState();
}

class _QuickUnlockSettingsDialogState
    extends State<_QuickUnlockSettingsDialog> {
  bool _busy = false;
  String? _error;

  bool get _isIos => defaultTargetPlatform == TargetPlatform.iOS;

  String get _authName => _isIos
      ? '面容识别'
      : defaultTargetPlatform == TargetPlatform.android
      ? '指纹或面容'
      : '系统认证';

  Future<void> _enable() async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await widget.controller.enableQuickUnlock();
    if (!mounted) {
      return;
    }
    if (result.succeeded) {
      setState(() {
        _busy = false;
      });
      if (widget.firstUnlockPrompt) {
        Navigator.of(context).pop();
      }
      return;
    }
    setState(() {
      _busy = false;
      _error = _quickUnlockErrorMessage(result.error);
    });
  }

  Future<void> _disable() async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await widget.controller.disableQuickUnlock();
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _error = result.succeeded ? null : _quickUnlockErrorMessage(result.error);
    });
  }

  Future<void> _setWeakBiometric(bool value) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await widget.controller.setAllowWeakBiometricQuickUnlock(
      value,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _error = result.succeeded ? null : _quickUnlockErrorMessage(result.error);
    });
  }

  Future<void> _setColdStart(bool value) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await widget.controller.setAllowQuickUnlockOnFirstLaunch(
      value,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _error = result.succeeded ? null : _quickUnlockErrorMessage(result.error);
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return AlertDialog(
      key: const ValueKey('prism-quick-unlock-dialog'),
      title: _isIos ? '面容识别快速解锁' : '快速解锁',
      hasFields: true,
      destructive: false,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(widget.firstUnlockPrompt ? '以后设置' : '关闭'),
        ),
      ],
      child: SizedBox(
        width: 420,
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final supported = controller.quickUnlockSupported;
            final enabled = controller.quickUnlockEnabled;
            final weakOnly = controller.quickUnlockCapability == 'weak';
            final notEnrolled =
                controller.quickUnlockCapability == 'not_enrolled';
            final unavailable =
                controller.quickUnlockCapability == 'unavailable';
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  !supported
                      ? weakOnly
                            ? '当前设备仅支持弱级人脸识别。'
                            : notEnrolled
                            ? '尚未录入指纹或面容。'
                            : unavailable
                            ? '系统生物识别当前不可用。'
                            : '当前设备不支持$_authName快速解锁。'
                      : enabled
                      ? '已开启。锁定后可使用$_authName快速解锁。'
                      : '尚未开启。开启后可使用$_authName快速解锁，'
                            '无需每次都输入主密码。',
                  style: AppTextStyle.body
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
                if (!supported && !weakOnly) ...[
                  const SizedBox(height: CipherbookVisualTokens.space8),
                  Text(
                    _isIos
                        ? '常见原因是未在系统设置中录入面容或当前系统不支持。'
                              '主密码解锁不受影响，可继续使用主密码；'
                              '在系统设置中录入面容后可再次尝试开启。'
                        : defaultTargetPlatform == TargetPlatform.android
                        ? unavailable
                              ? '设备有指纹或面容硬件，但系统未把生物识别接口开放给第三方应用（系统返回不可用），无法用于快速解锁。'
                                    '主密码解锁不受影响，不需要反复重试；系统更新后可再次检查。'
                              : notEnrolled
                              ? '设备支持生物识别，但尚未录入指纹或面容。'
                                    '请先在系统设置中录入指纹或面容，再尝试开启快速解锁。'
                                    '主密码解锁不受影响。'
                              : '当前设备没有可用的生物识别认证。'
                                    '主密码解锁不受影响，可继续使用主密码。'
                        : '主密码解锁不受影响，可继续使用主密码。',
                    key: const ValueKey('prism-quick-unlock-unsupported'),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                ],
                if (weakOnly) ...[
                  const SizedBox(height: CipherbookVisualTokens.space12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '允许弱级人脸快速解锁（安全性较低）',
                          style: AppTextStyle.subheadline.of(
                            context,
                            emphasized: true,
                          ),
                        ),
                      ),
                      Switch(
                        key: const ValueKey('prism-quick-unlock-allow-weak'),
                        value: controller.weakBiometricQuickUnlockAllowed,
                        semanticLabel: '允许弱级人脸快速解锁',
                        onChanged: _busy
                            ? null
                            : (value) => unawaited(_setWeakBiometric(value)),
                      ),
                    ],
                  ),
                  const SizedBox(height: CipherbookVisualTokens.space4),
                  Text(
                    '平台将人脸识别归类为弱级，更容易被照片或视频欺骗，'
                    '安全性低于强生物识别。仅在接受这一风险时开启；'
                    '主密码始终可用，关闭此项会停用本次快速解锁设置。',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                ],
                if (supported && !enabled) ...[
                  const SizedBox(height: CipherbookVisualTokens.space12),
                  SizedBox(
                    height: CipherbookVisualTokens.mobileControlHeight,
                    child: FilledButton(
                      key: const ValueKey('prism-quick-unlock-enable'),
                      onPressed: _busy ? null : () => unawaited(_enable()),
                      child: Text(_isIos ? '开启面容识别快速解锁' : '开启快速解锁'),
                    ),
                  ),
                  const SizedBox(height: CipherbookVisualTokens.space8),
                  Text(
                    '$_authName仅用于释放本机保存的快速解锁密钥，'
                    '不会上传或保存主密码。',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                ],
                if (supported && enabled) ...[
                  const SizedBox(height: CipherbookVisualTokens.space12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '冷启动直接快速解锁',
                          style: AppTextStyle.subheadline.of(
                            context,
                            emphasized: true,
                          ),
                        ),
                      ),
                      Switch(
                        key: const ValueKey('prism-quick-unlock-cold-start'),
                        value: controller.allowQuickUnlockOnFirstLaunch,
                        semanticLabel: '冷启动直接快速解锁',
                        onChanged: _busy
                            ? null
                            : (value) => unawaited(_setColdStart(value)),
                      ),
                    ],
                  ),
                  const SizedBox(height: CipherbookVisualTokens.space4),
                  Text(
                    '开启后，下次冷启动时可直接使用$_authName解锁，'
                    '无需先输入主密码；关闭时必须先输入一次主密码。',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: CipherbookVisualTokens.space12),
                  SizedBox(
                    height: CipherbookVisualTokens.mobileControlHeight,
                    child: OutlinedButton(
                      key: const ValueKey('prism-quick-unlock-disable'),
                      onPressed: _busy ? null : () => unawaited(_disable()),
                      child: const Text('关闭快速解锁'),
                    ),
                  ),
                ],
                if (_busy) ...[
                  const SizedBox(height: CipherbookVisualTokens.space12),
                  const Row(
                    children: [
                      ActivityIndicator(size: 16),
                      SizedBox(width: CipherbookVisualTokens.space8),
                      Text('处理中…'),
                    ],
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: CipherbookVisualTokens.space8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _error!,
                      key: const ValueKey('prism-quick-unlock-error'),
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: CipherbookVisualTokens.danger),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

String _quickUnlockErrorMessage(Object? error) {
  if (error is StateError) {
    return error.message;
  }
  final message = error?.toString();
  if (message == null || message.isEmpty) {
    return '操作失败，请重试。';
  }
  return message
      .replaceFirst(RegExp(r'^Bad state: '), '')
      .replaceFirst(RegExp(r'^Exception: '), '');
}
