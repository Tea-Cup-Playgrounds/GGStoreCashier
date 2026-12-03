import 'dart:convert';
import 'package:dio/dio.dart';
import '../config/api_config.dart';
import '../models/dashboard_stats.dart';
import 'auth_service.dart';
import 'cache_manager.dart';

class DashboardService {
  static const String _cacheKey = 'dashboard:stats';

  static bool lastFetchWasStale = false;

  static Future<DashboardStats> getStats({bool forceRefresh = false}) async {
    final startTime = DateTime.now();
    print('[DASHBOARD] getStats called, forceRefresh: $forceRefresh');
    
    // Check cache if not forcing refresh
    if (!forceRefresh && CacheManager.isValid(_cacheKey)) {
      final entry = CacheManager.get(_cacheKey);
      if (entry != null) {
        try {
          final elapsed = DateTime.now().difference(startTime).inMilliseconds;
          print('[DASHBOARD] Returning cached data (${elapsed}ms)');
          lastFetchWasStale = false;
          // Fix: Convert LinkedMap to proper Map<String, dynamic> via JSON round-trip
          final data = json.decode(json.encode(entry.data)) as Map<String, dynamic>;
          return DashboardStats.fromJson(data);
        } catch (e) {
          print('[DASHBOARD] Cache data invalid: $e, will fetch from API');
          // Cache data is corrupted, fall through to API fetch
        }
      }
    }

    // Fetch from API
    try {
      print('[DASHBOARD] Cache miss, fetching from API...');
      final token = await AuthService.getToken();
      final dio = Dio(BaseOptions(
        baseUrl: ApiConfig.apiUrl,
        headers: {
          'Authorization': 'Bearer $token',
          ...ApiConfig.defaultHeaders,
        },
        connectTimeout: ApiConfig.connectTimeout,
        receiveTimeout: ApiConfig.receiveTimeout,
      ));

      final response = await dio.get('/api/dashboard');
      final elapsed = DateTime.now().difference(startTime).inMilliseconds;
      print('[DASHBOARD] API response received (${elapsed}ms)');
      final data = response.data as Map<String, dynamic>;

      await CacheManager.put(_cacheKey, data);
      lastFetchWasStale = false;
      return DashboardStats.fromJson(data);
    } catch (e) {
      final elapsed = DateTime.now().difference(startTime).inMilliseconds;
      print('[DASHBOARD] API error after ${elapsed}ms: $e');
      // On network failure, try stale cache
      final entry = CacheManager.get(_cacheKey);
      if (entry != null) {
        try {
          print('[DASHBOARD] Returning stale cache');
          entry.isStale = true;
          lastFetchWasStale = true;
          // Fix: Convert LinkedMap to proper Map<String, dynamic> via JSON round-trip
          final data = json.decode(json.encode(entry.data)) as Map<String, dynamic>;
          return DashboardStats.fromJson(data);
        } catch (cacheError) {
          print('[DASHBOARD] Stale cache also invalid: $cacheError');
          // Fall through to rethrow original error
        }
      }
      print('[DASHBOARD] No cache available, rethrowing error');
      rethrow;
    }
  }
}
