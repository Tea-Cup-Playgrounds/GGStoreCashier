import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gg_store_cashier/core/models/access.dart';
import 'package:gg_store_cashier/core/provider/access_provider.dart';
import 'package:gg_store_cashier/core/router/app_router.dart';
import 'package:gg_store_cashier/core/services/connectivity_monitor.dart';
import 'package:gg_store_cashier/features/finance/presentation/pages/finance_page.dart';
import 'package:gg_store_cashier/core/services/notification_service.dart';
import 'package:gg_store_cashier/core/services/offline_queue.dart';
import 'package:gg_store_cashier/core/services/sync_service.dart';
import 'package:gg_store_cashier/core/theme/app_theme.dart';
import 'package:gg_store_cashier/shared/widgets/connectivity_banner.dart';
import 'package:go_router/go_router.dart';

class ScaffoldWithBottomNavbar extends ConsumerStatefulWidget {
  const ScaffoldWithBottomNavbar(this.navigationShell, {super.key});

  final StatefulNavigationShell navigationShell;

  @override
  ConsumerState<ScaffoldWithBottomNavbar> createState() => _ScaffoldWithBottomNavbarState();
}

class _ScaffoldWithBottomNavbarState extends ConsumerState<ScaffoldWithBottomNavbar> {
  ProviderSubscription<AsyncValue<ConnectivityStatus>>? _connectivitySub;
  bool _syncStarted = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Start connectivity monitoring now that the user is logged in.
    // This ensures the HTTP probe never runs on the login page.
    ConnectivityMonitor.instance.start();
    // Send what was saved while offline: now (also after the app was closed offline and opened
    // again online, or after logging in again), every minute while anything waits, and below
    // whenever the connection comes back.
    if (!_syncStarted) {
      _syncStarted = true;
      SyncService.start();
    }
    _connectivitySub ??= ref.listenManual(connectivityProvider, (previous, next) {
      final prev = previous?.valueOrNull;
      final curr = next.valueOrNull;
      if (prev == null || prev == curr) return;
      if (curr == ConnectivityStatus.online) {
        SyncService.syncAll();
        NotificationService.showOnlineNotification();
      } else if (curr == ConnectivityStatus.offline) {
        NotificationService.showOfflineNotification();
      }
    });
  }

  @override
  void dispose() {
    _connectivitySub?.close();
    super.dispose();
  }

  void _onTap(int index) {
    // Tapping the open tab again returns to its first screen, also when screens were pushed with
    // Navigator.push (finance and warehouse pages), which the route reset alone leaves in place.
    if (index == widget.navigationShell.currentIndex) {
      _branchNavigatorKeys[index].currentState?.popUntil((route) => route.isFirst);
    }
    widget.navigationShell.goBranch(
      index,
      initialLocation: index == widget.navigationShell.currentIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;

    if (isLandscape) {
      return _LandscapeLayout(
        navigationShell: widget.navigationShell,
        onTap: _onTap,
      );
    }

    return _PortraitLayout(
      navigationShell: widget.navigationShell,
      onTap: _onTap,
    );
  }
}

// ── Portrait: original bottom nav layout ─────────────────────────────────────

class _PortraitLayout extends ConsumerWidget {
  final StatefulNavigationShell navigationShell;
  final ValueChanged<int> onTap;

  const _PortraitLayout({
    required this.navigationShell,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pendingCount = ref.watch(pendingOfflineCountProvider).valueOrNull ?? 0;
    final cs = Theme.of(context).colorScheme;
    final currentIndex = navigationShell.currentIndex;

    return Scaffold(
      body: Column(
        children: [
          const ConnectivityBanner(),
          Expanded(child: navigationShell),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(
            top: BorderSide(color: cs.outlineVariant, width: 1.2),
          ),
        ),
        child: SafeArea(
          child: SizedBox(
            height: 80,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: _navItems(pendingCount, ref.watch(currentAccessProvider)).map((item) {
                return _BottomNavItem(
                  icon: item.icon,
                  activeIcon: item.activeIcon,
                  label: item.label,
                  isActive: currentIndex == item.branch,
                  badgeCount: item.badge,
                  onTap: () => onTap(item.branch),
                );
              }).toList(),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Landscape: side rail layout ───────────────────────────────────────────────

class _LandscapeLayout extends ConsumerWidget {
  final StatefulNavigationShell navigationShell;
  final ValueChanged<int> onTap;

  const _LandscapeLayout({
    required this.navigationShell,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pendingCount = ref.watch(pendingOfflineCountProvider).valueOrNull ?? 0;
    final cs = Theme.of(context).colorScheme;
    final currentIndex = navigationShell.currentIndex;
    final items = _navItems(pendingCount, ref.watch(currentAccessProvider));
    final selected = items.indexWhere((i) => i.branch == currentIndex);

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ConnectivityBanner(),
            Expanded(
              child: Row(
                children: [
                  // Side navigation rail
                  Container(
                    decoration: BoxDecoration(
                      color: cs.surface,
                      border: Border(
                        right: BorderSide(color: cs.outlineVariant, width: 1.2),
                      ),
                    ),
                    child: NavigationRail(
                      selectedIndex: selected < 0 ? null : selected,
                      onDestinationSelected: (position) => onTap(items[position].branch),
                      backgroundColor: cs.surface,
                      labelType: NavigationRailLabelType.all,
                      selectedIconTheme: IconThemeData(color: context.gold, size: 22),
                      unselectedIconTheme: IconThemeData(color: cs.onSurface.withValues(alpha: 0.55), size: 22),
                      selectedLabelTextStyle: TextStyle(
                        color: context.gold,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                      unselectedLabelTextStyle: TextStyle(
                        color: cs.onSurface.withValues(alpha: 0.55),
                        fontSize: 11,
                      ),
                      indicatorColor: context.gold.withValues(alpha: 0.12),
                      destinations: items.map((item) {
                        return NavigationRailDestination(
                          icon: item.badge > 0
                              ? Badge(
                                  label: Text('${item.badge}'),
                                  child: Icon(item.icon),
                                )
                              : Icon(item.icon),
                          selectedIcon: item.badge > 0
                              ? Badge(
                                  label: Text('${item.badge}'),
                                  child: Icon(item.activeIcon),
                                )
                              : Icon(item.activeIcon),
                          label: Text(item.label),
                        );
                      }).toList(),
                    ),
                  ),
                  // Page content
                  Expanded(child: navigationShell),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Shared nav item data ──────────────────────────────────────────────────────

/// Navigator of each StatefulShellBranch, in branch order (see AppRouter).
final _branchNavigatorKeys = [
  AppRouter.homeNavKey,
  AppRouter.cashierNavKey,
  AppRouter.inventoryNavKey,
  AppRouter.settingsNavKey,
  AppRouter.financeNavKey,
];

class _NavItemData {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final int badge;
  /// Index of the StatefulShellBranch the item opens (see AppRouter); the display order differs
  /// because Finance (branch 4) sits before Settings and is hidden without finance access.
  final int branch;
  const _NavItemData(this.icon, this.activeIcon, this.label, {required this.branch, this.badge = 0});
}

List<_NavItemData> _navItems(int pendingCount, UserAccess access) => [
      const _NavItemData(Icons.home_outlined, Icons.home, 'Home', branch: 0),
      if (access.canSell) _NavItemData(Icons.shopping_cart_outlined, Icons.shopping_cart, 'Cashier', branch: 1, badge: pendingCount),
      if (access.canSeeInventory) const _NavItemData(Icons.inventory_2_outlined, Icons.inventory_2, 'Inventory', branch: 2),
      if (canUseFinance(access)) const _NavItemData(Icons.account_balance_wallet_outlined, Icons.account_balance_wallet, 'Finance', branch: 4),
      const _NavItemData(Icons.settings_outlined, Icons.settings, 'Settings', branch: 3),
    ];

// ── Portrait bottom nav item widget ──────────────────────────────────────────

class _BottomNavItem extends StatelessWidget {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool isActive;
  final VoidCallback onTap;
  final int badgeCount;

  const _BottomNavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.isActive,
    required this.onTap,
    this.badgeCount = 0,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isActive ? context.gold.withValues(alpha: 0.1) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: Icon(
                    isActive ? activeIcon : icon,
                    key: ValueKey(isActive),
                    color: isActive
                        ? Theme.of(context).bottomNavigationBarTheme.selectedItemColor
                        : Theme.of(context).bottomNavigationBarTheme.unselectedItemColor,
                    size: 20,
                  ),
                ),
                if (badgeCount > 0)
                  Positioned(
                    top: -4,
                    right: -6,
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: const BoxDecoration(
                        color: Colors.red,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        badgeCount > 99 ? '99+' : '$badgeCount',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 8,
                          fontWeight: FontWeight.bold,
                          height: 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                color: isActive
                    ? Theme.of(context).bottomNavigationBarTheme.selectedItemColor
                    : Theme.of(context).bottomNavigationBarTheme.unselectedItemColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
