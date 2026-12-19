import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';

abstract final class AppColors {
  static const background = Color(0xFFF6F7FB);
  static const surface = Color(0xFFFFFFFF);
  static const border = Color(0xFFE5E7EB);
  static const text = Color(0xFF1B1F3B);
  static const muted = Color(0xFF6B7280);
  static const primary = Color(0xFF4F46E5);
  static const primarySoft = Color(0xFFEEF0FF);
  static const secondary = Color(0xFF0EA5A4);
  static const secondarySoft = Color(0xFFDDF4F1);
  static const success = Color(0xFF0F766E);
  static const danger = Color(0xFFB42318);
  static const amber = Color(0xFFB45309);
  static const amberSoft = Color(0xFFFEF3C7);

  static const backgroundDark = Color(0xFF0F1220);
  static const surfaceDark = Color(0xFF181C2F);
  static const borderDark = Color(0xFF2A2F45);
  static const textDark = Color(0xFFECEEFF);
  static const mutedDark = Color(0xFF9AA1B9);
  static const primaryDark = Color(0xFF7C83FF);
  static const primarySoftDark = Color(0xFF23275A);
  static const secondaryDark = Color(0xFF2DD4BF);
  static const secondarySoftDark = Color(0xFF132B2A);
  static const dangerDark = Color(0xFFF97066);
  static const amberDark = Color(0xFFFBBF24);
  static const amberSoftDark = Color(0xFF3A2D10);
}

abstract final class AppTheme {
  static ThemeData get light => _theme(
        brightness: Brightness.light,
        background: AppColors.background,
        surface: AppColors.surface,
        border: AppColors.border,
        text: AppColors.text,
        muted: AppColors.muted,
        primary: AppColors.primary,
        primarySoft: AppColors.primarySoft,
        secondary: AppColors.secondary,
        secondarySoft: AppColors.secondarySoft,
        danger: AppColors.danger,
        amber: AppColors.amber,
        amberSoft: AppColors.amberSoft,
      );

  static ThemeData get dark => _theme(
        brightness: Brightness.dark,
        background: AppColors.backgroundDark,
        surface: AppColors.surfaceDark,
        border: AppColors.borderDark,
        text: AppColors.textDark,
        muted: AppColors.mutedDark,
        primary: AppColors.primaryDark,
        primarySoft: AppColors.primarySoftDark,
        secondary: AppColors.secondaryDark,
        secondarySoft: AppColors.secondarySoftDark,
        danger: AppColors.dangerDark,
        amber: AppColors.amberDark,
        amberSoft: AppColors.amberSoftDark,
      );

  static ThemeData _theme({
    required Brightness brightness,
    required Color background,
    required Color surface,
    required Color border,
    required Color text,
    required Color muted,
    required Color primary,
    required Color primarySoft,
    required Color secondary,
    required Color secondarySoft,
    required Color danger,
    required Color amber,
    required Color amberSoft,
  }) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: primary,
      onPrimary: brightness == Brightness.light ? Colors.white : const Color(0xFF0F1220),
      primaryContainer: primarySoft,
      onPrimaryContainer: primary,
      secondary: secondary,
      onSecondary: brightness == Brightness.light ? Colors.white : const Color(0xFF0F1220),
      secondaryContainer: secondarySoft,
      onSecondaryContainer: secondary,
      tertiary: amber,
      onTertiary: brightness == Brightness.light ? Colors.white : const Color(0xFF0F1220),
      tertiaryContainer: amberSoft,
      onTertiaryContainer: amber,
      error: danger,
      onError: Colors.white,
      errorContainer: danger.withValues(alpha: 0.12),
      onErrorContainer: danger,
      surface: surface,
      onSurface: text,
      onSurfaceVariant: muted,
      outline: border,
      outlineVariant: border,
      shadow: Colors.black,
      scrim: Colors.black,
      inverseSurface: text,
      onInverseSurface: surface,
      inversePrimary: primary,
      surfaceTint: primary,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      canvasColor: background,
      dividerColor: border,
      splashFactory: InkSparkle.splashFactory,
    );

    TextTheme textTheme = base.textTheme.apply(bodyColor: text, displayColor: text);
    try {
      textTheme = GoogleFonts.interTextTheme(textTheme);
    } catch (_) {
      // Offline or font unavailable: keep the default font.
    }
    textTheme = textTheme.copyWith(
      titleLarge: textTheme.titleLarge?.copyWith(fontSize: 24, fontWeight: FontWeight.w600, height: 1.2),
      titleMedium: textTheme.titleMedium?.copyWith(fontSize: 17, fontWeight: FontWeight.w600, height: 1.3),
      bodyLarge: textTheme.bodyLarge?.copyWith(fontSize: 14, fontWeight: FontWeight.w400, height: 1.4),
      bodyMedium: textTheme.bodyMedium?.copyWith(fontSize: 14, fontWeight: FontWeight.w400, height: 1.4),
      bodySmall: textTheme.bodySmall?.copyWith(fontSize: 12, fontWeight: FontWeight.w400, color: muted, height: 1.4),
      labelLarge: textTheme.labelLarge?.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
      labelMedium: textTheme.labelMedium?.copyWith(fontSize: 12, fontWeight: FontWeight.w600, color: muted),
      labelSmall: textTheme.labelSmall?.copyWith(fontSize: 12, fontWeight: FontWeight.w400, color: muted),
    );

    return base.copyWith(
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: text,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        titleTextStyle: textTheme.titleMedium?.copyWith(color: text),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: border),
        ),
      ),
      dividerTheme: DividerThemeData(color: border, thickness: 1, space: 24),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        hintStyle: textTheme.bodyMedium?.copyWith(color: muted),
        labelStyle: textTheme.bodyMedium?.copyWith(color: muted),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: border)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: border)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: primary, width: 1.4)),
        errorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: danger)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 52),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: textTheme.labelLarge,
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 52),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          side: BorderSide(color: border),
          foregroundColor: text,
          textStyle: textTheme.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          foregroundColor: primary,
          textStyle: textTheme.labelLarge,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          foregroundColor: text,
        ),
      ),
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: primary,
        inactiveTrackColor: border,
        thumbColor: primary,
        overlayColor: primary.withValues(alpha: 0.10),
        trackHeight: 4,
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: BorderSide(color: border),
        labelStyle: textTheme.labelMedium,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: muted,
        textColor: text,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: text,
        contentTextStyle: textTheme.bodyMedium?.copyWith(color: surface),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        titleTextStyle: textTheme.titleMedium?.copyWith(color: text),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: primary, linearTrackColor: border),
    );
  }
}
