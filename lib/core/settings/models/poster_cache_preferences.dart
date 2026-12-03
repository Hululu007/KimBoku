/// 海报磁盘缓存自动清理偏好。
///
/// 持久化于应用数据目录的 `poster_cache_preferences.json`（version 1）。
/// 读取规则：结构 / 版本 / 字段类型非法视为损坏并抛出 [FormatException]（由调用方处理）；
/// 数值越界时归一化为默认值。
class PosterCachePreferences {
  static const int formatVersion = 1;

  /// 默认保留天数：30 天（0 表示不按天数清理）。
  static const int defaultRetentionDays = 30;
  static const int minRetentionDays = 0;
  static const int maxRetentionDays = 3650;
  static const List<int> retentionDayOptions = [7, 15, 30, 90, 0];

  /// 默认容量上限：500 MB（0 表示不限容量；自定义非零范围 50~51200 MB）。
  static const int defaultMaxSizeMb = 500;
  static const int minCustomMaxSizeMb = 50;
  static const int maxCustomMaxSizeMb = 51200;
  static const List<int> maxSizeMbOptions = [200, 500, 1024, 2048, 0];

  /// 海报缓存保留天数（0 表示不按天数清理）。
  final int retentionDays;

  /// 海报缓存容量上限，单位 MB（0 表示不限容量）。
  final int maxSizeMb;

  const PosterCachePreferences({
    this.retentionDays = defaultRetentionDays,
    this.maxSizeMb = defaultMaxSizeMb,
  });

  PosterCachePreferences copyWith({
    int? retentionDays,
    int? maxSizeMb,
  }) =>
      PosterCachePreferences(
        retentionDays: retentionDays ?? this.retentionDays,
        maxSizeMb: maxSizeMb ?? this.maxSizeMb,
      );

  static bool isValidRetentionDays(int value) =>
      value >= minRetentionDays && value <= maxRetentionDays;

  static int normalizeRetentionDays(int value) =>
      isValidRetentionDays(value) ? value : defaultRetentionDays;

  static bool isValidMaxSizeMb(int value) =>
      value == 0 ||
      (value >= minCustomMaxSizeMb && value <= maxCustomMaxSizeMb);

  static int normalizeMaxSizeMb(int value) =>
      isValidMaxSizeMb(value) ? value : defaultMaxSizeMb;

  /// 严格解析：结构 / 版本 / 字段类型非法时抛出 [FormatException]。
  static PosterCachePreferences fromJson(Map<String, dynamic> json) {
    if (json['version'] != formatVersion) {
      throw const FormatException('海报缓存偏好格式无效');
    }
    final rawRetention = json['retentionDays'];
    if (rawRetention != null && rawRetention is! int) {
      throw const FormatException('海报缓存偏好格式无效');
    }
    final rawMaxSize = json['maxSizeMb'];
    if (rawMaxSize != null && rawMaxSize is! int) {
      throw const FormatException('海报缓存偏好格式无效');
    }
    return PosterCachePreferences(
      retentionDays:
          normalizeRetentionDays(rawRetention as int? ?? defaultRetentionDays),
      maxSizeMb: normalizeMaxSizeMb(rawMaxSize as int? ?? defaultMaxSizeMb),
    );
  }

  Map<String, dynamic> toJson() => {
        'version': formatVersion,
        'retentionDays': retentionDays,
        'maxSizeMb': maxSizeMb,
      };

  @override
  bool operator ==(Object other) =>
      other is PosterCachePreferences &&
      other.retentionDays == retentionDays &&
      other.maxSizeMb == maxSizeMb;

  @override
  int get hashCode => Object.hash(retentionDays, maxSizeMb);

  @override
  String toString() =>
      'PosterCachePreferences(retentionDays: $retentionDays, maxSizeMb: $maxSizeMb)';
}
