import 'dart:async';
import 'dart:convert';
import 'dart:developer' as dev;
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum DeviceConnectionType { bluetooth, wifi, usb }

enum DeviceCategory { printer, scanner }

class PairedDevice {
  final String id;
  final String name;
  final DeviceConnectionType connectionType;
  final DeviceCategory category;
  bool isConnected;

  PairedDevice({
    required this.id,
    required this.name,
    required this.connectionType,
    required this.category,
    this.isConnected = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'connectionType': connectionType.name,
        'category': category.name,
        'isConnected': isConnected,
      };

  factory PairedDevice.fromJson(Map<String, dynamic> j) => PairedDevice(
        id: j['id'],
        name: j['name'],
        connectionType: DeviceConnectionType.values.firstWhere((e) => e.name == j['connectionType']),
        category: DeviceCategory.values.firstWhere((e) => e.name == j['category']),
        isConnected: j['isConnected'] ?? false,
      );
}

class DiscoveredDevice {
  final String id;
  final String name;
  final DeviceConnectionType connectionType;
  final int? rssi;

  const DiscoveredDevice({
    required this.id,
    required this.name,
    required this.connectionType,
    this.rssi,
  });
}

class DeviceService {
  static const _prefsKey = 'paired_devices';

  // ── Persistence ────────────────────────────────────────────────────────────

  static Future<List<PairedDevice>> loadPaired() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_prefsKey) ?? [];
    return raw.map((s) => PairedDevice.fromJson(jsonDecode(s))).toList();
  }

  static Future<void> savePaired(List<PairedDevice> devices) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _prefsKey,
      devices.map((d) => jsonEncode(d.toJson())).toList(),
    );
  }

  static Future<void> addPaired(PairedDevice device) async {
    final list = await loadPaired();
    list.removeWhere((d) => d.id == device.id);
    list.add(device);
    await savePaired(list);
  }

  static Future<void> removePaired(String deviceId) async {
    final list = await loadPaired();
    list.removeWhere((d) => d.id == deviceId);
    await savePaired(list);
  }

  // ── Permissions ────────────────────────────────────────────────────────────

  /// "Nearby devices" (Android 12+). Location is not required: the manifest declares
  /// BLUETOOTH_SCAN with neverForLocation, and on Android 11 and older (where these two are
  /// granted automatically) flutter_blue_plus asks for location itself when the scan starts.
  static Future<bool> requestBluetoothPermissions() async {
    if (defaultTargetPlatform == TargetPlatform.android) {
      final statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
      ].request();
      return statuses.values.every((s) => s.isGranted);
    }
    return true;
  }

  // ── Bluetooth Scan ─────────────────────────────────────────────────────────

  /// Scans for nearby Bluetooth (BLE) devices for [duration] and returns them as they are found.
  /// The stream closes when the scan ends (timeout, Bluetooth turned off, or an error), so
  /// listeners get onDone. Cancelling the subscription stops the scan.
  ///
  /// FlutterBluePlus.startScan returns as soon as scanning starts, and its result streams never
  /// close, so the end of the scan is taken from FlutterBluePlus.isScanning instead.
  static Stream<DiscoveredDevice> scanBluetooth({
    Duration duration = const Duration(seconds: 5),
  }) {
    final controller = StreamController<DiscoveredDevice>();
    StreamSubscription<List<ScanResult>>? resultsSub;
    StreamSubscription<bool>? scanningSub;
    var finished = false;

    Future<void> finish() async {
      if (finished) return;
      finished = true;
      await resultsSub?.cancel();
      await scanningSub?.cancel();
      if (FlutterBluePlus.isScanningNow) {
        try {
          await FlutterBluePlus.stopScan();
        } catch (e) {
          dev.log('BT stopScan error: $e');
        }
      }
      if (!controller.isClosed) await controller.close();
    }

    controller.onListen = () async {
      try {
        if (!await requestBluetoothPermissions()) return await finish();
        final state = await FlutterBluePlus.adapterState.first;
        if (state != BluetoothAdapterState.on || finished) return await finish();

        resultsSub = FlutterBluePlus.onScanResults.listen((results) {
          for (final r in results) {
            if (controller.isClosed) return;
            final id = r.device.remoteId.str;
            final name = r.device.platformName.isNotEmpty
                ? r.device.platformName
                : r.advertisementData.advName.isNotEmpty
                    ? r.advertisementData.advName
                    : 'Unknown (${id.length > 8 ? id.substring(0, 8) : id})';
            controller.add(DiscoveredDevice(
              id: id,
              name: name,
              connectionType: DeviceConnectionType.bluetooth,
              rssi: r.rssi,
            ));
          }
        }, onError: (Object e) => dev.log('BT scan results error: $e'));

        await FlutterBluePlus.startScan(timeout: duration);
        if (finished) return await finish();
        // isScanning re-emits its latest value (true right after startScan) and turns false
        // when the timeout fires or the scan is stopped.
        scanningSub = FlutterBluePlus.isScanning.where((scanning) => !scanning).listen((_) => finish());
      } catch (e) {
        dev.log('BT scan error: $e');
        await finish();
      }
    };
    controller.onCancel = finish;
    return controller.stream;
  }

  /// Returns current Bluetooth adapter state stream.
  static Stream<BluetoothAdapterState> get adapterState => FlutterBluePlus.adapterState;
}
