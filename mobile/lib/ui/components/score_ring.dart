import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

/// A 270° ring that opens at the bottom (DESIGN.md §6). The fill sweeps from 0 to its value in
/// 600 ms on first load (at once under reduced motion). A 3px `textMuted` tick, 2px longer
/// than the track is wide, marks the 30-day average. The track colour is `colors.track`.
///
/// Small rings (72px, stroke 8: the Today trio) put the value and label below the ring; the
/// hero ring (200px, stroke 14) holds the value in `display` with the label under it.
class ScoreRing extends StatelessWidget {
  const ScoreRing({
    super.key,
    required this.color,
    required this.semanticLabel,
    this.progress,
    this.value,
    this.label,
    this.reason,
    this.average,
    this.hero = false,
    this.onWash = false,
  });

  final Color color;

  /// 0..1 fill, or null for an empty track.
  final double? progress;

  /// The number shown ("72", "8,412"), or null for "–".
  final String? value;

  /// "Recovered", "of 8,000", "Sleep".
  final String? label;

  /// Why there is no value ("Needs 7 days").
  final String? reason;

  /// 30-day average as 0..1 of the ring, or null for no tick.
  final double? average;

  final bool hero;

  /// Drawn on the sky wash (Recovery detail): the track uses `border` in both themes, since
  /// `sunken` vanishes on the light wash.
  final bool onWash;
  final String semanticLabel;

  static const smallSize = 72.0;
  static const heroSize = 200.0;
  static const smallStroke = 8.0;
  static const heroStroke = 14.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final size = hero ? heroSize : smallSize;
    final stroke = hero ? heroStroke : smallStroke;
    final target = (progress ?? 0).clamp(0.0, 1.0);
    final ring = TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: target),
      duration: context.motion(Motion.sweep),
      curve: Motion.curve,
      builder: (context, t, child) => CustomPaint(
        size: Size.square(size),
        painter: ScoreRingPainter(
          progress: progress == null ? null : t,
          average: average,
          stroke: stroke,
          track: onWash ? c.border : c.track,
          fill: color,
          tick: c.textMuted,
        ),
        child: child,
      ),
      // Small rings keep their centre empty; the value (or "–") sits in the value line
      // below, so the three labels in the trio stay on one baseline.
      child: SizedBox.square(
        dimension: size,
        child: hero
            ? Padding(
                padding: EdgeInsets.all(stroke + Space.s16),
                child: _heroCentre(c),
              )
            : null,
      ),
    );
    final below = hero ? null : _smallBelow(c);
    return Semantics(
      label: semanticLabel,
      container: true,
      child: ExcludeSemantics(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ring,
            if (below != null) ...[const SizedBox(height: Space.s8), below],
          ],
        ),
      ),
    );
  }

  Widget _smallBelow(BasalColors c) {
    final v = value;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          v ?? '–',
          textAlign: TextAlign.center,
          style: BasalType.value.copyWith(
            color: v == null ? c.textMuted : c.text,
          ),
        ),
        if (label != null)
          Text(
            label!,
            textAlign: TextAlign.center,
            style: BasalType.label.copyWith(color: c.textMuted),
          ),
        if (v == null && reason != null)
          Text(
            reason!,
            textAlign: TextAlign.center,
            style: BasalType.caption.copyWith(color: c.textMuted),
          ),
      ],
    );
  }

  Widget _heroCentre(BasalColors c) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value ?? '–',
          style: BasalType.display.copyWith(
            color: value == null ? c.textMuted : c.text,
          ),
        ),
        if (value != null && label != null)
          Text(label!, style: BasalType.label.copyWith(color: c.textMuted)),
        if (value == null && reason != null)
          Text(reason!, style: BasalType.label.copyWith(color: c.textMuted)),
      ],
    ),
  );
}

class ScoreRingPainter extends CustomPainter {
  ScoreRingPainter({
    required this.progress,
    required this.average,
    required this.stroke,
    required this.track,
    required this.fill,
    required this.tick,
  });

  /// Current (animated) fill 0..1, or null for an empty track.
  final double? progress;
  final double? average;
  final double stroke;
  final Color track;
  final Color fill;
  final Color tick;

  static const _start = math.pi * 3 / 4; // 135°: bottom left
  static const _sweep = math.pi * 3 / 2; // 270°

  @override
  void paint(Canvas canvas, Size size) {
    // Inset by one extra pixel so the average tick (track width + 2) stays inside.
    final inset = stroke / 2 + 1;
    final rect = Rect.fromLTWH(
      inset,
      inset,
      size.width - inset * 2,
      size.height - inset * 2,
    );
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, _start, _sweep, false, base..color = track);
    final p = progress;
    if (p != null && p > 0) {
      canvas.drawArc(rect, _start, _sweep * p, false, base..color = fill);
    }
    final avg = average;
    if (avg != null) {
      final a = _start + _sweep * avg.clamp(0.0, 1.0);
      final centre = rect.center;
      final r = rect.width / 2;
      final dir = Offset(math.cos(a), math.sin(a));
      // 3px wide, spanning the track plus 1px each side, so it reads on track and fill.
      canvas.drawLine(
        centre + dir * (r - stroke / 2 - 1),
        centre + dir * (r + stroke / 2 + 1),
        Paint()
          ..color = tick
          ..strokeWidth = 3,
      );
    }
  }

  @override
  bool shouldRepaint(ScoreRingPainter old) =>
      old.progress != progress ||
      old.average != average ||
      old.track != track ||
      old.fill != fill ||
      old.tick != tick;
}
