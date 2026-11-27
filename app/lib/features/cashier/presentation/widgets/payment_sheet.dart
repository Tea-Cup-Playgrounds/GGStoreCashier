import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:gg_store_cashier/core/helper/currency_formatter.dart';
import 'package:gg_store_cashier/core/helper/rupiah_input_formatter.dart';
import 'package:gg_store_cashier/core/models/sales.dart';
import 'package:gg_store_cashier/core/services/sales_service.dart';
import 'package:gg_store_cashier/core/theme/app_theme.dart';

/// What the cashier confirmed in [PaymentSheet].
class PaymentSheetResult {
  final List<PaymentEntry> payments;
  final CustomerChoice? customer;
  const PaymentSheetResult({required this.payments, this.customer});
}

String _rupiahText(double value) => RupiahInputFormatter()
    .formatEditUpdate(TextEditingValue.empty, TextEditingValue(text: value.round().toString()))
    .text;

class _PaymentRow {
  PaymentMethod method;
  final amount = TextEditingController();
  final reference = TextEditingController();
  _PaymentRow(this.method);

  double get value => RupiahInputFormatter.parseRupiahAsDouble(amount.text) ?? 0;

  void dispose() {
    amount.dispose();
    reference.dispose();
  }
}

/// Checkout: one or more payment methods (split payment), change from cash, and the customer
/// (required when the cart has IMEI items). Offline only cash is offered.
class PaymentSheet extends StatefulWidget {
  final double total;
  final List<PaymentMethod> methods;
  final bool requireCustomer;
  final bool offline;

  const PaymentSheet({super.key, required this.total, required this.methods, this.requireCustomer = false, this.offline = false});

  static Future<PaymentSheetResult?> show(BuildContext context,
          {required double total, required List<PaymentMethod> methods, bool requireCustomer = false, bool offline = false}) =>
      showModalBottomSheet<PaymentSheetResult>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => PaymentSheet(total: total, methods: methods, requireCustomer: requireCustomer, offline: offline),
      );

  @override
  State<PaymentSheet> createState() => _PaymentSheetState();
}

class _PaymentSheetState extends State<PaymentSheet> {
  final _rows = <_PaymentRow>[];
  final _customerSearch = TextEditingController();
  final _newName = TextEditingController();
  final _newPhone = TextEditingController();
  Timer? _debounce;
  List<Customer> _found = [];
  Customer? _customer;
  bool _newCustomer = false;
  bool _showCustomer = false;

  List<PaymentMethod> get _available => widget.offline ? widget.methods.where((m) => m.isCash).toList() : widget.methods;

  @override
  void initState() {
    super.initState();
    _showCustomer = widget.requireCustomer;
    final cash = _available.where((m) => m.isCash);
    final first = _PaymentRow(cash.isNotEmpty ? cash.first : _available.first);
    first.amount.text = _rupiahText(widget.total);
    _rows.add(first);
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.dispose();
    }
    _debounce?.cancel();
    _customerSearch.dispose();
    _newName.dispose();
    _newPhone.dispose();
    super.dispose();
  }

  double get _paid => _rows.fold(0, (s, r) => s + r.value);
  double get _nonCash => _rows.where((r) => !r.method.isCash).fold(0, (s, r) => s + r.value);
  double get _change => (_paid - widget.total).clamp(0, double.infinity).toDouble();

  String? get _problem {
    if (_paid < widget.total) return 'Kurang ${CurrencyFormatter.formatToRupiah(widget.total - _paid)}';
    if (_nonCash > widget.total) return 'Pembayaran non-tunai melebihi total';
    if (_rows.any((r) => r.method.requiresReference && r.reference.text.trim().isEmpty)) return 'Isi nomor referensi';
    if (widget.requireCustomer && _customerChoice == null) return 'Pelanggan wajib diisi untuk HP / barang ber-IMEI';
    return null;
  }

  CustomerChoice? get _customerChoice {
    if (_newCustomer) {
      final name = _newName.text.trim();
      return name.length >= 2 ? CustomerChoice.newCustomer(name: name, phone: _newPhone.text.trim()) : null;
    }
    return _customer == null ? null : CustomerChoice.existing(_customer!);
  }

  void _searchCustomers(String value) {
    _debounce?.cancel();
    if (value.trim().length < 3) {
      setState(() => _found = []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      try {
        final found = await SalesService.searchCustomers(value.trim());
        if (mounted) setState(() => _found = found);
      } catch (_) {
        if (mounted) setState(() => _found = []);
      }
    });
  }

  void _setAmount(_PaymentRow row, double amount) => setState(() => row.amount.text = _rupiahText(amount));

  /// Quick cash: exact amount and the next round notes above it.
  List<double> get _quickCash {
    final remaining = widget.total - _rows.where((r) => !r.method.isCash).fold<double>(0, (s, r) => s + r.value);
    if (remaining <= 0) return const [];
    final options = <double>{remaining};
    for (final note in [10000.0, 20000.0, 50000.0, 100000.0]) {
      options.add((remaining / note).ceil() * note);
    }
    return options.toList()..sort();
  }

  // ── layout ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final problem = _problem;
    final short = _paid < widget.total;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // Drag handle + title bar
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
            Expanded(child: Text('Pembayaran', style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
            IconButton(
              tooltip: 'Tutup',
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Navigator.pop(context),
            ),
          ]),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _totalHero(text),
              if (widget.offline) ...[const SizedBox(height: 12), _offlineBanner(text)],
              const SizedBox(height: 16),

              // ── customer ──
              if (_showCustomer) _buildCustomer(cs) else _customerRow(cs, text),
              const SizedBox(height: 20),

              // ── payments ──
              _sectionLabel(text, _rows.length > 1 ? 'Metode pembayaran (split)' : 'Metode pembayaran'),
              const SizedBox(height: 8),
              for (var i = 0; i < _rows.length; i++) _buildRow(_rows[i], i),
              if (_rows.length < _available.length)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => setState(() {
                      final unused = _available.where((m) => !_rows.any((r) => r.method.id == m.id));
                      _rows.add(_PaymentRow(unused.first));
                    }),
                    icon: const Icon(Icons.call_split_rounded, size: 18),
                    label: const Text('Bagi ke metode lain'),
                  ),
                ),
              const SizedBox(height: 12),
              _summary(cs, text, short),
            ]),
          ),
        ),

        // Sticky footer: blocking reason + pay button, always visible above the keyboard.
        Container(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          decoration: BoxDecoration(
            color: cs.surface,
            border: Border(top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6))),
          ),
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              // A shortfall is already shown in red in the summary; other blocking reasons show here.
              if (problem != null && !short)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(children: [
                    Icon(Icons.error_outline_rounded, size: 18, color: cs.error),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(problem, style: text.bodyMedium?.copyWith(color: cs.error, fontWeight: FontWeight.w600)),
                    ),
                  ]),
                ),
              SizedBox(
                height: 56,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: context.gold,
                    foregroundColor: context.onGold,
                    disabledBackgroundColor: cs.onSurface.withValues(alpha: 0.08),
                    disabledForegroundColor: cs.onSurface.withValues(alpha: 0.38),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    textStyle: text.titleMedium?.copyWith(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  onPressed: problem != null ? null : _submit,
                  icon: const Icon(Icons.check_rounded),
                  label: Text('Bayar ${CurrencyFormatter.formatToRupiah(widget.total)}'),
                ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  void _submit() => Navigator.pop(
        context,
        PaymentSheetResult(
          payments: _rows
              .where((r) => r.value > 0)
              .map((r) => PaymentEntry(method: r.method, amount: r.value, reference: r.reference.text.trim()))
              .toList(),
          customer: _customerChoice,
        ),
      );

  Widget _sectionLabel(TextTheme text, String label) => Text(
        label,
        style: text.labelLarge?.copyWith(color: context.mutedText, fontWeight: FontWeight.w600, letterSpacing: 0.2),
      );

  /// The amount due, as the largest thing on the sheet.
  Widget _totalHero(TextTheme text) {
    final light = context.isLightMode;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: light ? AppTheme.lightGoldContainer : AppTheme.gold.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.gold.withValues(alpha: light ? 0.18 : 0.25)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Total tagihan', style: text.bodyMedium?.copyWith(color: context.mutedText)),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            CurrencyFormatter.formatToRupiah(widget.total),
            style: text.displaySmall?.copyWith(fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: -0.5),
          ),
        ),
      ]),
    );
  }

  Widget _offlineBanner(TextTheme text) {
    // Dark amber text: the plain warning orange is unreadable (~2:1) on a light background.
    final fg = context.isLightMode ? const Color(0xFF92400E) : AppTheme.warning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        Icon(Icons.wifi_off_rounded, size: 18, color: fg),
        const SizedBox(width: 10),
        Expanded(
          child: Text('Sedang offline — hanya pembayaran tunai',
              style: text.bodyMedium?.copyWith(color: fg, fontWeight: FontWeight.w600)),
        ),
      ]),
    );
  }

  /// Collapsed customer entry: a clear tappable row instead of a stray link.
  Widget _customerRow(ColorScheme cs, TextTheme text) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => _showCustomer = true),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: cs.outlineVariant),
          ),
          child: Row(children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: cs.surfaceContainerHighest,
              child: Icon(Icons.person_outline_rounded, size: 20, color: context.mutedText),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Pelanggan', style: text.titleSmall?.copyWith(fontSize: 14, fontWeight: FontWeight.w600)),
                Text('Opsional — tambahkan untuk riwayat & garansi',
                    style: text.bodySmall?.copyWith(color: context.mutedText)),
              ]),
            ),
            Icon(Icons.add_rounded, color: context.gold),
          ]),
        ),
      ),
    );
  }

  Widget _buildCustomer(ColorScheme cs) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 12),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.outlineVariant)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text(widget.requireCustomer ? 'Pelanggan (wajib)' : 'Pelanggan',
                overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
          TextButton(
            onPressed: () => setState(() {
              _newCustomer = !_newCustomer;
              _customer = null;
            }),
            child: Text(_newCustomer ? 'Cari yang sudah ada' : 'Pelanggan baru'),
          ),
          if (!widget.requireCustomer)
            IconButton(
              tooltip: 'Tanpa pelanggan',
              icon: const Icon(Icons.close_rounded, size: 20),
              onPressed: () => setState(() {
                _showCustomer = false;
                _newCustomer = false;
                _customer = null;
                _found = [];
                _customerSearch.clear();
                _newName.clear();
                _newPhone.clear();
              }),
            ),
        ]),
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_newCustomer) ...[
              TextField(
                  controller: _newName,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'Nama', isDense: true)),
              const SizedBox(height: 8),
              TextField(
                controller: _newPhone,
                keyboardType: TextInputType.phone,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'No. HP', isDense: true),
              ),
            ] else if (_customer != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.person, color: context.gold),
                title: Text(_customer!.name),
                subtitle: _customer!.phone == null ? null : Text(_customer!.phone!),
                trailing: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _customer = null)),
              )
            else ...[
              TextField(
                controller: _customerSearch,
                keyboardType: TextInputType.text,
                onChanged: _searchCustomers,
                decoration: const InputDecoration(
                    hintText: 'Cari no. HP atau nama (min. 3 huruf)', prefixIcon: Icon(Icons.search), isDense: true),
              ),
              for (final c in _found.take(5))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(c.name),
                  subtitle: c.phone == null ? null : Text(c.phone!),
                  onTap: () => setState(() {
                    _customer = c;
                    _found = [];
                  }),
                ),
            ],
          ]),
        ),
      ]),
    );
  }

  static IconData _methodIcon(PaymentMethod m) => switch (m.type) {
        'cash' => Icons.payments_outlined,
        'qris' => Icons.qr_code_2_rounded,
        'ewallet' => Icons.account_balance_wallet_outlined,
        'card' => Icons.credit_card_rounded,
        'transfer' => Icons.account_balance_outlined,
        _ => Icons.payment_rounded,
      };

  Widget _buildRow(_PaymentRow row, int index) {
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final choices = _available.where((m) => m.id == row.method.id || !_rows.any((r) => r.method.id == m.id)).toList();
    final split = _rows.length > 1;

    final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (split)
        Row(children: [
          Expanded(child: Text('Pembayaran ${index + 1}', style: text.labelLarge?.copyWith(fontWeight: FontWeight.w700))),
          IconButton(
            tooltip: 'Hapus',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close_rounded, size: 20),
            onPressed: () => setState(() {
              _rows.remove(row);
              WidgetsBinding.instance.addPostFrameCallback((_) => row.dispose());
            }),
          ),
        ]),

      // One tap per method instead of a dropdown.
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final m in choices) _methodChip(m, selected: m.id == row.method.id, onTap: () => setState(() => row.method = m)),
      ]),
      const SizedBox(height: 12),
      TextField(
        controller: row.amount,
        keyboardType: TextInputType.number,
        inputFormatters: [RupiahInputFormatter()],
        onChanged: (_) => setState(() {}),
        style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
        decoration: InputDecoration(
          labelText: row.method.isCash ? 'Uang diterima' : 'Jumlah',
          suffixIcon: row.amount.text.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Kosongkan',
                  icon: const Icon(Icons.backspace_outlined, size: 20),
                  onPressed: () => setState(() => row.amount.clear()),
                ),
        ),
      ),
      if (row.method.requiresReference) ...[
        const SizedBox(height: 10),
        TextField(
          controller: row.reference,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(labelText: 'No. referensi / approval'),
        ),
      ],
      if (row.method.isCash && _quickCash.isNotEmpty) ...[
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final amount in _quickCash)
            _quickCashChip(
              amount == _quickCash.first ? 'Uang pas' : CurrencyFormatter.formatToRupiah(amount),
              selected: (row.value - amount).abs() < 0.5,
              onTap: () => _setAmount(row, amount),
            ),
        ]),
      ],
    ]);

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: split
          ? Container(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.outlineVariant)),
              child: body,
            )
          : body,
    );
  }

  Widget _methodChip(PaymentMethod m, {required bool selected, required VoidCallback onTap}) {
    final cs = Theme.of(context).colorScheme;
    final gold = context.gold;
    return Material(
      color: selected ? gold.withValues(alpha: context.isLightMode ? 0.10 : 0.16) : cs.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? gold : cs.outlineVariant, width: selected ? 1.6 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(_methodIcon(m), size: 18, color: selected ? gold : context.mutedText),
              const SizedBox(width: 8),
              Text(m.name,
                  style: TextStyle(
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? cs.onSurface : cs.onSurface.withValues(alpha: 0.8),
                  )),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _quickCashChip(String label, {required bool selected, required VoidCallback onTap}) {
    final cs = Theme.of(context).colorScheme;
    final gold = context.gold;
    return Material(
      color: selected
          ? gold.withValues(alpha: context.isLightMode ? 0.10 : 0.16)
          : cs.surfaceContainerHighest.withValues(alpha: 0.6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: selected ? gold : Colors.transparent, width: 1.4),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40, minWidth: 72),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Center(
              widthFactor: 1,
              child: Text(label, style: TextStyle(fontWeight: FontWeight.w600, color: selected ? gold : cs.onSurface)),
            ),
          ),
        ),
      ),
    );
  }

  /// Total, paid, and the number the cashier says out loud: change, or what is still missing.
  Widget _summary(ColorScheme cs, TextTheme text, bool short) {
    final hasCash = _rows.any((r) => r.method.isCash);
    final lightMode = context.isLightMode;
    final good = lightMode ? const Color(0xFF15803D) : AppTheme.success;

    Widget line(String label, double value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Text(label, style: text.bodyMedium?.copyWith(color: context.mutedText)),
            const Spacer(),
            Text(CurrencyFormatter.formatToRupiah(value), style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
          ]),
        );

    final keyLabel = short ? 'Kurang' : 'Kembalian';
    final keyValue = short ? widget.total - _paid : _change;
    final keyColor = short ? cs.error : (_change > 0 ? good : cs.onSurface);
    final showKey = short || hasCash || _change > 0;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: lightMode ? 0.55 : 0.35),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(children: [
        line('Total tagihan', widget.total),
        line('Dibayar', _paid),
        if (showKey) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.7)),
          ),
          Row(children: [
            Text(keyLabel, style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: keyColor)),
            const SizedBox(width: 12),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(CurrencyFormatter.formatToRupiah(keyValue),
                    style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: keyColor)),
              ),
            ),
          ]),
        ],
      ]),
    );
  }
}
