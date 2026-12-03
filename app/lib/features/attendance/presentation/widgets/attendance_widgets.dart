import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/models/attendance.dart';
import '../../../../core/provider/access_provider.dart';
import '../../../../core/provider/auth_provider.dart';
import '../../../../core/services/attendance_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/utils/snackbar_service.dart';
import '../../../finance/presentation/widgets/finance_widgets.dart';
import '../../../warehouse/presentation/widgets/status_badge.dart';

String hm(DateTime? d) => d == null ? '—' : DateFormat('HH.mm').format(d);
String durationLabel(int minutes) => minutes <= 0 ? '—' : '${minutes ~/ 60} j ${(minutes % 60).toString().padLeft(2, '0')} m';

Color attendanceStatusColor(String status) => switch (status) {
      'accepted' || 'done' => AppTheme.success,
      'flagged' => AppTheme.warning,
      'working' => AppTheme.goldDark,
      'rejected' => AppTheme.destructive,
      _ => Colors.grey,
    };

/// A clock-in / clock-out row.
class AttendanceEventTile extends StatelessWidget {
  final AttendanceEvent event;
  final bool showName;
  final VoidCallback? onTap;
  const AttendanceEventTile({super.key, required this.event, this.showName = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final e = event;
    final reasons = e.flags.where((f) => f.code != 'manual').map((f) => f.label).join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        child: ListTile(
          onTap: onTap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: cs.outlineVariant, width: 0.8)),
          leading: CircleAvatar(
            backgroundColor: attendanceStatusColor(e.status).withValues(alpha: 0.12),
            child: Icon(e.isIn ? Icons.login_rounded : Icons.logout_rounded, color: attendanceStatusColor(e.status)),
          ),
          title: Text(
            '${showName ? '${e.userName} · ' : ''}${e.isIn ? 'Masuk' : 'Pulang'} ${hm(e.occurredAt)} · ${e.locationCode}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: Text([e.sourceLabel, if (reasons.isNotEmpty) reasons].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: StatusBadge(e.statusLabel, color: attendanceStatusColor(e.status)),
        ),
      ),
    );
  }
}

/// The private selfie of an event, loaded with the session.
class AttendanceSelfie extends StatefulWidget {
  final AttendanceEvent event;
  final double width;
  final double height;
  const AttendanceSelfie({super.key, required this.event, this.width = 120, this.height = 160});

  @override
  State<AttendanceSelfie> createState() => _AttendanceSelfieState();
}

class _AttendanceSelfieState extends State<AttendanceSelfie> {
  late final Future<List<int>>? _bytes = widget.event.hasSelfie ? AttendanceService.selfie(widget.event.id) : null;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget box(String text) => Container(
          width: widget.width,
          height: widget.height,
          alignment: Alignment.center,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: cs.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
          child: Text(text, textAlign: TextAlign.center, style: Theme.of(context).textTheme.labelSmall),
        );
    if (_bytes == null) return box(widget.event.selfiePurged ? 'Foto dihapus (90 hari)' : 'Tanpa foto');
    return FutureBuilder<List<int>>(
      future: _bytes,
      builder: (context, snap) {
        if (snap.hasError) return box(snap.error.toString());
        if (!snap.hasData) return box('Memuat…');
        return ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image.memory(
            Uint8List.fromList(snap.data!),
            width: widget.width,
            height: widget.height,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => box('Foto tidak bisa ditampilkan'),
          ),
        );
      },
    );
  }
}

/// Everything recorded about one clock-in, with the manager's actions (review, void). Pops true
/// when something changed.
class AttendanceEventSheet extends ConsumerStatefulWidget {
  final AttendanceEvent event;
  const AttendanceEventSheet({super.key, required this.event});

  static Future<bool?> show(BuildContext context, AttendanceEvent event) => showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.75,
          maxChildSize: 0.95,
          builder: (_, controller) => PrimaryScrollController(controller: controller, child: AttendanceEventSheet(event: event)),
        ),
      );

  @override
  ConsumerState<AttendanceEventSheet> createState() => _AttendanceEventSheetState();
}

class _AttendanceEventSheetState extends ConsumerState<AttendanceEventSheet> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action, String message) async {
    setState(() => _busy = true);
    try {
      await action();
      SnackBarService.success(message);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      SnackBarService.error(e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final cs = Theme.of(context).colorScheme;
    final me = ref.watch(authProvider).user?.id;
    final canManage = ref.watch(currentAccessProvider).can('attendance.manage', e.locationId) && e.userId != me;
    Widget row(String label, String? value) => value == null || value.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 112, child: Text(label, style: TextStyle(color: cs.onSurfaceVariant))),
              Expanded(child: Text(value, style: const TextStyle(fontWeight: FontWeight.w600))),
            ]),
          );
    final liveness = e.liveness == null
        ? null
        : (e.liveness!['passed'] == true
            ? 'Lolos'
            : e.liveness!['checked'] == true
                ? 'Gagal'
                : 'Tidak berjalan di perangkat ini');

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Row(children: [
          Expanded(
            child: Text('${e.isIn ? 'Absen masuk' : 'Absen pulang'} · ${e.userName}',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ),
          StatusBadge(e.statusLabel, color: attendanceStatusColor(e.status)),
        ]),
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          AttendanceSelfie(event: e),
          const SizedBox(width: 12),
          Expanded(
            child: Column(children: [
              row('Waktu server', DateFormat('dd MMM yyyy HH.mm').format(e.occurredAt)),
              row('Lokasi', e.locationCode),
              row('Cara', [e.sourceLabel, if (e.deviceLabel != null) e.deviceLabel!].join(' · ')),
              if (e.distanceM != null) row('Jarak', '${e.distanceM} m dari titik toko (akurasi ${e.accuracyM?.round() ?? '-'} m)'),
              if (e.qrOk != null) row('QR toko', e.qrOk! ? 'Valid' : 'Tidak valid'),
              row('Cek wajah', liveness),
              row('Skor risiko', '${e.riskScore}'),
            ]),
          ),
        ]),
        if (e.flags.isNotEmpty) ...[
          const SizedBox(height: 12),
          SectionCard(
            title: 'Hasil pemeriksaan',
            child: Column(children: [
              for (final f in e.flags)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(children: [
                    StatusBadge(
                        f.code == 'manual'
                            ? 'Info'
                            : f.hard
                                ? 'Ditolak'
                                : 'Dicek',
                        color: f.code == 'manual'
                            ? Colors.blue
                            : f.hard
                                ? AppTheme.destructive
                                : AppTheme.warning),
                    const SizedBox(width: 8),
                    Expanded(child: Text(f.label)),
                  ]),
                ),
            ]),
          ),
        ],
        if (e.note != null) row('Catatan', e.note),
        if (e.createdByName != null && e.createdBy != e.userId) row('Dicatat oleh', e.createdByName),
        if (e.reviewedByName != null) row('Diperiksa', '${e.reviewedByName}${e.reviewNote != null ? ' — ${e.reviewNote}' : ''}'),
        if (e.voidedByName != null) row('Dibatalkan', '${e.voidedByName} — ${e.voidReason ?? ''}'),
        if (canManage && e.status == 'flagged') ...[
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: AppTheme.destructive, side: const BorderSide(color: AppTheme.destructive)),
                onPressed: _busy
                    ? null
                    : () async {
                        final note =
                            await askReason(context, title: 'Tolak absen ini?', message: 'Absen tidak dihitung. Karyawan melihat alasannya.', confirm: 'Tolak');
                        if (note != null) await _run(() => AttendanceService.review(e.id, approve: false, note: note), 'Absen ditolak');
                      },
                icon: const Icon(Icons.close_rounded),
                label: const Text('Tolak'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: AppTheme.success),
                onPressed: _busy ? null : () => _run(() => AttendanceService.review(e.id, approve: true), 'Absen disetujui'),
                icon: const Icon(Icons.check_rounded),
                label: const Text('Setujui'),
              ),
            ),
          ]),
        ],
        if (canManage && (e.status == 'accepted' || e.status == 'flagged')) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: _busy
                ? null
                : () async {
                    final reason =
                        await askReason(context, title: 'Batalkan absen ini?', message: 'Absen tetap tercatat sebagai dibatalkan beserta alasannya.');
                    if (reason != null) await _run(() => AttendanceService.voidEvent(e.id, reason), 'Absen dibatalkan');
                  },
            icon: const Icon(Icons.undo_rounded),
            label: const Text('Batalkan absen'),
          ),
        ],
      ],
    );
  }
}
