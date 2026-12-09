import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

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

const _viewPermissions = ['attendance.view_location', 'attendance.manage'];

/// The first location the user may look at, for pages that need one.
int? _firstLocation(WidgetRef ref, Set<int>? scope) {
  final all = ref.read(financeLocationsProvider).valueOrNull ?? const [];
  final usable = all.where((l) => !l.isWarehouse && (scope == null || scope.contains(l.id))).toList();
  if (usable.isNotEmpty) return usable.first.id;
  return scope?.firstOrNull ?? all.firstOrNull?.id;
}

Scaffold _page(BuildContext context, {required String title, required Widget body, List<Widget>? actions, Widget? fab}) {
  final cs = Theme.of(context).colorScheme;
  return Scaffold(
    backgroundColor: cs.surfaceContainerLow,
    appBar: AppBar(title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)), backgroundColor: cs.surface, elevation: 0, actions: actions),
    floatingActionButton: fab,
    body: body,
  );
}

// ── Kehadiran hari ini ───────────────────────────────────────────────────────

/// Who has clocked in at a location on a day, with the hours and anything that needs a look.
class AttendanceBoardPage extends ConsumerStatefulWidget {
  const AttendanceBoardPage({super.key});

  @override
  ConsumerState<AttendanceBoardPage> createState() => _AttendanceBoardPageState();
}

class _AttendanceBoardPageState extends ConsumerState<AttendanceBoardPage> {
  int? _locationId;
  DateTime _day = DateTime.now();
  List<BoardPerson> _people = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await ref.read(financeLocationsProvider.future).catchError((_) => const <Never>[]);
      if (!mounted) return;
      _locationId = _firstLocation(ref, scopeFor(ref.read(currentAccessProvider), _viewPermissions));
      _load();
    });
  }

  Future<void> _load() async {
    final location = _locationId;
    if (location == null) {
      setState(() {
        _loading = false;
        _error = 'Tidak ada lokasi yang dapat Anda lihat';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final people = await AttendanceService.board(locationId: location, date: ymd(_day));
      if (mounted) setState(() => _people = people);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openPerson(BoardPerson person) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _PersonSheet(person: person, locationId: _locationId!, day: _day),
    );
    if (changed == true) _load();
  }

  Future<void> _manual() async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ManualAttendanceSheet(locationId: _locationId!, people: _people),
    );
    if (saved == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final access = ref.watch(currentAccessProvider);
    ref.watch(financeLocationsProvider);
    final scope = scopeFor(access, _viewPermissions);
    final canManage = _locationId != null && access.can('attendance.manage', _locationId);
    final today = DateUtils.isSameDay(_day, DateTime.now());
    final working = _people.where((p) => p.status == 'working').length;
    final done = _people.where((p) => p.status == 'done').length;
    final absent = _people.where((p) => p.status == 'absent').length;
    final review = _people.fold<int>(0, (s, p) => s + p.pendingReview);

    return _page(
      context,
      title: 'Kehadiran',
      actions: [IconButton(tooltip: 'Muat ulang', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded))],
      fab: canManage
          ? FloatingActionButton.extended(
              heroTag: 'attendance-manual',
              backgroundColor: AppTheme.gold,
              foregroundColor: Colors.black,
              onPressed: _manual,
              icon: const Icon(Icons.edit_calendar_outlined),
              label: const Text('Absen manual'),
            )
          : null,
      body: Column(children: [
        Container(
          color: cs.surface,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Column(children: [
            FinanceLocationChips(
              scope: scope,
              value: _locationId,
              onChanged: (id) {
                if (id == null) return;
                setState(() => _locationId = id);
                _load();
              },
            ),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              IconButton(
                tooltip: 'Hari sebelumnya',
                onPressed: () {
                  setState(() => _day = _day.subtract(const Duration(days: 1)));
                  _load();
                },
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              TextButton(
                onPressed: () async {
                  final now = DateTime.now();
                  final picked = await showDatePicker(context: context, initialDate: _day, firstDate: DateTime(2024), lastDate: now);
                  if (picked == null) return;
                  setState(() => _day = picked);
                  _load();
                },
                child: Text(today ? 'Hari ini, ${DateFormat('d MMM yyyy').format(_day)}' : DateFormat('EEEE, d MMM yyyy').format(_day)),
              ),
              IconButton(
                tooltip: 'Hari berikutnya',
                onPressed: today
                    ? null
                    : () {
                        setState(() => _day = _day.add(const Duration(days: 1)));
                        _load();
                      },
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ]),
          ]),
        ),
        Expanded(
          child: AsyncBody(
            loading: _loading,
            error: _error,
            onRetry: _load,
            builder: () => RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                children: [
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    _Count('Bekerja', working, AppTheme.goldDark),
                    _Count('Pulang', done, AppTheme.success),
                    _Count('Belum absen', absent, Colors.grey),
                    if (review > 0) _Count('Perlu dicek', review, AppTheme.warning),
                  ]),
                  const SizedBox(height: 12),
                  if (_people.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('Belum ada karyawan di lokasi ini'))),
                  for (final p in _people) _PersonTile(person: p, onTap: () => _openPerson(p)),
                ],
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class _Count extends StatelessWidget {
  final String label;
  final int value;
  final Color color;
  const _Count(this.label, this.value, this.color);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
        child: Text('$label: $value', style: TextStyle(fontWeight: FontWeight.w700, color: color)),
      );
}

class _PersonTile extends StatelessWidget {
  final BoardPerson person;
  final VoidCallback onTap;
  const _PersonTile({required this.person, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = person;
    final color = attendanceStatusColor(p.status);
    final details = [
      if (p.firstIn != null) 'Masuk ${hm(p.firstIn)}',
      if (p.lastOut != null) 'Pulang ${hm(p.lastOut)}',
      if (p.minutes > 0) durationLabel(p.minutes),
      if (p.pendingReview > 0) '${p.pendingReview} perlu dicek',
      if (p.rejected > 0) '${p.rejected} ditolak',
      if (p.flags.contains('manual')) 'manual',
      if (p.hasPin == false) 'belum punya PIN',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        child: ListTile(
          onTap: onTap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: cs.outlineVariant, width: 0.8)),
          leading: CircleAvatar(
            backgroundColor: color.withValues(alpha: 0.12),
            child: Text(p.name.isEmpty ? '?' : p.name[0].toUpperCase(), style: TextStyle(color: color, fontWeight: FontWeight.w700)),
          ),
          title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: details.isEmpty ? null : Text(details.join(' · ')),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            if (p.pendingReview > 0) const Padding(padding: EdgeInsets.only(right: 6), child: Icon(Icons.flag_rounded, color: AppTheme.warning, size: 18)),
            StatusBadge(p.statusLabel, color: color),
          ]),
        ),
      ),
    );
  }
}

/// One employee's day: every clock-in (tap to review), plus manual entry and PIN reset.
class _PersonSheet extends ConsumerStatefulWidget {
  final BoardPerson person;
  final int locationId;
  final DateTime day;
  const _PersonSheet({required this.person, required this.locationId, required this.day});

  @override
  ConsumerState<_PersonSheet> createState() => _PersonSheetState();
}

class _PersonSheetState extends ConsumerState<_PersonSheet> {
  bool _changed = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.person;
    final me = ref.watch(authProvider).user?.id;
    final canManage = ref.watch(currentAccessProvider).can('attendance.manage', widget.locationId) && p.userId != me;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Row(children: [
            Expanded(child: Text(p.name, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
            StatusBadge(p.statusLabel, color: attendanceStatusColor(p.status)),
          ]),
          const SizedBox(height: 4),
          Text([DateFormat('EEEE, d MMM yyyy').format(widget.day), if (p.minutes > 0) 'Jam kerja ${durationLabel(p.minutes)}'].join(' · ')),
          const SizedBox(height: 12),
          if (p.events.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('Belum ada absen pada hari ini')),
          for (final e in p.events)
            AttendanceEventTile(
              event: e,
              onTap: () async {
                final changed = await AttendanceEventSheet.show(context, e);
                if (changed == true && context.mounted) Navigator.pop(context, true);
              },
            ),
          if (canManage) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async {
                final saved = await showModalBottomSheet<bool>(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (_) => ManualAttendanceSheet(
                    locationId: widget.locationId,
                    people: [p],
                    initialType: p.status == 'working' ? 'out' : 'in',
                    initialDay: widget.day,
                  ),
                );
                if (saved == true && context.mounted) Navigator.pop(context, true);
              },
              icon: const Icon(Icons.edit_calendar_outlined),
              label: const Text('Catat absen manual'),
            ),
            if (p.hasPin == true)
              TextButton.icon(
                onPressed: () async {
                  final ok = await confirmAction(context,
                      title: 'Reset PIN ${p.name}?', message: 'PIN absensi kios dihapus; ${p.name} perlu membuat PIN baru di aplikasi.', confirm: 'Reset PIN');
                  if (!ok) return;
                  try {
                    SnackBarService.success(await AttendanceService.resetPin(p.userId));
                    _changed = true;
                  } catch (e) {
                    SnackBarService.error(e.toString());
                  }
                },
                icon: const Icon(Icons.pin_outlined),
                label: const Text('Reset PIN kios'),
              ),
          ],
        ],
      ),
    );
  }
}

/// Records a clock-in / clock-out for someone who couldn't (no phone, no signal). Marked as
/// manual with the manager's name and reason; at most 7 days back; never for yourself.
class ManualAttendanceSheet extends ConsumerStatefulWidget {
  final int locationId;
  final List<BoardPerson> people;
  final String initialType;
  final DateTime? initialDay;
  const ManualAttendanceSheet({super.key, required this.locationId, required this.people, this.initialType = 'in', this.initialDay});

  @override
  ConsumerState<ManualAttendanceSheet> createState() => _ManualAttendanceSheetState();
}

class _ManualAttendanceSheetState extends ConsumerState<ManualAttendanceSheet> {
  int? _userId;
  late String _type = widget.initialType;
  late DateTime _day = widget.initialDay ?? DateTime.now();
  TimeOfDay _time = TimeOfDay.now();
  final _reason = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.people.length == 1) _userId = widget.people.first.userId;
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final at = DateTime(_day.year, _day.month, _day.day, _time.hour, _time.minute);
    if (_userId == null) return setState(() => _error = 'Pilih karyawan');
    if (_reason.text.trim().isEmpty) return setState(() => _error = 'Alasan wajib diisi');
    if (at.isAfter(DateTime.now().add(const Duration(minutes: 1)))) return setState(() => _error = 'Waktu tidak boleh di masa depan');
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await AttendanceService.manual(userId: _userId!, locationId: widget.locationId, type: _type, at: at, reason: _reason.text.trim());
      SnackBarService.success('Absen manual dicatat');
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(authProvider).user?.id;
    final people = widget.people.where((p) => p.userId != me).toList();
    final now = DateTime.now();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Text('Absen manual', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text('Untuk karyawan yang tidak bisa absen sendiri. Tercatat sebagai manual atas nama Anda, paling lama 7 hari ke belakang.',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 16),
          DropdownButtonFormField<int>(
            initialValue: _userId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Karyawan', border: OutlineInputBorder(), prefixIcon: Icon(Icons.person_outline)),
            items: [for (final p in people) DropdownMenuItem(value: p.userId, child: Text(p.name))],
            onChanged: (v) => setState(() => _userId = v),
          ),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'in', label: Text('Masuk'), icon: Icon(Icons.login_rounded)),
              ButtonSegment(value: 'out', label: Text('Pulang'), icon: Icon(Icons.logout_rounded)),
            ],
            selected: {_type},
            onSelectionChanged: (s) => setState(() => _type = s.first),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  final picked = await showDatePicker(context: context, initialDate: _day, firstDate: now.subtract(const Duration(days: 7)), lastDate: now);
                  if (picked != null) setState(() => _day = picked);
                },
                icon: const Icon(Icons.event_outlined),
                label: Text(DateFormat('d MMM yyyy').format(_day)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  final picked = await showTimePicker(context: context, initialTime: _time);
                  if (picked != null) setState(() => _time = picked);
                },
                icon: const Icon(Icons.schedule_rounded),
                label: Text('${_time.hour.toString().padLeft(2, '0')}.${_time.minute.toString().padLeft(2, '0')}'),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          TextField(
            controller: _reason,
            maxLength: 500,
            decoration: const InputDecoration(labelText: 'Alasan *', hintText: 'Contoh: HP rusak, absen di depan saya', border: OutlineInputBorder()),
          ),
          if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: const TextStyle(color: AppTheme.destructive))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.gold, foregroundColor: Colors.black, minimumSize: const Size.fromHeight(48)),
            onPressed: _saving ? null : _save,
            child: const Text('Simpan absen manual'),
          ),
        ],
      ),
    );
  }
}

// ── Perlu dicek ──────────────────────────────────────────────────────────────

/// Flagged clock-ins waiting for a manager, and the ones the server rejected (attempts with
/// fake GPS, outside the store, a wrong QR) as a trail.
class AttendanceReviewPage extends ConsumerStatefulWidget {
  const AttendanceReviewPage({super.key});

  @override
  ConsumerState<AttendanceReviewPage> createState() => _AttendanceReviewPageState();
}

class _AttendanceReviewPageState extends ConsumerState<AttendanceReviewPage> {
  int? _locationId;
  String _status = 'flagged';
  List<AttendanceEvent> _events = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final from = ymd(DateTime.now().subtract(const Duration(days: 30)));
      final events = await AttendanceService.events(locationId: _locationId, status: _status, from: from);
      if (mounted) setState(() => _events = events);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final access = ref.watch(currentAccessProvider);
    ref.watch(financeLocationsProvider);
    final scope = scopeFor(access, _viewPermissions);
    return _page(
      context,
      title: 'Perlu dicek',
      actions: [IconButton(tooltip: 'Muat ulang', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded))],
      body: Column(children: [
        Container(
          color: cs.surface,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            FinanceLocationChips(
              scope: scope,
              value: _locationId,
              allLabel: 'Semua',
              onChanged: (id) {
                setState(() => _locationId = id);
                _load();
              },
            ),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'flagged', label: Text('Perlu dicek')),
                ButtonSegment(value: 'rejected', label: Text('Ditolak')),
              ],
              selected: {_status},
              onSelectionChanged: (s) {
                setState(() => _status = s.first);
                _load();
              },
            ),
          ]),
        ),
        Expanded(
          child: AsyncBody(
            loading: _loading,
            error: _error,
            onRetry: _load,
            builder: () => RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: [
                  Text(
                    _status == 'flagged'
                        ? 'Absen yang tercatat tetapi ada yang janggal (akurasi GPS rendah, jam HP berbeda, cek wajah tidak berjalan). Periksa fotonya, lalu setujui atau tolak. 30 hari terakhir.'
                        : 'Percobaan absen yang ditolak otomatis: lokasi palsu, di luar toko, tanpa lokasi, atau QR tidak valid. Tidak dihitung. 30 hari terakhir.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(height: 12),
                  if (_events.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(child: Text(_status == 'flagged' ? 'Tidak ada yang perlu dicek' : 'Tidak ada absen yang ditolak')),
                    ),
                  for (final e in _events)
                    AttendanceEventTile(
                      event: e,
                      showName: true,
                      onTap: () async {
                        final changed = await AttendanceEventSheet.show(context, e);
                        if (changed == true) _load();
                      },
                    ),
                ],
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

// ── Perangkat ────────────────────────────────────────────────────────────────

/// Employees' phones waiting for approval, active phones and kiosks, and revoked ones.
class AttendanceDevicesPage extends ConsumerStatefulWidget {
  const AttendanceDevicesPage({super.key});

  @override
  ConsumerState<AttendanceDevicesPage> createState() => _AttendanceDevicesPageState();
}

class _AttendanceDevicesPageState extends ConsumerState<AttendanceDevicesPage> {
  List<AttendanceDevice> _devices = const [];
  bool _loading = true;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final devices = await AttendanceService.devices();
      if (mounted) setState(() => _devices = devices);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _approve(AttendanceDevice d) async {
    final ok = await confirmAction(
      context,
      title: 'Setujui HP ${d.userName ?? ''}?',
      message: 'Pastikan HP ini benar milik ${d.userName ?? 'karyawan'} (sebaiknya di depan Anda). HP lain miliknya yang masih aktif akan dicabut.',
      confirm: 'Setujui',
    );
    if (!ok) return;
    await _act(() => AttendanceService.approveDevice(d.id), 'HP disetujui');
  }

  Future<void> _revoke(AttendanceDevice d) async {
    final reason = await askReason(context,
        title: 'Cabut perangkat ini?', message: 'Perangkat tidak bisa dipakai absen lagi sampai didaftarkan dan disetujui ulang.', confirm: 'Cabut');
    if (reason == null) return;
    await _act(() => AttendanceService.revokeDevice(d.id, reason), 'Perangkat dicabut');
  }

  // Owners only: removes the record, so the phone shows as not registered and can start over.
  Future<void> _delete(AttendanceDevice d) async {
    final whose = d.kind == 'kiosk' ? 'kios ${d.locationCode ?? ''}' : 'HP ${d.isSelf ? 'Anda' : d.userName ?? ''}';
    final ok = await confirmAction(
      context,
      title: 'Hapus $whose?',
      message: 'Perangkat dihapus dari daftar dan harus didaftarkan ulang dari awal. '
          'Riwayat absen tetap tersimpan. Untuk sekadar menghentikan pemakaian, gunakan Cabut.',
      confirm: 'Hapus',
    );
    if (!ok) return;
    await _act(() => AttendanceService.deleteDevice(d.id), 'Perangkat dihapus');
  }

  Future<void> _act(Future<void> Function() action, String message) async {
    setState(() => _busy = true);
    try {
      await action();
      SnackBarService.success(message);
      await _load();
    } catch (e) {
      SnackBarService.error(e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = _devices.where((d) => d.isPending).toList();
    final active = _devices.where((d) => d.isActive).toList();
    final revoked = _devices.where((d) => d.status == 'revoked').take(30).toList();
    // Owners have nobody above them: they manage their own phone and may remove records.
    final isOwner = ref.watch(currentAccessProvider).isOwner;
    Widget deleteButton(AttendanceDevice d) => TextButton(
          style: TextButton.styleFrom(foregroundColor: AppTheme.destructive),
          onPressed: _busy ? null : () => _delete(d),
          child: const Text('Hapus'),
        );
    return _page(
      context,
      title: 'Perangkat absensi',
      actions: [IconButton(tooltip: 'Muat ulang', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded))],
      body: AsyncBody(
        loading: _loading,
        error: _error,
        onRetry: _load,
        builder: () => RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              Text(
                'Satu karyawan hanya boleh punya satu HP aktif. Menyetujui HP baru mencabut HP lamanya. '
                '${isOwner ? 'Cabut menghentikan pemakaian dan menyimpan riwayatnya; Hapus membuang perangkat sepenuhnya agar didaftarkan dari awal.' : 'Anda tidak bisa menyetujui HP Anda sendiri.'}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              MenuGroupLabel('Menunggu persetujuan (${pending.length})'),
              if (pending.isEmpty) const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Tidak ada')),
              for (final d in pending)
                _DeviceCard(
                  device: d,
                  actions: [
                    if (!d.isSelf || isOwner) OutlinedButton(onPressed: _busy ? null : () => _revoke(d), child: const Text('Tolak')),
                    if (!d.isSelf || isOwner)
                      FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: AppTheme.success),
                        onPressed: _busy ? null : () => _approve(d),
                        child: const Text('Setujui'),
                      ),
                    if (d.isSelf && !isOwner) const Text('HP Anda: disetujui atasan Anda'),
                    if (isOwner) deleteButton(d),
                  ],
                ),
              MenuGroupLabel('Aktif (${active.length})'),
              if (active.isEmpty) const Padding(padding: EdgeInsets.only(bottom: 8), child: Text('Tidak ada')),
              for (final d in active)
                _DeviceCard(device: d, actions: [
                  if (!d.isSelf || d.kind == 'kiosk' || isOwner)
                    TextButton(
                      style: TextButton.styleFrom(foregroundColor: AppTheme.destructive),
                      onPressed: _busy ? null : () => _revoke(d),
                      child: const Text('Cabut'),
                    ),
                  if (isOwner) deleteButton(d),
                ]),
              if (revoked.isNotEmpty) ...[
                const MenuGroupLabel('Dicabut'),
                for (final d in revoked) _DeviceCard(device: d, actions: [if (isOwner) deleteButton(d)]),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DeviceCard extends StatelessWidget {
  final AttendanceDevice device;
  final List<Widget> actions;
  const _DeviceCard({required this.device, required this.actions});

  @override
  Widget build(BuildContext context) {
    final d = device;
    final cs = Theme.of(context).colorScheme;
    final kiosk = d.kind == 'kiosk';
    final when = DateFormat('d MMM yyyy HH.mm');
    final lines = [
      if (kiosk) 'Kios ${d.locationCode ?? ''}' else 'Lokasi: ${d.userLocations.isEmpty ? '-' : d.userLocations.join(', ')}',
      [d.label, d.platform].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
      if (d.isPending && d.requestedAt != null) 'Didaftarkan ${when.format(d.requestedAt!)}',
      if (d.isActive && d.approvedByName != null) 'Disetujui ${d.approvedByName}',
      if (d.lastSeenAt != null) 'Terakhir dipakai ${when.format(d.lastSeenAt!)}',
      if (d.revokeReason != null) 'Alasan: ${d.revokeReason}',
      'ID ${d.deviceUid.length > 8 ? d.deviceUid.substring(0, 8) : d.deviceUid}',
    ].where((s) => s.isNotEmpty).toList();
    return SectionCard(
      title: kiosk ? (d.label ?? 'Tablet kios') : (d.userName ?? 'Karyawan'),
      trailing: StatusBadge(d.statusLabel,
          color: d.isActive
              ? AppTheme.success
              : d.isPending
                  ? AppTheme.warning
                  : Colors.grey),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(kiosk ? Icons.tablet_android_outlined : Icons.smartphone_outlined, size: 18, color: cs.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(child: Text(lines.join('\n'), style: Theme.of(context).textTheme.bodySmall)),
        ]),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(alignment: WrapAlignment.end, spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
        ],
      ]),
    );
  }
}
