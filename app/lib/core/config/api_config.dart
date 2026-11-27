import 'package:flutter_dotenv/flutter_dotenv.dart';

class ApiConfig {
  /// Emulator-only address of the PC running the API. A real phone cannot reach it.
  static const String emulatorUrl = 'http://10.0.2.2:5000';

  /// Set at build time to bake the server into the APK regardless of app/.env:
  /// `flutter build apk --dart-define=API_BASE_URL=https://your-domain.ngrok-free.dev`
  static const String _definedUrl = String.fromEnvironment('API_BASE_URL');

  /// Order: --dart-define, then app/.env, then the emulator address.
  static String get apiUrl {
    if (_definedUrl.isNotEmpty) return _clean(_definedUrl);
    final fromEnv = dotenv.isInitialized ? dotenv.env['API_BASE_URL']?.trim() : null;
    if (fromEnv != null && fromEnv.isNotEmpty && fromEnv != 'PENDING_NGROK_URL') return _clean(fromEnv);
    return emulatorUrl;
  }

  /// True when the build points at the emulator-only address, which times out on a real phone.
  static bool get isEmulatorOnlyUrl {
    final host = Uri.tryParse(apiUrl)?.host ?? '';
    return host == '10.0.2.2' || host == 'localhost' || host == '127.0.0.1';
  }

  static String _clean(String url) => url.endsWith('/') ? url.substring(0, url.length - 1) : url;

  // API endpoints
  static String get loginEndpoint => '$apiUrl/api/auth/login';
  static String get logoutEndpoint => '$apiUrl/api/auth/logout';
  static String get meEndpoint => '$apiUrl/api/auth/me';
  static String get testEndpoint => '$apiUrl/api/test';
  static String get usersEndpoint => '$apiUrl/api/users';
  static String get categoriesEndpoint => '$apiUrl/api/categories';

  // Default headers for all requests (includes ngrok bypass header)
  static Map<String, String> get defaultHeaders => {
    'ngrok-skip-browser-warning': 'true',
  };

  // Connection settings
  /// API_TIMEOUT is in milliseconds (the API writes 30000 into app/.env). Values under 1000 are
  /// read as seconds, as older .env files had them. Kept between 3 and 30 seconds, so a dead
  /// connection fails quickly enough for checkout to fall back to the offline queue.
  static Duration get connectTimeout {
    final raw = int.tryParse((dotenv.isInitialized ? dotenv.env['API_TIMEOUT'] : null) ?? '') ?? 10000;
    final ms = raw < 1000 ? raw * 1000 : raw;
    return Duration(milliseconds: ms.clamp(3000, 30000));
  }
  static const Duration receiveTimeout = Duration(seconds: 30);
  static const Duration sendTimeout = Duration(seconds: 30);

  // Debug settings — disabled in release
  static const bool enableLogging = bool.fromEnvironment('dart.vm.product') == false;
  static const bool enableNetworkLogging = bool.fromEnvironment('dart.vm.product') == false;
}
