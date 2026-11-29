import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../../models/vault_models.dart';
import '../../state/vault_controller.dart';
import '../theme/cipherbook_glyphs.dart';

typedef PasswordContextMenuBuilder =
    List<PopupMenuItem> Function(BuildContext context, VaultItem item);

List<PopupMenuItem> buildPasswordContextMenuItems({
  required BuildContext context,
  required VaultController controller,
  required VaultItem item,
  required VoidCallback onOpen,
  VoidCallback? onEdit,
  ValueChanged<VaultItem>? onChanged,
}) {
  Future<void> run(Future<bool> Function() operation) async {
    if (await operation()) {
      onChanged?.call(item);
    }
  }

  return [
    PopupMenuItem(
      label: '查看详情',
      glyph: Glyphs.chevronForward,
      onPressed: onOpen,
    ),
    if (!item.isDeleted && onEdit != null)
      PopupMenuItem(label: '编辑', glyph: VaultGlyphs.edit, onPressed: onEdit),
    if (!item.isDeleted)
      PopupMenuItem(
        label: item.favorite ? '取消收藏' : '收藏',
        glyph: VaultGlyphs.favorite,
        checked: item.favorite,
        onPressed: () => unawaited(
          run(
            () => togglePasswordFavorite(
              context: context,
              controller: controller,
              item: item,
            ),
          ),
        ),
      ),
    if (item.isDeleted)
      PopupMenuItem(
        label: '恢复',
        glyph: VaultGlyphs.restore,
        onPressed: () => unawaited(
          run(
            () => restorePasswordItem(
              context: context,
              controller: controller,
              item: item,
            ),
          ),
        ),
      )
    else
      PopupMenuItem(
        label: '移到回收站',
        glyph: VaultGlyphs.delete,
        danger: true,
        section: const PopupMenuSection(),
        onPressed: () => unawaited(
          run(
            () => movePasswordItemToRecycleBin(
              context: context,
              controller: controller,
              item: item,
            ),
          ),
        ),
      ),
    if (item.isDeleted)
      PopupMenuItem(
        label: '永久删除',
        glyph: VaultGlyphs.delete,
        danger: true,
        section: const PopupMenuSection(),
        onPressed: () => unawaited(
          run(
            () => permanentlyDeletePasswordItem(
              context: context,
              controller: controller,
              item: item,
            ),
          ),
        ),
      ),
  ];
}

Future<bool> togglePasswordFavorite({
  required BuildContext context,
  required VaultController controller,
  required VaultItem item,
}) async {
  final result = await controller.setItemFavorite(
    itemId: item.id,
    favorite: !item.favorite,
  );
  if (!context.mounted) {
    return result.error == null;
  }
  return _handleResult(context, result);
}

Future<bool> movePasswordItemToRecycleBin({
  required BuildContext context,
  required VaultController controller,
  required VaultItem item,
}) async {
  final confirmed = await _confirmPasswordAction(
    context: context,
    dialogKey: const ValueKey('prism-password-delete-confirm'),
    title: '移到回收站？',
    message: '“${_itemLabel(item)}”可从回收站恢复。',
    confirmLabel: '移到回收站',
    destructive: true,
  );
  if (!confirmed || !context.mounted) {
    return false;
  }
  final result = await controller.deleteItem(item.id);
  if (!context.mounted) {
    return result.error == null;
  }
  return _handleResult(context, result);
}

Future<bool> restorePasswordItem({
  required BuildContext context,
  required VaultController controller,
  required VaultItem item,
}) async {
  final result = await controller.restoreItem(item.id);
  if (!context.mounted) {
    return result.error == null;
  }
  return _handleResult(context, result);
}

Future<bool> permanentlyDeletePasswordItem({
  required BuildContext context,
  required VaultController controller,
  required VaultItem item,
}) async {
  final confirmed = await _confirmPasswordAction(
    context: context,
    dialogKey: const ValueKey('prism-password-delete-permanent-confirm'),
    title: '永久删除？',
    message: '“${_itemLabel(item)}”将被永久删除，且无法恢复。',
    confirmLabel: '永久删除',
    destructive: true,
  );
  if (!confirmed || !context.mounted) {
    return false;
  }
  final result = await controller.deleteItemPermanently(item.id);
  if (!context.mounted) {
    return result.error == null;
  }
  return _handleResult(context, result);
}

Future<bool> _confirmPasswordAction({
  required BuildContext context,
  required Key dialogKey,
  required String title,
  required String message,
  required String confirmLabel,
  required bool destructive,
}) async {
  final confirmed = await showFloatingDialog<bool>(
    context: context,
    child: Builder(
      builder: (dialogContext) {
        return AlertDialog(
          key: dialogKey,
          title: title,
          destructive: destructive,
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              key: const ValueKey('prism-password-delete-confirm-submit'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(confirmLabel),
            ),
          ],
          child: Text(message),
        );
      },
    ),
  );
  return confirmed ?? false;
}

Future<bool> _handleResult(
  BuildContext context,
  VaultOperationResult result,
) async {
  final error = result.error;
  if (error == null) {
    return true;
  }
  if (!context.mounted) {
    return false;
  }
  await showFloatingDialog<void>(
    context: context,
    child: Builder(
      builder: (dialogContext) {
        return AlertDialog(
          key: const ValueKey('prism-password-action-error'),
          title: '操作失败',
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('关闭'),
            ),
          ],
          child: Text(error.toString()),
        );
      },
    ),
  );
  return false;
}

String _itemLabel(VaultItem item) {
  final title = item.title.trim();
  return title.isEmpty ? '未命名条目' : title;
}
