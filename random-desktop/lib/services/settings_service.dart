import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 网络通道
enum NetworkChannel {
  /// 通过自建镜像站访问
  mirror,

  /// 直接访问 GitHub
  direct,
}

/// 应用设置持久化。
class SettingsService {
  static final SettingsService instance = SettingsService._();

  SettingsService._();

  static const String _keyAutoCheckUpdates = 'auto_check_updates';
  static const String _keyLastUpdateCheck = 'last_update_check';
  static const String _keySkippedUpdateVersion = 'skipped_update_version';
  static const String _keyNetworkChannel = 'network_channel';

  SharedPreferences? _prefs;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    debugPrint('[设置服务] 初始化完成');
  }

  bool get autoCheckUpdates {
    return _prefs?.getBool(_keyAutoCheckUpdates) ?? true;
  }

  Future<void> setAutoCheckUpdates(bool enabled) async {
    await _prefs?.setBool(_keyAutoCheckUpdates, enabled);
    debugPrint('[设置服务] 自动检查更新已${enabled ? '启用' : '关闭'}');
  }

  DateTime? get lastUpdateCheck {
    final millis = _prefs?.getInt(_keyLastUpdateCheck);
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }

  Future<void> setLastUpdateCheck(DateTime time) async {
    await _prefs?.setInt(_keyLastUpdateCheck, time.millisecondsSinceEpoch);
  }

  String? get skippedUpdateVersion {
    return _prefs?.getString(_keySkippedUpdateVersion);
  }

  Future<void> setSkippedUpdateVersion(String version) async {
    await _prefs?.setString(_keySkippedUpdateVersion, version);
    debugPrint('[设置服务] 已跳过更新提醒: $version');
  }

  Future<void> clearSkippedUpdateVersion() async {
    await _prefs?.remove(_keySkippedUpdateVersion);
    debugPrint('[设置服务] 已清除跳过的更新版本');
  }

  NetworkChannel get networkChannel {
    final value = _prefs?.getString(_keyNetworkChannel);
    return value == NetworkChannel.direct.name
        ? NetworkChannel.direct
        : NetworkChannel.mirror;
  }

  Future<void> setNetworkChannel(NetworkChannel channel) async {
    await _prefs?.setString(_keyNetworkChannel, channel.name);
    debugPrint(
      '[设置服务] 网络通道已切换为${channel == NetworkChannel.mirror ? '镜像' : '直连'}',
    );
  }

  bool get useMirror => networkChannel == NetworkChannel.mirror;
}
