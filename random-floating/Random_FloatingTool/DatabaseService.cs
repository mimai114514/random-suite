using System;
using System.Collections.Generic;
using System.IO;
using Microsoft.Data.Sqlite;

namespace Random_FloatingTool
{
    /// <summary>
    /// SQLite 数据库服务，负责列表和日志的持久化存储
    /// </summary>
    public class DatabaseService : IDisposable
    {
        private readonly SqliteConnection _connection;

        /// <summary>
        /// 初始化数据库服务，自动创建数据库文件和表结构
        /// </summary>
        /// <param name="dbPath">数据库文件的完整路径</param>
        public DatabaseService(string dbPath)
        {
            // 确保目录存在
            string dir = Path.GetDirectoryName(dbPath);
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
            {
                Directory.CreateDirectory(dir);
            }

            _connection = new SqliteConnection($"Data Source={dbPath}");
            _connection.Open();

            // 启用外键约束
            using var pragmaCmd = _connection.CreateCommand();
            pragmaCmd.CommandText = "PRAGMA foreign_keys = ON;";
            pragmaCmd.ExecuteNonQuery();

            InitializeTables();
        }

        /// <summary>
        /// 创建数据库表结构
        /// </summary>
        private void InitializeTables()
        {
            using var transaction = _connection.BeginTransaction();
            try
            {
                long userVersion;
                using (var versionCmd = _connection.CreateCommand())
                {
                    versionCmd.Transaction = transaction;
                    versionCmd.CommandText = "PRAGMA user_version;";
                    userVersion = Convert.ToInt64(versionCmd.ExecuteScalar());
                }

                using var cmd = _connection.CreateCommand();
                cmd.Transaction = transaction;
                cmd.CommandText = @"
                CREATE TABLE IF NOT EXISTS lists (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    sort_order INTEGER DEFAULT 0,
                    selected_count INTEGER DEFAULT 0
                );

                CREATE TABLE IF NOT EXISTS list_items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    list_id INTEGER NOT NULL,
                    content TEXT NOT NULL,
                    normalized_content TEXT,
                    sort_order INTEGER DEFAULT 0,
                    selected_count INTEGER DEFAULT 0,
                    FOREIGN KEY (list_id) REFERENCES lists(id) ON DELETE CASCADE
                );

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
                );
            ";
                if (userVersion < 2)
                {
                    cmd.ExecuteNonQuery();
                }

                if (userVersion < 2)
                {
                    ExecuteInTransaction(transaction, "ALTER TABLE logs RENAME TO logs_v1;");
                    ExecuteInTransaction(transaction, @"
                        CREATE TABLE logs (
                            id INTEGER PRIMARY KEY AUTOINCREMENT,
                            timestamp TEXT NOT NULL,
                            mode TEXT NOT NULL,
                            list_id INTEGER,
                            item_id INTEGER,
                            result_number INTEGER,
                            FOREIGN KEY (list_id) REFERENCES lists(id) ON DELETE SET NULL,
                            FOREIGN KEY (item_id) REFERENCES list_items(id) ON DELETE SET NULL
                        );");
                    ExecuteInTransaction(transaction, @"
                        INSERT INTO logs (id, timestamp, mode, list_id, item_id, result_number)
                        SELECT id, timestamp, mode, list_id, item_id, result_number FROM logs_v1;");
                    ExecuteInTransaction(transaction, "DROP TABLE logs_v1;");
                    ExecuteInTransaction(transaction, "PRAGMA user_version = 2;");
                    userVersion = 2;
                }

                if (userVersion < 3)
                {
                    if (!ColumnExists(transaction, "list_items", "normalized_content"))
                    {
                        ExecuteInTransaction(transaction,
                            "ALTER TABLE list_items ADD COLUMN normalized_content TEXT;");
                    }

                    ExecuteInTransaction(transaction,
                        "UPDATE list_items SET normalized_content = lower(trim(content));");
                    // Keep the earliest row when legacy data contains duplicates.
                    ExecuteInTransaction(transaction, @"
                        DELETE FROM list_items
                        WHERE id NOT IN (
                            SELECT MIN(id) FROM list_items
                            GROUP BY list_id, normalized_content
                        );");
                    ExecuteInTransaction(transaction, @"
                        CREATE UNIQUE INDEX IF NOT EXISTS idx_list_items_normalized_content
                        ON list_items(list_id, normalized_content);");
                }

                if (userVersion < 3)
                {
                    ExecuteInTransaction(transaction, "PRAGMA user_version = 3;");
                }

                if (userVersion < 4)
                {
                    if (!ColumnExists(transaction, "logs", "dedup_enabled"))
                    {
                        ExecuteInTransaction(transaction,
                            "ALTER TABLE logs ADD COLUMN dedup_enabled INTEGER NOT NULL DEFAULT 0;");
                    }
                    if (!ColumnExists(transaction, "logs", "remaining_count"))
                    {
                        ExecuteInTransaction(transaction,
                            "ALTER TABLE logs ADD COLUMN remaining_count INTEGER;");
                    }
                    ExecuteInTransaction(transaction, "PRAGMA user_version = 4;");
                }

                transaction.Commit();
            }
            catch
            {
                transaction.Rollback();
                throw;
            }
        }

        private void ExecuteInTransaction(SqliteTransaction transaction, string sql)
        {
            using var command = _connection.CreateCommand();
            command.Transaction = transaction;
            command.CommandText = sql;
            command.ExecuteNonQuery();
        }

        private bool ColumnExists(SqliteTransaction transaction, string table, string column)
        {
            using var command = _connection.CreateCommand();
            command.Transaction = transaction;
            command.CommandText = $"PRAGMA table_info({table});";
            using var reader = command.ExecuteReader();
            while (reader.Read())
            {
                if (string.Equals(reader.GetString(1), column, StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }
            return false;
        }

        #region 列表操作

        /// <summary>
        /// 获取所有列表组（按 sort_order 排序）
        /// </summary>
        /// <returns>列表组列表，每项包含 (Id, Name)</returns>
        public List<(int Id, string Name)> GetAllGroups()
        {
            var groups = new List<(int, string)>();
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT id, name FROM lists ORDER BY sort_order, id;";
            using var reader = cmd.ExecuteReader();
            while (reader.Read())
            {
                groups.Add((reader.GetInt32(0), reader.GetString(1)));
            }
            return groups;
        }

        /// <summary>
        /// 获取指定列表组的所有项（按 sort_order 排序）
        /// </summary>
        /// <param name="listId">列表组 ID</param>
        /// <returns>列表项列表，每项包含 (Id, Content)</returns>
        public List<(int Id, string Content)> GetItemsByGroup(int listId)
        {
            var items = new List<(int, string)>();
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT id, content FROM list_items WHERE list_id = @listId ORDER BY sort_order, id;";
            cmd.Parameters.AddWithValue("@listId", listId);
            using var reader = cmd.ExecuteReader();
            while (reader.Read())
            {
                items.Add((reader.GetInt32(0), reader.GetString(1)));
            }
            return items;
        }

        /// <summary>
        /// 添加列表组
        /// </summary>
        /// <param name="name">组名</param>
        /// <returns>新组的 ID</returns>
        public int AddGroup(string name)
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = @"
                INSERT INTO lists (name, sort_order) 
                VALUES (@name, (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM lists));
                SELECT last_insert_rowid();";
            cmd.Parameters.AddWithValue("@name", name);
            return Convert.ToInt32(cmd.ExecuteScalar());
        }

        /// <summary>
        /// 添加列表项
        /// </summary>
        /// <param name="listId">所属组 ID</param>
        /// <param name="content">项内容</param>
        /// <returns>新项的 ID</returns>
        public int AddItem(int listId, string content)
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = @"
                INSERT INTO list_items (list_id, content, normalized_content, sort_order)
                VALUES (@listId, @content, @normalizedContent,
                    (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM list_items WHERE list_id = @listId));
                SELECT last_insert_rowid();";
            cmd.Parameters.AddWithValue("@listId", listId);
            cmd.Parameters.AddWithValue("@content", content);
            cmd.Parameters.AddWithValue("@normalizedContent", content.Trim().ToLowerInvariant());
            return Convert.ToInt32(cmd.ExecuteScalar());
        }

        #endregion

        #region 日志操作

        /// <summary>
        /// 写入列表模式的抽取日志，并增加选中计数
        /// </summary>
        /// <param name="listId">列表组 ID</param>
        /// <param name="itemId">被抽中的项 ID</param>
        /// <param name="dedupEnabled">本次抽取是否开启去重</param>
        /// <param name="remainingCount">去重抽取后列表剩余项数</param>
        public void AddListModeLog(int listId, int itemId, bool dedupEnabled = false, int? remainingCount = null)
        {
            using var transaction = _connection.BeginTransaction();
            try 
            {
                using (var cmd = _connection.CreateCommand())
                {
                    cmd.Transaction = transaction;
                    cmd.CommandText = @"
                        INSERT INTO logs (timestamp, mode, list_id, item_id, dedup_enabled, remaining_count)
                        VALUES (@timestamp, 'listmode', @listId, @itemId, @dedupEnabled, @remainingCount);";
                    cmd.Parameters.AddWithValue("@timestamp", DateTime.Now.ToString("o"));
                    cmd.Parameters.AddWithValue("@listId", listId);
                    cmd.Parameters.AddWithValue("@itemId", itemId);
                    cmd.Parameters.AddWithValue("@dedupEnabled", dedupEnabled ? 1 : 0);
                    cmd.Parameters.AddWithValue("@remainingCount", (object?)remainingCount ?? DBNull.Value);
                    cmd.ExecuteNonQuery();
                }

                using (var cmd = _connection.CreateCommand())
                {
                    cmd.Transaction = transaction;
                    cmd.CommandText = "UPDATE lists SET selected_count = selected_count + 1 WHERE id = @listId;";
                    cmd.Parameters.AddWithValue("@listId", listId);
                    cmd.ExecuteNonQuery();
                }

                using (var cmd = _connection.CreateCommand())
                {
                    cmd.Transaction = transaction;
                    cmd.CommandText = "UPDATE list_items SET selected_count = selected_count + 1 WHERE id = @itemId;";
                    cmd.Parameters.AddWithValue("@itemId", itemId);
                    cmd.ExecuteNonQuery();
                }

                transaction.Commit();
            }
            catch
            {
                transaction.Rollback();
                throw;
            }
        }

        /// <summary>
        /// 写入数字模式的抽取日志
        /// </summary>
        /// <param name="resultNumber">被抽中的数字</param>
        public void AddNumModeLog(int resultNumber)
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = @"
                INSERT INTO logs (timestamp, mode, result_number)
                VALUES (@timestamp, 'nummode', @resultNumber);";
            cmd.Parameters.AddWithValue("@timestamp", DateTime.Now.ToString("o"));
            cmd.Parameters.AddWithValue("@resultNumber", resultNumber);
            cmd.ExecuteNonQuery();
        }

        /// <summary>
        /// 写入去重开关的操作日志，不参与抽取计数
        /// </summary>
        /// <param name="listId">列表组 ID</param>
        /// <param name="enabled">true 表示主动开启，false 表示主动关闭</param>
        public void AddDedupToggleLog(int listId, bool enabled)
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = @"
                INSERT INTO logs (timestamp, mode, list_id, dedup_enabled)
                VALUES (@timestamp, 'dedup', @listId, @dedupEnabled);";
            cmd.Parameters.AddWithValue("@timestamp", DateTime.Now.ToString("o"));
            cmd.Parameters.AddWithValue("@listId", listId);
            cmd.Parameters.AddWithValue("@dedupEnabled", enabled ? 1 : 0);
            cmd.ExecuteNonQuery();
        }

        /// <summary>
        /// 获取所有日志记录
        /// </summary>
        public List<(int Id, string Timestamp, string Mode, int? GroupId, int? ItemId, int? ResultNumber)> GetLogs()
        {
            var logs = new List<(int, string, string, int?, int?, int?)>();
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT id, timestamp, mode, list_id, item_id, result_number FROM logs ORDER BY id DESC;";
            using var reader = cmd.ExecuteReader();
            while (reader.Read())
            {
                logs.Add((
                    reader.GetInt32(0),
                    reader.GetString(1),
                    reader.GetString(2),
                    reader.IsDBNull(3) ? null : reader.GetInt32(3),
                    reader.IsDBNull(4) ? null : reader.GetInt32(4),
                    reader.IsDBNull(5) ? null : reader.GetInt32(5)
                ));
            }
            return logs;
        }

        #endregion

        public void Dispose()
        {
            _connection?.Close();
            _connection?.Dispose();
        }
    }
}
