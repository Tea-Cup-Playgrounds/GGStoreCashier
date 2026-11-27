import 'package:material_ui/material_ui.dart';
import 'package:gg_store_cashier/core/theme/app_theme.dart';

class SnackBarService {
  static final messengerKey = GlobalKey<ScaffoldMessengerState>();

  static void show(
    String message, {
    Color? backgroundColor,
    Duration duration = const Duration(seconds: 2),
  }) {
    messengerKey.currentState?.clearSnackBars();
    messengerKey.currentState?.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: backgroundColor ?? _accent(),
        behavior: SnackBarBehavior.floating,
        // margin: const EdgeInsets.all(8),
        duration: duration,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }

  /// Gold accent for the current theme (deeper gold in light mode).
  static Color _accent() {
    final ctx = messengerKey.currentContext;
    return ctx != null ? ctx.gold : AppTheme.gold;
  }

  static void success(String message) {
    show(message, backgroundColor: AppTheme.success);
  }

  static void error(String message) {
    show(message, backgroundColor: Colors.red);
  }
}
