import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

/// Единая дизайн-система приложения в стиле **iOS 27.2.1**
/// (Liquid Glass surfaces, Inset Grouped карточки, Squircle-иконки,
/// капсульные элементы, плавные Cupertino-переходы).
class AppTheme {
  /// true на десктопах (Windows / macOS / Linux): используется нативная
  /// графитовая палитра (macOS Tahoe / Liquid Glass) без «чёрных дыр» на LCD.
  static bool get isDesktopPlatform =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  // ── Dark mode colors (iOS 27.2.1 Liquid Glass midnight slate — без «чёрных дыр») ──
  static const Color darkBackground = Color(0xFF0D121F);
  static const Color secondaryDarkBackground = Color(0xFF171E2E); // secondarySystemBackground
  static const Color tertiaryDarkBackground = Color(0xFF222B40); // tertiarySystemBackground
  static const Color quaternaryDarkBackground = Color(0xFF2E3852);

  static const Color desktopDarkBackground = Color(0xFF101624);
  static const Color desktopSecondaryDarkBackground = Color(0xFF1A2234);
  static const Color desktopTertiaryDarkBackground = Color(0xFF242E45);

  static Color get effectiveDarkBackground =>
      isDesktopPlatform ? desktopDarkBackground : darkBackground;

  static Color get effectiveDarkSurface =>
      isDesktopPlatform ? desktopSecondaryDarkBackground : secondaryDarkBackground;

  static Color get effectiveDarkFieldFill =>
      isDesktopPlatform ? desktopTertiaryDarkBackground : tertiaryDarkBackground;

  // ── Light mode colors (iOS grouped palette) ──
  static const Color lightBackground = Color(0xFFF2F2F7); // systemGroupedBackground
  static const Color secondaryLightBackground = Color(0xFFFFFFFF);
  static const Color tertiaryLightBackground = Color(0xFFE5E5EA);

  // ── Semantic iOS system colors ──
  static const Color primaryBlue = Color(0xFF0A84FF); // systemBlue (dark)
  static const Color primaryBlueLight = Color(0xFF007AFF); // systemBlue (light)
  static const Color successGreen = Color(0xFF30D158); // systemGreen (dark)
  static const Color successGreenLight = Color(0xFF34C759); // systemGreen (light)
  static const Color warningOrange = Color(0xFFFF9F0A); // systemOrange (dark)
  static const Color warningOrangeLight = Color(0xFFFF9500); // systemOrange (light)
  static const Color errorRed = Color(0xFFFF453A); // systemRed (dark)
  static const Color errorRedLight = Color(0xFFFF3B30); // systemRed (light)
  static const Color systemIndigo = Color(0xFF5E5CE6);
  static const Color systemPurple = Color(0xFFBF5AF2);
  static const Color systemTeal = Color(0xFF64D2FF);
  static const Color systemMint = Color(0xFF00C7BE);
  static const Color systemPink = Color(0xFFFF375F);
  static const Color cardBackground = Color(0xFF1C1C1E);

  // ── Geometry tokens (iOS 27.2.1) ──
  static const double cardPadding = 14.0;
  static const double cardCornerRadius = 20.0;
  static const double dialogCornerRadius = 24.0;
  static const double sheetCornerRadius = 26.0;
  static const double fieldCornerRadius = 14.0;
  static const double pillCornerRadius = 22.0;
  static const double cardBorderWidth = 0.75;

  // ── Adaptive helpers ──
  static Color accent(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? primaryBlue
          : primaryBlueLight;

  static Color green(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? successGreen
          : successGreenLight;

  static Color orange(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? warningOrange
          : warningOrangeLight;

  static Color red(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? errorRed
          : errorRedLight;

  static Color glassBorder(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? Colors.white.withAlpha(isDesktopPlatform ? 32 : 24)
          : Colors.black.withAlpha(16);

  static Color subtleFill(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? Colors.white.withAlpha(16)
          : Colors.black.withAlpha(10);

  /// Адаптивный горизонтальный отступ экрана — на десктопе заполняем окно
  /// естественно, без чёрных пустых полос по бокам.
  static double pageHorizontalPadding(double width) {
    if (width >= 1440) return 28;
    if (width >= 900) return 20;
    return 14;
  }

  /// Адаптивная ширина модальных диалогов создания/редактирования.
  static double dialogWidth(BuildContext context, {double maxWidth = 640}) {
    final screenW = MediaQuery.sizeOf(context).width;
    return (screenW - 32).clamp(280.0, maxWidth);
  }

  static List<BoxShadow>? cardShadow(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? null
          : [
              BoxShadow(
                color: Colors.black.withAlpha(10),
                blurRadius: 12,
                offset: const Offset(0, 3),
              ),
            ];

  static const PageTransitionsTheme _iosPageTransitions = PageTransitionsTheme(
    builders: {
      TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
      TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
      TargetPlatform.android: CupertinoPageTransitionsBuilder(),
      TargetPlatform.windows: CupertinoPageTransitionsBuilder(),
      TargetPlatform.linux: CupertinoPageTransitionsBuilder(),
    },
  );

  static final ActionIconThemeData _iosActionIcons = ActionIconThemeData(
    backButtonIconBuilder: (context) => Icon(
      Icons.arrow_back_ios_new_rounded,
      size: 20,
      color: Theme.of(context).colorScheme.onSurface,
    ),
    closeButtonIconBuilder: (context) => Icon(
      Icons.close_rounded,
      size: 21,
      color: Theme.of(context).colorScheme.onSurface,
    ),
  );

  // ═════════════════════════════════════════════════════════════════════════
  // DARK THEME (iOS 27.2.1)
  // ═════════════════════════════════════════════════════════════════════════
  static ThemeData get darkTheme {
    final scaffoldBg = effectiveDarkBackground;
    final surface = effectiveDarkSurface;
    final fieldFill = effectiveDarkFieldFill;
    final border = Colors.white.withAlpha(isDesktopPlatform ? 28 : 22);

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      primaryColor: primaryBlue,
      scaffoldBackgroundColor: scaffoldBg,
      pageTransitionsTheme: _iosPageTransitions,
      actionIconTheme: _iosActionIcons,
      colorScheme: ColorScheme.dark(
        primary: primaryBlue,
        secondary: systemIndigo,
        surface: surface,
        surfaceContainerHighest: fieldFill,
        surfaceContainerHigh: const Color(0xFF242429),
        error: errorRed,
        onSurface: Colors.white,
        onSurfaceVariant: const Color(0xFFAEAEB2),
        outline: const Color(0xFF3A3A3C),
        outlineVariant: const Color(0xFF2C2C2E),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scaffoldBg,
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        centerTitle: true,
        titleTextStyle: const TextStyle(
          color: Colors.white,
          fontSize: 17,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.25,
        ),
        iconTheme: const IconThemeData(color: Colors.white, size: 22),
      ),
      cardTheme: CardThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(cardCornerRadius),
          side: BorderSide(color: border, width: cardBorderWidth),
        ),
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(dialogCornerRadius),
          side: BorderSide(color: Colors.white.withAlpha(28), width: 0.8),
        ),
        titleTextStyle: const TextStyle(
          color: Colors.white,
          fontSize: 18,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
        contentTextStyle: TextStyle(
          color: Colors.white.withAlpha(195),
          fontSize: 14.5,
          height: 1.4,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        constraints: const BoxConstraints(maxWidth: 760),
        dragHandleColor: Colors.white.withAlpha(65),
        dragHandleSize: const Size(38, 4),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(sheetCornerRadius)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: fieldFill,
        contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(fieldCornerRadius),
          borderSide: BorderSide(color: border, width: 0.8),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(fieldCornerRadius),
          borderSide: BorderSide(color: border, width: 0.8),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(fieldCornerRadius),
          borderSide: const BorderSide(color: primaryBlue, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(fieldCornerRadius),
          borderSide: const BorderSide(color: errorRed, width: 1.2),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(fieldCornerRadius),
          borderSide: const BorderSide(color: errorRed, width: 1.5),
        ),
        labelStyle: const TextStyle(color: Color(0xFFAEAEB2), fontSize: 14),
        hintStyle: TextStyle(color: Colors.white.withAlpha(105), fontSize: 14.5),
        floatingLabelStyle: const TextStyle(color: primaryBlue, fontWeight: FontWeight.w600),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: primaryBlue,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: -0.15),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primaryBlue,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: -0.15),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: primaryBlue,
          side: BorderSide(color: Colors.white.withAlpha(35)),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: primaryBlue,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: primaryBlue,
        foregroundColor: Colors.white,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: fieldFill,
        selectedColor: primaryBlue.withAlpha(55),
        side: BorderSide(color: border, width: 0.75),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        labelStyle: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500),
      ),
      tabBarTheme: TabBarThemeData(
        indicatorColor: primaryBlue,
        labelColor: primaryBlue,
        unselectedLabelColor: const Color(0xFF8E8E93),
        dividerColor: Colors.white.withAlpha(18),
        labelStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
        unselectedLabelStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.all(Colors.white),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? successGreen : quaternaryDarkBackground,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF2C2C2E),
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Colors.white.withAlpha(24)),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: const Color(0xFF242426),
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Colors.white.withAlpha(26), width: 0.8),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: Colors.white.withAlpha(18),
        thickness: 0.75,
        space: 1,
      ),
      listTileTheme: const ListTileThemeData(
        iconColor: Color(0xFFAEAEB2),
        contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: primaryBlue,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: primaryBlue.withAlpha(42),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (s) => TextStyle(
            fontSize: 11.5,
            fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
            color: s.contains(WidgetState.selected) ? primaryBlue : const Color(0xFF8E8E93),
          ),
        ),
      ),
      textTheme: const TextTheme(
        headlineMedium: TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
          color: Colors.white,
        ),
        titleMedium: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
          color: Colors.white,
        ),
        bodyMedium: TextStyle(
          fontSize: 15,
          color: Color(0xFFE5E5EA),
        ),
        labelSmall: TextStyle(
          fontSize: 12.5,
          color: Color(0xFFAEAEB2),
        ),
      ),
    );
  }

  // ═════════════════════════════════════════════════════════════════════════
  // LIGHT THEME (iOS 27.2.1)
  // ═════════════════════════════════════════════════════════════════════════
  static ThemeData get lightTheme {
    const scaffoldBg = Color(0xFFF2F2F7);
    const surfaceColor = Color(0xFFFFFFFF);
    const fieldFill = Color(0xFFF2F2F7);
    const borderColor = Color(0xFFD6D6DC);
    const labelColor = Color(0xFF1C1C1E);
    const secondaryLabel = Color(0xFF3C3C43);
    const tertiaryLabel = Color(0xFF8E8E93);

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      primaryColor: primaryBlueLight,
      scaffoldBackgroundColor: scaffoldBg,
      pageTransitionsTheme: _iosPageTransitions,
      actionIconTheme: _iosActionIcons,
      colorScheme: const ColorScheme.light(
        primary: primaryBlueLight,
        secondary: Color(0xFF5856D6),
        surface: surfaceColor,
        surfaceContainerHighest: fieldFill,
        surfaceContainerHigh: Color(0xFFEBEBF0),
        error: errorRedLight,
        onSurface: labelColor,
        onSurfaceVariant: Color(0xFF6C6C70),
        outline: borderColor,
        outlineVariant: Color(0xFFE5E5EA),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: scaffoldBg,
        foregroundColor: labelColor,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        centerTitle: true,
        titleTextStyle: TextStyle(
          color: labelColor,
          fontSize: 17,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.25,
        ),
        iconTheme: IconThemeData(color: labelColor, size: 22),
      ),
      cardTheme: CardThemeData(
        color: surfaceColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shadowColor: Colors.black.withAlpha(12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(cardCornerRadius),
          side: BorderSide(color: Colors.black.withAlpha(15), width: cardBorderWidth),
        ),
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surfaceColor,
        surfaceTintColor: Colors.transparent,
        elevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(dialogCornerRadius),
          side: BorderSide(color: Colors.black.withAlpha(14), width: 0.75),
        ),
        titleTextStyle: const TextStyle(
          color: labelColor,
          fontSize: 18,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
        contentTextStyle: const TextStyle(
          color: secondaryLabel,
          fontSize: 14.5,
          height: 1.4,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surfaceColor,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        constraints: const BoxConstraints(maxWidth: 760),
        dragHandleColor: Colors.black.withAlpha(45),
        dragHandleSize: const Size(38, 4),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(sheetCornerRadius)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: fieldFill,
        contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(fieldCornerRadius),
          borderSide: const BorderSide(color: borderColor, width: 0.8),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(fieldCornerRadius),
          borderSide: const BorderSide(color: borderColor, width: 0.8),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(fieldCornerRadius),
          borderSide: const BorderSide(color: primaryBlueLight, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(fieldCornerRadius),
          borderSide: const BorderSide(color: errorRedLight, width: 1.2),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(fieldCornerRadius),
          borderSide: const BorderSide(color: errorRedLight, width: 1.5),
        ),
        labelStyle: const TextStyle(color: tertiaryLabel, fontSize: 14),
        hintStyle: const TextStyle(color: tertiaryLabel, fontSize: 14.5),
        floatingLabelStyle: const TextStyle(color: primaryBlueLight, fontWeight: FontWeight.w600),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: primaryBlueLight,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: -0.15),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primaryBlueLight,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: -0.15),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: primaryBlueLight,
          side: const BorderSide(color: borderColor),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: primaryBlueLight,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: primaryBlueLight,
        foregroundColor: Colors.white,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surfaceColor,
        selectedColor: primaryBlueLight.withAlpha(32),
        side: const BorderSide(color: borderColor, width: 0.75),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        labelStyle: const TextStyle(color: labelColor, fontSize: 13, fontWeight: FontWeight.w500),
      ),
      tabBarTheme: TabBarThemeData(
        indicatorColor: primaryBlueLight,
        labelColor: primaryBlueLight,
        unselectedLabelColor: tertiaryLabel,
        dividerColor: Colors.black.withAlpha(16),
        labelStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
        unselectedLabelStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.all(Colors.white),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? successGreenLight : const Color(0xFFD1D1D6),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: labelColor,
        contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surfaceColor,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: Colors.black.withAlpha(15), width: 0.75),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: Colors.black.withAlpha(16),
        thickness: 0.75,
        space: 1,
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: fieldFill,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(fieldCornerRadius),
            borderSide: const BorderSide(color: borderColor, width: 0.8),
          ),
        ),
      ),
      listTileTheme: const ListTileThemeData(
        iconColor: tertiaryLabel,
        contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: primaryBlueLight,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surfaceColor,
        surfaceTintColor: Colors.transparent,
        indicatorColor: primaryBlueLight.withAlpha(28),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (s) => TextStyle(
            fontSize: 11.5,
            fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500,
            color: s.contains(WidgetState.selected) ? primaryBlueLight : tertiaryLabel,
          ),
        ),
      ),
      textTheme: const TextTheme(
        headlineMedium: TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
          color: labelColor,
        ),
        titleMedium: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.2,
          color: labelColor,
        ),
        bodyMedium: TextStyle(
          fontSize: 15,
          color: secondaryLabel,
        ),
        labelSmall: TextStyle(
          fontSize: 12.5,
          color: tertiaryLabel,
        ),
      ),
    );
  }
}
