import 'package:material_ui/material_ui.dart';

/// The Instrument Sans type scale from DESIGN.md §3. Each style sets both `fontWeight` and the
/// variable `wght`/`wdth` axes, and `tnum` where the scale asks for it. Colours are applied by
/// the caller (or the theme's default text colour).
abstract final class BasalType {
  static const family = 'Instrument Sans';

  static TextStyle _style({
    required double size,
    required double line,
    required int weight,
    double width = 100,
    bool tnum = false,
    double trackingPct = 0,
  }) => TextStyle(
    fontFamily: family,
    fontSize: size,
    height: line / size,
    fontWeight: FontWeight.values[(weight ~/ 100) - 1],
    fontVariations: [
      FontVariation('wght', weight.toDouble()),
      FontVariation('wdth', width),
    ],
    fontFeatures: tnum ? const [FontFeature.tabularFigures()] : null,
    letterSpacing: trackingPct == 0 ? null : size * trackingPct / 100,
    leadingDistribution: TextLeadingDistribution.even,
  );

  /// 56/60, 500, `tnum`, tracking −1.5%: the number in a hero ring, hero values.
  static final display = _style(
    size: 56,
    line: 60,
    weight: 500,
    tnum: true,
    trackingPct: -1.5,
  );

  /// 28/34, 600, tracking −0.5%: screen titles.
  static final headline = _style(
    size: 28,
    line: 34,
    weight: 600,
    trackingPct: -0.5,
  );

  /// 20/26, 600: section headings.
  static final title = _style(size: 20, line: 26, weight: 600);

  /// 22/28, 600, `tnum`: metric values in rows and tiles.
  static final value = _style(size: 22, line: 28, weight: 600, tnum: true);

  /// 17/24, 400: the insight sentence under a score.
  static final bodyLarge = _style(size: 17, line: 24, weight: 400);

  /// 15/22, 400: running text, list rows.
  static final body = _style(size: 15, line: 22, weight: 400);

  /// 13/18, 500: metric names, chip and button labels.
  static final label = _style(size: 13, line: 18, weight: 500);

  /// [label] at weight 600: the verdict next to an out-of-range value.
  static final labelStrong = _style(size: 13, line: 18, weight: 600);

  /// 12/16, 500, width 92, `tnum`: axis labels, timestamps, units, legends.
  static final caption = _style(
    size: 12,
    line: 16,
    weight: 500,
    width: 92,
    tnum: true,
  );
}
