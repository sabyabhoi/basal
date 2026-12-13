import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

/// Every colour token in DESIGN.md §2, for one brightness. Widgets read colours from here
/// (`context.colors`), never from literals.
@immutable
class BasalColors extends ThemeExtension<BasalColors> {
  const BasalColors({
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.sunken,
    required this.border,
    required this.text,
    required this.textMuted,
    required this.textFaint,
    required this.accent,
    required this.attention,
    required this.error,
    required this.skyTop,
    required this.sleep,
    required this.recovery,
    required this.steps,
    required this.vitals,
    required this.stageAwake,
    required this.stageRem,
    required this.stageLight,
    required this.stageDeep,
    required this.bandOpacity,
  });

  static const light = BasalColors(
    brightness: Brightness.light,
    bg: Color(0xFFF4F7FB),
    surface: Color(0xFFFCFEFF),
    sunken: Color(0xFFE9EDF2),
    border: Color(0xFFD9DFE5),
    text: Color(0xFF161B22),
    textMuted: Color(0xFF585E66),
    textFaint: Color(0xFF7B8187),
    accent: Color(0xFF1666AA),
    attention: Color(0xFFAE6700),
    error: Color(0xFFBA3535),
    skyTop: Color(0xFFC9E2F2),
    sleep: Color(0xFF6A55B8),
    recovery: Color(0xFF1A8A51),
    steps: Color(0xFFC26300),
    vitals: Color(0xFFCA4459),
    stageAwake: Color(0xFFD17236),
    stageRem: Color(0xFF1990B5),
    stageLight: Color(0xFF3B6CBF),
    stageDeep: Color(0xFF483A9A),
    bandOpacity: 0.14,
  );

  static const dark = BasalColors(
    brightness: Brightness.dark,
    bg: Color(0xFF0A1018),
    surface: Color(0xFF131A24),
    sunken: Color(0xFF050911),
    border: Color(0xFF282E38),
    text: Color(0xFFEBEFF2),
    textMuted: Color(0xFFA2A8B1),
    textFaint: Color(0xFF7A8189),
    accent: Color(0xFF7FBEF3),
    attention: Color(0xFFEEB154),
    error: Color(0xFFF47B74),
    skyTop: Color(0xFF22233E),
    sleep: Color(0xFFA495F0),
    recovery: Color(0xFF5CCB89),
    steps: Color(0xFFF8A052),
    vitals: Color(0xFFEF7D88),
    stageAwake: Color(0xFFF5AB77),
    stageRem: Color(0xFF6CCDEA),
    stageLight: Color(0xFF639BE1),
    stageDeep: Color(0xFF7B67CC),
    bandOpacity: 0.18,
  );

  final Brightness brightness;
  final Color bg;
  final Color surface;
  final Color sunken;
  final Color border;
  final Color text;
  final Color textMuted;
  final Color textFaint;
  final Color accent;
  final Color attention;
  final Color error;
  final Color skyTop;

  final Color sleep;
  final Color recovery;
  final Color steps;
  final Color vitals;

  final Color stageAwake;
  final Color stageRem;
  final Color stageLight;
  final Color stageDeep;

  /// The baseline band: the metric colour at 14% (light) or 18% (dark), no stroke.
  final double bandOpacity;

  Color band(Color metric) => metric.withValues(alpha: bandOpacity);

  /// Grouped surfaces: a soft tinted two-layer shadow in light, none in dark (surfaces stand
  /// out by lightness). Blur only, never spread.
  List<BoxShadow> get surfaceShadow =>
      brightness == Brightness.dark ? const [] : [_smallShadow, _largeShadow];

  /// Small controls on a track (the segmented thumb): the small layer only.
  List<BoxShadow> get thumbShadow =>
      brightness == Brightness.dark ? const [] : [_smallShadow];

  BoxShadow get _smallShadow => BoxShadow(
    color: text.withValues(alpha: 0.04),
    offset: const Offset(0, 1),
    blurRadius: 2,
  );

  BoxShadow get _largeShadow => BoxShadow(
    color: text.withValues(alpha: 0.05),
    offset: const Offset(0, 8),
    blurRadius: 24,
  );

  /// Score ring and RangeBar tracks. `sunken` all but vanishes on the dark `surface` (and
  /// swallows the 18% band), so dark uses `border`.
  Color get track => brightness == Brightness.dark ? border : sunken;

  @override
  BasalColors copyWith() => this;

  @override
  BasalColors lerp(BasalColors? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return BasalColors(
      brightness: t < 0.5 ? brightness : other.brightness,
      bg: c(bg, other.bg),
      surface: c(surface, other.surface),
      sunken: c(sunken, other.sunken),
      border: c(border, other.border),
      text: c(text, other.text),
      textMuted: c(textMuted, other.textMuted),
      textFaint: c(textFaint, other.textFaint),
      accent: c(accent, other.accent),
      attention: c(attention, other.attention),
      error: c(error, other.error),
      skyTop: c(skyTop, other.skyTop),
      sleep: c(sleep, other.sleep),
      recovery: c(recovery, other.recovery),
      steps: c(steps, other.steps),
      vitals: c(vitals, other.vitals),
      stageAwake: c(stageAwake, other.stageAwake),
      stageRem: c(stageRem, other.stageRem),
      stageLight: c(stageLight, other.stageLight),
      stageDeep: c(stageDeep, other.stageDeep),
      bandOpacity: lerpDouble(bandOpacity, other.bandOpacity, t)!,
    );
  }
}
