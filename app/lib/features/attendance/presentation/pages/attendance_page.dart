import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/models/access.dart';
import '../../../../core/models/attendance.dart';
import '../../../../core/provider/access_provider.dart';
import '../../../../core/provider/auth_provider.dart';
import '../../../../core/services/attendance_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/utils/snackbar_service.dart';
import '../../../../shared/widgets/menu_list.dart';
import '../../../finance/presentation/widgets/finance_widgets.dart';
import '../../../warehouse/presentation/widgets/status_badge.dart';
import '../widgets/attendance_widgets.dart';
import 'attendance_manage_pages.dart';
import 'clock_flow_page.dart';
import 'kiosk_page.dart';

/// Whether the user has anything to do with attendance (clocking in or managing it).
bool canUseAttendance(UserAccess access) => access.can('attendance.clock') || access.can('attendance.view_location') || access.can('attendance.manage');

/// Absensi: clock in / out from this phone, today's record, the kiosk PIN, and for managers the
/// board, the review queue, devices and the kiosk.
class AttendancePage extends ConsumerStatefulWidget {
  const AttendancePage({super.key});

  @override
  ConsumerState<AttendancePage> createState() => _AttendancePageState();
}

class _AttendancePageState extends ConsumerState<AttendancePage> {
  AttendanceMe? _me;
  KioskInfo? _kiosk;
  bool _loading = true;
  String? _error;
  int? _locationId;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final access = ref.read(currentAccessProvider);
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final me = access.can('attendance.clock') ? await AttendanceService.me() : null;
      KioskInfo? kiosk;
      try {
        kiosk = await AttendanceService.kiosk();
      } catch (_) {
        kiosk = null; // not a kiosk tablet
      }
      if (!mounted) return;
      setState(() {
        _me = me;
        _kiosk = kiosk;
        final ready = me?.locations.where((l) => l.ready).toList() ?? const [];
        if (me?.open == true) {
          _locationId = me!.openLocationId;
        } else if (_locationId == null || !ready.any((l) => l.id == _locationId)) {
          _locationId = ready.isEmpty ? null : ready.first.id;
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _register() async {
    setState(() => _busy = true);
    try {
      final name = ref.read(authProvider).user?.name ?? 'Karyawan';
      final (_, message) = await AttendanceService.registerDevice(label: 'HP $name');
      SnackBarService.success(message);
      await _load();
    } catch (e) {
      SnackBarService.error(e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clock(AttendanceLocation location, String type) async {
    final done = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => ClockFlowPage(location: location, type: type)));
    if (done == true || mounted) _load();
  }

  Future<void> _setPin() async {
    final saved = await showDialog<bool>(context: context, builder: (_) => const _PinDialog());
    if (saved == true) _load();
  }

  Future<void> _makeKiosk() async {
    final access = ref.read(currentAccessProvider);
    final scope = scopeFor(access, const ['attendance.manage']);
    final locations = (ref.read(financeLocationsProvider).valueOrNull ?? const []).where((l) => scope == null || scope.contains(l.id)).toList();
    if (locations.isEmpty) return SnackBarService.error('Tidak ada lokasi yang Anda kelola');
    final picked = await showModalBottomSheet<int>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => ListView(shrinkWrap: true, children: [
        const ListTile(title: Text('Jadikan tablet ini kios absensi untuk:', style: TextStyle(fontWeight: FontWeight.w700))),
        for (final l in locations) ListTile(leading: const Icon(Icons.storefront_outlined), title: Text(l.label), onTap: () => Navigator.pop(ctx, l.id)),
      ]),
    );
    if (picked == null) return;
    try {
      await AttendanceService.registerKiosk(locationId: picked, label: 'Tablet toko');
      SnackBarService.success('Tablet ini sekarang kios absensi');
      await _load();
    } catch (e) {
      SnackBarService.error(e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final access = ref.watch(currentAccessProvider);
    ref.watch(financeLocationsProvider);
    final canView = access.can('attendance.view_location') || access.can('attendance.manage');
    final canManage = access.can('attendance.manage');
    final me = _me;

    return Scaffold(
      backgroundColor: cs.surfaceContainerLow,
      appBar: AppBar(
        title: const Text('Absensi', style: TextStyle(fontWeight: FontWeight.w600)),
        backgroundColor: cs.surface,
        elevation: 0,
        actions: [IconButton(tooltip: 'Muat ulang', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded))],
      ),
      body: AsyncBody(
        loading: _loading,
        error: _error,
        onRetry: _load,
        builder: () => RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              if (me != null) ..._employee(context, me),
              if (canView || _kiosk != null || canManage) ...[
                const MenuGroupLabel('Manajer'),
                if (canView)
                  MenuTile(
                    icon: Icons.groups_outlined,
                    title: 'Kehadiran hari ini',
                    subtitle: 'Siapa yang sudah absen, jam masuk dan pulang',
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AttendanceBoardPage())),
                  ),
                if (canView)
                  MenuTile(
                    icon: Icons.gpp_maybe_outlined,
                    title: 'Perlu dicek',
                    subtitle: 'Absen mencurigakan dan yang ditolak otomatis',
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AttendanceReviewPage())),
                  ),
                if (canManage)
                  MenuTile(
                    icon: Icons.phonelink_lock_outlined,
                    title: 'Perangkat',
                    subtitle: 'Setujui HP karyawan, cabut perangkat',
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AttendanceDevicesPage())),
                  ),
                if (_kiosk != null)
                  MenuTile(
                    icon: Icons.tablet_android_outlined,
                    title: 'Buka mode kios',
                    subtitle: 'Tablet ini kios absensi ${_kiosk!.locationCode}: QR untuk HP karyawan dan absen dengan PIN',
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const KioskPage())).then((_) => _load()),
                  )
                else if (canManage)
                  MenuTile(
                    icon: Icons.tablet_android_outlined,
                    title: 'Jadikan tablet ini kios',
                    subtitle: 'Untuk tablet di toko: menampilkan QR absen dan absen dengan PIN',
                    onTap: _makeKiosk,
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _employee(BuildContext context, AttendanceMe me) {
    final cs = Theme.of(context).colorScheme;
    final ready = me.locations.where((l) => l.ready).toList();
    final location = ready.where((l) => l.id == _locationId).firstOrNull;
    final device = me.device;
    final deviceOk = device?.isActive == true;
    final type = me.open ? 'out' : 'in';
    final wrongPlace = me.open && location != null && me.openLocationId != location.id;
    final kiosk = _kiosk; // this device is the store's kiosk, not anyone's own phone

    return [
      SectionCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            me.open
                ? 'Sedang bekerja di ${me.openLocationCode} sejak ${hm(me.openSince)}'
                : (me.events.any((e) => e.counts) ? 'Sudah absen pulang hari ini' : 'Belum absen masuk hari ini'),
            style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          if (ready.isEmpty)
            Text('Absensi belum diaktifkan di lokasi Anda. Hubungi owner.', style: TextStyle(color: cs.onSurfaceVariant))
          else if (kiosk != null)
            Text(
                'Perangkat ini adalah kios absensi ${kiosk.locationCode}, bukan HP pribadi. Untuk absen di sini, buka mode kios lalu ketuk nama Anda dan masukkan PIN.',
                style: TextStyle(color: cs.onSurfaceVariant))
          else ...[
            if (ready.length > 1 && !me.open) ...[
              Wrap(spacing: 8, children: [
                for (final l in ready)
                  ChoiceChip(
                    label: Text(l.code ?? l.name),
                    selected: l.id == _locationId,
                    selectedColor: AppTheme.gold.withValues(alpha: 0.15),
                    onSelected: (_) => setState(() => _locationId = l.id),
                  ),
              ]),
              const SizedBox(height: 12),
            ],
            if (wrongPlace) Text('Absen masuk Anda di ${me.openLocationCode}; absen pulang di sana.', style: const TextStyle(color: AppTheme.warning)),
            SizedBox(
              height: 56,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: me.open ? AppTheme.destructive : AppTheme.gold,
                  foregroundColor: me.open ? Colors.white : Colors.black,
                ),
                onPressed: !deviceOk || location == null || wrongPlace ? null : () => _clock(location, type),
                icon: Icon(me.open ? Icons.logout_rounded : Icons.login_rounded),
                label: Text(me.open ? 'Absen Pulang' : 'Absen Masuk', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            ),
            if (location != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  [
                    location.label,
                    if (location.site!.requireQr) 'pindai QR di tablet toko',
                    if (location.site!.requireSelfie) 'selfie',
                    'radius ${location.site!.radiusM} m',
                  ].join(' · '),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
          ],
        ]),
      ),
      if (kiosk == null)
        SectionCard(
          title: 'HP ini',
          trailing: device == null
              ? null
              : StatusBadge(device.statusLabel,
                  color: device.isActive
                      ? AppTheme.success
                      : device.isPending
                          ? AppTheme.warning
                          : Colors.grey),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(switch (device?.status) {
              null => 'HP ini belum terdaftar untuk absen. Satu karyawan hanya boleh memakai satu HP, dan manajer harus menyetujuinya.',
              'pending' => 'Menunggu persetujuan manajer. Minta manajer menyetujuinya (sebaiknya di depan Anda).',
              'revoked' => 'HP ini dicabut${device!.revokeReason != null ? ': ${device.revokeReason}' : ''}.',
              _ => 'HP ini dapat dipakai untuk absen.',
            }),
            if (me.hasOtherActiveDevice && !deviceOk)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child:
                    Text('HP lain Anda masih aktif; setelah HP ini disetujui, HP lama tidak bisa dipakai lagi.', style: TextStyle(color: cs.onSurfaceVariant)),
              ),
            if (device == null || device.status == 'revoked') ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(onPressed: _busy ? null : _register, icon: const Icon(Icons.app_registration_rounded), label: const Text('Daftarkan HP ini')),
            ],
            // Owners have nobody to approve their phone: registering again approves it (server side).
            if (device?.isPending == true && ref.watch(currentAccessProvider).isOwner) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(onPressed: _busy ? null : _register, icon: const Icon(Icons.verified_outlined), label: const Text('Aktifkan HP ini')),
            ],
          ]),
        ),
      MenuTile(
        icon: Icons.pin_outlined,
        title: 'PIN absensi kios',
        subtitle: me.hasPin ? 'Sudah diatur · ketuk untuk mengganti' : 'Belum diatur · dipakai untuk absen di tablet toko',
        statusColor: me.hasPin ? AppTheme.success : AppTheme.warning,
        onTap: _setPin,
      ),
      if (me.events.isNotEmpty) ...[
        const MenuGroupLabel('Hari ini'),
        for (final e in me.events) AttendanceEventTile(event: e, onTap: () => AttendanceEventSheet.show(context, e)),
      ],
    ];
  }
}

/// Sets the employee's 6-digit kiosk PIN (current password required).
class _PinDialog extends StatefulWidget {
  const _PinDialog();

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _password = TextEditingController();
  final _pin = TextEditingController();
  final _again = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _pin.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_pin.text.length != 6) return setState(() => _error = 'PIN harus 6 angka');
    if (_pin.text != _again.text) return setState(() => _error = 'PIN tidak sama');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      SnackBarService.success(await AttendanceService.setPin(password: _password.text, pin: _pin.text));
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    InputDecoration deco(String label) => InputDecoration(labelText: label, border: const OutlineInputBorder(), counterText: '');
    final digits = [FilteringTextInputFormatter.digitsOnly];
    return AlertDialog(
      title: const Text('PIN absensi kios'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Dipakai untuk absen di tablet toko. Jangan beri tahu siapa pun: absen dengan PIN orang lain tercatat atas nama Anda.'),
          const SizedBox(height: 12),
          TextField(controller: _password, obscureText: true, decoration: deco('Kata sandi akun')),
          const SizedBox(height: 10),
          TextField(
              controller: _pin,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              inputFormatters: digits,
              decoration: deco('PIN baru (6 angka)')),
          const SizedBox(height: 10),
          TextField(
              controller: _again, obscureText: true, keyboardType: TextInputType.number, maxLength: 6, inputFormatters: digits, decoration: deco('Ulangi PIN')),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: AppTheme.destructive))),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')),
        FilledButton(onPressed: _saving ? null : _save, child: const Text('Simpan')),
      ],
    );
  }
}
