import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Monochrome Studio Paper / Warm Rice editorial white theme adapted from
/// the user's `g2/luma_next` gallery design system, paired with refined
/// Solar Gold accents matching the NORYX particle entity.
class NoryxTheme {
  // Warm paper canvas & elevated crisp white surfaces (luma_next Warm Rice / Studio Paper)
  static const background = Color(0xFFF6F4EF);
  static const surface = Color(0xFFFFFFFF);
  static const surfaceAlt = Color(0xFFEFEDE7);
  static const surfaceMuted = Color(0xFFE3DFD6);

  // High-contrast ink hierarchy
  static const ink = Color(0xFF0A0A0C);
  static const inkSecondary = Color(0xFF525049);
  static const inkTertiary = Color(0xFF837E75);
  static const hairline = Color(0x180A0A0C);

  // Refined Solar Gold (from luma_next) & semantic accents with WCAG-AA contrast on white
  static const solarGold = Color(0xFFF5C842);
  static const solarSoft = Color(0xFFFFF3C4);
  static const goldInk = Color(0xFF9A6700);
  static const success = Color(0xFF15803D);
  static const warning = Color(0xFFB45309);
  static const danger = Color(0xFFDC2626);

  // Backwards-compatible aliases (tuned for crisp readability on light surfaces)
  static const cyan = Color(0xFF0F172A);
  static const muted = inkSecondary;

  static ThemeData get light {
    const scheme = ColorScheme.light(
      primary: ink,
      onPrimary: Colors.white,
      secondary: solarGold,
      onSecondary: ink,
      surface: surface,
      onSurface: ink,
      surfaceContainerHighest: surfaceAlt,
      onSurfaceVariant: inkSecondary,
      outline: hairline,
      outlineVariant: surfaceMuted,
      error: danger,
      onError: Colors.white,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      dividerColor: hairline,
      dividerTheme: const DividerThemeData(color: hairline, thickness: 1, space: 1),
      appBarTheme: const AppBarTheme(
        backgroundColor: background,
        foregroundColor: ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: ink,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.4,
        ),
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.dark,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: Brightness.dark,
        ),
      ),
      cardTheme: CardThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: hairline, width: 1),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: hairline, width: 1),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: ink,
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: ink,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: const StadiumBorder(),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: ink,
          side: const BorderSide(color: Color(0x280A0A0C)),
          shape: const StadiumBorder(),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: ink,
          shape: const StadiumBorder(),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: ink,
          foregroundColor: Colors.white,
          elevation: 0,
          minimumSize: const Size(44, 48),
          shape: const StadiumBorder(),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        labelStyle: const TextStyle(color: inkSecondary),
        hintStyle: const TextStyle(color: inkTertiary),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: Color(0x220A0A0C)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: Color(0x220A0A0C)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: ink, width: 1.5),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surface,
        selectedColor: solarSoft,
        labelStyle: const TextStyle(color: ink, fontSize: 12, fontWeight: FontWeight.w600),
        side: const BorderSide(color: hairline),
        shape: const StadiumBorder(),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: solarGold,
        foregroundColor: ink,
        elevation: 1,
        shape: CircleBorder(),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? ink : Colors.white,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? solarGold : surfaceMuted,
        ),
      ),
      listTileTheme: const ListTileThemeData(
        iconColor: ink,
        textColor: ink,
      ),
      navigationBarTheme: const NavigationBarThemeData(
        backgroundColor: surface,
        indicatorColor: solarSoft,
        elevation: 0,
        labelTextStyle: WidgetStatePropertyAll(
          TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: ink),
        ),
      ),
    );
  }

  /// Legacy alias kept so any remaining references inherit the new white theme.
  static ThemeData get dark => light;
}
