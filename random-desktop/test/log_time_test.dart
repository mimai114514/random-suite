import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:random_desktop/utils/log_time.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('C# 带 +08:00 偏移的时间按 UTC+8 原样展示', () {
    expect(
      formatLogTimestamp('2026-12-01T14:30:00.1234567+08:00'),
      '2026-12-01 14:30:00',
    );
  });

  test('UTC 时间转换为 UTC+8', () {
    expect(
      formatLogTimestamp('2026-12-01T06:30:00.000Z'),
      '2026-12-01 14:30:00',
    );
  });

  test('跨日转换正确', () {
    expect(
      formatLogTimestamp('2026-11-30T20:00:00.000Z'),
      '2026-12-01 04:00:00',
    );
  });

  test('空值与非法值回退', () {
    expect(formatLogTimestamp(null), '未知时间');
    expect(formatLogTimestamp('not a time'), 'not a time');
  });

  test('SQLite 写入读取后仍按 UTC+8 展示', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('random_log_time_');
    final db = await databaseFactoryFfi.openDatabase('${dir.path}/random.db');
    try {
      await db.execute(
        'CREATE TABLE logs (id INTEGER PRIMARY KEY, timestamp TEXT NOT NULL)',
      );
      await db.insert('logs', {
        'timestamp': DateTime.utc(2026, 12, 1, 6, 30).toIso8601String(),
      });
      await db.insert('logs', {
        'timestamp': '2026-12-01T14:30:00.1234567+08:00',
      });

      final rows = await db.query('logs', orderBy: 'id');
      expect(
        formatLogTimestamp(rows[0]['timestamp'] as String),
        '2026-12-01 14:30:00',
      );
      expect(
        formatLogTimestamp(rows[1]['timestamp'] as String),
        '2026-12-01 14:30:00',
      );
    } finally {
      await db.close();
      await dir.delete(recursive: true);
    }
  });
}
