import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../../../core/models/attendance.dart';

class GpsException implements Exception {
  final String message;
  const GpsException(this.message);
  @override
  String toString() => message;
}

/// Takes several fresh GPS fixes about a second apart. The server compares them: real GPS moves a
/// little between fixes, fake GPS apps often repeat the same point, and Android marks positions that
/// come from a mock-location app (isMocked), which rejects the clock-in.
class GpsSampler {
  static Future<List<GpsSample>> take({int count = 4, Duration timeout = const Duration(seconds: 15)}) async {
    if (!await Geolocator.isLocationServiceEnabled()) throw const GpsException('GPS di HP mati. Nyalakan lokasi lalu coba lagi.');
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) permission = await Geolocator.requestPermission();
    if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
      throw const GpsException('Izin lokasi ditolak. Izinkan lokasi untuk aplikasi ini di pengaturan HP.');
    }

    final settings = !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? AndroidSettings(accuracy: LocationAccuracy.best, distanceFilter: 0, intervalDuration: const Duration(seconds: 1))
        : const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 0);
    final samples = <GpsSample>[];
    final done = Completer<void>();
    late final StreamSubscription<Position> sub;
    sub = Geolocator.getPositionStream(locationSettings: settings).listen(
      (p) {
        samples.add(_sample(p));
        if (samples.length >= count && !done.isCompleted) done.complete();
      },
      onError: (Object e) {
        if (!done.isCompleted) done.completeError(e);
      },
    );
    try {
      await done.future.timeout(timeout);
    } on TimeoutException {
      // Fewer fixes than asked: use what came, else one direct reading.
    } finally {
      await sub.cancel();
    }
    if (samples.isEmpty) {
      final p =
          await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, timeLimit: Duration(seconds: 15)));
      samples.add(_sample(p));
    }
    return samples;
  }

  static GpsSample _sample(Position p) => GpsSample(
        lat: p.latitude,
        lng: p.longitude,
        accuracy: p.accuracy,
        mocked: p.isMocked,
        time: p.timestamp.millisecondsSinceEpoch,
      );
}
