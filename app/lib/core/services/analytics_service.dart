import 'dart:convert';
import 'package:dio/dio.dart';
import '../config/api_config.dart';
import '../models/business_overview.dart';
import 'auth_service.dart';
import 'cache_manager.dart';

Map<String, dynamic> _castMap(dynamic m) =>
    json.decode(json.encode(m)) as Map<String, dynamic>;

List<Map<String, dynamic>> _castList(dynamic l) =>
    (l as List).map(_castMap).toList();

class AnalyticsService {
  static bool lastFetchWasStale = false;

  static Future<Dio> _dio() async {
    final token = await AuthService.getToken();
    return Dio(BaseOptions(
      baseUrl: ApiConfig.apiUrl,
      headers: {'Authorization': 'Bearer $token', ...ApiConfig.defaultHeaders},
      connectTimeout: ApiConfig.connectTimeout,
      receiveTimeout: ApiConfig.receiveTimeout,
    ));
  }

  static Future<Map<String, dynamic>> getSummary({bool forceRefresh = false}) async {
    lastFetchWasStale = false;
    const key = 'analytics:summary';

    if (!forceRefresh && CacheManager.isValid(key)) {
      final entry = CacheManager.get(key);
      if (entry != null) {
        return _castMap(entry.data);
      }
    }

    try {
      final dio = await _dio();
      final res = await dio.get('/api/analytics/summary');
      await CacheManager.put(key, res.data);
      return _castMap(res.data);
    } on DioException {
      final entry = CacheManager.get(key);
      if (entry != null) {
        entry.isStale = true;
        lastFetchWasStale = true;
        return _castMap(entry.data);
      }
      rethrow;
    }
  }

  static Future<List<Map<String, dynamic>>> getRevenueTrend(int days, {bool forceRefresh = false}) async {
    lastFetchWasStale = false;
    final key = 'analytics:trend_$days';

    if (!forceRefresh && CacheManager.isValid(key)) {
      final entry = CacheManager.get(key);
      if (entry != null) {
        return _castList((_castMap(entry.data))['data']);
      }
    }

    try {
      final dio = await _dio();
      final res = await dio.get('/api/analytics/revenue-trend', queryParameters: {'days': days});
      await CacheManager.put(key, res.data);
      return _castList(res.data['data']);
    } on DioException {
      final entry = CacheManager.get(key);
      if (entry != null) {
        entry.isStale = true;
        lastFetchWasStale = true;
        return _castList((_castMap(entry.data))['data']);
      }
      rethrow;
    }
  }

  static Future<List<Map<String, dynamic>>> getBranchRevenue(String date, {bool forceRefresh = false}) async {
    lastFetchWasStale = false;
    final key = 'analytics:branch_$date';

    if (!forceRefresh && CacheManager.isValid(key)) {
      final entry = CacheManager.get(key);
      if (entry != null) {
        return _castList((_castMap(entry.data))['data']);
      }
    }

    try {
      final dio = await _dio();
      final res = await dio.get('/api/analytics/branch-revenue', queryParameters: {'date': date});
      await CacheManager.put(key, res.data);
      return _castList(res.data['data']);
    } on DioException {
      final entry = CacheManager.get(key);
      if (entry != null) {
        entry.isStale = true;
        lastFetchWasStale = true;
        return _castList((_castMap(entry.data))['data']);
      }
      rethrow;
    }
  }

  static Future<List<Map<String, dynamic>>> getCategorySales(int days, {bool forceRefresh = false}) async {
    lastFetchWasStale = false;
    final key = 'analytics:category_$days';

    if (!forceRefresh && CacheManager.isValid(key)) {
      final entry = CacheManager.get(key);
      if (entry != null) {
        return _castList((_castMap(entry.data))['data']);
      }
    }

    try {
      final dio = await _dio();
      final res = await dio.get('/api/analytics/category-sales', queryParameters: {'days': days});
      await CacheManager.put(key, res.data);
      return _castList(res.data['data']);
    } on DioException {
      final entry = CacheManager.get(key);
      if (entry != null) {
        entry.isStale = true;
        lastFetchWasStale = true;
        return _castList((_castMap(entry.data))['data']);
      }
      rethrow;
    }
  }

  static Future<List<Map<String, dynamic>>> getTopProducts(int days, {bool forceRefresh = false}) async {
    lastFetchWasStale = false;
    final key = 'analytics:top_$days';

    if (!forceRefresh && CacheManager.isValid(key)) {
      final entry = CacheManager.get(key);
      if (entry != null) {
        return _castList((_castMap(entry.data))['data']);
      }
    }

    try {
      final dio = await _dio();
      final res = await dio.get('/api/analytics/top-products', queryParameters: {'days': days});
      await CacheManager.put(key, res.data);
      return _castList(res.data['data']);
    } on DioException {
      final entry = CacheManager.get(key);
      if (entry != null) {
        entry.isStale = true;
        lastFetchWasStale = true;
        return _castList((_castMap(entry.data))['data']);
      }
      rethrow;
    }
  }

  /// The owner's home screen in one request (GET /api/analytics/overview).
  /// [days] is 7, 30 or 90. Offline, the last cached copy comes back with `stale: true`.
  static Future<OverviewResult> getOverview(int days, {bool forceRefresh = false}) async {
    final key = 'analytics:overview_$days';

    if (!forceRefresh && CacheManager.isValid(key)) {
      final entry = CacheManager.get(key);
      if (entry != null) {
        return OverviewResult(BusinessOverview.fromJson(_castMap(entry.data)), stale: false, fetchedAt: entry.storedAt);
      }
    }

    try {
      final dio = await _dio();
      final res = await dio.get('/api/analytics/overview', queryParameters: {'days': days});
      await CacheManager.put(key, res.data);
      return OverviewResult(BusinessOverview.fromJson(_castMap(res.data)), stale: false, fetchedAt: DateTime.now());
    } on DioException {
      final entry = CacheManager.get(key);
      if (entry != null) {
        return OverviewResult(BusinessOverview.fromJson(_castMap(entry.data)), stale: true, fetchedAt: entry.storedAt);
      }
      rethrow;
    }
  }
}

class OverviewResult {
  final BusinessOverview data;

  /// True when the server could not be reached and [data] is the last cached copy.
  final bool stale;
  final DateTime fetchedAt;

  const OverviewResult(this.data, {required this.stale, required this.fetchedAt});
}
