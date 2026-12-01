import 'dart:io';

import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite/sqflite.dart';

class DatabaseService {
  static const String _dbName = 'random.db';
  late Database _db;

  Future<void> initialize() async {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }

    final dbPath = await getApplicationDocumentsDirectory();
    final path = join(dbPath.path, 'dev', 'Random', _dbName);

    // Ensure directory exists
    await Directory(dirname(path)).create(recursive: true);

    _db = await openDatabase(
      path,
      version: 4,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS lists (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            sort_order INTEGER DEFAULT 0,
            selected_count INTEGER DEFAULT 0
          )
        ''');

        await db.execute('''
          CREATE TABLE IF NOT EXISTS list_items (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            list_id INTEGER NOT NULL,
            content TEXT NOT NULL,
            normalized_content TEXT NOT NULL,
            sort_order INTEGER DEFAULT 0,
            selected_count INTEGER DEFAULT 0,
            FOREIGN KEY (list_id) REFERENCES lists(id) ON DELETE CASCADE
          )
        ''');
        await db.execute('''
          CREATE UNIQUE INDEX IF NOT EXISTS idx_list_items_normalized_content
          ON list_items(list_id, normalized_content)
        ''');

        await db.execute('''
          CREATE TABLE IF NOT EXISTS logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp TEXT NOT NULL,
            mode TEXT NOT NULL,
            list_id INTEGER,
            item_id INTEGER,
            result_number INTEGER,
            dedup_enabled INTEGER NOT NULL DEFAULT 0,
            remaining_count INTEGER,
            FOREIGN KEY (list_id) REFERENCES lists(id) ON DELETE SET NULL,
            FOREIGN KEY (item_id) REFERENCES list_items(id) ON DELETE SET NULL
          )
        ''');

        // 兼容 user_version 为 0 但已存在旧表结构的数据库
        final logColumns = await db.rawQuery('PRAGMA table_info(logs)');
        final logColumnNames = logColumns
            .map((column) => column['name'])
            .toSet();
        if (!logColumnNames.contains('dedup_enabled')) {
          await db.execute(
            'ALTER TABLE logs ADD COLUMN dedup_enabled INTEGER NOT NULL DEFAULT 0',
          );
        }
        if (!logColumnNames.contains('remaining_count')) {
          await db.execute(
            'ALTER TABLE logs ADD COLUMN remaining_count INTEGER',
          );
        }
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('ALTER TABLE logs RENAME TO logs_v1');

          await db.execute('''
            CREATE TABLE logs (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              timestamp TEXT NOT NULL,
              mode TEXT NOT NULL,
              list_id INTEGER,
              item_id INTEGER,
              result_number INTEGER,
              FOREIGN KEY (list_id) REFERENCES lists(id) ON DELETE SET NULL,
              FOREIGN KEY (item_id) REFERENCES list_items(id) ON DELETE SET NULL
            )
          ''');

          await db.execute('''
            INSERT INTO logs (
              id, timestamp, mode, list_id, item_id, result_number
            )
            SELECT id, timestamp, mode, list_id, item_id, result_number
            FROM logs_v1
          ''');

          await db.execute('DROP TABLE logs_v1');
        }
        if (oldVersion < 3) {
          final columns = await db.rawQuery('PRAGMA table_info(list_items)');
          final hasNormalized = columns.any(
            (column) => column['name'] == 'normalized_content',
          );
          if (!hasNormalized) {
            await db.execute(
              'ALTER TABLE list_items ADD COLUMN normalized_content TEXT',
            );
          }
          await db.execute('''
            UPDATE list_items
            SET normalized_content = LOWER(TRIM(content))
          ''');
          // Keep the earliest row when legacy data contains duplicates.
          await db.execute('''
            DELETE FROM list_items
            WHERE id NOT IN (
              SELECT MIN(id)
              FROM list_items
              GROUP BY list_id, normalized_content
            )
          ''');
          await db.execute('''
            CREATE UNIQUE INDEX IF NOT EXISTS idx_list_items_normalized_content
            ON list_items(list_id, normalized_content)
          ''');
        }
        if (oldVersion < 4) {
          final columns = await db.rawQuery('PRAGMA table_info(logs)');
          final names = columns.map((column) => column['name']).toSet();
          if (!names.contains('dedup_enabled')) {
            await db.execute(
              'ALTER TABLE logs ADD COLUMN dedup_enabled INTEGER NOT NULL DEFAULT 0',
            );
          }
          if (!names.contains('remaining_count')) {
            await db.execute(
              'ALTER TABLE logs ADD COLUMN remaining_count INTEGER',
            );
          }
        }
      },
    );
  }

  // ==================== List Operations ====================

  Future<List<Map<String, dynamic>>> getGroups() async {
    return await _db.query(
      'lists',
      orderBy: 'sort_order, id',
    ); // Renamed table, kept method name for compatibility
  }

  Future<int> addGroup(String name) async {
    final result = await _db.rawQuery(
      'SELECT COALESCE(MAX(sort_order), 0) + 1 as next_order FROM lists',
    );
    final nextOrder = result.first['next_order'] as int;

    return await _db.insert('lists', {'name': name, 'sort_order': nextOrder});
  }

  Future<void> updateGroup(int id, String name) async {
    await _db.update('lists', {'name': name}, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deleteGroup(int id) async {
    await _db.delete('lists', where: 'id = ?', whereArgs: [id]);
  }

  // ==================== Item Operations ====================

  Future<List<Map<String, dynamic>>> getItems(int listId) async {
    return await _db.query(
      'list_items',
      where: 'list_id = ?',
      whereArgs: [listId],
      orderBy: 'sort_order, id',
    );
  }

  Future<int> addItem(int listId, String content) async {
    final result = await _db.rawQuery(
      'SELECT COALESCE(MAX(sort_order), 0) + 1 as next_order FROM list_items WHERE list_id = ?',
      [listId],
    );
    final nextOrder = result.first['next_order'] as int;

    return await _db.insert('list_items', {
      'list_id': listId,
      'content': content,
      'normalized_content': content.trim().toLowerCase(),
      'sort_order': nextOrder,
    });
  }

  Future<void> addItems(int listId, List<String> contents) async {
    final result = await _db.rawQuery(
      'SELECT COALESCE(MAX(sort_order), 0) + 1 as next_order FROM list_items WHERE list_id = ?',
      [listId],
    );
    int nextOrder = result.first['next_order'] as int;

    final batch = _db.batch();
    for (final content in contents) {
      batch.insert('list_items', {
        'list_id': listId,
        'content': content,
        'normalized_content': content.trim().toLowerCase(),
        'sort_order': nextOrder++,
      });
    }
    await batch.commit();
  }

  Future<void> updateItem(int id, String content) async {
    await _db.update(
      'list_items',
      {'content': content, 'normalized_content': content.trim().toLowerCase()},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> deleteItem(int id) async {
    await _db.delete('list_items', where: 'id = ?', whereArgs: [id]);
  }

  // ==================== Log Operations ====================

  Future<List<Map<String, dynamic>>> getLogs({
    int limit = 50,
    int offset = 0,
    String? modeFilter,
    String? searchQuery,
  }) async {
    final where = <String>[];
    final args = <dynamic>[];
    if (modeFilter != null) {
      where.add('l.mode = ?');
      args.add(modeFilter);
    }
    if (searchQuery != null && searchQuery.isNotEmpty) {
      where.add(
        '(i.content LIKE ? OR CAST(l.result_number AS TEXT) LIKE ? '
        "OR (l.mode = 'dedup' AND (CASE l.dedup_enabled WHEN 1 "
        "THEN '去重功能已开启' ELSE '去重功能已关闭' END) LIKE ?))",
      );
      args.add('%$searchQuery%');
      args.add('%$searchQuery%');
      args.add('%$searchQuery%');
    }
    final whereClause = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    args.addAll([limit, offset]);
    return await _db.rawQuery('''
      SELECT 
        l.id, l.timestamp, l.mode, l.result_number,
        l.dedup_enabled, l.remaining_count,
        l.list_id, l.item_id,
        g.name as group_name,
        i.content as item_content
      FROM logs l
      LEFT JOIN lists g ON l.list_id = g.id
      LEFT JOIN list_items i ON l.item_id = i.id
      $whereClause
      ORDER BY l.id DESC
      LIMIT ? OFFSET ?
    ''', args);
  }

  Future<int> getLogCount({String? modeFilter, String? searchQuery}) async {
    final where = <String>[];
    final args = <dynamic>[];
    if (modeFilter != null) {
      where.add('l.mode = ?');
      args.add(modeFilter);
    }
    if (searchQuery != null && searchQuery.isNotEmpty) {
      where.add(
        '(i.content LIKE ? OR CAST(l.result_number AS TEXT) LIKE ? '
        "OR (l.mode = 'dedup' AND (CASE l.dedup_enabled WHEN 1 "
        "THEN '去重功能已开启' ELSE '去重功能已关闭' END) LIKE ?))",
      );
      args.add('%$searchQuery%');
      args.add('%$searchQuery%');
      args.add('%$searchQuery%');
    }
    final whereClause = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final result = await _db.rawQuery('''
      SELECT COUNT(*) as count
      FROM logs l
      LEFT JOIN lists g ON l.list_id = g.id
      LEFT JOIN list_items i ON l.item_id = i.id
      $whereClause
    ''', args);
    return Sqflite.firstIntValue(result) ?? 0;
  }

  Future<void> addLog({
    String mode = 'listmode',
    int? listId,
    int? itemId,
    int? resultNumber,
    bool dedupEnabled = false,
    int? remainingCount,
  }) async {
    await _db.transaction((txn) async {
      await txn.insert('logs', {
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'mode': mode,
        'list_id': listId,
        'item_id': itemId,
        'result_number': resultNumber,
        'dedup_enabled': dedupEnabled ? 1 : 0,
        'remaining_count': remainingCount,
      });

      if (mode == 'listmode' && listId != null && itemId != null) {
        await txn.rawUpdate(
          'UPDATE lists SET selected_count = selected_count + 1 WHERE id = ?',
          [listId],
        );
        await txn.rawUpdate(
          'UPDATE list_items SET selected_count = selected_count + 1 WHERE id = ?',
          [itemId],
        );
      }
    });
  }

  /// Persist every log from one draw and update all counters atomically.
  Future<void> addLogs(List<Map<String, dynamic>> logs) async {
    await _db.transaction((txn) async {
      for (final log in logs) {
        final mode = log['mode'] as String? ?? 'listmode';
        final listId = log['listId'] as int?;
        final itemId = log['itemId'] as int?;
        await txn.insert('logs', {
          'timestamp':
              log['timestamp'] as String? ??
              DateTime.now().toUtc().toIso8601String(),
          'mode': mode,
          'list_id': listId,
          'item_id': itemId,
          'result_number': log['resultNumber'] as int?,
          'dedup_enabled': (log['dedupEnabled'] as bool? ?? false) ? 1 : 0,
          'remaining_count': log['remainingCount'] as int?,
        });
        if (mode == 'listmode' && listId != null && itemId != null) {
          await txn.rawUpdate(
            'UPDATE lists SET selected_count = selected_count + 1 WHERE id = ?',
            [listId],
          );
          await txn.rawUpdate(
            'UPDATE list_items SET selected_count = selected_count + 1 WHERE id = ?',
            [itemId],
          );
        }
      }
    });
  }

  Future<void> clearLogs() async {
    // Ideally we might want to reset counts too, or not?
    // Usually clear logs means clear history, but counts might be persistent stats.
    // User didn't specify, so I will just clear logs table, and counts remain.
    await _db.delete('logs');
  }

  Future<void> deleteLog(int id) async {
    await _db.delete('logs', where: 'id = ?', whereArgs: [id]);
  }

  // ==================== Stats Operations ====================

  Future<Map<String, int>> getModeCounts() async {
    final result = await _db.rawQuery('''
      SELECT mode, COUNT(*) as count 
      FROM logs 
      GROUP BY mode
    ''');

    final Map<String, int> counts = {};
    for (final row in result) {
      counts[row['mode'] as String] = row['count'] as int;
    }
    return counts;
  }

  Future<List<Map<String, dynamic>>> getGroupDrawCounts() async {
    // Can now use the counter directly or count logs. Counting logs is more robust if logs are deleted but counts persist?
    // Or if counts are intended to be a cache. The user said "add selected_count... increase it...".
    // This implies we should use this new column for display if possible, or maybe it's for external tools?
    // "再在desktop中的对应位置增加显示" -> Display it.
    // For this stats query, counting logs is still correct for "Draw Counts" history.
    // But for "Show in UI", I should use the column in ListPage.

    return await _db.rawQuery('''
      SELECT g.name, COUNT(l.id) as count
      FROM logs l
      JOIN lists g ON l.list_id = g.id
      WHERE l.mode = 'listmode'
      GROUP BY g.id
      ORDER BY count DESC
    ''');
  }

  Future<List<Map<String, dynamic>>> getDailyDrawCounts(int days) async {
    return await _db.rawQuery('''
      SELECT substr(timestamp, 1, 10) as date, COUNT(*) as count
      FROM logs
      WHERE mode IN ('nummode', 'listmode')
        AND date(timestamp) >= date('now', '-$days days')
      GROUP BY date
      ORDER BY date ASC
    ''');
  }

  // ==================== Item Stats ====================

  /// 获取指定列表中每个项的总抽取次数，按次数降序
  Future<List<Map<String, dynamic>>> getItemDrawCounts(int listId) async {
    return await _db.query(
      'list_items',
      columns: ['id', 'content', 'selected_count'],
      where: 'list_id = ?',
      whereArgs: [listId],
      orderBy: 'selected_count DESC',
    );
  }

  /// 获取指定列表中每个项在最近 N 天内的抽取次数
  Future<List<Map<String, dynamic>>> getItemDrawCountsByPeriod(
    int listId,
    int days,
  ) async {
    return await _db.rawQuery(
      '''
      SELECT 
        i.id, i.content,
        COUNT(l.id) as period_count
      FROM list_items i
      LEFT JOIN logs l ON l.item_id = i.id
        AND l.mode = 'listmode'
        AND date(l.timestamp) >= date('now', '-$days days')
      WHERE i.list_id = ?
      GROUP BY i.id
      ORDER BY period_count DESC
    ''',
      [listId],
    );
  }

  /// 获取指定列表中每个项最后被抽取的时间，按时间升序（最久未抽取的在前）
  Future<List<Map<String, dynamic>>> getItemLastDrawTime(int listId) async {
    return await _db.rawQuery(
      '''
      SELECT
        i.id, i.content,
        MAX(l.timestamp) as last_drawn
      FROM list_items i
      LEFT JOIN logs l ON l.item_id = i.id AND l.mode = 'listmode'
      WHERE i.list_id = ?
      GROUP BY i.id
      ORDER BY last_drawn IS NOT NULL, last_drawn ASC
    ''',
      [listId],
    );
  }
}
