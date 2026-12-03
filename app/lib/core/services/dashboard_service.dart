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
    
    // Check cache if not forcing refresh
    if (!forceRefresh && CacheManager.isValid(_cacheKey)) {
      final entry = CacheManager.get(_cacheKey);
      if (entry != null) {
        try {
          final elapsed = DateTime.now().difference(startTime).inMilliseconds;
          lastFetchWasStale = false;
          // Fix: Convert LinkedMap to proper Map<String, dynamic> via JSON round-trip
          final data = json.decode(json.encode(entry.data)) as Map<String, dynamic>;
          return DashboardStats.fromJson(data);
        } catch (e) {
          // Cache data is corrupted, fall through to API fetch
        }
      }
    }

    // Fetch from API
    try {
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
      final data = response.data as Map<String, dynamic>;

      await CacheManager.put(_cacheKey, data);
      lastFetchWasStale = false;
      return DashboardStats.fromJson(data);
    } catch (e) {
      final elapsed = DateTime.now().difference(startTime).inMilliseconds;
      // On network failure, try stale cache
      final entry = CacheManager.get(_cacheKey);
      if (entry != null) {
        try {
          entry.isStale = true;
          lastFetchWasStale = true;
          // Fix: Convert LinkedMap to proper Map<String, dynamic> via JSON round-trip
          final data = json.decode(json.encode(entry.data)) as Map<String, dynamic>;
          return DashboardStats.fromJson(data);
        } catch (cacheError) {
          // Fall through to rethrow original error
        }
      }
      rethrow;
    }
  }
}
