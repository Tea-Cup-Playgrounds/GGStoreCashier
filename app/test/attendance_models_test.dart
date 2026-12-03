// The attendance (absensi) models read real API responses (captured from the dev API into
// test/fixtures/attendance): the employee's screen, the kiosk, the manager's board and devices.
// The day in the fixtures: two rejected attempts (fake GPS, outside the area), one clock-in that a
// manager approved after it was flagged, and a manual clock-out.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gg_store_cashier/core/models/attendance.dart';

Map<String, dynamic> fixture(String name) =>
    jsonDecode(File('test/fixtures/attendance/$name.json').readAsStringSync()) as Map<String, dynamic>;

void main() {
  test('employee screen (GET /me)', () {
    final me = AttendanceMe.fromJson(fixture('me'));
    expect(me.locations, hasLength(1));
    final place = me.locations.single;
    expect(place.code, 'BR01');
    expect(place.ready, isTrue);
    expect(place.site!.radiusM, 100);
    expect(place.site!.requireQr, isTrue);
    expect(place.site!.latitude, closeTo(-5.1477, 1e-6));

    expect(me.device!.isActive, isTrue);
    expect(me.hasOtherActiveDevice, isFalse);
    expect(me.hasPin, isTrue);
    expect(me.open, isFalse, reason: 'clocked out manually');
    expect(me.openLocationId, isNull);

    expect(me.events, hasLength(4));
    final out = me.events.first; // newest first
    expect(out.type, 'out');
    expect(out.source, 'manual');
    expect(out.sourceLabel, 'Manual');
    expect(out.counts, isTrue);
    expect(out.note, isNotEmpty);
    expect(out.flags.single.code, 'manual');

    final approved = me.events[1];
    expect(approved.status, 'accepted');
    expect(approved.flags.single.code, 'liveness_unverified');
    expect(approved.flags.single.hard, isFalse);
    expect(approved.reviewedByName, isNotNull);
    expect(approved.qrOk, isTrue);
    expect(approved.distanceM, 0);
    expect(approved.hasSelfie, isTrue);
    expect(approved.occurredAt.isUtc, isFalse, reason: 'shown in local time');

    final rejected = me.events.where((e) => e.status == 'rejected').toList();
    expect(rejected.map((e) => e.flags.single.code), containsAll(['outside_geofence', 'mock_location']));
    expect(rejected.every((e) => !e.counts && e.hardFlags.isNotEmpty), isTrue);
    expect(rejected.first.statusLabel, 'Ditolak');
  });

  test('kiosk (GET /kiosk)', () {
    final kiosk = KioskInfo.fromJson(fixture('kiosk'));
    expect(kiosk.locationCode, 'BR01');
    expect(kiosk.site!.enabled, isTrue);
    expect(kiosk.staff.map((s) => s.name), containsAll(['Admin Cabang Satu', 'Kasir Cabang Satu']));
    final kasir = kiosk.staff.firstWhere((s) => s.name == 'Kasir Cabang Satu');
    expect(kasir.hasPin, isTrue);
    expect(kasir.open, isFalse);
    expect(kasir.here, isFalse);
  });

  test('board (GET /board)', () {
    final people = (fixture('board')['people'] as List).map((p) => BoardPerson.fromJson(Map<String, dynamic>.from(p as Map))).toList();
    final admin = people.firstWhere((p) => p.name == 'Admin Cabang Satu');
    expect(admin.status, 'absent');
    expect(admin.statusLabel, 'Belum absen');
    expect(admin.hasPin, isFalse);

    final kasir = people.firstWhere((p) => p.name == 'Kasir Cabang Satu');
    expect(kasir.status, 'done');
    expect(kasir.firstIn, isNotNull);
    expect(kasir.lastOut, isNotNull);
    expect(kasir.lastOut!.isBefore(kasir.firstIn!), isFalse);
    expect(kasir.rejected, 2);
    expect(kasir.pendingReview, 0);
    expect(kasir.flags, contains('manual'));
    expect(kasir.events, hasLength(4));
  });

  test('devices (GET /devices)', () {
    final devices = (fixture('devices')['devices'] as List).map((d) => AttendanceDevice.fromJson(Map<String, dynamic>.from(d as Map))).toList();
    final phone = devices.firstWhere((d) => d.kind == 'personal');
    expect(phone.isActive, isTrue);
    expect(phone.userName, 'Kasir Cabang Satu');
    expect(phone.userLocations, ['BR01']);
    expect(phone.approvedByName, 'Admin Cabang Satu');
    expect(phone.isSelf, isFalse);
    final kiosks = devices.where((d) => d.kind == 'kiosk').toList();
    expect(kiosks, isNotEmpty);
    expect(kiosks.every((d) => d.locationCode == 'BR01' && d.userId == null), isTrue);
  });

  test('payload pieces sent with a clock-in', () {
    const sample = GpsSample(lat: -5.1, lng: 119.4, accuracy: 8.5, mocked: false, time: 1700000000000);
    expect(sample.toJson(), {'lat': -5.1, 'lng': 119.4, 'accuracy': 8.5, 'mocked': false, 'time': 1700000000000});
    const unchecked = LivenessResult(checked: false, passed: false, method: 'none');
    expect(unchecked.toJson(), {'checked': false, 'passed': false, 'method': 'none'});
    const live = LivenessResult(checked: true, passed: true, details: {'turn': 'kiri', 'tries': 1});
    expect(live.toJson()['method'], 'pose');
    expect(live.toJson()['turn'], 'kiri');
  });
}
