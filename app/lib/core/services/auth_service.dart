import 'dart:convert';
import 'dart:developer' as dev;
import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/api_config.dart';
import '../models/user.dart';
import '../models/access.dart';
import './socket_service.dart';
import './auth_debug.dart';
import 'error_handler.dart';

class AuthService {
  static final _dio = Dio(BaseOptions(
    baseUrl: ApiConfig.apiUrl,
    connectTimeout: ApiConfig.connectTimeout,
    receiveTimeout: ApiConfig.receiveTimeout,
    sendTimeout: ApiConfig.sendTimeout,
    headers: {
      'ngrok-skip-browser-warning': 'true',
    },
  ));

  // Cached SharedPreferences instance — avoids re-initializing on every call.
  // Populated on first access; all subsequent calls reuse the same instance.
  static SharedPreferences? _prefs;
  static Future<SharedPreferences> _getPrefs() async {
    _prefs ??= await SharedPreferences.getInstance();
    return _prefs!;
  }

  static const String _tokenKey = 'auth_token';
  static const String _userKey = 'user_data';
  static const String _rememberMeKey = 'remember_me';

  // Initialize dio with interceptors for logging
  static void _initializeDio() {
    if (ApiConfig.enableNetworkLogging) {
      _dio.interceptors.add(LogInterceptor(
        requestBody: true,
        responseBody: true,
        requestHeader: true,
        responseHeader: false,
        error: true,
        logPrint: (obj) {
          if (ApiConfig.enableLogging) {
            dev.log('[DIO] $obj');
          }
        },
      ));
    }
  }

  // Login method
  static Future<AuthResult> login(String username, String password, {bool rememberMe = false}) async {
    _initializeDio(); // Initialize logging

    try {
      if (ApiConfig.enableLogging) {
        dev.log('=== LOGIN ATTEMPT ===');
        dev.log('Username: $username');
        dev.log('API URL: ${ApiConfig.apiUrl}');
        dev.log('Login Endpoint: ${ApiConfig.loginEndpoint}');
      }

      final response = await _dio.post(
        '/api/auth/login',
        data: {
          'username': username,
          'password': password,
          'rememberMe': rememberMe,
        },
        options: Options(
          headers: {
            'Content-Type': 'application/json',
          },
          validateStatus: (status) {
            // Accept all status codes to handle them manually
            return status != null && status < 500;
          },
        ),
      );

      if (ApiConfig.enableLogging) {
        dev.log('Response status: ${response.statusCode}');
        dev.log('Response data: ${response.data}');
      }

      if (response.statusCode == 200) {
        final data = response.data;
        // The access block travels with the stored user so permissions are known offline.
        final user = User.fromJson({...Map<String, dynamic>.from(data['user'] as Map), 'access': data['access']});
        final token = data['token'];

        // Store token and user data
        await AuthDebug.logEvent('LOGIN_SUCCESS - User: ${user.username}, RememberMe: $rememberMe');
        await _storeAuthData(token, user, rememberMe: rememberMe);

        // Connect to Socket.IO for real-time updates
        SocketService.ensureConnected(token: token, branchId: user.defaultLocationId ?? 0);

        if (ApiConfig.enableLogging) {
          dev.log('Login successful for user: ${user.username}');
          dev.log('Socket.IO connection initiated for location: ${user.defaultLocationId}');
        }

        return AuthResult.success(user);
      } else {
        final errorData = response.data;
        final remaining = errorData?['remainingAttempts'];
        final locked = errorData?['lockedUntil'];
        final isLockedOut = response.statusCode == 429;
        return AuthResult.failure(
          errorData?['error'] ?? 'Login failed',
          remainingAttempts: remaining is int ? remaining : int.tryParse(remaining?.toString() ?? ''),
          isLockedOut: isLockedOut,
          lockedUntil: locked is int ? locked : int.tryParse(locked?.toString() ?? ''),
        );
      }
    } catch (e) {
      if (ApiConfig.enableLogging) {
        dev.log('=== LOGIN ERROR ===');
        dev.log('Error: $e');
      }

      if (e is DioException) {
        if (ApiConfig.enableLogging) {
          dev.log('DioException type: ${e.type}');
          dev.log('DioException message: ${e.message}');
          dev.log('Response: ${e.response?.data}');
        }

        if (e.response?.statusCode == 401) {
          final errorData = e.response?.data;
          final remaining = errorData?['remainingAttempts'];
          return AuthResult.failure(
            errorData?['error'] ?? 'Invalid credentials',
            remainingAttempts: remaining is int ? remaining : int.tryParse(remaining?.toString() ?? ''),
          );
        } else if (e.response?.statusCode == 429) {
          final errorData = e.response?.data;
          final locked = errorData?['lockedUntil'];
          return AuthResult.failure(
            errorData?['error'] ?? 'Too many attempts',
            isLockedOut: true,
            lockedUntil: locked is int ? locked : int.tryParse(locked?.toString() ?? ''),
          );
        }
      }
      return AuthResult.failure(_getErrorMessage(e));
    }
  }

  // Check if user is authenticated
  // Uses local token check only — fast and offline-safe.
  // Background token validation happens via AuthGuard on navigation.
  static Future<bool> isAuthenticated() async {
    try {
      final token = await getToken();
      return token != null;
    } catch (e) {
      return false;
    }
  }

  // Get current user
  static Future<User?> getCurrentUser() async {
    try {
      final prefs = await _getPrefs();
      final userJson = prefs.getString(_userKey);
      if (userJson != null) return User.fromJson(json.decode(userJson));
      return null;
    } catch (e) {
      return null;
    }
  }

  /// Replaces the stored user's access with a fresh copy from the server.
  static Future<User?> updateStoredAccess(UserAccess access) async {
    final user = await getCurrentUser();
    if (user == null) return null;
    final updated = user.copyWith(access: access);
    final prefs = await _getPrefs();
    await prefs.setString(_userKey, json.encode(updated.toJson()));
    return updated;
  }

  // Get stored token
  static Future<String?> getToken() async {
    try {
      final prefs = await _getPrefs();
      final token = prefs.getString(_tokenKey);
      print('[AUTH] getToken called: ${token != null ? "TOKEN EXISTS (${token.substring(0, 20)}...)" : "NO TOKEN FOUND"}');
      dev.log('getToken called: ${token != null ? "token exists" : "NO TOKEN FOUND"}');
      return token;
    } catch (e) {
      print('[AUTH] getToken ERROR: $e');
      dev.log('getToken error: $e');
      return null;
    }
  }

  // Logout
  static Future<void> logout() async {
    dev.log('[AUTH] ===== LOGOUT CALLED =====');
    dev.log('[AUTH] Stack trace: ${StackTrace.current}');
    try {
      final token = await getToken();
      if (token != null) {
        // Call logout endpoint
        await _dio.post(
          '/api/auth/logout',
          options: Options(
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
          ),
        );
      }
    } catch (e) {
      // Continue with local logout even if server call fails
    } finally {
      // Disconnect Socket.IO
      SocketService.disconnect();

      // Clear local storage
      await _clearAuthData();
    }
  }

  static Future<void> _storeAuthData(String token, User user, {bool rememberMe = false}) async {
    dev.log('[AUTH] ===== STORING AUTH DATA =====');
    dev.log('[AUTH] Token: ${token.substring(0, 20)}...');
    dev.log('[AUTH] User: ${user.username}');
    dev.log('[AUTH] RememberMe: $rememberMe');
    final prefs = await _getPrefs();
    await prefs.setString(_tokenKey, token);
    await prefs.setString(_userKey, json.encode(user.toJson()));
    await prefs.setBool(_rememberMeKey, rememberMe);
    dev.log('[AUTH] Auth data stored successfully');
  }

  static Future<void> _clearAuthData() async {
    await AuthDebug.logEvent('CLEAR_AUTH_DATA - Removing token, user, rememberMe');
    dev.log('[AUTH] ===== CLEARING AUTH DATA =====');
    final prefs = await _getPrefs();
    await prefs.remove(_tokenKey);
    await prefs.remove(_userKey);
    await prefs.remove(_rememberMeKey);
    // Invalidate the cache so the next read reflects the cleared state.
    _prefs = null;
    await AuthDebug.logEvent('CLEAR_AUTH_DATA - Complete');
  }

  static Future<void> clearSessionIfNotRemembered() async {
    final prefs = await _getPrefs();
    final remembered = prefs.getBool(_rememberMeKey) ?? false;
    if (!remembered) {
      await prefs.remove(_tokenKey);
      await prefs.remove(_userKey);
    }
  }

  // Get error message from exception
  static String _getErrorMessage(dynamic error) {
    if (error is DioException) {
      final body = error.response?.data;
      if (body is Map && body['error'] != null) return body['error'].toString();

      // The server could not be reached. Say which address was tried, since "check your internet"
      // is wrong when the phone is online but the APK points at the wrong server.
      final unreachable = error.response == null &&
          (error.type == DioExceptionType.connectionTimeout ||
              error.type == DioExceptionType.sendTimeout ||
              error.type == DioExceptionType.receiveTimeout ||
              error.type == DioExceptionType.connectionError ||
              error.type == DioExceptionType.unknown);
      if (unreachable) {
        if (ApiConfig.isEmulatorOnlyUrl) {
          return 'Server tidak dapat dijangkau dari HP ini. Aplikasi ini memakai alamat emulator '
              '(${ApiConfig.apiUrl}). Build ulang APK dengan alamat server yang benar.';
        }
        return 'Server tidak merespons (${ApiConfig.apiUrl}). Pastikan server dan ngrok sedang menyala, '
            'lalu coba lagi.';
      }
    }
    return ErrorHandler.describe(error);
  }
}

class AuthResult {
  final bool isSuccess;
  final String? error;
  final User? user;
  final int? remainingAttempts;
  final bool isLockedOut;
  final int? lockedUntil;

  AuthResult._({
    required this.isSuccess,
    this.error,
    this.user,
    this.remainingAttempts,
    this.isLockedOut = false,
    this.lockedUntil,
  });

  factory AuthResult.success(User user) {
    return AuthResult._(
      isSuccess: true,
      user: user,
    );
  }

  factory AuthResult.failure(
    String error, {
    int? remainingAttempts,
    bool isLockedOut = false,
    int? lockedUntil,
  }) {
    return AuthResult._(
      isSuccess: false,
      error: error,
      remainingAttempts: remainingAttempts,
      isLockedOut: isLockedOut,
      lockedUntil: lockedUntil,
    );
  }
}
