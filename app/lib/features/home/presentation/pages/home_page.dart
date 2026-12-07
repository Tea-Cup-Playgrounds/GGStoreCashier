import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/router/app_router.dart';
import '../../../../core/helper/screen_type_utils.dart';
import '../../../../core/constants/screen_breakpoints.dart';
import '../../../../core/provider/access_provider.dart';
import '../../../../core/provider/auth_provider.dart';
import '../../../../core/provider/realtime_provider.dart';
import '../../../../core/models/dashboard_stats.dart';
import '../../../../core/services/dashboard_service.dart';
import '../../../../core/helper/currency_formatter.dart';
import '../../../../core/services/error_handler.dart';
import '../../../../shared/widgets/skeleton_loader.dart';
import '../widgets/stat_card.dart';
import '../widgets/quick_action_card.dart';
import '../widgets/transaction_item.dart';
import '../../../devices/presentation/widgets/sale_receipt_sheet.dart';
import '../../../../shared/widgets/pull_to_refresh.dart';
import '../../../../shared/widgets/live_clock.dart';
import '../../../../core/services/location_service.dart';
import '../../../../core/services/connectivity_monitor.dart';
import '../../../../shared/widgets/error_page.dart';
import 'superadmin_dashboard_page.dart';
import '../../../finance/presentation/pages/finance_page.dart';
import '../../../attendance/presentation/pages/attendance_page.dart';

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage>
    with TickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  late AnimationController _animationController;
  late List<Animation<Offset>> _slideAnimations;
  late List<Animation<double>> _fadeAnimations;

  DashboardStats? _stats;
  bool _isLoading = true; // Start true: show skeleton while loading user role and data
  String? _error;
  bool _isDataStale = false;

  ProviderSubscription<RealtimeTransactionState>? _txSub;
  ProviderSubscription<RealtimeProductState>? _productSub;
  ProviderSubscription<AsyncValue<ConnectivityStatus>>? _connectivitySub;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _setupAnimations();
    // Wait for auth provider to initialize before loading data
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadDashboard();
    });
    // Request location permission silently on load for timezone awareness
    LocationService.requestPermission();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Live events mean the data changed: bypass the dashboard cache.
    _txSub ??= ref.listenManual(realtimeTransactionProvider, (prev, next) {
      if (next.lastUpdateTime != prev?.lastUpdateTime) _loadDashboard(forceRefresh: true);
    });
    _productSub ??= ref.listenManual(realtimeProductProvider, (prev, next) {
      if (next.lastUpdateTime != prev?.lastUpdateTime) _loadDashboard(forceRefresh: true);
    });
    _connectivitySub ??= ref.listenManual(connectivityProvider, (previous, next) {
      if (previous?.valueOrNull == ConnectivityStatus.offline &&
          next.valueOrNull == ConnectivityStatus.online) {
        if (mounted) _loadDashboard();
      }
    });
  }

  void _setupAnimations() {
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 1200),
      vsync: this,
    );

    _slideAnimations = List.generate(6, (index) {
      return Tween<Offset>(
        begin: const Offset(0, 0.3),
        end: Offset.zero,
      ).animate(CurvedAnimation(
        parent: _animationController,
        curve: Interval(
          index * 0.1,
          0.6 + (index * 0.1),
          curve: Curves.easeOutCubic,
        ),
      ));
    });

    _fadeAnimations = List.generate(6, (index) {
      return Tween<double>(
        begin: 0.0,
        end: 1.0,
      ).animate(CurvedAnimation(
        parent: _animationController,
        curve: Interval(
          index * 0.1,
          0.6 + (index * 0.1),
          curve: Curves.easeOut,
        ),
      ));
    });
  }

  Future<void> _loadDashboard({bool forceRefresh = false}) async {
    final startTime = DateTime.now();    
    
    if (mounted && _stats == null) {
      setState(() => _isLoading = true);
    }
    
    try {
      final stats = await DashboardService.getStats(forceRefresh: forceRefresh);
      final elapsed = DateTime.now().difference(startTime).inMilliseconds;
      
      if (mounted) {
        setState(() {
          _stats = stats;
          _isLoading = false;
          _isDataStale = DashboardService.lastFetchWasStale;
        });
        _animationController.forward(from: 0);
      }
    } catch (e) {
      final elapsed = DateTime.now().difference(startTime).inMilliseconds;
      
      if (mounted) {
        setState(() {
          _error = ErrorHandler.describe(e);
          _isLoading = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _txSub?.close();
    _productSub?.close();
    _connectivitySub?.close();
    _animationController.dispose();
    super.dispose();
  }

  String _getGreeting() {
    final hour = DateTime.now().hour;
    if (hour < 10) return 'Selamat Pagi';
    if (hour < 15) return 'Selamat Siang';
    if (hour < 18) return 'Selamat Sore';
    return 'Selamat Malam';
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // Keep page alive
    final authState = ref.watch(authProvider);
    final user = authState.user;

    // Wait for auth to fully initialize before showing any dashboard
    if (user == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    final access = ref.watch(currentAccessProvider);

    // Users who read reports for every location get the all-locations analytics dashboard.
    if (access.can('reports.view_all')) {
      return const SuperAdminDashboardPage();
    }

    final canAddStock = access.can('stock.adjust') || access.can('purchases.manage');

    final screenType = getScreenType(context);
    final orientation = getOrientation(context);
    final horizontalPadding =
        Breakpoints.getHorizontalPadding(screenType, orientation);
    final statsColumns =
        Breakpoints.getGridColumns(screenType, orientation);
    final quickActionsColumns = screenType == ScreenType.tablet
        ? (orientation == OrientationType.landscape ? 5 : 4)
        : 3;

    return SafeArea(
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                    maxWidth: Breakpoints.maxContentWidth),
                child: _isLoading
                    ? _buildSkeletonLoader(screenType)
                    : _error != null
                        ? _buildError()
                        : _stats != null
                            ? _buildContent(
                                screenType,
                                orientation,
                                horizontalPadding,
                                statsColumns,
                                quickActionsColumns,
                                canAddStock,
                                user.name,
                                _isDataStale,
                              )
                            : _buildSkeletonLoader(screenType),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSkeletonLoader(ScreenType screenType) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header skeleton
          const Row(
            children: [
              SkeletonLoader.circle(size: 48),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SkeletonLoader.text(width: 150, height: 20),
                    SizedBox(height: 8),
                    SkeletonLoader.text(width: 100, height: 14),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          
          // Stats grid skeleton
          const SkeletonDashboardStats(),
          const SizedBox(height: 24),
          
          // Quick actions skeleton
          const SkeletonLoader.text(width: 120, height: 18),
          const SizedBox(height: 12),
          Row(
            children: List.generate(
              screenType == ScreenType.phone ? 2 : 4,
              (index) => Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: index < 3 ? 12 : 0),
                  child: const SkeletonLoader.card(height: 80),
                ),
              ),
            ),
          ),
          const SizedBox(height: 24),
          
          // Recent transactions skeleton
          const SkeletonLoader.text(width: 150, height: 18),
          const SizedBox(height: 12),
          const SkeletonList(itemCount: 3),
        ],
      ),
    );
  }

  Widget _buildError() {
    final isOffline = ConnectivityMonitor.instance.currentStatus == ConnectivityStatus.offline;
    if (isOffline && !_isDataStale) {
      return ErrorPage(
        error: AppError(
          type: AppErrorType.offline,
          userMessage: ErrorHandler.messageFor(AppErrorType.offline),
        ),
        onRetry: _loadDashboard,
      );
    }
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.error_outline,
              size: 48, color: AppTheme.destructive),
          const SizedBox(height: 16),
          const Text('Gagal memuat dashboard'),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: _loadDashboard,
            icon: const Icon(Icons.refresh),
            label: const Text('Coba Lagi'),
            style: ElevatedButton.styleFrom(backgroundColor: context.gold),
          ),
        ],
      ),
    );
  }

  Widget _buildContent(
    ScreenType screenType,
    OrientationType orientation,
    double horizontalPadding,
    int statsColumns,
    int quickActionsColumns,
    bool canAddStock,
    String userName,
    bool isDataStale,
  ) {
    final stats = _stats!;
    final access = ref.watch(currentAccessProvider);
    // Sales figures for people who sell or read sales reports; the others (e.g. warehouse staff)
    // get the stock at their locations instead.
    final showSales = access.canSell || access.can('reports.view_location');
    final stock = stats.stock;

    return PullToRefresh(
      onRefresh: () => _loadDashboard(forceRefresh: true),
      child: SingleChildScrollView(
      padding: EdgeInsets.symmetric(
          horizontal: horizontalPadding, vertical: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          SlideTransition(
            position: _slideAnimations[0],
            child: FadeTransition(
              opacity: _fadeAnimations[0],
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 20),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      context.gold.withValues(alpha: 0.05),
                      Colors.transparent,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _getGreeting(),
                          style: Theme.of(context)
                              .textTheme
                              .bodyLarge
                              ?.copyWith(
                                color: context.mutedText,
                                fontSize: screenType == ScreenType.tablet
                                    ? 18
                                    : null,
                              ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          userName,
                          style: Theme.of(context)
                              .textTheme
                              .headlineMedium
                              ?.copyWith(
                                fontWeight: FontWeight.bold,
                                fontSize: screenType == ScreenType.tablet
                                    ? 36
                                    : null,
                              ),
                        ),
                        if (isDataStale) ...[
                          const SizedBox(height: 4),
                          const Tooltip(
                            message: 'Data mungkin tidak terbaru',
                            child: Icon(
                              Icons.cloud_off,
                              size: 14,
                              color: Colors.orange,
                            ),
                          ),
                        ],
                      ],
                    ),
                    Row(
                      children: [
                        const LiveClock(),
                        const SizedBox(width: 8),
                        IconButton(
                          onPressed: _loadDashboard,
                          icon: Icon(Icons.refresh,
                              color: context.mutedText),
                          tooltip: 'Refresh',
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),

          const SizedBox(height: 24),

          // Stats Grid
          SlideTransition(
            position: _slideAnimations[1],
            child: FadeTransition(
              opacity: _fadeAnimations[1],
              child: GridView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: statsColumns,
                  crossAxisSpacing: 16,
                  mainAxisSpacing: 16,
                  mainAxisExtent:
                      screenType == ScreenType.tablet ? 160 : 140,
                ),
                children: [
                  if (!showSales && stock != null) ...[
                    StatCard(
                      icon: Icons.inventory_2_outlined,
                      label: 'Unit di Stok',
                      value: stock.unitsOnHand.toString(),
                      isHighlighted: true,
                    ),
                    StatCard(
                      icon: Icons.local_shipping_outlined,
                      label: 'Transfer Masuk',
                      value: stock.incomingTransfers.toString(),
                    ),
                    StatCard(
                      icon: Icons.trending_down,
                      label: 'Stok Menipis',
                      value: stock.lowStockCount.toString(),
                      isPositive: stock.lowStockCount == 0,
                    ),
                    StatCard(
                      icon: Icons.remove_shopping_cart_outlined,
                      label: 'Stok Habis',
                      value: stock.outOfStockCount.toString(),
                      isPositive: stock.outOfStockCount == 0,
                    ),
                  ] else ...[
                  StatCard(
                    icon: Icons.attach_money,
                    label: 'Pendapatan Hari Ini',
                    value: CurrencyFormatter.formatToCompactRupiah(
                        stats.todayRevenue),
                    isHighlighted: true,
                  ),
                  StatCard(
                    icon: Icons.receipt_long_outlined,
                    label: 'Transaksi Hari Ini',
                    value: stats.todayTransactions.toString(),
                  ),
                  StatCard(
                    icon: Icons.shopping_bag_outlined,
                    label: 'Transaksi Bulan Ini',
                    value: stats.monthlyTransactions.toString(),
                  ),
                  StatCard(
                    icon: Icons.inventory_2_outlined,
                    label: 'Stok Kritis',
                    value: (stats.lowStockCount + stats.outOfStockCount)
                        .toString(),
                    isPositive: stats.lowStockCount + stats.outOfStockCount == 0,
                  ),
                  ],
                ],
              ),
            ),
          ),

          const SizedBox(height: 32),

          // Quick Actions
          SlideTransition(
            position: _slideAnimations[2],
            child: FadeTransition(
              opacity: _fadeAnimations[2],
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Aksi Cepat',
                    style: Theme.of(context)
                        .textTheme
                        .headlineSmall
                        ?.copyWith(
                          fontWeight: FontWeight.w600,
                          fontSize:
                              screenType == ScreenType.tablet ? 26 : null,
                        ),
                  ),
                  const SizedBox(height: 16),
                  GridView(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate:
                        SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: quickActionsColumns,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: 16,
                      mainAxisExtent:
                          screenType == ScreenType.tablet ? 150 : 130,
                    ),
                    children: [
                      // Selling shortcuts only for people who may sell (the Cashier tab is hidden
                      // for the others, e.g. warehouse staff and accountants).
                      if (access.canSell) ...[
                        QuickActionCard(
                          icon: Icons.shopping_cart_outlined,
                          label: 'Transaksi Baru',
                          onTap: () => context.go(AppRouter.cashier),
                        ),
                        QuickActionCard(
                          icon: Icons.local_offer_outlined,
                          label: 'Pasang Kupon',
                          onTap: () => context.go(AppRouter.cashier),
                        ),
                      ],
                      if (access.canSeeInventory)
                        QuickActionCard(
                          icon: Icons.inventory_2_outlined,
                          label: 'Cek Stok',
                          onTap: () => context.go(AppRouter.inventory),
                        ),
                      if (access.canSell)
                        QuickActionCard(
                          icon: Icons.bluetooth,
                          label: 'Kontrol Perangkat',
                          onTap: () => context.go(AppRouter.cashier),
                        ),
                      if (canAddStock)
                        QuickActionCard(
                          icon: Icons.add,
                          label: 'Tambah Stok',
                          onTap: () => context.go(AppRouter.inventory),
                        ),
                      if (canUseAttendance(ref.watch(currentAccessProvider)))
                        QuickActionCard(
                          icon: Icons.how_to_reg_outlined,
                          label: 'Absensi',
                          onTap: () => context.push(AppRouter.attendance),
                        ),
                      if (canUseFinance(ref.watch(currentAccessProvider)))
                        QuickActionCard(
                          icon: Icons.account_balance_wallet_outlined,
                          label: 'Keuangan',
                          onTap: () => context.go(AppRouter.finance),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // Recent sales only for people who see sales.
          if (showSales) ...[
          const SizedBox(height: 32),

          // Recent Transactions
          SlideTransition(
            position: _slideAnimations[3],
            child: FadeTransition(
              opacity: _fadeAnimations[3],
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Transaksi Terbaru',
                        style: Theme.of(context)
                            .textTheme
                            .headlineSmall
                            ?.copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: screenType == ScreenType.tablet
                                  ? 26
                                  : null,
                            ),
                      ),
                      TextButton(
                        onPressed: () {},
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Lihat Semua',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelLarge
                                  ?.copyWith(color: context.gold),
                            ),
                            const SizedBox(width: 4),
                            Icon(Icons.chevron_right,
                                size: 16, color: context.gold),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (stats.recentTransactions.isEmpty)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 32),
                        child: Text(
                          'Belum ada transaksi hari ini',
                          style: TextStyle(color: context.mutedText),
                        ),
                      ),
                    )
                  else
                    ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: stats.recentTransactions.length,
                      separatorBuilder: (_, __) =>
                          const SizedBox(height: 12),
                      itemBuilder: (context, index) {
                        final tx = stats.recentTransactions[index];
                        return SlideTransition(
                          position: _slideAnimations[4],
                          child: FadeTransition(
                            opacity: _fadeAnimations[4],
                            child: TransactionItem(
                              id: tx.id,
                              number: tx.number,
                              onTap: tx.id.isEmpty ? null : () => SaleReceiptSheet.showSale(context, tx.id),
                              time: tx.relativeTime,
                              items: tx.itemCount,
                              total: tx.finalAmount,
                              paymentMethod:
                                  tx.paymentMethod ?? 'cash',
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
          ],

          const SizedBox(height: 100),
        ],
      ),
    ), // SingleChildScrollView
    ); // PullToRefresh
  }
}
