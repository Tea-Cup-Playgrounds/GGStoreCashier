import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import '../services/auth_service.dart';
import '../services/socket_service.dart';
import '../services/auth_debug.dart';
import '../models/user.dart';

class AuthGuard {
  /// Redirect logic — local token check only, no network call.
  static Future<String?> redirectLogic(BuildContext context, GoRouterState state) async {
    try {
      final token = await AuthService.getToken();
      final isAuthenticated = token != null;
      final loc = state.matchedLocation;
      final isLoginRoute = loc == '/';

      print('[AUTH_GUARD] Route: $loc, HasToken: $isAuthenticated');
      await AuthDebug.logEvent('AUTH_GUARD - Route: $loc, HasToken: $isAuthenticated');

      if (!isAuthenticated && !isLoginRoute) {
        print('[AUTH_GUARD] No token, redirecting to login');
        return '/';
      }
      if (isAuthenticated && isLoginRoute) {
        print('[AUTH_GUARD] Has token on login page, redirecting to home');
        return '/home';
      }

      if (isAuthenticated && !isLoginRoute) {
        try {
          print('[AUTH_GUARD] Checking user for route: $loc');
          final user = await AuthService.getCurrentUser();
          if (user == null) {
            print('[AUTH_GUARD] User null despite token, logging out');
            await AuthDebug.logEvent('AUTH_GUARD - User null despite token, logging out');
            await AuthService.logout();
            return '/';
          }
          print('[AUTH_GUARD] User OK: ${user.username}');
          // Live updates for restored sessions too; no-op when already connected.
          SocketService.ensureConnected(token: token, branchId: user.defaultLocationId ?? 0);
          final hasAccess = await _checkRouteAccess(loc, user);
          if (!hasAccess) {
            print('[AUTH_GUARD] No access to $loc, redirecting to home');
            return '/home';
          }
          print('[AUTH_GUARD] Access granted to $loc');
        } catch (e) {
          print('[AUTH_GUARD] Error checking user: $e, logging out');
          await AuthDebug.logEvent('AUTH_GUARD - Error checking user: $e, logging out');
          await AuthService.logout();
          return '/';
        }
      }

      print('[AUTH_GUARD] No redirect needed');
      return null;
    } catch (e) {
      print('[AUTH_GUARD] Top-level error: $e, redirecting to login');
      await AuthDebug.logEvent('AUTH_GUARD - Top-level error: $e, redirecting to login');
      // Any error during auth check → redirect to login
      return '/';
    }
  }

  // Pages that need a permission. The access stored with the user is used, so this works offline;
  // the API checks every request again.
  static const _routePermissions = {
    '/users': 'users.manage',
    '/vouchers': 'vouchers.manage',
  };

  static Future<bool> _checkRouteAccess(String route, User user) async {
    // /branch/edit/:id needs locations.manage at that location.
    final branchEdit = RegExp(r'^/branch/edit/(\d+)').firstMatch(route);
    if (branchEdit != null) return user.access.can('locations.manage', int.parse(branchEdit.group(1)!));
    // The finance tab: expenses / pulsa deposit, a branch's own reports, or the books.
    if (route.startsWith('/finance')) {
      return user.access.can('expenses.manage') || user.access.can('reports.view_location') || user.access.can('accounting.view');
    }
    // Absensi: clocking in, or looking after a location's attendance.
    if (route.startsWith('/attendance')) {
      return ['attendance.clock', 'attendance.view_location', 'attendance.manage'].any(user.access.can);
    }
    for (final entry in _routePermissions.entries) {
      if (route.startsWith(entry.key)) return user.access.can(entry.value);
    }
    return true;
  }

  static Future<bool> validateSession() async {
    try {
      final isAuth = await AuthService.isAuthenticated();
      if (!isAuth) return false;
      final user = await AuthService.getCurrentUser();
      return user != null;
    } catch (e) {
      return false;
    }
  }
}
