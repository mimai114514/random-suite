import 'package:intl/intl.dart';

/// 将数据库中的日志时间统一转换为 UTC+8 展示。
///
/// 新日志以 UTC（带 Z）或带时区的 ISO-8601 写入；解析后先归一到 UTC，
/// 再固定偏移 8 小时，避免受运行机器时区影响。
String formatLogTimestamp(String? timestamp) {
  if (timestamp == null) return '未知时间';
  try {
    final dt = DateTime.parse(timestamp).toUtc().add(const Duration(hours: 8));
    return DateFormat('yyyy-MM-dd HH:mm:ss').format(dt);
  } catch (_) {
    return timestamp;
  }
}
