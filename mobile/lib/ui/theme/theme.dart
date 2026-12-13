import 'package:material_ui/material_ui.dart';

import 'colors.dart';
import 'tokens.dart';
import 'type.dart';

export 'colors.dart';
export 'tokens.dart';
export 'icons.dart';
export 'type.dart';

/// ThemeData for one brightness, built only from the tokens.
ThemeData buildTheme(BasalColors c) {
  final scheme = ColorScheme(
    brightness: c.brightness,
    primary: c.text,
    onPrimary: c.surface,
    secondary: c.accent,
    onSecondary: c.surface,
    error: c.error,
    onError: c.surface,
    surface: c.surface,
    onSurface: c.text,
    onSurfaceVariant: c.textMuted,
    surfaceContainerLowest: c.bg,
    surfaceContainerLow: c.surface,
    surfaceContainer: c.surface,
    surfaceContainerHigh: c.surface,
    surfaceContainerHighest: c.sunken,
    outline: c.border,
    outlineVariant: c.border,
    shadow: c.text,
    surfaceTint: Colors.transparent,
  );
  TextStyle t(TextStyle s, Color color) => s.copyWith(color: color);
  final textTheme = TextTheme(
    displayLarge: t(BasalType.display, c.text),
    displayMedium: t(BasalType.display, c.text),
    displaySmall: t(BasalType.display, c.text),
    headlineLarge: t(BasalType.headline, c.text),
    headlineMedium: t(BasalType.headline, c.text),
    headlineSmall: t(BasalType.headline, c.text),
    titleLarge: t(BasalType.title, c.text),
    titleMedium: t(BasalType.bodyLarge, c.text),
    titleSmall: t(BasalType.label, c.text),
    bodyLarge: t(BasalType.bodyLarge, c.text),
    bodyMedium: t(BasalType.body, c.text),
    bodySmall: t(BasalType.caption, c.textMuted),
    labelLarge: t(BasalType.label, c.text),
    labelMedium: t(BasalType.label, c.text),
    labelSmall: t(BasalType.caption, c.textMuted),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: c.brightness,
    colorScheme: scheme,
    fontFamily: BasalType.family,
    textTheme: textTheme,
    scaffoldBackgroundColor: c.bg,
    canvasColor: c.bg,
    dividerColor: c.border,
    splashFactory: NoSplash.splashFactory,
    highlightColor: c.sunken.withValues(alpha: 0.6),
    hoverColor: c.sunken.withValues(alpha: 0.4),
    focusColor: c.accent.withValues(alpha: 0.16),
    extensions: [c],
    dividerTheme: DividerThemeData(color: c.border, thickness: 1, space: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: c.bg,
      foregroundColor: c.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: t(BasalType.title, c.text),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: Colors.transparent,
      elevation: 0,
      height: 64,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => t(
          BasalType.caption,
          s.contains(WidgetState.selected) ? c.text : c.textMuted,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(
          size: 24,
          color: s.contains(WidgetState.selected) ? c.accent : c.textMuted,
        ),
      ),
    ),
    iconTheme: IconThemeData(color: c.textMuted, size: 20),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: c.accent),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.accent,
      selectionColor: c.accent.withValues(alpha: 0.24),
      selectionHandleColor: c.accent,
    ),
    datePickerTheme: DatePickerThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      headerBackgroundColor: c.surface,
      headerForegroundColor: c.text,
      shape: RoundedRectangleBorder(borderRadius: Radii.surfaceRadius),
      dayStyle: BasalType.label,
      yearStyle: BasalType.label,
      todayForegroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.surface : c.accent,
      ),
      todayBorder: BorderSide(color: c.accent),
      dayForegroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? c.surface
            : s.contains(WidgetState.disabled)
            ? c.textFaint
            : c.text,
      ),
      dayBackgroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.text : null,
      ),
      cancelButtonStyle: TextButton.styleFrom(
        foregroundColor: c.accent,
        textStyle: BasalType.label,
        shape: Radii.pill,
      ),
      confirmButtonStyle: TextButton.styleFrom(
        foregroundColor: c.accent,
        textStyle: BasalType.label,
        shape: Radii.pill,
      ),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(),
  );
}
