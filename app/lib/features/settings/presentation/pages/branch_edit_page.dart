import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/helper/rupiah_input_formatter.dart';
import '../../../../core/models/branch.dart';
import '../../../../core/models/sales.dart' show ShiftSettings;
import '../../../../core/services/branch_service.dart';
import '../../../../core/services/connectivity_monitor.dart';
import '../../../../core/services/location_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../shared/widgets/text_input.dart';

import 'package:gg_store_cashier/core/services/error_handler.dart';
class BranchEditPage extends ConsumerStatefulWidget {
  final int branchId;
  const BranchEditPage({super.key, required this.branchId});

  @override
  ConsumerState<BranchEditPage> createState() => _BranchEditPageState();
}

class _BranchEditPageState extends ConsumerState<BranchEditPage> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _addressController = TextEditingController();
  final _phoneController = TextEditingController();
  final _openingCashController = TextEditingController();
  ShiftSettings _shift = const ShiftSettings();

  Branch? _branch;
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isFetchingLocation = false;
  bool _isStale = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadBranch();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _addressController.dispose();
    _phoneController.dispose();
    _openingCashController.dispose();
    super.dispose();
  }

  Future<void> _loadBranch() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final branch = await BranchService.getBranch(widget.branchId);
      if (mounted) {
        setState(() {
          _branch = branch;
          _nameController.text = branch.name;
          _addressController.text = branch.address ?? '';
          _phoneController.text = branch.phone ?? '';
          _shift = branch.shiftSettings;
          _openingCashController.text = _shift.openingCash > 0
              ? RupiahInputFormatter()
                  .formatEditUpdate(TextEditingValue.empty, TextEditingValue(text: _shift.openingCash.round().toString()))
                  .text
              : '';
          _isStale = BranchService.lastFetchWasStale;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = ErrorHandler.describe(e);
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _autofillAddress() async {
    setState(() => _isFetchingLocation = true);
    try {
      final result = await LocationService.getCurrentLocation();
      if (mounted && result.address != null && result.address!.isNotEmpty) {
        _addressController.text = result.address!;
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Tidak dapat menentukan alamat dari lokasi saat ini'),
          behavior: SnackBarBehavior.floating,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ErrorHandler.describe(e)),
          backgroundColor: AppTheme.destructive,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ));
      }
    } finally {
      if (mounted) setState(() => _isFetchingLocation = false);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isSaving = true);
    try {
      final savedOnline = await BranchService.updateBranch(
        widget.branchId,
        _nameController.text.trim(),
        _addressController.text.trim().isEmpty ? null : _addressController.text.trim(),
        _phoneController.text.trim().isEmpty ? null : _phoneController.text.trim(),
        settings: {
          ...?_branch?.settings,
          'shift': _shift.copyWith(openingCash: RupiahInputFormatter.parseRupiahAsDouble(_openingCashController.text) ?? 0).toJson(),
        },
      );
      if (mounted) {
        final msg = savedOnline ? 'Cabang berhasil diperbarui' : 'Perubahan disimpan — akan dikirim saat online';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(msg),
          backgroundColor: savedOnline ? AppTheme.success : Colors.orange,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ));
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSaving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ErrorHandler.describe(e)),
          backgroundColor: AppTheme.destructive,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isOffline = ref.watch(connectivityProvider).valueOrNull == ConnectivityStatus.offline;

    return Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(
        title: Row(
          children: [
            const Text('Edit Cabang'),
            if (_isStale) ...[
              const SizedBox(width: 8),
              const Tooltip(
                message: 'Data mungkin tidak terbaru',
                child: Icon(Icons.cloud_off, size: 14, color: Colors.orange),
              ),
            ],
          ],
        ),
        backgroundColor: cs.surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: _isLoading
          ? Center(child: CircularProgressIndicator(color: context.gold))
          : _error != null
              ? _buildError()
              : _buildForm(cs, isOffline),
    );
  }

  Widget _buildError() {
    final isOffline = ref.read(connectivityProvider).valueOrNull == ConnectivityStatus.offline;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              isOffline ? Icons.wifi_off : Icons.error_outline,
              size: 56,
              color: isOffline ? Colors.orange : AppTheme.destructive,
            ),
            const SizedBox(height: 16),
            Text(
              isOffline ? 'Kamu Sedang Offline' : 'Gagal memuat data cabang',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              isOffline ? 'Data cabang belum tersimpan di perangkat ini. Coba lagi saat online.' : _error!,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6)),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            CustomButton(text: 'Coba Lagi', icon: Icons.refresh, onPressed: _loadBranch),
          ],
        ),
      ),
    );
  }

  Widget _buildForm(ColorScheme cs, bool isOffline) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Offline notice
            if (isOffline)
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.wifi_off, size: 14, color: Colors.orange),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Kamu offline — perubahan akan disimpan dan dikirim saat online',
                        style: TextStyle(fontSize: 12, color: Colors.orange),
                      ),
                    ),
                  ],
                ),
              ),

            // Header card
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: context.gold.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: context.gold.withValues(alpha: 0.2)),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: context.gold.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.storefront_outlined, color: context.gold, size: 24),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Branch ID: ${widget.branchId}',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: cs.onSurface.withValues(alpha: 0.5))),
                        Text(_branch?.name ?? '',
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 32),

            TextInput(
              controller: _nameController,
              label: 'Nama Cabang',
              hintText: 'cth. Cabang Pusat',
              prefixIcon: Icons.storefront_outlined,
              validator: (v) {
                if (v == null || v.trim().isEmpty) return 'Nama wajib diisi';
                if (v.trim().length < 2) return 'Nama minimal 2 karakter';
                return null;
              },
            ),

            const SizedBox(height: 20),

            TextInput(
              controller: _addressController,
              label: 'Alamat',
              hintText: 'cth. Jl. Sudirman No. 1, Jakarta',
              prefixIcon: Icons.location_on_outlined,
              maxLines: 3,
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _isFetchingLocation ? null : _autofillAddress,
                icon: _isFetchingLocation
                    ? SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: context.gold))
                    : const Icon(Icons.my_location, size: 18),
                label: Text(_isFetchingLocation ? 'Mendapatkan lokasi...' : 'Gunakan lokasi saat ini'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.gold,
                  side: BorderSide(color: context.gold.withValues(alpha: 0.4)),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),

            const SizedBox(height: 20),

            TextInput(
              controller: _phoneController,
              label: 'Telepon',
              hintText: 'cth. +62 21 1234 5678',
              prefixIcon: Icons.phone_outlined,
              keyboardType: TextInputType.phone,
              validator: (v) {
                if (v != null && v.trim().isNotEmpty) {
                  if (!RegExp(r'^[+\d\s\-()]{6,20}$').hasMatch(v.trim())) {
                    return 'Masukkan nomor telepon yang valid';
                  }
                }
                return null;
              },
            ),

            const SizedBox(height: 32),
            _shiftSection(cs),
            const SizedBox(height: 40),

            CustomButton(
              text: isOffline ? 'Simpan (akan disinkronkan)' : 'Simpan Perubahan',
              icon: isOffline ? Icons.cloud_upload_outlined : Icons.save_outlined,
              fullWidth: true,
              isLoading: _isSaving,
              onPressed: _save,
            ),
          ],
        ),
      ),
    );
  }

  /// Per-branch shift settings: manual by default, or auto-open at a set time.
  Widget _shiftSection(ColorScheme cs) {
    final text = Theme.of(context).textTheme;
    return Container(
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: cs.outlineVariant)),
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.point_of_sale_outlined, color: context.gold),
          const SizedBox(width: 10),
          Text('Shift kasir', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        ]),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Text(
            'Shift yang ditutup kasir baru final pukul 00:00, jadi penutupan yang tidak sengaja masih bisa dibatalkan di hari yang sama.',
            style: text.bodySmall?.copyWith(color: context.mutedText),
          ),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('Buka shift otomatis'),
          subtitle: Text(_shift.autoOpen
              ? 'Shift dibuka saat kasir pertama kali membuka kasir setelah jam ${_shift.autoOpenTime}'
              : 'Mati: kasir membuka shift secara manual'),
          value: _shift.autoOpen,
          onChanged: (v) => setState(() => _shift = _shift.copyWith(autoOpen: v)),
        ),
        if (_shift.autoOpen)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.schedule_rounded, color: context.mutedText),
            title: const Text('Jam buka otomatis'),
            subtitle: const Text('Sekali sehari per kasir'),
            trailing: OutlinedButton(onPressed: _pickAutoOpenTime, child: Text(_shift.autoOpenTime)),
          ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: TextInput(
            controller: _openingCashController,
            label: 'Modal awal default',
            hintText: 'Rp0',
            prefixIcon: Icons.payments_outlined,
            keyboardType: TextInputType.number,
            inputFormatters: [RupiahInputFormatter()],
          ),
        ),
      ]),
    );
  }

  Future<void> _pickAutoOpenTime() async {
    final parts = _shift.autoOpenTime.split(':');
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: int.tryParse(parts.first) ?? 8, minute: int.tryParse(parts.last) ?? 0),
      builder: (ctx, child) => MediaQuery(data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true), child: child!),
    );
    if (picked == null) return;
    final hhmm = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() => _shift = _shift.copyWith(autoOpenTime: hhmm));
  }
}
