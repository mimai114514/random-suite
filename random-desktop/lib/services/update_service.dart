// 更新检查服务
// 通过 GitHub Releases API 检测是否有新版本

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'settings_service.dart';

/// 从网络获取 Release JSON 的回调，返回响应体；失败时返回 null
typedef ReleaseFetcher =
    Future<String?> Function(Uri uri, Map<String, String> headers);

/// 一个 GitHub Release
class AppRelease {
  const AppRelease({
    required this.version,
    required this.tagName,
    required this.htmlUrl,
    required this.notes,
    this.publishedAt,
    this.prerelease = false,
  });

  /// 去掉前缀 v 的版本号，例如 1.2.3
  final String version;
  final String tagName;
  final String htmlUrl;
  final String notes;
  final DateTime? publishedAt;
  final bool prerelease;
}

/// 更新检查结果
class UpdateCheckResult {
  const UpdateCheckResult({
    required this.currentVersion,
    this.release,
    this.error,
  });

  final String currentVersion;

  /// 仅当存在比当前版本更新的版本时非空
  final AppRelease? release;

  /// 检查失败时的错误码（network / parse）
  final String? error;

  bool get hasUpdate => release != null;

  bool get hasError => error != null;
}

class UpdateService {
  UpdateService._() {
    _httpClient.connectionTimeout = _timeout;
  }

  static final UpdateService instance = UpdateService._();

  static const String repository = 'mimai114514/random-suite';
  static const String releaseApiUrl =
      'https://api.github.com/repos/$repository/releases/latest';
  static const String releasePageUrl =
      'https://github.com/$repository/releases/latest';

  /// 自建镜像站前缀，路径沿用 GitHub 原始域名，例如：
  /// `https://<mirror>/api.github.com/...`、`https://<mirror>/github.com/...`
  static const String mirrorBaseUrl = 'https://github.spaceofinfinity.top';

  static const String mirrorReleaseApiUrl =
      '$mirrorBaseUrl/api.github.com/repos/$repository/releases/latest';

  static List<Uri> _releaseApiUris({
    String? mirrorUrl,
    required bool useMirror,
  }) {
    final uris = <Uri>[];
    final mirror = mirrorUrl ?? (useMirror ? mirrorReleaseApiUrl : '');
    if (mirror.isNotEmpty) {
      uris.add(Uri.parse(mirror));
    }
    uris.add(Uri.parse(releaseApiUrl));
    return uris;
  }

  /// 按当前网络通道把 GitHub 链接转换为镜像链接。
  static String resolveUrl(String url, {bool? useMirror}) {
    final mirror = useMirror ?? SettingsService.instance.useMirror;
    if (!mirror) return url;
    if (url.startsWith(mirrorBaseUrl)) return url;
    if (url.startsWith('https://')) {
      return '$mirrorBaseUrl/${url.substring('https://'.length)}';
    }
    if (url.startsWith('http://')) {
      return '$mirrorBaseUrl/${url.substring('http://'.length)}';
    }
    return url;
  }

  /// 自动检查的最小间隔
  static const Duration checkInterval = Duration(hours: 24);

  static const Duration _timeout = Duration(seconds: 8);

  final HttpClient _httpClient = HttpClient();

  /// 检查更新。
  ///
  /// [force] 为 true 时忽略自动检查开关与时间间隔（用于手动检查）。
  /// 自动检查失败时不会记录检查时间，以便下次启动重试。
  Future<UpdateCheckResult> check({
    bool force = false,
    ReleaseFetcher? fetcher,
    String? mirrorUrl,
  }) async {
    final currentVersion = await _currentVersion();

    if (!force) {
      if (!SettingsService.instance.autoCheckUpdates) {
        return UpdateCheckResult(currentVersion: currentVersion);
      }
      final lastCheck = SettingsService.instance.lastUpdateCheck;
      if (lastCheck != null &&
          DateTime.now().difference(lastCheck) < checkInterval) {
        return UpdateCheckResult(currentVersion: currentVersion);
      }
    }

    AppRelease? release;
    var sawResponse = false;
    final uris = _releaseApiUris(
      mirrorUrl: mirrorUrl,
      useMirror: SettingsService.instance.useMirror,
    );
    for (final uri in uris) {
      final body = await (fetcher ?? _fetch)(uri, _headers(currentVersion));
      if (body == null) continue;
      sawResponse = true;
      final parsed = parseRelease(body);
      if (parsed == null) continue;
      release = parsed;
      break;
    }

    if (release == null) {
      return UpdateCheckResult(
        currentVersion: currentVersion,
        error: sawResponse ? 'parse' : 'network',
      );
    }

    await SettingsService.instance.setLastUpdateCheck(DateTime.now());

    if (compareVersions(release.version, currentVersion) <= 0) {
      return UpdateCheckResult(currentVersion: currentVersion);
    }

    return UpdateCheckResult(currentVersion: currentVersion, release: release);
  }

  /// 判断某个版本是否被用户选择“稍后提醒”
  bool isSkipped(String version) {
    return SettingsService.instance.skippedUpdateVersion == version;
  }

  /// 忘记被跳过的版本（手动检查到新版本时使用）
  Future<void> clearSkippedVersion() async {
    await SettingsService.instance.clearSkippedUpdateVersion();
  }

  static Map<String, String> _headers(String currentVersion) {
    return {
      'Accept': 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
      'User-Agent': 'random-suite/$currentVersion',
    };
  }

  Future<String> _currentVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return normalizeVersion(info.version) ?? info.version;
    } catch (error) {
      debugPrint('[更新检查] 读取当前版本失败: $error');
      return '0.0.0';
    }
  }

  Future<String?> _fetch(Uri uri, Map<String, String> headers) async {
    try {
      final request = await _httpClient.getUrl(uri).timeout(_timeout);
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(_timeout);
      final body = await utf8.decoder.bind(response).join().timeout(_timeout);
      if (response.statusCode != HttpStatus.ok) {
        debugPrint('[更新检查] GitHub 返回 ${response.statusCode}');
        return null;
      }
      return body;
    } catch (error) {
      debugPrint('[更新检查] 请求失败: $error');
      return null;
    }
  }

  /// 解析 GitHub Release API 的响应体
  @visibleForTesting
  static AppRelease? parseRelease(String body) {
    try {
      final json = jsonDecode(body);
      if (json is! Map<String, dynamic>) return null;
      if (json['draft'] == true) return null;

      final tagName = json['tag_name'];
      final htmlUrl = json['html_url'];
      if (tagName is! String || tagName.isEmpty) return null;
      if (htmlUrl is! String || htmlUrl.isEmpty) return null;

      final version = normalizeVersion(tagName);
      if (version == null) return null;

      final notes = json['body'] is String ? json['body'] as String : '';
      final publishedAt = DateTime.tryParse(
        json['published_at'] is String ? json['published_at'] as String : '',
      );

      return AppRelease(
        version: version,
        tagName: tagName,
        htmlUrl: htmlUrl,
        notes: notes.trim(),
        publishedAt: publishedAt,
        prerelease: json['prerelease'] == true,
      );
    } catch (error) {
      debugPrint('[更新检查] 解析 Release 失败: $error');
      return null;
    }
  }

  /// 去掉版本号前缀 v/V 与构建元数据，无法识别时返回 null
  @visibleForTesting
  static String? normalizeVersion(String input) {
    var value = input.trim();
    if (value.isEmpty) return null;
    if (value.startsWith('v') || value.startsWith('V')) {
      value = value.substring(1);
    }
    final buildIndex = value.indexOf('+');
    if (buildIndex >= 0) {
      value = value.substring(0, buildIndex);
    }
    if (value.isEmpty) return null;
    return _ParsedVersion.parse(value) == null ? null : value;
  }

  /// 比较两个版本号，返回 -1 / 0 / 1（遵循 SemVer 规则）
  @visibleForTesting
  static int compareVersions(String a, String b) {
    final left = _ParsedVersion.parse(a);
    final right = _ParsedVersion.parse(b);
    if (left == null || right == null) return 0;

    for (var i = 0; i < 3; i++) {
      if (left.numbers[i] != right.numbers[i]) {
        return left.numbers[i] < right.numbers[i] ? -1 : 1;
      }
    }

    if (left.prerelease.isEmpty && right.prerelease.isEmpty) return 0;
    if (left.prerelease.isEmpty) return 1;
    if (right.prerelease.isEmpty) return -1;

    final length = left.prerelease.length < right.prerelease.length
        ? left.prerelease.length
        : right.prerelease.length;
    for (var i = 0; i < length; i++) {
      final result = _comparePrerelease(
        left.prerelease[i],
        right.prerelease[i],
      );
      if (result != 0) return result;
    }

    if (left.prerelease.length == right.prerelease.length) return 0;
    return left.prerelease.length < right.prerelease.length ? -1 : 1;
  }

  static int _comparePrerelease(String a, String b) {
    final aNumber = int.tryParse(a);
    final bNumber = int.tryParse(b);
    if (aNumber != null && bNumber != null) {
      return aNumber.compareTo(bNumber).sign;
    }
    if (aNumber != null) return -1;
    if (bNumber != null) return 1;
    return a.compareTo(b).sign;
  }
}

class _ParsedVersion {
  const _ParsedVersion(this.numbers, this.prerelease);

  final List<int> numbers;
  final List<String> prerelease;

  static _ParsedVersion? parse(String input) {
    var value = input.trim();
    if (value.startsWith('v') || value.startsWith('V')) {
      value = value.substring(1);
    }
    final buildIndex = value.indexOf('+');
    if (buildIndex >= 0) {
      value = value.substring(0, buildIndex);
    }
    if (value.isEmpty) return null;

    var core = value;
    var prerelease = <String>[];
    final dashIndex = value.indexOf('-');
    if (dashIndex >= 0) {
      core = value.substring(0, dashIndex);
      prerelease = value
          .substring(dashIndex + 1)
          .split('.')
          .where((part) => part.isNotEmpty)
          .toList(growable: false);
      if (prerelease.isEmpty) return null;
    }

    final parts = core.split('.');
    if (parts.isEmpty || parts.length > 3) return null;

    final numbers = <int>[];
    for (final part in parts) {
      final number = int.tryParse(part);
      if (number == null || number < 0) return null;
      numbers.add(number);
    }
    while (numbers.length < 3) {
      numbers.add(0);
    }

    return _ParsedVersion(numbers, prerelease);
  }
}
