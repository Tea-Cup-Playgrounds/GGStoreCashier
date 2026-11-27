import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:gg_store_cashier/core/helper/currency_formatter.dart';
import 'package:gg_store_cashier/core/helper/rupiah_input_formatter.dart';
import 'package:gg_store_cashier/core/models/sales.dart';
import 'package:gg_store_cashier/core/services/error_handler.dart';
import 'package:gg_store_cashier/core/services/offline_queue.dart';
import 'package:gg_store_cashier/core/services/sales_service.dart';
import 'package:gg_store_cashier/core/services/sync_service.dart';
import 'package:gg_store_cashier/core/theme/app_theme.dart';
import 'package:gg_store_cashier/shared/utils/snackbar_service.dart';
import 'package:gg_store_cashier/shared/widgets/text_input.dart';

String _rupiahText(double value) => RupiahInputFormatter()
    .formatEditUpdate(TextEditingValue.empty, TextEditingValue(text: value.round().toString()))
    .text;

/// The cashier's shift, in one of three states:
///   none     → open a shift (opening cash prefilled from the branch setting)
///   open     → totals; count the drawer and request the close
///   closing  → waits for its automatic close at 00:00; the close can be cancelled until then
/// Pops with (changed, session): the active session afterwards, or null once closed for good.
class ShiftSheet extends StatefulWidget {
  final int locationId;
  final CashSession? session;
  final ShiftSettings settings;

  const ShiftSheet({super.key, required this.locationId, this.session, this.settings = const ShiftSettings()});

  /// Returns (changed, session): changed is false when the sheet was dismissed.
  static Future<(bool, CashSession?)> show(BuildContext context,
      {required int locationId, CashSession? session, ShiftSettings settings = const ShiftSettings()}) async {
    final result = await showModalBottomSheet<(bool, CashSession?)>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ShiftSheet(locationId: locationId, session: session, settings: settings),
    );
    return result ?? (false, session);
  }

  @override
  State<ShiftSheet> createState() => _ShiftSheetState();
}

class _ShiftSheetState extends State<ShiftSheet> {
  final _cash = TextEditingController();
  final _note = TextEditingController();
  CashSession? _session;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _session = widget.session;
    if (_session == null && widget.settings.openingCash > 0) _cash.text = _rupiahText(widget.settings.openingCash);
    if (_session != null) _refresh();
  }

  @override
  void dispose() {
    _cash.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final s = await SalesService.getShift(_session!.id);
      if (mounted) setState(() => _session = s);
    } catch (e) {
      SnackBarService.error(ErrorHandler.describe(e));
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      SnackBarService.error(ErrorHandler.describe(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open() => _run(() async {
        final s = await SalesService.openShift(
          locationId: widget.locationId,
          openingCash: RupiahInputFormatter.parseRupiahAsDouble(_cash.text) ?? 0,
        );
        SnackBarService.success('Shift dibuka');
        if (mounted) Navigator.pop(context, (true, s));
      });

  /// Sales of this shift still on the device aren't in the server's expected cash yet; try to
  /// send them first. Returns false (and says why) when some are left.
  Future<bool> _syncShiftSales() async {
    if (OfflineQueue.unsyncedForShift(_session!.id) == 0) return true;
    await SyncService.syncAll();
    final left = OfflineQueue.unsyncedForShift(_session!.id);
    if (left == 0) return true;
    SnackBarService.error('Masih ada $left transaksi shift ini yang belum terkirim. '
        'Kirim dulu lewat menu Sinkronisasi sebelum menutup shift.');
    return false;
  }

  Future<void> _close({required bool immediate}) async {
    final counted = _session!.isClosing
        ? _session!.countedCash
        : RupiahInputFormatter.parseRupiahAsDouble(_cash.text);
    if (counted == null) {
      SnackBarService.error('Isi jumlah uang tunai di laci');
      return;
    }
    if (immediate && !await _confirmImmediate()) return;
    await _run(() async {
      if (!await _syncShiftSales()) return;
      final (s, message) = await SalesService.closeShift(
        _session!.id,
        countedCash: counted,
        note: _session!.isClosing ? null : _note.text.trim(),
        immediate: immediate,
      );
      if (s.isClosing) {
        SnackBarService.show(message, duration: const Duration(seconds: 4));
        if (mounted) Navigator.pop(context, (true, s));
        return;
      }
      if ((s.difference ?? 0) == 0) {
        SnackBarService.success(message);
      } else {
        SnackBarService.show(message, backgroundColor: AppTheme.warning, duration: const Duration(seconds: 4));
      }
      if (mounted) Navigator.pop(context, (true, null));
    });
  }

  Future<bool> _confirmImmediate() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tutup final sekarang?'),
        content: const Text('Shift langsung ditutup dan tidak bisa dibuka lagi. '
            'Gunakan ini hanya jika Anda akan membuka shift baru hari ini.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Tutup final')),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _cancelClose() => _run(() async {
        final s = await SalesService.cancelCloseShift(_session!.id);
        SnackBarService.success('Penutupan dibatalkan, shift dilanjutkan');
        if (mounted) Navigator.pop(context, (true, s));
      });

  // ── layout ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final s = _session;
    final title = s == null ? 'Buka Shift' : (s.isClosing ? 'Menunggu Tutup Otomatis' : 'Shift Berjalan');

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Center(
          child: Container(
            margin: const EdgeInsets.only(top: 10, bottom: 4),
            width: 40,
            height: 4,
            decoration: BoxDecoration(color: cs.outlineVariant, borderRadius: BorderRadius.circular(2)),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 8, 0),
          child: Row(children: [
            Expanded(child: Text(title, style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
            IconButton(tooltip: 'Tutup', icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
          ]),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (s == null) ..._openBody(text) else if (s.isClosing) ..._closingBody(s, cs, text) else ..._runningBody(s, cs, text),
            ]),
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          decoration: BoxDecoration(
            color: cs.surface,
            border: Border(top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6))),
          ),
          child: SafeArea(top: false, child: _actions(s, cs, text)),
        ),
      ]),
    );
  }

  List<Widget> _openBody(TextTheme text) => [
        Text('Shift bersifat opsional. Dengan shift, kas di laci dicocokkan saat tutup.',
            style: text.bodyMedium?.copyWith(color: context.mutedText)),
        if (widget.settings.autoOpen) ...[
          const SizedBox(height: 12),
          _infoBanner(Icons.schedule_rounded,
              'Cabang ini membuka shift otomatis setiap hari pukul ${widget.settings.autoOpenTime}.', tone: _Tone.info),
        ],
        const SizedBox(height: 16),
        TextInput(
          label: 'Modal awal (uang di laci)',
          hintText: 'Rp0',
          controller: _cash,
          keyboardType: TextInputType.number,
          inputFormatters: [RupiahInputFormatter()],
          prefixIcon: Icons.point_of_sale_outlined,
        ),
      ];

  List<Widget> _runningBody(CashSession s, ColorScheme cs, TextTheme text) => [
        _openedLine(s, text),
        const SizedBox(height: 12),
        _totals(s, cs, text),
        const SizedBox(height: 16),
        TextInput(
          label: 'Uang tunai dihitung *',
          hintText: 'Rp0',
          controller: _cash,
          keyboardType: TextInputType.number,
          inputFormatters: [RupiahInputFormatter()],
          prefixIcon: Icons.payments_outlined,
        ),
        const SizedBox(height: 8),
        TextInput(label: 'Catatan', controller: _note, prefixIcon: Icons.notes),
        const SizedBox(height: 12),
        _infoBanner(Icons.nightlight_round,
            'Shift ditutup final otomatis pukul 00:00. Sampai saat itu penutupan masih bisa dibatalkan.',
            tone: _Tone.info),
      ];

  List<Widget> _closingBody(CashSession s, ColorScheme cs, TextTheme text) {
    final at = s.closeRequestedAt == null ? '' : ' pukul ${DateFormat('HH:mm').format(s.closeRequestedAt!.toLocal())}';
    final diff = s.pendingDifference ?? 0;
    return [
      _infoBanner(Icons.hourglass_top_rounded,
          'Ditutup$at, final otomatis pukul 00:00. Penjualan dijeda — batalkan penutupan untuk lanjut berjualan.',
          tone: _Tone.warning),
      const SizedBox(height: 12),
      _openedLine(s, text),
      const SizedBox(height: 12),
      _totals(s, cs, text),
      const SizedBox(height: 12),
      _row(text, 'Uang dihitung', s.countedCash ?? 0, bold: true),
      _row(text, 'Selisih', diff,
          bold: true,
          color: diff == 0 ? null : (diff > 0 ? (context.isLightMode ? const Color(0xFF15803D) : AppTheme.success) : cs.error),
          signed: true),
    ];
  }

  Widget _actions(CashSession? s, ColorScheme cs, TextTheme text) {
    if (s == null) return _primary('Buka Shift', Icons.play_arrow_rounded, _busy ? null : _open);
    if (s.isClosing) {
      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _primary('Batalkan Penutupan & Lanjut', Icons.undo_rounded, _busy ? null : _cancelClose),
        const SizedBox(height: 4),
        TextButton(
          onPressed: _busy ? null : () => _close(immediate: true),
          child: Text('Tutup final sekarang', style: TextStyle(color: cs.error)),
        ),
      ]);
    }
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _primary('Tutup Shift', Icons.lock_clock_outlined, _busy ? null : () => _close(immediate: false)),
      const SizedBox(height: 4),
      TextButton(
        onPressed: _busy ? null : () => _close(immediate: true),
        child: Text('Tutup final sekarang (untuk shift berikutnya hari ini)',
            textAlign: TextAlign.center, style: TextStyle(color: context.mutedText)),
      ),
    ]);
  }

  Widget _primary(String label, IconData icon, VoidCallback? onPressed) => SizedBox(
        height: 52,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: context.gold,
            foregroundColor: context.onGold,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            textStyle: Theme.of(context).textTheme.titleMedium?.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          onPressed: onPressed,
          icon: _busy
              ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: context.onGold))
              : Icon(icon),
          label: Text(label),
        ),
      );

  Widget _openedLine(CashSession s, TextTheme text) => Row(children: [
        Icon(Icons.access_time_rounded, size: 16, color: context.mutedText),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            s.openedAt == null ? 'Shift aktif' : 'Dibuka ${DateFormat('dd-MM-yyyy HH:mm').format(s.openedAt!.toLocal())}',
            style: text.bodyMedium?.copyWith(color: context.mutedText),
          ),
        ),
        if (s.autoOpened)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: context.gold.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
            child: Text('Otomatis', style: text.labelSmall?.copyWith(color: context.gold, fontWeight: FontWeight.w700)),
          ),
      ]);

  Widget _totals(CashSession s, ColorScheme cs, TextTheme text) => Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: context.isLightMode ? 0.55 : 0.35),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(children: [
          _row(text, 'Modal awal', s.openingCash),
          _row(text, 'Penjualan (${s.salesCount})', s.salesTotal),
          for (final m in s.byMethod) _row(text, '   ${m.name}', m.amount, muted: true),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.7)),
          ),
          _row(text, 'Kas seharusnya di laci', s.expectedCash, bold: true),
        ]),
      );

  Widget _row(TextTheme text, String label, double value, {bool bold = false, bool muted = false, Color? color, bool signed = false}) {
    final style = (bold ? text.titleSmall?.copyWith(fontSize: 15, fontWeight: FontWeight.w700) : text.bodyMedium)
        ?.copyWith(color: color ?? (muted ? context.mutedText : null));
    final amount = CurrencyFormatter.formatToRupiah(value.abs());
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Expanded(child: Text(label, style: style)),
        Text(signed && value != 0 ? '${value > 0 ? '+' : '−'}$amount' : CurrencyFormatter.formatToRupiah(value), style: style),
      ]),
    );
  }

  Widget _infoBanner(IconData icon, String message, {required _Tone tone}) {
    final light = context.isLightMode;
    final fg = switch (tone) {
      _Tone.warning => light ? const Color(0xFF92400E) : AppTheme.warning,
      _Tone.info => context.mutedText,
    };
    final bg = switch (tone) {
      _Tone.warning => AppTheme.warning.withValues(alpha: 0.12),
      _Tone.info => Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: light ? 0.55 : 0.35),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 18, color: fg),
        const SizedBox(width: 10),
        Expanded(child: Text(message, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: fg, fontWeight: FontWeight.w500))),
      ]),
    );
  }
}

enum _Tone { info, warning }
