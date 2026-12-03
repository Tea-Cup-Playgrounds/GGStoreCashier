import 'dart:developer' as dev;
import 'package:shared_preferences/shared_preferences.dart';

/// Debug utility to trace auth state across app restarts
class AuthDebug {
  static const String _logKey = 'auth_debug_log';
  static const String _tokenKey = 'auth_token';
  static const String _userKey = 'user';
  static const String _rememberMeKey = 'remember_me';

  /// Log an auth event with timestamp
  static Future<void> logEvent(String event) async {
    final timestamp = DateTime.now().toIso8601String();
    final message = '[$timestamp] $event';
    dev.log('[AUTH_DEBUG] $message');
    
    try {
      final prefs = await SharedPreferences.getInstance();
      final logs = prefs.getStringList(_logKey) ?? [];
      logs.add(message);
      // Keep only last 50 entries
      if (logs.length > 50) {
        logs.removeRange(0, logs.length - 50);
      }
      await prefs.setStringList(_logKey, logs);
    } catch (e) {
      dev.log('[AUTH_DEBUG] Failed to save log: $e');
    }
  }

  /// Get current auth state from SharedPreferences
  static Future<Map<String, dynamic>> getAuthState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString(_tokenKey);
      final user = prefs.getString(_userKey);
      final rememberMe = prefs.getBool(_rememberMeKey);
      
      return {
        'hasToken': token != null,
        'tokenPreview': token != null ? '${token.substring(0, 20)}...' : 'null',
        'hasUser': user != null,
        'rememberMe': rememberMe,
      };
    } catch (e) {
      return {'error': e.toString()};
    }
  }

  /// Log app startup and current auth state
  static Future<void> logAppStart() async {
    final state = await getAuthState();
    await logEvent('APP_START - Token: ${state['hasToken']}, RememberMe: ${state['rememberMe']}');
  }

  /// Get all debug logs
  static Future<List<String>> getLogs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getStringList(_logKey) ?? [];
    } catch (e) {
      return ['Error loading logs: $e'];
    }
  }

  /// Clear debug logs
  static Future<void> clearLogs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_logKey);
      dev.log('[AUTH_DEBUG] Logs cleared');
    } catch (e) {
      dev.log('[AUTH_DEBUG] Failed to clear logs: $e');
    }
  }

  /// Print all logs to console
  static Future<void> printLogs() async {
    final logs = await getLogs();
    dev.log('[AUTH_DEBUG] ===== AUTH DEBUG LOGS (${logs.length}) =====');
    for (final log in logs) {
      dev.log(log);
    }
    dev.log('[AUTH_DEBUG] ===== END LOGS =====');
  }
}
