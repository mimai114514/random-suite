import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:random_desktop/services/settings_service.dart';
import 'package:random_desktop/services/update_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Random Desktop',
      packageName: 'io.github.mimai114514.random_suite',
      version: '4.2.0',
      buildNumber: '1',
      buildSignature: '',
    );
    await SettingsService.instance.init();
  });

  String releaseJson({
    String tag = 'v4.3.0',
    String body = 'release notes',
    bool draft = false,
    bool prerelease = false,
  }) {
    return jsonEncode({
      'tag_name': tag,
      'html_url':
          'https://github.com/mimai114514/random-suite/releases/tag/$tag',
      'body': body,
      'published_at': '2026-01-02T03:04:05Z',
      'draft': draft,
      'prerelease': prerelease,
    });
  }

  test('比较版本号遵循 SemVer', () {
    expect(UpdateService.compareVersions('1.0.0', '1.0.0'), 0);
    expect(UpdateService.compareVersions('v1.0.0', '1.0.0'), 0);
    expect(UpdateService.compareVersions('1.0.1', '1.0.0'), 1);
    expect(UpdateService.compareVersions('1.0.0', '1.0.1'), -1);
    expect(UpdateService.compareVersions('1.10.0', '1.9.9'), 1);
    expect(UpdateService.compareVersions('2.0', '2.0.0'), 0);
    expect(UpdateService.compareVersions('1.0.0-beta', '1.0.0'), -1);
    expect(UpdateService.compareVersions('1.0.0', '1.0.0-beta.2'), 1);
    expect(UpdateService.compareVersions('1.0.0-beta.1', '1.0.0-beta.2'), -1);
    expect(UpdateService.compareVersions('1.0.0-alpha', '1.0.0-beta'), -1);
    expect(UpdateService.compareVersions('1.0.0-beta.10', '1.0.0-beta.2'), 1);
  });

  test('解析 Release 并去掉版本前缀', () {
    final release = UpdateService.parseRelease(releaseJson(tag: 'v4.3.0'));

    expect(release, isNotNull);
    expect(release!.version, '4.3.0');
    expect(release.tagName, 'v4.3.0');
    expect(release.notes, 'release notes');
    expect(release.htmlUrl, contains('v4.3.0'));
    expect(release.publishedAt, isNotNull);
  });

  test('忽略草稿与无效标签', () {
    expect(UpdateService.parseRelease(releaseJson(draft: true)), isNull);
    expect(UpdateService.parseRelease(releaseJson(tag: 'latest')), isNull);
    expect(UpdateService.parseRelease('not json'), isNull);
  });

  test('检测到比当前版本更新的 Release', () async {
    final result = await UpdateService.instance.check(
      force: true,
      fetcher: (uri, headers) async => releaseJson(tag: 'v4.3.0'),
    );

    expect(result.hasError, isFalse);
    expect(result.hasUpdate, isTrue);
    expect(result.currentVersion, '4.2.0');
    expect(result.release!.version, '4.3.0');
  });

  test('当前版本与 Release 相同时没有更新', () async {
    final result = await UpdateService.instance.check(
      force: true,
      fetcher: (uri, headers) async => releaseJson(tag: 'v4.2.0'),
    );

    expect(result.hasError, isFalse);
    expect(result.hasUpdate, isFalse);
  });

  test('优先使用镜像源', () async {
    final calls = <Uri>[];
    final result = await UpdateService.instance.check(
      force: true,
      mirrorUrl: 'https://mirror.example.com/releases/latest',
      fetcher: (uri, headers) async {
        calls.add(uri);
        return releaseJson(tag: 'v4.3.0');
      },
    );

    expect(result.hasUpdate, isTrue);
    expect(calls, hasLength(1));
    expect(calls.single.host, 'mirror.example.com');
  });

  test('镜像源失败时回落官方 API', () async {
    final calls = <Uri>[];
    final result = await UpdateService.instance.check(
      force: true,
      mirrorUrl: 'https://mirror.example.com/releases/latest',
      fetcher: (uri, headers) async {
        calls.add(uri);
        if (uri.host == 'mirror.example.com') return null;
        return releaseJson(tag: 'v4.3.0');
      },
    );

    expect(result.hasUpdate, isTrue);
    expect(calls, hasLength(2));
    expect(calls.first.host, 'mirror.example.com');
    expect(calls.last.host, 'api.github.com');
  });

  test('镜像通道下默认请求镜像 API', () async {
    await SettingsService.instance.setNetworkChannel(NetworkChannel.mirror);
    final calls = <Uri>[];

    final result = await UpdateService.instance.check(
      force: true,
      fetcher: (uri, headers) async {
        calls.add(uri);
        return releaseJson(tag: 'v4.3.0');
      },
    );

    expect(result.hasUpdate, isTrue);
    expect(calls, hasLength(1));
    expect(calls.single.host, 'github.spaceofinfinity.top');
    expect(calls.single.path, startsWith('/api.github.com/repos/'));
  });

  test('直连通道下只请求官方 API', () async {
    await SettingsService.instance.setNetworkChannel(NetworkChannel.direct);
    final calls = <Uri>[];

    await UpdateService.instance.check(
      force: true,
      fetcher: (uri, headers) async {
        calls.add(uri);
        return releaseJson(tag: 'v4.3.0');
      },
    );

    expect(calls, hasLength(1));
    expect(calls.single.host, 'api.github.com');
  });

  test('镜像通道下下载页链接转换为镜像地址', () {
    const url = 'https://github.com/x/y/releases/tag/v1.0.0';

    expect(
      UpdateService.resolveUrl(url, useMirror: true),
      'https://github.spaceofinfinity.top/github.com/x/y/releases/tag/v1.0.0',
    );
    expect(UpdateService.resolveUrl(url, useMirror: false), url);
  });

  test('网络失败返回错误且不记录检查时间', () async {
    final result = await UpdateService.instance.check(
      force: true,
      fetcher: (uri, headers) async => null,
    );

    expect(result.hasError, isTrue);
    expect(result.hasUpdate, isFalse);
    expect(SettingsService.instance.lastUpdateCheck, isNull);
  });

  test('自动检查到达间隔后不再请求', () async {
    var calls = 0;
    Future<String?> fetcher(Uri uri, Map<String, String> headers) async {
      calls++;
      return releaseJson(tag: 'v4.3.0');
    }

    final first = await UpdateService.instance.check(fetcher: fetcher);
    expect(calls, 1);
    expect(first.hasUpdate, isTrue);

    final second = await UpdateService.instance.check(fetcher: fetcher);
    expect(calls, 1);
    expect(second.hasUpdate, isFalse);
  });

  test('关闭自动检查后不再请求', () async {
    await SettingsService.instance.setAutoCheckUpdates(false);

    var calls = 0;
    await UpdateService.instance.check(
      fetcher: (uri, headers) async {
        calls++;
        return releaseJson();
      },
    );

    expect(calls, 0);
  });

  test('可以记住并清除跳过的版本', () async {
    await SettingsService.instance.setSkippedUpdateVersion('4.3.0');

    expect(UpdateService.instance.isSkipped('4.3.0'), isTrue);
    expect(UpdateService.instance.isSkipped('4.4.0'), isFalse);

    await UpdateService.instance.clearSkippedVersion();
    expect(UpdateService.instance.isSkipped('4.3.0'), isFalse);
  });
}
