import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:http_parser/http_parser.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/attendance.dart';
import 'api_client.dart';

/// This install's attendance identity: a random id created once and kept on the device. A manager
/// approves it per employee; reinstalling the app creates a new one that needs approval again.
class DeviceIdentity {
  static const _key = 'attendance_device_uid';
  static String? _cached;

  static Future<String> uid() async {
    if (_cached != null) return _cached!;
    final prefs = await SharedPreferences.getInstance();
    var value = prefs.getString(_key);
    if (value == null || value.length < 16) {
      value = const Uuid().v4();
      await prefs.setString(_key, value);
    }
    return _cached = value;
  }

  static String get platform => kIsWeb ? 'web' : defaultTargetPlatform.name;
}

/// Client for /api/attendance (see API/src/routes/attendance.js). The server checks everything
/// again and keeps the time; the app only collects the evidence.
class AttendanceService {
  static Future<AttendanceMe> me() async =>
      AttendanceMe.fromJson(await ApiClient.request('GET', '/api/attendance/me', query: {'device_uid': await DeviceIdentity.uid()}));

  static Future<(AttendanceDevice, String)> registerDevice({required String label}) async {
    final body = await ApiClient.request('POST', '/api/attendance/devices', data: {
      'device_uid': await DeviceIdentity.uid(),
      'platform': DeviceIdentity.platform,
      'label': label,
    });
    return (AttendanceDevice.fromJson(Map<String, dynamic>.from(body['device'] as Map)), body['message']?.toString() ?? '');
  }

  static Future<String> setPin({required String password, required String pin}) async =>
      (await ApiClient.request('POST', '/api/attendance/pin', data: {'password': password, 'pin': pin}))['message']?.toString() ?? 'PIN disimpan';

  /// A one-time nonce for the next clock-in (valid for two minutes).
  static Future<String> challenge({required int locationId, required String mode}) async {
    final body = await ApiClient.request('POST', '/api/attendance/challenge', data: {
      'location_id': locationId,
      'device_uid': await DeviceIdentity.uid(),
      'mode': mode,
    });
    return body['nonce'].toString();
  }

  /// Sends a clock-in / clock-out. Returns the API's message and the stored event (which may be
  /// rejected: rejected attempts are kept as a trail).
  static Future<(String, AttendanceEvent)> clock({
    required String nonce,
    required int locationId,
    required String type,
    required String mode,
    List<GpsSample> samples = const [],
    String? qrCode,
    LivenessResult? liveness,
    List<int>? selfie,
    int? userId,
    String? pin,
  }) async {
    final payload = {
      'nonce': nonce,
      'location_id': locationId,
      'type': type,
      'mode': mode,
      'device_uid': await DeviceIdentity.uid(),
      'device_time': DateTime.now().toUtc().toIso8601String(),
      'samples': samples.map((s) => s.toJson()).toList(),
      if (qrCode != null) 'qr_code': qrCode,
      if (liveness != null) 'liveness': liveness.toJson(),
      if (userId != null) 'user_id': userId,
      if (pin != null) 'pin': pin,
    };
    final form = FormData.fromMap({
      'payload': jsonEncode(payload),
      if (selfie != null) 'selfie': MultipartFile.fromBytes(selfie, filename: 'selfie.jpg', contentType: MediaType('image', 'jpeg')),
    });
    final body = await ApiClient.request('POST', '/api/attendance/clock', data: form);
    return (body['message']?.toString() ?? '', AttendanceEvent.fromJson(Map<String, dynamic>.from(body['event'] as Map)));
  }

  static Future<List<int>> selfie(String eventId) => ApiClient.bytes('/api/attendance/events/$eventId/selfie');

  // ── kiosk ──

  static Future<KioskInfo> kiosk() async =>
      KioskInfo.fromJson(await ApiClient.request('GET', '/api/attendance/kiosk', query: {'device_uid': await DeviceIdentity.uid()}));

  static Future<(String, int)> kioskQr() async {
    final body = await ApiClient.request('GET', '/api/attendance/kiosk/qr', query: {'device_uid': await DeviceIdentity.uid()});
    return (body['code'].toString(), (body['expires_in'] as num?)?.toInt() ?? 30);
  }

  static Future<void> registerKiosk({required int locationId, required String label}) async {
    await ApiClient.request('POST', '/api/attendance/kiosks', data: {
      'device_uid': await DeviceIdentity.uid(),
      'location_id': locationId,
      'label': label,
      'platform': DeviceIdentity.platform,
    });
  }

  // ── managers ──

  static Future<List<BoardPerson>> board({required int locationId, String? date}) async {
    final body = await ApiClient.request('GET', '/api/attendance/board', query: {'location_id': locationId, if (date != null) 'date': date});
    return ApiClient.list(body, 'people', BoardPerson.fromJson);
  }

  static Future<List<AttendanceEvent>> events({int? locationId, String? status, String? from}) async {
    final body = await ApiClient.request('GET', '/api/attendance/events', query: {
      if (locationId != null) 'location_id': locationId,
      if (status != null) 'status': status,
      if (from != null) 'from': from,
    });
    return ApiClient.list(body, 'events', AttendanceEvent.fromJson);
  }

  static Future<List<AttendanceDevice>> devices({String? status}) async {
    final body = await ApiClient.request('GET', '/api/attendance/devices', query: {if (status != null) 'status': status});
    return ApiClient.list(body, 'devices', AttendanceDevice.fromJson);
  }

  static Future<String> resetPin(int userId) async =>
      (await ApiClient.request('POST', '/api/attendance/users/$userId/pin-reset'))['message']?.toString() ?? 'PIN direset';

  static Future<void> approveDevice(String id) => ApiClient.request('POST', '/api/attendance/devices/$id/approve');
  static Future<void> revokeDevice(String id, String reason) => ApiClient.request('POST', '/api/attendance/devices/$id/revoke', data: {'reason': reason});
  /// Owners only: removes the device record so the phone starts over as not registered.
  static Future<void> deleteDevice(String id) => ApiClient.request('DELETE', '/api/attendance/devices/$id');

  static Future<AttendanceEvent> review(String id, {required bool approve, String note = ''}) async => AttendanceEvent.fromJson(Map<String, dynamic>.from(
      (await ApiClient.request('POST', '/api/attendance/events/$id/review', data: {'decision': approve ? 'approve' : 'reject', 'note': note}))['event']
          as Map));

  static Future<AttendanceEvent> voidEvent(String id, String reason) async => AttendanceEvent.fromJson(
      Map<String, dynamic>.from((await ApiClient.request('POST', '/api/attendance/events/$id/void', data: {'reason': reason}))['event'] as Map));

  static Future<void> manual({required int userId, required int locationId, required String type, required DateTime at, required String reason}) =>
      ApiClient.request('POST', '/api/attendance/manual', data: {
        'user_id': userId,
        'location_id': locationId,
        'type': type,
        'occurred_at': at.toUtc().toIso8601String(),
        'reason': reason,
      });
}
