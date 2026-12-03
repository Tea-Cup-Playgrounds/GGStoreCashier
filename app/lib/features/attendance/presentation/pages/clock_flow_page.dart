import 'package:material_ui/material_ui.dart';

import '../../../../core/models/attendance.dart';
import '../../../../core/services/attendance_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/barcode_scanner_page.dart';
import '../../data/gps_sampler.dart';
import '../widgets/attendance_widgets.dart';
import 'selfie_capture_page.dart';

enum _StepState { waiting, running, done, failed }

/// Clock-in / clock-out from the employee's own (approved) phone. The order keeps every proof
/// fresh: the selfie first (it can take a while), then the GPS fixes, then the store's QR (valid for
/// about a minute), then a one-time challenge, and the request goes out at once. The server decides.
class ClockFlowPage extends StatefulWidget {
  final AttendanceLocation location;
  final String type; // in | out
  const ClockFlowPage({super.key, required this.location, required this.type});

  @override
  State<ClockFlowPage> createState() => _ClockFlowPageState();
}

class _ClockFlowPageState extends State<ClockFlowPage> {
  late final List<(String, String)> _steps = [
    if (widget.location.site?.requireSelfie ?? true) ('selfie', 'Selfie dan cek wajah'),
    ('gps', 'Mengambil lokasi GPS'),
    if (widget.location.site?.requireQr ?? true) ('qr', 'Memindai QR di tablet toko'),
    ('send', 'Mengirim ke server'),
  ];
  final Map<String, _StepState> _state = {};
  final Map<String, String> _detail = {};
  String? _error;
  String? _message;
  AttendanceEvent? _result;

  SelfieResult? _selfie;
  List<GpsSample>? _samples;
  String? _qr;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  void _set(String key, _StepState state, [String? detail]) {
    if (!mounted) return;
    setState(() {
      _state[key] = state;
      if (detail != null) _detail[key] = detail;
    });
  }

  Future<void> _run() async {
    setState(() => _error = null);
    for (final (key, _) in _steps) {
      if (_state[key] == _StepState.done && key != 'send') continue;
      _set(key, _StepState.running);
      try {
        switch (key) {
          case 'selfie':
            final selfie = await SelfieCapturePage.open(context);
            if (selfie == null) throw Exception('Selfie dibatalkan');
            _selfie = selfie;
            _set(
                key,
                _StepState.done,
                selfie.liveness.passed
                    ? 'Wajah terverifikasi'
                    : selfie.liveness.checked
                        ? 'Cek wajah tidak lolos'
                        : 'Foto diambil');
          case 'gps':
            final samples = await GpsSampler.take();
            _samples = samples;
            final best = samples.map((s) => s.accuracy).reduce((a, b) => a < b ? a : b);
            _set(key, _StepState.done, '${samples.length} titik, akurasi ± ${best.round()} m');
          case 'qr':
            if (!mounted) return;
            final code = await scanWithCamera(context, title: 'Pindai QR di tablet toko');
            if (code == null) throw Exception('QR belum dipindai');
            _qr = code;
            _set(key, _StepState.done, 'QR terbaca');
          case 'send':
            final nonce = await AttendanceService.challenge(locationId: widget.location.id, mode: 'phone');
            final (message, event) = await AttendanceService.clock(
              nonce: nonce,
              locationId: widget.location.id,
              type: widget.type,
              mode: 'phone',
              samples: _samples ?? const [],
              qrCode: _qr,
              liveness: _selfie?.liveness,
              selfie: _selfie?.bytes,
            );
            _set(key, _StepState.done);
            if (mounted) {
              setState(() {
                _message = message;
                _result = event;
              });
            }
        }
      } catch (e) {
        _set(key, _StepState.failed);
        if (mounted) setState(() => _error = e is GpsException ? e.message : e.toString().replaceFirst('Exception: ', ''));
        // After a failed send, take fresh GPS fixes and a fresh QR (it is only valid for about a minute).
        if (key == 'send') {
          _state.remove('gps');
          _state.remove('qr');
        }
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final title = widget.type == 'in' ? 'Absen Masuk' : 'Absen Pulang';
    final result = _result;
    return Scaffold(
      backgroundColor: cs.surfaceContainerLow,
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(widget.location.label, style: Theme.of(context).textTheme.bodySmall),
        ]),
        backgroundColor: cs.surface,
        elevation: 0,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (result == null) ...[
            for (final (key, label) in _steps)
              ListTile(
                leading: switch (_state[key] ?? _StepState.waiting) {
                  _StepState.waiting => Icon(Icons.radio_button_unchecked, color: cs.onSurfaceVariant),
                  _StepState.running => const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5, color: AppTheme.gold)),
                  _StepState.done => const Icon(Icons.check_circle_rounded, color: AppTheme.success),
                  _StepState.failed => const Icon(Icons.error_rounded, color: AppTheme.destructive),
                },
                title: Text(label),
                subtitle: _detail[key] == null ? null : Text(_detail[key]!),
              ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: AppTheme.destructive.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(12)),
                child: Text(_error!, style: const TextStyle(color: AppTheme.destructive)),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(onPressed: _run, icon: const Icon(Icons.refresh_rounded), label: const Text('Coba lagi')),
            ],
            const SizedBox(height: 16),
            Text(
              'Waktu absen dicatat oleh server, bukan jam HP. Lokasi palsu (fake GPS), lokasi di luar toko, atau QR yang tidak valid membuat absen ditolak.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ] else ...[
            const SizedBox(height: 24),
            Icon(
              result.status == 'accepted'
                  ? Icons.verified_rounded
                  : result.status == 'flagged'
                      ? Icons.pending_actions_rounded
                      : Icons.block_rounded,
              size: 72,
              color: attendanceStatusColor(result.status),
            ),
            const SizedBox(height: 12),
            Text(_message ?? '', textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text('${hm(result.occurredAt)} · ${result.locationCode}', textAlign: TextAlign.center),
            if (result.flags.isNotEmpty) ...[
              const SizedBox(height: 16),
              for (final f in result.flags)
                ListTile(
                  dense: true,
                  leading: Icon(f.hard ? Icons.block_rounded : Icons.flag_rounded, color: f.hard ? AppTheme.destructive : AppTheme.warning),
                  title: Text(f.label),
                ),
            ],
            if (result.status == 'flagged')
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Absen sudah tercatat; manajer akan memeriksanya.', textAlign: TextAlign.center),
              ),
            const SizedBox(height: 24),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppTheme.gold, foregroundColor: Colors.black),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Selesai'),
            ),
          ],
        ],
      ),
    );
  }
}
