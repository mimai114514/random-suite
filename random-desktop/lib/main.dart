import 'package:flutter/material.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'app.dart';
import 'services/settings_service.dart';
import 'services/telemetry_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SettingsService.instance.init();
  await TelemetryService.instance.init();

  // Windows 平台使用 ffi 初始化 sqflite
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  runApp(const RandomDesktopApp());
}
