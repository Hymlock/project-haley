import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

abstract final class HaleyDesign {
  static const gutter = 16.0;
  static const radius = 16.0;
  static const touch = 48.0;
  static const label = 14.0;

  // The type scale: small print, [label] for names and text, title, and headline.
  static const small = 12.0, title = 16.0, headline = 20.0;
  static const lift = 1.0;
  static Duration motion(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 280);
}

/// Haley design system — a premium "Slate" deep theme with indigo
/// accents, in both dark and light variants.
class AppTheme {
  AppTheme._();

  // Slate palette
  static const slate50 = Color(0xFFF8FAFC);
  static const slate100 = Color(0xFFF1F5F9);
  static const slate200 = Color(0xFFE2E8F0);
  static const slate300 = Color(0xFFCBD5E1);
  static const slate400 = Color(0xFF94A3B8);
  static const slate500 = Color(0xFF64748B);
  static const slate600 = Color(0xFF475569);
  static const slate700 = Color(0xFF334155);
  static const slate800 = Color(0xFF1E293B);
  static const slate900 = Color(0xFF101E2B);
  static const slate950 = Color(0xFF041018);

  // Brand accents
  static const indigo = Color(0xFF6366F1);
  static const indigoLight = Color(0xFFA3AEFF);
  static const success = Color(0xFF22C55E);
  static const danger = Color(0xFFEF4444);
  static const warning = Color(0xFFF59E0B);

  /// [seed]: the phone's colour under "Match my phone's theme"; null keeps Haley classic.
  static ThemeData dark({Color? seed}) {
    final scheme = ColorScheme.fromSeed(
      seedColor: seed ?? indigo,
      brightness: Brightness.dark,
      surface: slate900,
    ).copyWith(
      primary: seed ?? indigoLight,
      onPrimary: slate950,
      surface: slate900,
      surfaceContainerHighest: slate800,
      onSurface: slate100,
      onSurfaceVariant: slate400,
      outline: slate700,
    );
    return _base(scheme).copyWith(
      scaffoldBackgroundColor: slate950,
      cardColor: slate900,
    );
  }

  static ThemeData light({Color? seed}) {
    final scheme = ColorScheme.fromSeed(
      seedColor: seed ?? indigo,
      brightness: Brightness.light,
      surface: slate50,
    ).copyWith(
      primary: seed == null ? const Color(0xFF4F46E5) : null,
      surface: slate50,
      surfaceContainerHighest: Colors.white,
      onSurface: slate900,
      onSurfaceVariant: slate600,
      outline: slate300,
    );
    return _base(scheme).copyWith(
      scaffoldBackgroundColor: slate50,
      cardColor: Colors.white,
    );
  }

  /// Dark clock and battery on a light page, light ones on a dark page.
  static SystemUiOverlayStyle overlay(Brightness page) =>
      (page == Brightness.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(statusBarColor: Colors.transparent);

  static ThemeData _base(ColorScheme scheme) {
    return ThemeData(
      useMaterial3: true,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(minimumSize: const Size.square(HaleyDesign.touch)),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(minimumSize: const Size.square(HaleyDesign.touch)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HaleyDesign.radius)),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: scheme.inverseSurface, borderRadius: BorderRadius.circular(10)),
        textStyle: TextStyle(color: scheme.onInverseSurface, fontSize: HaleyDesign.label),
      ),
      colorScheme: scheme,
      appBarTheme: AppBarTheme(
        // The bars are clear, so the clock and battery go by the page under them, not by the bar.
        systemOverlayStyle: overlay(scheme.brightness),
        centerTitle: false,
        elevation: 0,
        backgroundColor: Colors.transparent,
        foregroundColor: scheme.onSurface,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(HaleyDesign.radius),
          side: BorderSide(color: scheme.outline.withValues(alpha: 0.4)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(26),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(26),
          borderSide: BorderSide(color: scheme.outline.withValues(alpha: 0.5)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(26),
          borderSide: BorderSide(color: scheme.primary, width: 1.6),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        elevation: HaleyDesign.lift,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(minimumSize: const Size(64, HaleyDesign.touch)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(64, HaleyDesign.touch),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        side: BorderSide(color: scheme.outline.withValues(alpha: 0.5)),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outline.withValues(alpha: 0.4),
        thickness: 1,
      ),
    );
  }
}
