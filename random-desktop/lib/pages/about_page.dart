import 'dart:io';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../services/settings_service.dart';
import '../services/update_service.dart';
import '../widgets/update_dialog.dart';

/// 关于页面
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  String _version = '';
  bool _autoCheckUpdates = true;
  bool _useMirror = false;
  bool _checkingUpdate = false;

  @override
  void initState() {
    super.initState();
    _autoCheckUpdates = SettingsService.instance.autoCheckUpdates;
    _useMirror = SettingsService.instance.useMirror;
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(() => _version = info.version);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _version = '未知');
      }
    }
  }

  Future<void> _launchUrl(String url) async {
    try {
      if (Platform.isWindows) {
        // 使用 CMD start 命令安全跳转浏览器，无需 url_launcher 依赖
        await Process.run('cmd', ['/c', 'start', '', url]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [url]);
      } else {
        await Process.start('xdg-open', [url]);
      }
    } catch (e) {
      if (mounted) {
        _showSnackBar('无法打开链接: $e');
      }
    }
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  void _updateAutoCheckUpdates(bool enabled) {
    setState(() => _autoCheckUpdates = enabled);
    SettingsService.instance.setAutoCheckUpdates(enabled);
  }

  void _updateUseMirror(bool enabled) {
    setState(() => _useMirror = enabled);
    SettingsService.instance.setNetworkChannel(
      enabled ? NetworkChannel.mirror : NetworkChannel.direct,
    );
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);

    final result = await UpdateService.instance.check(force: true);
    if (!mounted) return;
    setState(() => _checkingUpdate = false);

    if (result.hasError) {
      _showSnackBar('检查更新失败，请稍后重试');
      return;
    }
    if (!result.hasUpdate) {
      _showSnackBar('当前已是最新版本 v${result.currentVersion}');
      return;
    }

    await showUpdateDialog(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Column(
              children: [
                // Logo 区域（使用 ClipRRect 增加圆角）
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: [
                      BoxShadow(
                        color: colorScheme.shadow.withValues(alpha: 0.08),
                        blurRadius: 20,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: Image.asset(
                      'assets/app_icon.png',
                      width: 96,
                      height: 96,
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                // 应用名与版本
                Text(
                  'Random Desktop',
                  style: textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _version.isEmpty ? '版本: 读取中...' : '版本: v$_version',
                  style: textTheme.bodyMedium?.copyWith(
                    color: colorScheme.outline,
                  ),
                ),
                const SizedBox(height: 24),
                // 简短描述
                Text(
                  'Random Suite 是一套功能强大的随机抽取工具集。Random Desktop 为您提供列表管理、抽取日志以及多维度的数据统计功能。',
                  textAlign: TextAlign.center,
                  style: textTheme.bodyLarge?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 24),
                // 更新设置
                Card(
                  elevation: 0,
                  color: colorScheme.surfaceContainerLow,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    children: [
                      SwitchListTile(
                        secondary: const Icon(Icons.system_update_alt),
                        title: const Text('自动检查更新'),
                        subtitle: const Text('启动时检查 GitHub Release（每天最多一次）'),
                        value: _autoCheckUpdates,
                        onChanged: _updateAutoCheckUpdates,
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        secondary: const Icon(Icons.swap_horiz_rounded),
                        title: const Text('使用镜像站'),
                        subtitle: const Text('检查更新与下载页经镜像访问，失败时回落官方'),
                        value: _useMirror,
                        onChanged: _updateUseMirror,
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.cloud_download_outlined),
                        title: const Text('检查更新'),
                        subtitle: Text(
                          _useMirror ? '从镜像站获取最新版本' : '从 GitHub 获取最新版本',
                        ),
                        trailing: _checkingUpdate
                            ? const SizedBox(
                                width: 24,
                                height: 24,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.chevron_right),
                        onTap: _checkingUpdate ? null : _checkForUpdates,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                // GitHub 链接卡片
                Card(
                  elevation: 0,
                  color: colorScheme.surfaceContainerLow,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => _launchUrl(
                      'https://github.com/mimai114514/random-suite',
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              Icons.code_rounded,
                              color: colorScheme.onPrimaryContainer,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'GitHub 仓库',
                                  style: textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'https://github.com/mimai114514/random-suite',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: colorScheme.outline,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.open_in_new_rounded,
                            color: colorScheme.outline,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 48),
                // 版权信息
                Text(
                  '© 2026 mimai114514. All rights reserved.',
                  style: textTheme.labelSmall?.copyWith(
                    color: colorScheme.outline,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
