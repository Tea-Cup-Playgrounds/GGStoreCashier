import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config/api_config.dart';

enum ConnectivityStatus { online, offline }

/// Runs the HTTP probe in a separate isolate so it NEVER blocks the UI thread.
Future<bool> _isolateProbe(String endpoint) {
  return Isolate.run(() async {
    try {
      final client = HttpClient();
      client.badCertificateCallback = (cert, host, port) => true;
      client.connectionTimeout = const Duration(seconds: 5);
      final request = await client.getUrl(Uri.parse(endpoint));
      request.headers.set('ngrok-skip-browser-warning', 'true');
      final response = await request.close();
      await response.drain<void>();
      client.close();
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    }
  });
}

/// Web version of the probe: a plain request through the browser (subject to the API's CORS rules).
Future<bool> _webProbe(String endpoint) async {
  try {
    final response = await Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 5),
      headers: {'ngrok-skip-browser-warning': 'true'},
      validateStatus: (_) => true,
    )).get<dynamic>(endpoint);
    final status = response.statusCode ?? 0;
    return status >= 200 && status < 300;
  } catch (_) {
    return false;
  }
}

class ConnectivityMonitor {
  ConnectivityMonitor._internal();

  static final ConnectivityMonitor instance = ConnectivityMonitor._internal();

  static const Duration _probeInterval = Duration(seconds: 30);
  // Debounce: collapse rapid connectivity events (e.g. keyboard open/close)
  static const Duration _debounce = Duration(seconds: 2);

  final _controller = StreamController<ConnectivityStatus>.broadcast();
  ConnectivityStatus _currentStatus = ConnectivityStatus.offline;
  ConnectivityStatus? _lastEmitted;
  bool _initialProbeComplete = false;
  bool _started = false;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  Timer? _periodicTimer;
  Timer? _debounceTimer;

  Stream<ConnectivityStatus> get statusStream => _controller.stream;
  ConnectivityStatus get currentStatus => _currentStatus;
  bool get initialProbeComplete => _initialProbeComplete;

  /// Start monitoring. Call this AFTER login, not on app startup.
  /// This prevents the HTTP probe from running while the user is on the
  /// login page and blocking keyboard input.
  void start() {
    if (_started) return;
    _started = true;

    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((_) => _debouncedProbe());

    _periodicTimer = Timer.periodic(_probeInterval, (_) => _probeAndEmit());

    // Delay first probe so the first frame renders before any network work.
    Timer(const Duration(milliseconds: 800), () => _probeAndEmit(isInitial: true));
  }

  void _debouncedProbe() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounce, _probeAndEmit);
  }

  Future<void> _probeAndEmit({bool isInitial = false}) async {
    final status = await probe();
    _currentStatus = status;

    if (status != _lastEmitted) {
      _lastEmitted = status;
      if (!_controller.isClosed) _controller.add(status);
    }

    if (isInitial) _initialProbeComplete = true;
  }

  /// Probes in a separate isolate — zero UI thread impact. On web, isolates and dart:io's
  /// HttpClient are unsupported (both throw, which used to report "offline" forever), so the
  /// browser's own networking is used through Dio instead; it is async and doesn't block the UI.
  Future<ConnectivityStatus> probe() async {
    try {
      final ok = kIsWeb ? await _webProbe(ApiConfig.testEndpoint) : await _isolateProbe(ApiConfig.testEndpoint);
      return ok ? ConnectivityStatus.online : ConnectivityStatus.offline;
    } catch (_) {
      return ConnectivityStatus.offline;
    }
  }

  void dispose() {
    _debounceTimer?.cancel();
    _connectivitySubscription?.cancel();
    _periodicTimer?.cancel();
    _controller.close();
  }
}

final connectivityProvider = StreamProvider<ConnectivityStatus>((ref) async* {
  yield ConnectivityMonitor.instance.currentStatus;
  yield* ConnectivityMonitor.instance.statusStream;
});
