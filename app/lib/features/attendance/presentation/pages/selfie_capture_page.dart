import 'dart:math';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/models/attendance.dart';
import '../../../../core/theme/app_theme.dart';
import '../../data/liveness_checker.dart';

class SelfieResult {
  final Uint8List bytes;
  final LivenessResult liveness;
  const SelfieResult(this.bytes, this.liveness);
}

/// Attendance selfie taken in the app (never from the gallery) with a liveness challenge: one
/// photo looking straight at the camera, then one with the head turned. A printed photo or a
/// picture on another screen can't turn its head. The straight photo is the one sent.
/// Where the face check can't run (web, desktop) the photo is sent unchecked and the server flags it.
class SelfieCapturePage extends StatefulWidget {
  final String title;
  const SelfieCapturePage({super.key, this.title = 'Selfie absensi'});

  static Future<SelfieResult?> open(BuildContext context, {String title = 'Selfie absensi'}) =>
      Navigator.of(context).push<SelfieResult>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => SelfieCapturePage(title: title)));

  @override
  State<SelfieCapturePage> createState() => _SelfieCapturePageState();
}

class _SelfieCapturePageState extends State<SelfieCapturePage> {
  static const _maxTries = 3;
  CameraController? _controller;
  String? _error;
  String? _hint;
  bool _busy = false;
  int _step = 0; // 0 = look straight, 1 = turn
  int _fails = 0;
  final String _turn = Random().nextBool() ? 'kiri' : 'kanan';
  Uint8List? _frontBytes;
  Uint8List? _lastBytes;
  FaceReading? _front;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) throw Exception('Kamera tidak ditemukan');
      final front = cameras.where((c) => c.lensDirection == CameraLensDirection.front).firstOrNull ?? cameras.first;
      final controller = CameraController(front, ResolutionPreset.medium, enableAudio: false);
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _controller = controller);
    } catch (e) {
      if (mounted) setState(() => _error = _cameraError(e));
    }
  }

  static String _cameraError(Object e) {
    final code = e is CameraException ? e.code : '';
    if (code.contains('AccessDenied') || code.contains('Restricted')) {
      return 'Izin kamera ditolak. Izinkan kamera untuk aplikasi ini di pengaturan HP, lalu coba lagi.';
    }
    if (code == 'cameraNotFound' || code == 'CameraNotFound' || e.toString().contains('tidak ditemukan')) return 'Kamera tidak ditemukan di perangkat ini.';
    return 'Kamera tidak bisa dibuka (${e is CameraException ? e.description ?? e.code : e}).';
  }

  @override
  void dispose() {
    _controller?.dispose();
    closeFaceDetector();
    super.dispose();
  }

  String get _instruction =>
      _step == 0 ? 'Hadap lurus ke kamera, wajah di dalam bingkai, mata terbuka.' : 'Sekarang tengokkan kepala ke $_turn, lalu ambil foto.';

  Future<void> _capture() async {
    final controller = _controller;
    if (controller == null || _busy) return;
    setState(() {
      _busy = true;
      _hint = null;
    });
    try {
      final file = await controller.takePicture();
      final bytes = await file.readAsBytes();
      _lastBytes = bytes;
      if (!livenessSupported) {
        // No on-device check here: send the photo; the server marks it for review.
        _finish(bytes, const LivenessResult(checked: false, passed: false, method: 'none'));
        return;
      }
      final reading = await readFace(file.path);
      if (_step == 0) {
        final eyes = reading?.eyesOpen;
        if (reading == null || reading.faces == 0) return _fail('Wajah tidak terlihat. Pastikan wajah di dalam bingkai dan cukup terang.');
        if (reading.faces > 1) return _fail('Terlihat lebih dari satu wajah. Pastikan hanya Anda di depan kamera.');
        if ((reading.yaw ?? 0).abs() > 15) return _fail('Hadapkan wajah lurus ke kamera.');
        if (eyes != null && eyes < 0.3) return _fail('Buka mata Anda.');
        setState(() {
          _frontBytes = bytes;
          _front = reading;
          _step = 1;
        });
      } else {
        final yaw = reading?.yaw ?? 0;
        final turned = reading != null && reading.faces == 1 && yaw.abs() > 18 && (yaw - (_front?.yaw ?? 0)).abs() > 15;
        if (!turned) return _fail('Tengokkan kepala lebih jauh ke $_turn (wajah tetap terlihat).');
        _finish(_frontBytes!, LivenessResult(checked: true, passed: true, details: _details(reading)));
      }
    } catch (e) {
      _fail('Gagal mengambil foto: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Map<String, Object?> _details(FaceReading? turn) => {
        'yaw_front': _front?.yaw?.toStringAsFixed(1),
        'yaw_turn': turn?.yaw?.toStringAsFixed(1),
        'eyes_open': _front?.eyesOpen?.toStringAsFixed(2),
        'turn': _turn,
        'tries': _fails + 1,
      };

  void _fail(String message) {
    setState(() {
      _fails += 1;
      _hint = message;
    });
  }

  void _finish(Uint8List bytes, LivenessResult liveness) => Navigator.of(context).pop(SelfieResult(bytes, liveness));

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        titleTextStyle: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
        title: Text(widget.title),
      ),
      body: _error != null
          ? Center(
              child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: const TextStyle(color: Colors.white), textAlign: TextAlign.center)))
          : controller == null
              ? const Center(child: CircularProgressIndicator(color: AppTheme.gold))
              : Column(children: [
                  Expanded(
                    child: Stack(alignment: Alignment.center, children: [
                      Center(child: AspectRatio(aspectRatio: 1 / controller.value.aspectRatio, child: CameraPreview(controller))),
                      IgnorePointer(
                        child: Container(
                          width: 230,
                          height: 300,
                          decoration: BoxDecoration(
                            border: Border.all(color: _step == 0 ? AppTheme.gold : AppTheme.success, width: 3),
                            borderRadius: const BorderRadius.all(Radius.elliptical(115, 150)),
                          ),
                        ),
                      ),
                    ]),
                  ),
                  Container(
                    width: double.infinity,
                    color: Colors.black,
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text('Langkah ${_step + 1} dari ${livenessSupported ? 2 : 1}', style: const TextStyle(color: Colors.white70)),
                      const SizedBox(height: 4),
                      Text(_instruction, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
                      if (_hint != null) ...[
                        const SizedBox(height: 8),
                        Text(_hint!, textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.warning)),
                      ],
                      const SizedBox(height: 16),
                      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        FloatingActionButton.large(
                          heroTag: 'selfie-capture',
                          backgroundColor: AppTheme.gold,
                          foregroundColor: Colors.black,
                          onPressed: _busy ? null : _capture,
                          child: _busy ? const CircularProgressIndicator(color: Colors.black) : const Icon(Icons.camera_alt_rounded, size: 36),
                        ),
                      ]),
                      if (_fails >= _maxTries && (_frontBytes ?? _lastBytes) != null) ...[
                        const SizedBox(height: 12),
                        TextButton(
                          onPressed: () => _finish(_frontBytes ?? _lastBytes!, LivenessResult(checked: true, passed: false, details: _details(null))),
                          child: const Text('Kirim tanpa lolos cek (akan diperiksa manajer)', style: TextStyle(color: Colors.white70)),
                        ),
                      ],
                    ]),
                  ),
                ]),
    );
  }
}
