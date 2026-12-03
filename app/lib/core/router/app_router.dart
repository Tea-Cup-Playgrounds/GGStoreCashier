import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import '../../features/auth/presentation/pages/login_page.dart';
import '../../features/home/presentation/pages/home_page.dart';
import '../../features/cashier/presentation/pages/cashier_page.dart';
import '../../features/inventory/presentation/pages/inventory_page.dart';
import '../../features/inventory/presentation/pages/product_detail_page.dart';
import '../../features/settings/presentation/pages/settings_page.dart';
import '../../features/finance/presentation/pages/finance_page.dart';
import 'package:gg_store_cashier/core/router/transition_factory.dart';
import 'package:gg_store_cashier/core/router/auth_guard.dart';
import 'package:gg_store_cashier/features/devices/presentation/pages/printer_devices_page.dart';
import 'package:gg_store_cashier/features/devices/presentation/pages/scanner_devices_page.dart';
import 'package:gg_store_cashier/features/devices/presentation/pages/device_manager_page.dart';
import 'package:gg_store_cashier/features/settings/presentation/pages/receipt_editor_page.dart';
import 'package:gg_store_cashier/features/inventory/presentation/pages/product_form_page.dart';
import 'package:gg_store_cashier/features/settings/presentation/pages/appearance_page.dart';
import 'package:gg_store_cashier/features/inventory/presentation/pages/category_form_page.dart';
import 'package:gg_store_cashier/features/cashier/presentation/pages/coupon_page.dart';
import 'package:gg_store_cashier/features/sync/presentation/pages/sync_queue_page.dart';
import 'package:gg_store_cashier/features/settings/presentation/pages/branch_edit_page.dart';
import 'package:gg_store_cashier/features/users/presentation/pages/user_management_page.dart';
import 'package:gg_store_cashier/features/vouchers/presentation/pages/voucher_management_page.dart';
import 'package:gg_store_cashier/features/vouchers/presentation/pages/voucher_form_page.dart';
import 'package:gg_store_cashier/core/models/voucher.dart';
import 'package:gg_store_cashier/features/attendance/presentation/pages/attendance_page.dart';
import 'package:gg_store_cashier/shared/layout/scaffold_with_bottom_navbar.dart';

mixin AppRouter {
  static const String login = '/';
  static const String home = '/home';
  static const String cashier = '/cashier';
  static const String inventory = '/inventory';
  static const String inventoryDetail = '/inventory/detail/:id';
  static const String inventoryAddItem = '/inventory/add';
  static const String devices = '/devices';
  static const String apprearance = '/appearance';
  static const String scannerDevices = '/devices/scanner';
  static const String printerDevices = '/devices/printer';
  static const String deviceManager = '/devices/manager';
  static const String receiptEditor = '/settings/receipt-editor';
  static const String settings = '/settings';
  static const String finance = '/finance';
  static const String userManagement = '/users';
  static const String branchEdit = '/branch/edit/:id';
  static const String voucherManagement = '/vouchers';
  static const String cashierCoupon = '/cashier/coupon';
  static const String syncQueue = '/sync';
  static const String categoryForm = '/inventory/category/form';
  static const String voucherCreate = '/vouchers/new';
  static const String voucherEdit = '/vouchers/edit/:id';
  static const String attendance = '/attendance';

  static final _rootNavigatorKey = GlobalKey<NavigatorState>();
  static final homeNavKey = GlobalKey<NavigatorState>();
  static final cashierNavKey = GlobalKey<NavigatorState>();
  static final inventoryNavKey = GlobalKey<NavigatorState>();
  static final devicesNavKey = GlobalKey<NavigatorState>();
  static final settingsNavKey = GlobalKey<NavigatorState>();
  static final financeNavKey = GlobalKey<NavigatorState>();

  static final GoRouter router = GoRouter(
    navigatorKey: _rootNavigatorKey,
    initialLocation: login,
    redirect: AuthGuard.redirectLogic,
    errorBuilder: (context, state) => Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 48, color: Colors.red),
            const SizedBox(height: 16),
            Text('Page not found', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => router.go(login),
              child: const Text('Go to Login'),
            ),
          ],
        ),
      ),
    ),
    routes: <RouteBase>[
      GoRoute(
        path: login,
        name: 'login',
        builder: (context, state) => const LoginPage(),
      ),
      GoRoute(
        path: inventoryDetail,
        name: 'inventoryDetail',
        pageBuilder: (context, state) {
          // id is a catalog product id (see /api/catalog/products/:id).
          final id = int.parse(state.pathParameters['id']!);
          return TransitionFactory.getSlideBuilder(
              context: context, state: state, child: ProductDetailPage(productId: id));
        },
      ),
      GoRoute(
        path: inventoryAddItem,
        name: 'inventoryAddItem',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const ProductFormPage()),
      ),
      GoRoute(
        path: apprearance,
        name: 'appearance',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const AppearancePage()),
      ),
      GoRoute(
        path: scannerDevices,
        name: 'scannerDevices',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const ScannerDevicesPage()),
      ),
      GoRoute(
        path: printerDevices,
        name: 'printerDevices',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const PrinterDevicesPage()),
      ),
      GoRoute(
        path: deviceManager,
        name: 'deviceManager',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const DeviceManagerPage()),
      ),
      GoRoute(
        path: receiptEditor,
        name: 'receiptEditor',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const ReceiptEditorPage()),
      ),
      GoRoute(
        path: userManagement,
        name: 'userManagement',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const UserManagementPage()),
      ),
      GoRoute(
        path: branchEdit,
        name: 'branchEdit',
        pageBuilder: (context, state) {
          final id = int.parse(state.pathParameters['id']!);
          return TransitionFactory.getSlideBuilder(context: context, state: state, child: BranchEditPage(branchId: id));
        },
      ),
      GoRoute(
        path: voucherManagement,
        name: 'voucherManagement',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const VoucherManagementPage()),
      ),
      GoRoute(
        path: voucherCreate,
        name: 'voucherCreate',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const VoucherFormPage()),
      ),
      GoRoute(
        path: voucherEdit,
        name: 'voucherEdit',
        pageBuilder: (context, state) {
          final voucher = state.extra as Voucher;
          return TransitionFactory.getSlideBuilder(
              context: context, state: state, child: VoucherFormPage(voucher: voucher));
        },
      ),
      GoRoute(
        path: AppRouter.categoryForm,
        name: 'categoryForm',
        pageBuilder: (context, state) {
          final category = state.extra as Map<String, dynamic>?;
          return TransitionFactory.getSlideBuilder(
              context: context, state: state, child: CategoryFormPage(category: category));
        },
      ),
      GoRoute(
        path: AppRouter.cashierCoupon,
        name: 'cashierCoupon',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const CouponPage()),
      ),
      GoRoute(
        path: AppRouter.syncQueue,
        name: 'syncQueue',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const SyncQueuePage()),
      ),
      GoRoute(
        path: AppRouter.attendance,
        name: 'attendance',
        pageBuilder: (context, state) =>
            TransitionFactory.getSlideBuilder(context: context, state: state, child: const AttendancePage()),
      ),
      // Pages with bottom nav scaffold
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) => ScaffoldWithBottomNavbar(navigationShell),
        branches: [
          StatefulShellBranch(navigatorKey: homeNavKey, routes: [
            GoRoute(
              path: home,
              name: 'home',
              builder: (context, state) => const HomePage(),
            ),
          ]),
          StatefulShellBranch(navigatorKey: cashierNavKey, routes: [
            GoRoute(
              path: cashier,
              name: 'cashier',
              builder: (context, state) => const CashierPage(),
            ),
          ]),
          StatefulShellBranch(navigatorKey: inventoryNavKey, routes: [
            GoRoute(
              path: inventory,
              name: 'inventory',
              builder: (context, state) => const InventoryPage(),
            ),
          ]),
          StatefulShellBranch(navigatorKey: settingsNavKey, routes: [
            GoRoute(
              path: settings,
              name: 'settings',
              builder: (context, state) => const SettingsPage(),
            ),
          ]),
          // Branch 4: shown in the nav before Settings, only to users with finance access.
          StatefulShellBranch(navigatorKey: financeNavKey, routes: [
            GoRoute(
              path: finance,
              name: 'finance',
              builder: (context, state) => const FinancePage(),
            ),
          ]),
        ],
      ),
    ],
  );
}
