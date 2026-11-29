import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../../core/app_info.dart';
import '../../../core/storage/data_backup_service.dart';
import '../../../core/storage/data_restore_guard.dart';
import '../../../core/storage/models/data_backup.dart';
import '../../theme/app_palette.dart';
import '../../theme/app_tokens.dart';
import '../dialogs/app_dialog.dart';
import '../widgets/app_message.dart';

/// 展示「备份与还原」管理弹窗（对齐单入口列表交互：新建 / 还原 / 删除）。
Future<void> showBackupManagerDialog(
  BuildContext context, {
  required DataBackupService service,
  bool Function()? isPlaybackActive,
  Future<String?> Function(String suggestedName)? pickSavePath,
  Future<String?> Function()? pickOpenPath,
  VoidCallback? onRestored,
  VoidCallback? onChanged,
}) {
  return showAppDialog<void>(
    context: context,
    builder: (_) => BackupManagerDialog(
      service: service,
      isPlaybackActive: isPlaybackActive,
      pickSavePath: pickSavePath,
      pickOpenPath: pickOpenPath,
      onRestored: onRestored,
      onChanged: onChanged,
    ),
  );
}

/// 统一「备份与还原」管理弹窗。
class BackupManagerDialog extends StatefulWidget {
  final DataBackupService service;
  final bool Function()? isPlaybackActive;
  final Future<String?> Function(String suggestedName)? pickSavePath;
  final Future<String?> Function()? pickOpenPath;
  final VoidCallback? onRestored;
  final VoidCallback? onChanged;

  const BackupManagerDialog({
    super.key,
    required this.service,
    this.isPlaybackActive,
    this.pickSavePath,
    this.pickOpenPath,
    this.onRestored,
    this.onChanged,
  });

  @override
  State<BackupManagerDialog> createState() => _BackupManagerDialogState();
}

class _BackupManagerDialogState extends State<BackupManagerDialog> {
  List<ManagedBackupItem> _items = const [];
  String? _backupsPath;
  bool _loading = true;
  bool _busy = false;
  bool _restored = false;
  String? _notice;
  bool _noticeIsError = false;

  @override
  void initState() {
    super.initState();
    _restored = dataRestorePendingRestart;
    unawaited(_reload());
  }

  Future<void> _reload() async {
    try {
      final path = await widget.service.backupsDirectoryPath();
      final items = await widget.service.listManagedBackups();
      if (!mounted) return;
      setState(() {
        _backupsPath = path;
        _items = items;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _notice = _errorMessage(error);
        _noticeIsError = true;
      });
    }
  }

  void _setNotice(String text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _notice = text;
      _noticeIsError = error;
    });
  }

  Future<void> _createManualBackup() async {
    if (_busy || _restored) return;
    setState(() => _busy = true);
    try {
      final path = await widget.service.createManualBackup();
      widget.onChanged?.call();
      await _reload();
      _setNotice('已新建手动备份：${path.split(Platform.pathSeparator).last}');
      if (mounted) {
        showAppMessage('已新建手动备份', type: AppMessageType.success);
      }
    } on DataBackupException catch (error) {
      _setNotice(error.message, error: true);
    } catch (error) {
      _setNotice(_errorMessage(error), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreFromPath(String path) async {
    if (_busy || _restored) return;
    if (widget.isPlaybackActive?.call() ?? false) {
      _setNotice('请先停止播放，再还原备份', error: true);
      return;
    }

    setState(() => _busy = true);
    final DataBackup backup;
    try {
      backup = await widget.service.readBackupFile(path);
    } on DataBackupException catch (error) {
      _setNotice(error.message, error: true);
      if (mounted) setState(() => _busy = false);
      return;
    } catch (error) {
      _setNotice(_errorMessage(error), error: true);
      if (mounted) setState(() => _busy = false);
      return;
    }

    if (!mounted) return;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.card,
        title: Text('还原此备份？',
            style: TextStyle(
                color: context.palette.textTitle, fontSize: AppType.heading)),
        content: Text(
          '备份时间：${_formatFullTime(backup.createdAt)}\n'
          '应用版本：${backup.appVersion ?? '未记录'}\n'
          '文件：${backup.files.length} 个 · ${_formatSize(backup.totalBytes)}'
          '${backup.consistent ? '' : '\n注意：该备份生成时有文件正在写入，可能不是同一时刻。'}\n\n'
          '将覆盖当前的历史、收藏、设置、配置源与直播源；还原前会自动生成 pre-restore 备份。\n'
          '还原完成后需要重启应用后生效。',
          style: TextStyle(
              color: context.palette.textBody,
              fontSize: AppType.label,
              height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: context.palette.textSub)),
          ),
          ElevatedButton(
            key: const ValueKey('backup-restore-confirm'),
            style: _primaryButtonStyle(context),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认还原'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      if (mounted) setState(() => _busy = false);
      return;
    }

    try {
      final result = await widget.service.restoreBackup(path, expected: backup);
      if (!mounted) return;
      dataRestorePendingRestart = true;
      _restored = true;
      widget.onRestored?.call();
      widget.onChanged?.call();
      await _reload();
      _setNotice('还原完成：${result.restoredFiles.length} 个文件；请重启应用');
      if (!mounted) return;
      await showAppDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: context.palette.card,
          title: Text('还原完成',
              style: TextStyle(
                  color: context.palette.textTitle, fontSize: AppType.heading)),
          content: Text(
            '已还原 ${result.restoredFiles.length} 个文件。\n'
            '还原前保护备份：${result.preRestorePath}\n'
            '${result.preRestoreSkipped.isEmpty ? '' : '注意：还原前有 ${result.preRestoreSkipped.length} 个文件未能备份，其原内容不可还原。\n'}\n'
            '请关闭并重新打开应用后生效；在此之前请勿播放或修改设置。',
            style: TextStyle(
                color: context.palette.textBody,
                fontSize: AppType.label,
                height: 1.5),
          ),
          actions: [
            ElevatedButton(
              style: _primaryButtonStyle(context),
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    } on DataBackupException catch (error) {
      _setNotice(error.message, error: true);
    } catch (error) {
      _setNotice(_errorMessage(error), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteItem(ManagedBackupItem item) async {
    if (_busy || _restored) return;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.card,
        title: Text('删除备份？',
            style: TextStyle(
                color: context.palette.textTitle, fontSize: AppType.heading)),
        content: Text(
          '删除后无法找回该备份文件：\n${item.name}',
          style: TextStyle(
              color: context.palette.textBody,
              fontSize: AppType.label,
              height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: context.palette.textSub)),
          ),
          ElevatedButton(
            key: const ValueKey('backup-delete-confirm'),
            style: ElevatedButton.styleFrom(
              backgroundColor: context.palette.danger,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadii.sm)),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await widget.service.deleteManagedBackup(item.path);
      widget.onChanged?.call();
      await _reload();
      _setNotice('已删除：${item.name}');
    } on DataBackupException catch (error) {
      _setNotice(error.message, error: true);
    } catch (error) {
      _setNotice(_errorMessage(error), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importExternal() async {
    if (_busy || _restored) return;
    final pick = widget.pickOpenPath;
    String? path;
    if (pick != null) {
      path = await pick();
    } else {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(label: '$appDisplayName 数据备份', extensions: ['json']),
        ],
      );
      path = file?.path;
    }
    if (path == null || path.trim().isEmpty || !mounted) return;
    await _restoreFromPath(path);
  }

  Future<void> _exportExternal() async {
    if (_busy || _restored) return;
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final suggestedName = 'kimboku-backup-${now.year}${two(now.month)}'
        '${two(now.day)}-${two(now.hour)}${two(now.minute)}${two(now.second)}.json';
    final pick = widget.pickSavePath;
    String? path;
    if (pick != null) {
      path = await pick(suggestedName);
    } else {
      final location = await getSaveLocation(
        suggestedName: suggestedName,
        acceptedTypeGroups: [
          const XTypeGroup(label: '$appDisplayName 数据备份', extensions: ['json']),
        ],
      );
      path = location?.path;
    }
    if (path == null || path.trim().isEmpty || !mounted) return;

    setState(() => _busy = true);
    try {
      await widget.service.exportBackup(path);
      _setNotice('已导出到：$path');
      if (mounted) {
        showAppMessage('数据备份已导出', type: AppMessageType.success);
      }
    } on DataBackupException catch (error) {
      _setNotice(error.message, error: true);
    } catch (error) {
      _setNotice(_errorMessage(error), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final startupCount =
        _items.where((e) => e.kind == ManagedBackupKind.startup).length;
    final protectedCount = _items
        .where((e) =>
            e.kind == ManagedBackupKind.manual ||
            e.kind == ManagedBackupKind.preReset)
        .length;

    return Dialog(
      backgroundColor: palette.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        side: BorderSide(color: context.glassBorder),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: 660,
          maxHeight: 560,
          minWidth: 520,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部标题与操作栏（对齐：标题/说明 + 「+ 新建备份」「关闭」）
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '备份与还原',
                          style: TextStyle(
                            fontSize: AppType.heading,
                            fontWeight: FontWeight.bold,
                            color: palette.textTitle,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '自动备份保留最新 ${DataBackupService.maxStartupBackups} 份（当前 $startupCount 份）；'
                          '手动备份与初始化备份永不自动删除（当前 $protectedCount 份）。',
                          key: const ValueKey('backup-dialog-subtitle'),
                          style: TextStyle(
                            fontSize: AppType.body,
                            color: palette.textSub,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ElevatedButton.icon(
                        key: const ValueKey('backup-dialog-create'),
                        style: _primaryButtonStyle(context),
                        onPressed: _busy || _restored
                            ? null
                            : () => unawaited(_createManualBackup()),
                        icon: const Icon(Icons.add_rounded, size: 16),
                        label: const Text('新建备份'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        key: const ValueKey('backup-dialog-close'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: palette.textMain,
                          side: BorderSide(color: palette.borderStrong),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadii.sm),
                          ),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 10),
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('关闭'),
                      ),
                    ],
                  ),
                ],
              ),
              if (_restored) ...[
                const SizedBox(height: 10),
                Text(
                  '本次会话已完成还原；请重启应用后再继续操作。',
                  style: TextStyle(fontSize: AppType.body, color: palette.warning),
                ),
              ],
              if (_notice != null) ...[
                const SizedBox(height: 8),
                Text(
                  _notice!,
                  key: const ValueKey('backup-dialog-notice'),
                  style: TextStyle(
                    fontSize: AppType.body,
                    color: _noticeIsError ? palette.warning : palette.textSub,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Divider(height: 1, color: palette.divider),
              // 中部列表区域
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _items.isEmpty
                        ? Center(
                            child: Text(
                              '暂无本地备份，点击右上角「+ 新建备份」可立即保存当前数据。',
                              key: const ValueKey('backup-dialog-empty'),
                              style: TextStyle(
                                fontSize: AppType.body,
                                color: palette.textSub,
                              ),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            itemCount: _items.length,
                            separatorBuilder: (_, __) =>
                                Divider(height: 1, color: palette.divider),
                            itemBuilder: (context, index) => _BackupRow(
                              item: _items[index],
                              disabled: _busy || _restored,
                              onRestore: () =>
                                  unawaited(_restoreFromPath(_items[index].path)),
                              onDelete: () =>
                                  unawaited(_deleteItem(_items[index])),
                            ),
                          ),
              ),
              Divider(height: 1, color: palette.divider),
              const SizedBox(height: 8),
              // 底部扩展：保留导入外部备份与导出到外部路径能力
              Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      _backupsPath == null ? '' : '目录：$_backupsPath',
                      style: TextStyle(
                        fontSize: AppType.caption,
                        color: palette.textSub.withValues(alpha: 0.78),
                      ),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('backup-dialog-import-external'),
                    onPressed: _busy || _restored
                        ? null
                        : () => unawaited(_importExternal()),
                    child: const Text('从文件导入…'),
                  ),
                  TextButton(
                    key: const ValueKey('backup-dialog-export-external'),
                    onPressed: _busy || _restored
                        ? null
                        : () => unawaited(_exportExternal()),
                    child: const Text('导出到其他位置…'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BackupRow extends StatelessWidget {
  final ManagedBackupItem item;
  final bool disabled;
  final VoidCallback onRestore;
  final VoidCallback onDelete;

  const _BackupRow({
    required this.item,
    required this.disabled,
    required this.onRestore,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final (badgeText, badgeBg, badgeFg, badgeBorder) = switch (item.kind) {
      ManagedBackupKind.manual => (
          '手动',
          const Color(0xFF1F4E2E).withValues(alpha: 0.6),
          const Color(0xFF5AD07A),
          const Color(0xFF2EA44F).withValues(alpha: 0.65),
        ),
      ManagedBackupKind.preReset => (
          '初始化前',
          palette.warning.withValues(alpha: 0.14),
          palette.warning,
          palette.warning.withValues(alpha: 0.45),
        ),
      ManagedBackupKind.preRestore => (
          '恢复前',
          palette.raised,
          palette.textSub,
          palette.borderStrong,
        ),
      ManagedBackupKind.startup => (
          '自动',
          palette.raised,
          palette.textSub,
          palette.borderStrong,
        ),
    };

    return Padding(
      key: ValueKey('backup-item-${item.name}'),
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppType.label,
                    fontWeight: FontWeight.w600,
                    color: palette.textTitle,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${_formatFullTime(item.modified)} · ${_formatSize(item.bytes)}',
                  style: TextStyle(
                    fontSize: AppType.caption,
                    color: palette.textSub,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: badgeBg,
              borderRadius: BorderRadius.circular(AppRadii.sm),
              border: Border.all(color: badgeBorder),
            ),
            child: Text(
              badgeText,
              style: TextStyle(
                fontSize: AppType.caption,
                fontWeight: FontWeight.w600,
                color: badgeFg,
              ),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: ValueKey('backup-restore-${item.name}'),
            style: OutlinedButton.styleFrom(
              foregroundColor: palette.textMain,
              side: BorderSide(color: palette.borderStrong),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            ),
            onPressed: disabled ? null : onRestore,
            child: const Text('还原'),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: ValueKey('backup-delete-${item.name}'),
            style: OutlinedButton.styleFrom(
              foregroundColor: palette.textMain,
              side: BorderSide(color: palette.borderStrong),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            ),
            onPressed: disabled ? null : onDelete,
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }
}

ButtonStyle _primaryButtonStyle(BuildContext context) => ElevatedButton.styleFrom(
      backgroundColor: context.palette.accent,
      foregroundColor: Theme.of(context).colorScheme.onPrimary,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.sm)),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    );

String _formatFullTime(DateTime dt) {
  final local = dt.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}

String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

String _errorMessage(Object error) {
  if (error is FormatException) return error.message;
  if (error is StateError) return error.message;
  return error.toString().replaceFirst('Exception: ', '');
}
