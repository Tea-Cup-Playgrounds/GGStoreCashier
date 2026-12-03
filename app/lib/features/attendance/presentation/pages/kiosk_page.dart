import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../../../core/models/attendance.dart';
import '../../../../core/services/attendance_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../finance/presentation/widgets/finance_widgets.dart';
import '../../data/gps_sampler.dart';
import '../widgets/attendance_widgets.dart';
import 'selfie_capture_page.dart';

/// Kiosk mode for the store's tablet. It shows the store's rotating QR (employees scan it with their
/// own phone, which proves they stand in front of the tablet) and lets employees without a phone
/// clock in here with their PIN and a selfie. The tablet stays signed in as the manager who set it up.
class KioskPage extends StatefulWidget {
  const KioskPage({super.key});

  @override
  State<KioskPage> createState() => _KioskPageState();
}

class _KioskPageState extends State<KioskPage> {
  KioskInfo? _info;
  String? _error;
  String? _code;
  String? _qrError;
  int _left = 0;
  DateTime _now = DateTime.now();
  Timer? _tick;
  Timer? _refresh;
  bool _fetchingQr = false;
  bool _busy = false;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _load();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _now = DateTime.now();
        if (_left > 0) _left -= 1;
      });
      if (_left <= 3) _fetchQr();
    });
    _refresh = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!_busy) _load();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _refresh?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final info = await AttendanceService.kiosk();
      if (mounted) {
        setState(() {
          _info = info;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _fetchQr() async {
    if (_fetchingQr) return;
    _fetchingQr = true;
    try {
      final (code, expiresIn) = await AttendanceService.kioskQr();
      if (mounted) {
        setState(() {
          _code = code;
          _left = expiresIn;
          _qrError = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _qrError = e.toString();
          _left = 10; // try again shortly
        });
      }
    } finally {
      _fetchingQr = false;
    }
  }

  Future<void> _exit() async {
    final ok = await confirmAction(context,
        title: 'Keluar dari mode kios?', message: 'Tablet kembali ke aplikasi biasa dengan akun yang sedang masuk.', confirm: 'Keluar');
    if (ok && mounted) Navigator.of(context).pop();
  }

  Future<void> _clock(KioskStaff person) async {
    final info = _info;
    if (info == null || _busy) return;
    if (person.open && !person.here) {
      return _showResult(false, '${person.name} sedang absen di ${person.openLocationCode ?? 'lokasi lain'}. Absen pulang di sana.');
    }
    if (!person.hasPin) {
      return _showResult(false, '${person.name} belum punya PIN absensi. Atur PIN di aplikasi (menu Absensi) dulu, atau minta manajer mencatat absen manual.');
    }
    final type = person.here ? 'out' : 'in';
    final pin = await showDialog<String>(context: context, barrierDismissible: false, builder: (_) => _PinPad(name: person.name, type: type));
    if (pin == null || !mounted) return;

    setState(() => _busy = true);
    // The tablet's own position is only a sanity check (a kiosk moved out of the store gets flagged).
    final gps = GpsSampler.take(count: 3, timeout: const Duration(seconds: 6)).catchError((_) => const <GpsSample>[]);
    try {
      SelfieResult? selfie;
      if (info.site?.requireSelfie ?? true) {
        selfie = await SelfieCapturePage.open(context, title: 'Selfie ${person.name}');
        if (selfie == null) return;
      }
      final samples = await gps;
      final nonce = await AttendanceService.challenge(locationId: info.locationId, mode: 'kiosk');
      final (message, event) = await AttendanceService.clock(
        nonce: nonce,
        locationId: info.locationId,
        type: type,
        mode: 'kiosk',
        samples: samples,
        liveness: selfie?.liveness,
        selfie: selfie?.bytes,
        userId: person.id,
        pin: pin,
      );
      await _showResult(event.status != 'rejected', '${person.name}: $message', event: event);
    } catch (e) {
      await _showResult(false, e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
      _load();
    }
  }

  Future<void> _showResult(bool ok, String message, {AttendanceEvent? event}) async {
    if (!mounted) return;
    final color = event == null ? (ok ? AppTheme.success : AppTheme.destructive) : attendanceStatusColor(event.status);
    final close = Timer(const Duration(seconds: 5), () {
      if (mounted) Navigator.of(context, rootNavigator: true).maybePop();
    });
    await showDialog<void>(
      context: context,
      useRootNavigator: true,
      builder: (ctx) => AlertDialog(
        icon: Icon(ok ? (event?.status == 'flagged' ? Icons.pending_actions_rounded : Icons.verified_rounded) : Icons.block_rounded, color: color, size: 56),
        title: Text(message, textAlign: TextAlign.center),
        content: event == null
            ? null
            : Column(mainAxisSize: MainAxisSize.min, children: [
                Text('${event.isIn ? 'Masuk' : 'Pulang'} pukul ${hm(event.occurredAt)}', style: const TextStyle(fontSize: 18)),
                for (final f in event.flags) Text('• ${f.label}', textAlign: TextAlign.center),
              ]),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Tutup'))],
      ),
    );
    close.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exit();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF111111),
        appBar: AppBar(
          backgroundColor: const Color(0xFF111111),
          foregroundColor: Colors.white,
          automaticallyImplyLeading: false,
          titleTextStyle: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
          actionsIconTheme: const IconThemeData(color: Colors.white70),
          title: Text(info == null ? 'Kios absensi' : 'Absensi · ${info.locationCode} ${info.locationName}'),
          actions: [
            IconButton(tooltip: 'Muat ulang', onPressed: _load, icon: const Icon(Icons.refresh_rounded)),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: Colors.white70),
              onPressed: _exit,
              icon: const Icon(Icons.logout_rounded),
              label: const Text('Keluar'),
            ),
          ],
        ),
        body: info == null
            ? Center(
                child: _error == null
                    ? const CircularProgressIndicator(color: AppTheme.gold)
                    : Padding(
                        padding: const EdgeInsets.all(24), child: Text(_error!, style: const TextStyle(color: Colors.white), textAlign: TextAlign.center)),
              )
            : LayoutBuilder(builder: (context, box) {
                final wide = box.maxWidth >= 720;
                final qr = _qrPanel(info);
                final staff = _staffPanel(info);
                return Stack(children: [
                  wide
                      ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [SizedBox(width: 360, child: qr), Expanded(child: staff)])
                      : Column(children: [qr, Expanded(child: staff)]),
                  if (_busy) const ModalBarrier(color: Colors.black38, dismissible: false),
                  if (_busy) const Center(child: CircularProgressIndicator(color: AppTheme.gold)),
                ]);
              }),
      ),
    );
  }

  Widget _qrPanel(KioskInfo info) {
    final code = _code;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(DateFormat('HH.mm.ss').format(_now),
            style: const TextStyle(color: Colors.white, fontSize: 40, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
        Text(DateFormat('EEEE, d MMMM yyyy').format(_now), style: const TextStyle(color: Colors.white70)),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
          child: code == null
              ? SizedBox(width: 220, height: 220, child: Center(child: Text(_qrError ?? 'Memuat QR…', textAlign: TextAlign.center)))
              : QrImageView(data: code, version: QrVersions.auto, size: 220, backgroundColor: Colors.white),
        ),
        const SizedBox(height: 8),
        Text(
          code == null ? '' : 'Pindai dengan aplikasi di HP Anda · berganti dalam $_left detik',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white70),
        ),
        if (_qrError != null && code != null) Text(_qrError!, style: const TextStyle(color: AppTheme.warning), textAlign: TextAlign.center),
      ]),
    );
  }

  Widget _staffPanel(KioskInfo info) {
    final q = _search.trim().toLowerCase();
    final staff = info.staff.where((s) => q.isEmpty || s.name.toLowerCase().contains(q)).toList();
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFF1C1C1C), borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Tidak bawa HP? Ketuk nama Anda untuk absen dengan PIN', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 16)),
        const SizedBox(height: 8),
        if (info.staff.length > 8)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextField(
              style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(
                hintText: 'Cari nama',
                hintStyle: TextStyle(color: Colors.white38),
                prefixIcon: Icon(Icons.search_rounded, color: Colors.white54),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _search = v),
            ),
          ),
        Expanded(
          child: staff.isEmpty
              ? const Center(child: Text('Tidak ada karyawan', style: TextStyle(color: Colors.white54)))
              : GridView.builder(
                  gridDelegate:
                      const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 220, mainAxisExtent: 92, crossAxisSpacing: 8, mainAxisSpacing: 8),
                  itemCount: staff.length,
                  itemBuilder: (context, i) {
                    final s = staff[i];
                    final color = s.here
                        ? AppTheme.success
                        : s.open
                            ? AppTheme.warning
                            : Colors.white24;
                    return Material(
                      color: const Color(0xFF262626),
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: _busy ? null : () => _clock(s),
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: color, width: 1.5)),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                            Text(s.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 16)),
                            const SizedBox(height: 4),
                            Text(
                              s.here
                                  ? 'Sedang bekerja · ketuk untuk pulang'
                                  : s.open
                                      ? 'Absen di ${s.openLocationCode ?? 'lokasi lain'}'
                                      : 'Ketuk untuk absen masuk',
                              maxLines: 2,
                              style: TextStyle(color: s.here ? AppTheme.success : Colors.white60, fontSize: 12),
                            ),
                            if (!s.hasPin) const Text('Belum punya PIN', style: TextStyle(color: AppTheme.warning, fontSize: 12)),
                          ]),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}

/// Six-digit PIN pad. Returns the PIN, or null when cancelled.
class _PinPad extends StatefulWidget {
  final String name;
  final String type;
  const _PinPad({required this.name, required this.type});

  @override
  State<_PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<_PinPad> {
  String _pin = '';

  void _press(String key) {
    setState(() {
      if (key == '⌫') {
        if (_pin.isNotEmpty) _pin = _pin.substring(0, _pin.length - 1);
      } else if (_pin.length < 6) {
        _pin += key;
      }
    });
    if (_pin.length == 6) Navigator.pop(context, _pin);
  }

  @override
  Widget build(BuildContext context) {
    const keys = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '', '0', '⌫'];
    return AlertDialog(
      title: Text('${widget.type == 'in' ? 'Absen masuk' : 'Absen pulang'} · ${widget.name}', textAlign: TextAlign.center),
      content: SizedBox(
        width: 280,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Masukkan PIN absensi Anda'),
          const SizedBox(height: 12),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < 6; i++)
              Container(
                width: 16,
                height: 16,
                margin: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < _pin.length ? AppTheme.gold : Colors.transparent,
                  border: Border.all(color: AppTheme.gold, width: 2),
                ),
              ),
          ]),
          const SizedBox(height: 16),
          GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 1.6,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              for (final k in keys)
                k.isEmpty
                    ? const SizedBox.shrink()
                    : OutlinedButton(
                        onPressed: () => _press(k),
                        child: Text(k, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                      ),
            ],
          ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal'))],
    );
  }
}
