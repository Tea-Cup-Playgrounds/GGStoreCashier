import 'package:material_ui/material_ui.dart';
import 'package:google_fonts/google_fonts.dart';

class AppTheme {
  // ── Dark mode palette ──────────────────────────────────────────────────────
  static const Color background = Color(0xFF0A0A0A);
  static const Color foreground = Color(0xFFFAFAFA);
  static const Color card = Color(0xFF141414);
  static const Color cardForeground = Color(0xFFFAFAFA);
  static const Color surface = Color(0xFF141414);
  static const Color surfaceElevated = Color(0xFF1F1F1F);
  static const Color secondary = Color(0xFF242424);
  static const Color secondaryForeground = Color(0xFFFAFAFA);
  static const Color muted = Color(0xFF1F1F1F);
  static const Color mutedForeground = Color(0xFF999999);
  static const Color border = Color(0xFF292929);
  static const Color input = Color(0xFF292929);

  // ── Gold accent (shared both modes) ───────────────────────────────────────
  static const Color gold = Color(0xFFD4AF37);
  static const Color goldLight = Color(0xFFE6C547);
  static const Color goldDark = Color(0xFFC19B26);

  // ── Semantic colors (shared both modes) ───────────────────────────────────
  static const Color destructive = Color(0xFFDC2626);
  static const Color destructiveForeground = Color(0xFFFAFAFA);
  static const Color success = Color(0xFF16A34A);
  static const Color warning = Color(0xFFF59E0B);

  // ── Light mode palette ────────────────────────────────────────────────────
  // Clean cool-neutral base (slate greys) with a deeper gold accent. The dark-mode gold
  // (#D4AF37) only reaches ~2:1 contrast on white, so light mode uses [lightGold] (4.6:1,
  // readable both as gold text on white and as white text on gold).
  static const Color lightBackground = Color(0xFFF5F6F8);
  static const Color lightSurface = Color(0xFFFFFFFF);
  static const Color lightSurfaceElevated = Color(0xFFF0F2F5);
  static const Color lightCard = Color(0xFFFFFFFF);
  static const Color lightSecondary = Color(0xFFEEF0F3);
  static const Color lightBorder = Color(0xFFE3E6EB);
  static const Color lightInput = Color(0xFFFFFFFF);
  static const Color lightForeground = Color(0xFF16181D);
  static const Color lightMutedForeground = Color(0xFF5B6270);
  static const Color lightMuted = Color(0xFFEEF0F3);
  static const Color lightGold = Color(0xFF94700C);
  static const Color lightGoldSoft = Color(0xFFC29A2A);
  static const Color lightGoldContainer = Color(0xFFFBF4DF);

  // ── Shared dark text theme ─────────────────────────────────────────────────
  static TextTheme get textTheme => TextTheme(
        displayLarge: GoogleFonts.inter(fontSize: 32, fontWeight: FontWeight.bold, color: foreground),
        displayMedium: GoogleFonts.inter(fontSize: 28, fontWeight: FontWeight.bold, color: foreground),
        displaySmall: GoogleFonts.inter(fontSize: 24, fontWeight: FontWeight.w600, color: foreground),
        headlineLarge: GoogleFonts.inter(fontSize: 22, fontWeight: FontWeight.w600, color: foreground),
        headlineMedium: GoogleFonts.inter(fontSize: 20, fontWeight: FontWeight.w600, color: foreground),
        headlineSmall: GoogleFonts.inter(fontSize: 18, fontWeight: FontWeight.w600, color: foreground),
        titleLarge: GoogleFonts.inter(fontSize: 16, fontWeight: FontWeight.w600, color: foreground),
        titleMedium: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w500, color: foreground),
        titleSmall: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w500, color: foreground),
        bodyLarge: GoogleFonts.inter(fontSize: 16, fontWeight: FontWeight.normal, color: foreground),
        bodyMedium: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.normal, color: foreground),
        bodySmall: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.normal, color: mutedForeground),
        labelLarge: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w500, color: foreground),
        labelMedium: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w500, color: foreground),
        labelSmall: GoogleFonts.inter(fontSize: 10, fontWeight: FontWeight.w500, color: mutedForeground),
      );

  // ── Light text theme (proper warm-neutral colors) ─────────────────────────
  static TextTheme get _lightTextTheme => TextTheme(
        displayLarge: GoogleFonts.inter(fontSize: 32, fontWeight: FontWeight.bold, color: lightForeground),
        displayMedium: GoogleFonts.inter(fontSize: 28, fontWeight: FontWeight.bold, color: lightForeground),
        displaySmall: GoogleFonts.inter(fontSize: 24, fontWeight: FontWeight.w600, color: lightForeground),
        headlineLarge: GoogleFonts.inter(fontSize: 22, fontWeight: FontWeight.w600, color: lightForeground),
        headlineMedium: GoogleFonts.inter(fontSize: 20, fontWeight: FontWeight.w600, color: lightForeground),
        headlineSmall: GoogleFonts.inter(fontSize: 18, fontWeight: FontWeight.w600, color: lightForeground),
        titleLarge: GoogleFonts.inter(fontSize: 16, fontWeight: FontWeight.w600, color: lightForeground),
        titleMedium: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w500, color: lightForeground),
        titleSmall: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w500, color: lightForeground),
        bodyLarge: GoogleFonts.inter(fontSize: 16, fontWeight: FontWeight.normal, color: lightForeground),
        bodyMedium: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.normal, color: lightForeground),
        bodySmall: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.normal, color: lightMutedForeground),
        labelLarge: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w500, color: lightForeground),
        labelMedium: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w500, color: lightForeground),
        labelSmall: GoogleFonts.inter(fontSize: 10, fontWeight: FontWeight.w500, color: lightMutedForeground),
      );

  // ── Dark theme ─────────────────────────────────────────────────────────────
  static ThemeData get darkTheme => ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: const ColorScheme.dark(
          brightness: Brightness.dark,
          primary: gold,
          onPrimary: background,
          secondary: secondary,
          onSecondary: secondaryForeground,
          surface: background,
          onSurface: foreground,
          surfaceContainerHighest: surfaceElevated,
          error: destructive,
          onError: destructiveForeground,
          outline: surface,
          outlineVariant: Color(0xFF565656),
        ),
        scaffoldBackgroundColor: background,
        textTheme: textTheme,
        appBarTheme: AppBarTheme(
          backgroundColor: background,
          foregroundColor: foreground,
          elevation: 0,
          surfaceTintColor: Colors.transparent,
          titleTextStyle: GoogleFonts.inter(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            color: foreground,
          ),
        ),
        cardTheme: const CardThemeData(color: card, elevation: 0, margin: EdgeInsets.zero),
        dividerTheme: const DividerThemeData(color: border, thickness: 1, space: 1),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: gold,
            foregroundColor: background,
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            textStyle: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w600),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: foreground,
            side: const BorderSide(color: border),
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            textStyle: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w500),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: gold,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            textStyle: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w500),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: input,
          border:
              OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: border)),
          enabledBorder:
              OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: border)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: gold, width: 2)),
          errorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: destructive)),
          focusedErrorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: destructive, width: 2)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          hintStyle: GoogleFonts.inter(color: mutedForeground, fontSize: 14),
        ),
        bottomNavigationBarTheme: const BottomNavigationBarThemeData(
          backgroundColor: card,
          selectedItemColor: gold,
          unselectedItemColor: mutedForeground,
          type: BottomNavigationBarType.fixed,
          elevation: 0,
        ),
        chipTheme: ChipThemeData(
          backgroundColor: surfaceElevated,
          labelStyle: GoogleFonts.inter(fontSize: 12, color: foreground),
          side: const BorderSide(color: border),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: surfaceElevated,
          contentTextStyle: GoogleFonts.inter(color: foreground, fontSize: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          behavior: SnackBarBehavior.floating,
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: card,
          elevation: 8,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          titleTextStyle: GoogleFonts.inter(fontSize: 18, fontWeight: FontWeight.w600, color: foreground),
          contentTextStyle: GoogleFonts.inter(fontSize: 14, color: mutedForeground),
        ),
        tabBarTheme: TabBarThemeData(
          labelColor: gold,
          unselectedLabelColor: mutedForeground,
          indicatorColor: gold,
          indicatorSize: TabBarIndicatorSize.label,
          labelStyle: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w600),
          unselectedLabelStyle: GoogleFonts.inter(fontSize: 14),
          dividerColor: border,
        ),
      );

  // ── Light theme ────────────────────────────────────────────────────────────
  static ThemeData get lightTheme => ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        colorScheme: const ColorScheme.light(
          primary: lightGold,
          onPrimary: Colors.white,
          primaryContainer: lightGoldContainer,
          onPrimaryContainer: Color(0xFF4A3800),
          secondary: lightSecondary,
          onSecondary: lightForeground,
          secondaryContainer: Color(0xFFE9ECF0),
          onSecondaryContainer: lightForeground,
          surface: lightSurface,
          onSurface: lightForeground,
          surfaceContainerLowest: Color(0xFFFFFFFF),
          surfaceContainerLow: lightBackground,
          surfaceContainer: lightSurfaceElevated,
          surfaceContainerHigh: Color(0xFFE9ECF0),
          surfaceContainerHighest: Color(0xFFE2E6EB),
          onSurfaceVariant: lightMutedForeground,
          error: destructive,
          onError: Colors.white,
          errorContainer: Color(0xFFFFDAD6),
          onErrorContainer: Color(0xFF93000A),
          outline: lightBorder,
          outlineVariant: Color(0xFFD5D9E0),
          inverseSurface: Color(0xFF1E2127),
          onInverseSurface: Color(0xFFF3F4F6),
          inversePrimary: goldLight,
          shadow: Color(0x14101828),
          scrim: Color(0x33000000),
        ),
        scaffoldBackgroundColor: lightBackground,
        textTheme: _lightTextTheme,
        appBarTheme: AppBarTheme(
          backgroundColor: lightSurface,
          foregroundColor: lightForeground,
          elevation: 0,
          surfaceTintColor: Colors.transparent,
          shadowColor: const Color(0x0F101828),
          scrolledUnderElevation: 0.5,
          titleTextStyle: GoogleFonts.inter(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            color: lightForeground,
          ),
          iconTheme: const IconThemeData(color: lightForeground),
        ),
        cardTheme: CardThemeData(
          color: lightCard,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: lightBorder),
          ),
        ),
        dividerTheme: const DividerThemeData(
          color: lightBorder,
          thickness: 1,
          space: 1,
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: lightGold,
            foregroundColor: Colors.white,
            elevation: 0,
            shadowColor: Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            textStyle: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w600),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: lightForeground,
            side: const BorderSide(color: lightBorder),
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            textStyle: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w500),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: lightGold,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            textStyle: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w500),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: lightInput,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: lightBorder),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: lightBorder),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: lightGold, width: 2),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: destructive),
          ),
          focusedErrorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: destructive, width: 2),
          ),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          hintStyle: GoogleFonts.inter(color: lightMutedForeground, fontSize: 14),
          labelStyle: GoogleFonts.inter(color: lightMutedForeground, fontSize: 14),
          floatingLabelStyle: GoogleFonts.inter(color: lightGold, fontSize: 12),
        ),
        bottomNavigationBarTheme: const BottomNavigationBarThemeData(
          backgroundColor: lightSurface,
          selectedItemColor: lightGold,
          unselectedItemColor: lightMutedForeground,
          type: BottomNavigationBarType.fixed,
          elevation: 4,
          selectedLabelStyle: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          unselectedLabelStyle: TextStyle(fontSize: 12),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: lightSurfaceElevated,
          labelStyle: GoogleFonts.inter(fontSize: 12, color: lightForeground),
          side: const BorderSide(color: lightBorder),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        listTileTheme: const ListTileThemeData(
          tileColor: lightSurface,
          iconColor: lightMutedForeground,
          contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        ),
        switchTheme: SwitchThemeData(
          thumbColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return Colors.white;
            return const Color(0xFF9AA1AD);
          }),
          trackColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return lightGold;
            }
            return const Color(0xFFE3E6EB);
          }),
          trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
        ),
        checkboxTheme: CheckboxThemeData(
          fillColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return lightGold;
            return Colors.transparent;
          }),
          checkColor: WidgetStateProperty.all(Colors.white),
          side: const BorderSide(color: Color(0xFFB8BEC8), width: 1.5),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        ),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: const Color(0xFF1E2127),
          contentTextStyle: GoogleFonts.inter(color: Colors.white, fontSize: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          behavior: SnackBarBehavior.floating,
          elevation: 4,
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: lightSurface,
          elevation: 8,
          shadowColor: const Color(0x1A101828),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          titleTextStyle: GoogleFonts.inter(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: lightForeground,
          ),
          contentTextStyle: GoogleFonts.inter(
            fontSize: 14,
            color: lightMutedForeground,
          ),
        ),
        popupMenuTheme: PopupMenuThemeData(
          color: lightSurface,
          elevation: 4,
          shadowColor: const Color(0x1A101828),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: lightBorder),
          ),
          textStyle: GoogleFonts.inter(fontSize: 14, color: lightForeground),
        ),
        progressIndicatorTheme: const ProgressIndicatorThemeData(
          color: lightGold,
          linearTrackColor: lightSecondary,
        ),
        tabBarTheme: TabBarThemeData(
          labelColor: lightGold,
          unselectedLabelColor: lightMutedForeground,
          indicatorColor: lightGold,
          indicatorSize: TabBarIndicatorSize.label,
          labelStyle: GoogleFonts.inter(fontSize: 14, fontWeight: FontWeight.w600),
          unselectedLabelStyle: GoogleFonts.inter(fontSize: 14),
          dividerColor: lightBorder,
        ),
      );
}

/// Theme-aware versions of the colors widgets used to hardcode from [AppTheme]. Dark mode gets
/// the original dark values unchanged; light mode gets the light palette.
extension AppColors on BuildContext {
  bool get isLightMode => Theme.of(this).brightness == Brightness.light;

  /// Accent for text, icons, borders and fills.
  Color get gold => isLightMode ? AppTheme.lightGold : AppTheme.gold;
  Color get goldLight => isLightMode ? AppTheme.lightGoldSoft : AppTheme.goldLight;
  Color get goldDark => isLightMode ? AppTheme.lightGold : AppTheme.goldDark;

  /// Text/icon color placed on a [gold] fill.
  Color get onGold => isLightMode ? Colors.white : Colors.black;

  Color get mutedText => isLightMode ? AppTheme.lightMutedForeground : AppTheme.mutedForeground;
  Color get appBackground => isLightMode ? AppTheme.lightBackground : AppTheme.background;
  Color get appSurface => isLightMode ? AppTheme.lightSurface : AppTheme.surface;
  Color get appCard => isLightMode ? AppTheme.lightCard : AppTheme.card;
  Color get appForeground => isLightMode ? AppTheme.lightForeground : AppTheme.foreground;
  Color get appMuted => isLightMode ? AppTheme.lightMuted : AppTheme.muted;
  Color get appBorder => isLightMode ? AppTheme.lightBorder : AppTheme.border;
}
