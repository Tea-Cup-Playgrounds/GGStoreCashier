// Models for /api/attendance (see API/src/routes/attendance.js).
import 'json_parse.dart';

class AttendanceFlag {
  final String code;
  final String label;

  /// true = this alone rejects the clock-in
  final bool hard;

  const AttendanceFlag({required this.code, required this.label, required this.hard});

  factory AttendanceFlag.fromJson(Map<String, dynamic> json) =>
      AttendanceFlag(code: json['code'].toString(), label: json['label'].toString(), hard: json['hard'] == true);
}

class AttendanceSiteInfo {
  final bool enabled;
  final double? latitude;
  final double? longitude;
  final int radiusM;
  final bool requireSelfie;
  final bool requireQr;
  final bool requireForShift;

  const AttendanceSiteInfo({
    required this.enabled,
    this.latitude,
    this.longitude,
    required this.radiusM,
    required this.requireSelfie,
    required this.requireQr,
    required this.requireForShift,
  });

  factory AttendanceSiteInfo.fromJson(Map<String, dynamic> json) => AttendanceSiteInfo(
        enabled: json['enabled'] == true,
        latitude: parseNullableDouble(json['latitude']),
        longitude: parseNullableDouble(json['longitude']),
        radiusM: parseInt(json['radius_m']),
        requireSelfie: json['require_selfie'] == true,
        requireQr: json['require_qr'] == true,
        requireForShift: json['require_for_shift'] == true,
      );
}

class AttendanceEvent {
  final String id;
  final int userId;
  final String userName;
  final int locationId;
  final String locationCode;
  final String type; // in | out
  final DateTime occurredAt;
  final String source; // phone | kiosk | manual
  final String status; // accepted | flagged | rejected | void
  final List<AttendanceFlag> flags;
  final bool hasSelfie;
  final bool selfiePurged;
  final int? distanceM;
  final double? accuracyM;
  final double? latitude;
  final double? longitude;
  final bool? qrOk;
  final int riskScore;
  final String? deviceLabel;
  final String? note;
  final int? createdBy;
  final String? createdByName;
  final String? reviewedByName;
  final String? reviewNote;
  final String? voidedByName;
  final String? voidReason;
  final Map<String, dynamic>? liveness;

  const AttendanceEvent({
    required this.id,
    required this.userId,
    required this.userName,
    required this.locationId,
    required this.locationCode,
    required this.type,
    required this.occurredAt,
    required this.source,
    required this.status,
    required this.flags,
    required this.hasSelfie,
    required this.selfiePurged,
    this.distanceM,
    this.accuracyM,
    this.latitude,
    this.longitude,
    this.qrOk,
    required this.riskScore,
    this.deviceLabel,
    this.note,
    this.createdBy,
    this.createdByName,
    this.reviewedByName,
    this.reviewNote,
    this.voidedByName,
    this.voidReason,
    this.liveness,
  });

  bool get isIn => type == 'in';
  bool get counts => status == 'accepted' || status == 'flagged';
  List<AttendanceFlag> get hardFlags => flags.where((f) => f.hard).toList();

  String get statusLabel => switch (status) {
        'accepted' => 'Diterima',
        'flagged' => 'Perlu dicek',
        'rejected' => 'Ditolak',
        'void' => 'Dibatalkan',
        _ => status,
      };

  String get sourceLabel => switch (source) {
        'phone' => 'HP pribadi',
        'kiosk' => 'Kios toko',
        'manual' => 'Manual',
        _ => source,
      };

  factory AttendanceEvent.fromJson(Map<String, dynamic> json) => AttendanceEvent(
        id: json['id'].toString(),
        userId: parseInt(json['user_id']),
        userName: json['user_name']?.toString() ?? '',
        locationId: parseInt(json['location_id']),
        locationCode: json['location_code']?.toString() ?? '',
        type: json['type'].toString(),
        occurredAt: parseDate(json['occurred_at'])!.toLocal(),
        source: json['source']?.toString() ?? 'phone',
        status: json['status'].toString(),
        flags: parseList(json['flags'], AttendanceFlag.fromJson),
        hasSelfie: json['has_selfie'] == true,
        selfiePurged: json['selfie_purged_at'] != null,
        distanceM: parseNullableInt(json['distance_m']),
        accuracyM: parseNullableDouble(json['accuracy_m']),
        latitude: parseNullableDouble(json['latitude']),
        longitude: parseNullableDouble(json['longitude']),
        qrOk: json['qr_ok'] is bool ? json['qr_ok'] as bool : null,
        riskScore: parseInt(json['risk_score']),
        deviceLabel: json['device_label'] as String?,
        note: json['note'] as String?,
        createdBy: parseNullableInt(json['created_by']),
        createdByName: json['created_by_name'] as String?,
        reviewedByName: json['reviewed_by_name'] as String?,
        reviewNote: json['review_note'] as String?,
        voidedByName: json['voided_by_name'] as String?,
        voidReason: json['void_reason'] as String?,
        liveness: json['liveness'] is Map ? Map<String, dynamic>.from(json['liveness'] as Map) : null,
      );
}

class AttendanceDevice {
  final String id;
  final String kind; // personal | kiosk
  final String deviceUid;
  final String? label;
  final String? platform;
  final String status; // pending | active | revoked
  final DateTime? requestedAt;
  final int? userId;
  final String? userName;
  final String? locationCode;
  final List<String> userLocations;
  final bool isSelf;
  final String? approvedByName;
  final String? revokeReason;
  final DateTime? lastSeenAt;

  const AttendanceDevice({
    required this.id,
    required this.kind,
    required this.deviceUid,
    this.label,
    this.platform,
    required this.status,
    this.requestedAt,
    this.userId,
    this.userName,
    this.locationCode,
    this.userLocations = const [],
    this.isSelf = false,
    this.approvedByName,
    this.revokeReason,
    this.lastSeenAt,
  });

  bool get isActive => status == 'active';
  bool get isPending => status == 'pending';

  String get statusLabel => switch (status) {
        'pending' => 'Menunggu persetujuan',
        'active' => 'Aktif',
        'revoked' => 'Dicabut',
        _ => status,
      };

  factory AttendanceDevice.fromJson(Map<String, dynamic> json) => AttendanceDevice(
        id: json['id'].toString(),
        kind: json['kind']?.toString() ?? 'personal',
        deviceUid: json['device_uid']?.toString() ?? '',
        label: json['label'] as String?,
        platform: json['platform'] as String?,
        status: json['status'].toString(),
        requestedAt: parseDate(json['requested_at'])?.toLocal(),
        userId: parseNullableInt(json['user_id']),
        userName: json['user_name'] as String?,
        locationCode: json['location_code'] as String?,
        userLocations: ((json['user_locations'] as List?) ?? const []).map((e) => e.toString()).toList(),
        isSelf: json['is_self'] == true,
        approvedByName: json['approved_by_name'] as String?,
        revokeReason: json['revoke_reason'] as String?,
        lastSeenAt: parseDate(json['last_seen_at'])?.toLocal(),
      );
}

class AttendanceLocation {
  final int id;
  final String? code;
  final String name;
  final AttendanceSiteInfo? site;

  const AttendanceLocation({required this.id, this.code, required this.name, this.site});

  String get label => code != null ? '$code · $name' : name;
  bool get ready => site?.enabled == true && site?.latitude != null;

  factory AttendanceLocation.fromJson(Map<String, dynamic> json) => AttendanceLocation(
        id: parseInt(json['id']),
        code: json['code'] as String?,
        name: json['name']?.toString() ?? '',
        site: json['site'] is Map ? AttendanceSiteInfo.fromJson(Map<String, dynamic>.from(json['site'] as Map)) : null,
      );
}

/// Everything the employee's Absensi screen needs (GET /api/attendance/me).
class AttendanceMe {
  final List<AttendanceLocation> locations;
  final AttendanceDevice? device;
  final bool hasOtherActiveDevice;
  final bool hasPin;
  final bool open;
  final int? openLocationId;
  final String? openLocationCode;
  final DateTime? openSince;
  final List<AttendanceEvent> events;

  const AttendanceMe({
    required this.locations,
    this.device,
    required this.hasOtherActiveDevice,
    required this.hasPin,
    required this.open,
    this.openLocationId,
    this.openLocationCode,
    this.openSince,
    required this.events,
  });

  factory AttendanceMe.fromJson(Map<String, dynamic> json) {
    final today = Map<String, dynamic>.from((json['today'] as Map?) ?? const {});
    final last = today['last'] is Map ? Map<String, dynamic>.from(today['last'] as Map) : null;
    final open = today['open'] == true;
    return AttendanceMe(
      locations: parseList(json['locations'], AttendanceLocation.fromJson),
      device: json['device'] is Map ? AttendanceDevice.fromJson(Map<String, dynamic>.from(json['device'] as Map)) : null,
      hasOtherActiveDevice: json['has_other_active_device'] == true,
      hasPin: json['has_pin'] == true,
      open: open,
      openLocationId: open ? parseNullableInt(last?['location_id']) : null,
      openLocationCode: open ? (last?['location_code'] as String?) : null,
      openSince: open ? parseDate(last?['occurred_at'])?.toLocal() : null,
      events: parseList(json['events'], AttendanceEvent.fromJson),
    );
  }
}

class KioskStaff {
  final int id;
  final String name;
  final bool hasPin;
  final bool open;
  final bool here;
  final String? openLocationCode;

  const KioskStaff({required this.id, required this.name, required this.hasPin, required this.open, required this.here, this.openLocationCode});

  factory KioskStaff.fromJson(Map<String, dynamic> json) {
    final today = Map<String, dynamic>.from((json['today'] as Map?) ?? const {});
    final last = today['last'] is Map ? Map<String, dynamic>.from(today['last'] as Map) : null;
    return KioskStaff(
      id: parseInt(json['id']),
      name: json['name']?.toString() ?? '',
      hasPin: json['has_pin'] == true,
      open: today['open'] == true,
      here: today['here'] == true,
      openLocationCode: last?['location_code'] as String?,
    );
  }
}

class KioskInfo {
  final String deviceId;
  final String label;
  final int locationId;
  final String locationCode;
  final String locationName;
  final AttendanceSiteInfo? site;
  final List<KioskStaff> staff;

  const KioskInfo({
    required this.deviceId,
    required this.label,
    required this.locationId,
    required this.locationCode,
    required this.locationName,
    this.site,
    required this.staff,
  });

  factory KioskInfo.fromJson(Map<String, dynamic> json) {
    final device = Map<String, dynamic>.from(json['device'] as Map);
    return KioskInfo(
      deviceId: device['id'].toString(),
      label: device['label']?.toString() ?? 'Tablet toko',
      locationId: parseInt(device['location_id']),
      locationCode: device['location_code']?.toString() ?? '',
      locationName: device['location_name']?.toString() ?? '',
      site: json['site'] is Map ? AttendanceSiteInfo.fromJson(Map<String, dynamic>.from(json['site'] as Map)) : null,
      staff: parseList(json['staff'], KioskStaff.fromJson),
    );
  }
}

/// One employee's day on the board (GET /api/attendance/board).
class BoardPerson {
  final int userId;
  final String name;
  final String status; // absent | working | done
  final DateTime? firstIn;
  final DateTime? lastOut;
  final int minutes;
  final List<String> flags;
  final int pendingReview;
  final int rejected;
  final bool? hasPin;
  final List<AttendanceEvent> events;

  const BoardPerson({
    required this.userId,
    required this.name,
    required this.status,
    this.firstIn,
    this.lastOut,
    required this.minutes,
    required this.flags,
    required this.pendingReview,
    required this.rejected,
    this.hasPin,
    required this.events,
  });

  String get statusLabel => switch (status) {
        'working' => 'Sedang bekerja',
        'done' => 'Sudah pulang',
        _ => 'Belum absen',
      };

  factory BoardPerson.fromJson(Map<String, dynamic> json) => BoardPerson(
        userId: parseInt(json['user_id']),
        name: json['name']?.toString() ?? '',
        status: json['status']?.toString() ?? 'absent',
        firstIn: parseDate(json['first_in'])?.toLocal(),
        lastOut: parseDate(json['last_out'])?.toLocal(),
        minutes: parseInt(json['minutes']),
        flags: ((json['flags'] as List?) ?? const []).map((e) => e.toString()).toList(),
        pendingReview: parseInt(json['pending_review']),
        rejected: parseInt(json['rejected']),
        hasPin: json['has_pin'] is bool ? json['has_pin'] as bool : null,
        events: parseList(json['events'], AttendanceEvent.fromJson),
      );
}

/// A GPS reading sent with a clock-in.
class GpsSample {
  final double lat;
  final double lng;
  final double accuracy;
  final bool mocked;
  final int time; // epoch ms

  const GpsSample({required this.lat, required this.lng, required this.accuracy, required this.mocked, required this.time});

  Map<String, dynamic> toJson() => {'lat': lat, 'lng': lng, 'accuracy': accuracy, 'mocked': mocked, 'time': time};
}

/// What the on-device face check found. checked = it could run here (not on the web / desktop).
class LivenessResult {
  final bool checked;
  final bool passed;
  final String method;
  final Map<String, Object?> details;

  const LivenessResult({required this.checked, required this.passed, this.method = 'pose', this.details = const {}});

  Map<String, dynamic> toJson() => {'checked': checked, 'passed': passed, 'method': method, ...details};
}
