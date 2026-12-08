// 新版本提示对话框

import 'dart:io';

import 'package:flutter/material.dart';

import '../services/update_service.dart';

/// 显示新版本对话框。
///
/// [onDismiss] 在用户点击“稍后”时调用，可用于记录跳过的版本。
Future<void> showUpdateDialog(
  BuildContext context,
  UpdateCheckResult result, {
  VoidCallback? onDismiss,
}) {
  final release = result.release;
  if (release == null) return Future.value();

  return showDialog<void>(
    context: context,
    builder: (context) => _UpdateDialog(result: result, onDismiss: onDismiss),
  );
}

class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog({required this.result, this.onDismiss});

  final UpdateCheckResult result;
  final VoidCallback? onDismiss;

  Future<void> _openReleasePage(ScaffoldMessengerState messenger) async {
    final release = result.release!;
    final url = UpdateService.resolveUrl(release.htmlUrl);
    try {
      if (Platform.isWindows) {
        await Process.run('cmd', ['/c', 'start', '', url]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [url]);
      } else {
        await Process.start('xdg-open', [url]);
      }
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text('无法打开下载页面')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final release = result.release!;
    final publishedAt = release.publishedAt;

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.system_update, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(child: Text('发现新版本 v${release.version}')),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '当前版本 v${result.currentVersion}',
              style: TextStyle(fontSize: 13, color: theme.colorScheme.outline),
            ),
            if (release.prerelease) ...[
              const SizedBox(height: 4),
              Text(
                '预发布版本',
                style: TextStyle(
                  fontSize: 13,
                  color: theme.colorScheme.tertiary,
                ),
              ),
            ],
            if (publishedAt != null) ...[
              const SizedBox(height: 4),
              Text(
                '发布于 ${_formatDate(publishedAt)}',
                style: TextStyle(
                  fontSize: 13,
                  color: theme.colorScheme.outline,
                ),
              ),
            ],
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: SingleChildScrollView(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    release.notes.isEmpty ? '本次更新暂无说明。' : release.notes,
                    style: const TextStyle(fontSize: 14, height: 1.4),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.of(context).pop();
            onDismiss?.call();
          },
          child: const Text('稍后'),
        ),
        FilledButton.icon(
          onPressed: () {
            final messenger = ScaffoldMessenger.of(context);
            Navigator.of(context).pop();
            _openReleasePage(messenger);
          },
          icon: const Icon(Icons.download),
          label: const Text('前往下载'),
        ),
      ],
    );
  }

  String _formatDate(DateTime time) {
    final local = time.toLocal();
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    return '${local.year}-$month-$day';
  }
}
