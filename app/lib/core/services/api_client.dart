import 'dart:convert';
import 'package:dio/dio.dart';
import '../config/api_config.dart';
import 'auth_service.dart';
import 'error_handler.dart';
import 'cache_manager.dart';

/// Thrown with the API's own error message (Indonesian, user-facing).
class ApiException implements UserFacingException {
  @override
  final String message;
  final int? statusCode;
  const ApiException(this.message, [this.statusCode]);

  @override
  String toString() => message;
}

/// Authenticated JSON requests to the API, shared by the services for the newer endpoints.
class ApiClient {
  static final _dio = Dio(BaseOptions(
    baseUrl: ApiConfig.apiUrl,
    connectTimeout: ApiConfig.connectTimeout,
    receiveTimeout: ApiConfig.receiveTimeout,
    sendTimeout: ApiConfig.sendTimeout,
    headers: ApiConfig.defaultHeaders,
  ));

  static bool _interceptorAdded = false;

  static void _ensureInterceptor() {
    if (_interceptorAdded) return;
    _interceptorAdded = true;
    _dio.interceptors.add(InterceptorsWrapper(
      onError: (error, handler) async {
        // Auto-logout on 401 (token expired/invalid)
        if (error.response?.statusCode == 401) {
          await AuthService.logout();
        }
        handler.next(error);
      },
    ));
  }

  static Future<Options> _auth() async {
    _ensureInterceptor();
    final token = await AuthService.getToken();
    if (token == null) {
      throw const ApiException('Sesi berakhir, silakan login kembali', 401);
    }
    return Options(headers: {'Authorization': 'Bearer $token'});
  }

  /// Sends the request and returns the decoded JSON body; failures become [ApiException]
  /// carrying the API's `error` message when there is one.
  static Future<Map<String, dynamic>> request(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Object? data,
  }) async {
    try {
      final options = (await _auth()).copyWith(method: method);
      final response = await _dio.request<dynamic>(path, queryParameters: query, data: data, options: options);
      return Map<String, dynamic>.from(response.data as Map);
    } on DioException catch (e) {
      final body = e.response?.data;
      final message = body is Map && body['error'] != null
          ? body['error'].toString()
          : e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout
              ? 'Tidak dapat terhubung ke server'
              : 'Terjadi kesalahan (${e.response?.statusCode ?? e.type.name})';
      throw ApiException(message, e.response?.statusCode);
    }
  }

  /// GET of a binary file (e.g. an attendance selfie, which is never public) with the session.
  static Future<List<int>> bytes(String path) async {
    try {
      final options = (await _auth()).copyWith(method: 'GET', responseType: ResponseType.bytes);
      final response = await _dio.request<List<int>>(path, options: options);
      return response.data ?? const [];
    } on DioException catch (e) {
      throw ApiException(e.response?.statusCode == 404 ? 'Foto tidak tersedia' : 'Gagal memuat foto', e.response?.statusCode);
    }
  }

  /// True when the last [getCached] call answered from the stored copy.
  static bool lastFromCache = false;

  /// GET that keeps the response for offline use: when the server can't be reached, the last stored
  /// copy under [cacheKey] is returned instead (and [lastFromCache] is set). Errors the server
  /// answered with (403, 404, ...) are still thrown.
  static Future<Map<String, dynamic>> getCached(String path, String cacheKey, {Map<String, dynamic>? query}) async {
    lastFromCache = false;
    try {
      final body = await request('GET', path, query: query);
      await CacheManager.put(cacheKey, body, ttl: const Duration(days: 30));
      return body;
    } on ApiException catch (e) {
      final cached = e.statusCode == null ? CacheManager.get(cacheKey) : null;
      if (cached == null) rethrow;
      lastFromCache = true;
      return json.decode(json.encode(cached.data)) as Map<String, dynamic>;
    }
  }

  /// Parses `body[key]` as a list of objects.
  static List<T> list<T>(Map<String, dynamic> body, String key, T Function(Map<String, dynamic>) parse) =>
      ((body[key] as List?) ?? const []).map((e) => parse(Map<String, dynamic>.from(e as Map))).toList();

  /// Parses `body[key]` as one object.
  static T one<T>(Map<String, dynamic> body, String key, T Function(Map<String, dynamic>) parse) =>
      parse(Map<String, dynamic>.from(body[key] as Map));
}
