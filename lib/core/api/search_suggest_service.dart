import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../bounded_map.dart';
import '../danmaku/danmaku_api.dart';
import '../net/http_client_factory.dart';

/// 单条在线搜索联想候选。
class SearchSuggestion {
  final String title;
  final String? subtitle;
  final int score;

  const SearchSuggestion({
    required this.title,
    this.subtitle,
    required this.score,
  });

  @override
  bool operator ==(Object other) =>
      other is SearchSuggestion &&
      other.title == title &&
      other.subtitle == subtitle &&
      other.score == score;

  @override
  int get hashCode => Object.hash(title, subtitle, score);
}

class _SuggestCacheEntry {
  final List<SearchSuggestion> items;
  final DateTime createdAt;

  const _SuggestCacheEntry(this.items, this.createdAt);
}

class _ScoredCandidate {
  String title;
  String? subtitle;
  int score;

  _ScoredCandidate({
    required this.title,
    this.subtitle,
    required this.score,
  });
}

/// 在线首拼 / 拼音与片名联想服务（优酷搜库 + 爱奇艺双源并发 + 缓存）。
///
/// 适用场景：CMS 接口与绝大多数虫包仅支持中文片名检索，输入 `swkhrml`、`kuangbiao`
/// 等首拼 / 拼音或前缀时实时补全为真实中文片名。
class SearchSuggestService {
  static final SearchSuggestService instance = SearchSuggestService();

  static const Duration requestTimeout = Duration(milliseconds: 2500);
  static const Duration cacheTtl = Duration(minutes: 10);
  static const int maxCacheEntries = 64;
  static const int maxResults = 10;

  static const String _desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static final RegExp _noisePattern = RegExp(
    r'(?:深度解读|解读|解说|花絮|陪看|直播|云包场|预告|定档|造型|大结局|抢先看|幕后|'
    r'免费全集|全集免费|完整版|在线观看|剧情|原著小说|小说|开播时间|开播|上线|'
    r'新剧|剧集|演员表|全集)',
  );

  final Dio _dio;
  final DateTime Function() _now;
  final Map<String, _SuggestCacheEntry> _cache = {};

  SearchSuggestService({Dio? dio, DateTime Function()? now})
      : _dio = dio ??
            HttpClientFactory.createDio(
              BaseOptions(
                connectTimeout: requestTimeout,
                receiveTimeout: requestTimeout,
                responseType: ResponseType.plain,
                headers: const <String, String>{
                  'User-Agent': _desktopUserAgent,
                  'Accept': 'application/json, text/plain, */*',
                },
                validateStatus: (code) =>
                    code != null && code >= 200 && code < 300,
              ),
              proxy: DanmakuApi.systemProxy,
            ),
        _now = now ?? DateTime.now;

  /// 向内存缓存写入联想条目（用于测试或预热，TTL 与 LRU 容量与线上一致）。
  void seedCache(String query, List<SearchSuggestion> items) {
    final key = query.trim().toLowerCase();
    if (key.isEmpty || items.isEmpty) return;
    _cache.putBounded(
      key,
      _SuggestCacheEntry(List<SearchSuggestion>.unmodifiable(items), _now()),
      maxCacheEntries,
    );
  }

  void clearCache() => _cache.clear();

  /// 根据用户输入并行请求优酷搜库与爱奇艺联想接口并合并排序返回前 10 条。
  ///
  /// 任一源失败/超时只返回 `null` 降级，不阻塞另一源。
  Future<List<SearchSuggestion>> suggest(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final key = trimmed.toLowerCase();
    final cached = _cache[key];
    if (cached != null) {
      if (_now().difference(cached.createdAt) < cacheTtl) {
        _cache.putBounded(key, cached, maxCacheEntries);
        return cached.items;
      }
      _cache.remove(key);
    }

    final results = await Future.wait<Map<String, dynamic>?>(
      [_fetchYouku(trimmed), _fetchIqiyi(trimmed)],
    );
    final merged = parseAndMerge(results[0], results[1]);
    if (merged.isNotEmpty) {
      _cache.putBounded(key, _SuggestCacheEntry(merged, _now()), maxCacheEntries);
    }
    return merged;
  }

  Future<Map<String, dynamic>?> _fetchYouku(String query) => _getJsonMap(
        'https://tip.soku.com/search_tip_1',
        queryParameters: {'query': query, 'site': '2'},
      );

  Future<Map<String, dynamic>?> _fetchIqiyi(String query) => _getJsonMap(
        'https://suggest.video.iqiyi.com/',
        queryParameters: {'key': query, 'platform': '11', 'rltnum': '10'},
      );

  Future<Map<String, dynamic>?> _getJsonMap(
    String url, {
    required Map<String, dynamic> queryParameters,
  }) async {
    try {
      final response = await _dio
          .get<String>(
            url,
            queryParameters: queryParameters,
            options: Options(responseType: ResponseType.plain),
          )
          .timeout(requestTimeout);
      final raw = response.data;
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// 合并、去重、噪音降权与排序纯函数。
  static List<SearchSuggestion> parseAndMerge(
    Map<String, dynamic>? youkuJson,
    Map<String, dynamic>? iqiyiJson,
  ) {
    final byKey = <String, _ScoredCandidate>{};

    void upsert(String rawTitle, String? subtitle, int score) {
      final title = rawTitle.trim();
      if (title.isEmpty) return;
      final key = title.toLowerCase();
      final existing = byKey[key];
      if (existing == null) {
        byKey[key] = _ScoredCandidate(
          title: title,
          subtitle: subtitle,
          score: score,
        );
      } else {
        existing.score = math.max(existing.score, score);
        if ((existing.subtitle == null || existing.subtitle!.isEmpty) &&
            subtitle != null &&
            subtitle.isNotEmpty) {
          existing.subtitle = subtitle;
        }
      }
    }

    int adjustScore(int base, int index, String title) {
      var score = base - index * 4;
      if (title.length <= 12) score += 5;
      score += _noisePattern.hasMatch(title) ? -40 : 25;
      return score;
    }

    final iqiyiList = iqiyiJson?['data'];
    if (iqiyiList is List) {
      for (var i = 0; i < iqiyiList.length; i++) {
        final rawItem = iqiyiList[i];
        if (rawItem is! Map) continue;
        final name = rawItem['name']?.toString().trim() ?? '';
        if (name.isEmpty) continue;
        final cname = rawItem['cname']?.toString().trim() ?? '';
        String? subtitle;
        if (cname.isNotEmpty) {
          final yearStr = rawItem['year']?.toString().trim() ?? '';
          final validYear = yearStr.isNotEmpty && yearStr != '0';
          subtitle = validYear ? '$cname · $yearStr' : cname;
        }
        final base = cname.isNotEmpty ? 120 : 80;
        upsert(name, subtitle, adjustScore(base, i, name));
      }
    }

    final youkuList = youkuJson?['r'];
    if (youkuList is List) {
      for (var i = 0; i < youkuList.length; i++) {
        final rawItem = youkuList[i];
        if (rawItem is! Map) continue;
        final w = rawItem['w']?.toString().trim() ?? '';
        if (w.isEmpty) continue;
        final rawK = rawItem['k'];
        final k = rawK is int ? rawK : int.tryParse(rawK?.toString() ?? '');
        final base = (k == 1 || k == 5) ? 110 : 75;
        upsert(w, null, adjustScore(base, i, w));
      }
    }

    final sorted = byKey.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));

    return List<SearchSuggestion>.unmodifiable(
      sorted.take(maxResults).map(
            (c) => SearchSuggestion(
              title: c.title,
              subtitle: c.subtitle,
              score: c.score,
            ),
          ),
    );
  }
}
