import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/copy.dart';
import '../../format/format.dart';
import '../theme/theme.dart';
import 'range_bar.dart';

/// Stage colours. Classic sleeps reuse Awake, Light (Restless) and Deep (Asleep).
Color stageColor(BasalColors c, SleepStage s) => switch (s) {
  SleepStage.awake => c.stageAwake,
  SleepStage.rem => c.stageRem,
  SleepStage.light || SleepStage.restless => c.stageLight,
  SleepStage.deep || SleepStage.asleep => c.stageDeep,
};

/// Rows top to bottom (Awake, REM, Light, Deep; or Awake, Restless, Asleep). Each segment is a
/// block in its stage colour with 3px corners and 1px `border` connectors. Bed and wake times
/// sit at the ends with `moon` and `sun-horizon`. [highlight] dims other stages to 30%.
class Hypnogram extends StatelessWidget {
  const Hypnogram({
    super.key,
    required this.session,
    this.highlight,
    this.semanticLabel,
  });

  final SleepSession session;
  final SleepStage? highlight;
  final String? semanticLabel;

  static const rowHeight = 28.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final rows = session.rows;
    final label =
        semanticLabel ??
        'Sleep stages from ${formatTime(session.start.wall, use24h: use24h)} '
            'to ${formatTime(session.end.wall, use24h: use24h)}: '
            '${[for (final s in rows) '${s.label} ${formatDuration(session.minutesIn(s))}'].join(', ')}';
    final caption = BasalType.caption.copyWith(color: c.textMuted);
    return Semantics(
      label: label,
      container: true,
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 64,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final s in rows)
                        SizedBox(
                          height: rowHeight,
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              s.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: caption,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: CustomPaint(
                    size: Size(double.infinity, rowHeight * rows.length),
                    painter: HypnogramPainter(
                      segments: session.segments,
                      rows: rows,
                      start: session.start.instant,
                      end: session.end.instant,
                      highlight: highlight,
                      colorOf: (s) => stageColor(c, s),
                      connector: c.border,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: Space.s8),
            // Bed time aligned to the plot start, wake time to the plot end.
            Row(
              children: [
                const SizedBox(width: 64),
                Icon(Ph.moon, size: 16, color: c.textMuted),
                const SizedBox(width: Space.s4),
                Expanded(
                  child: Text(
                    formatTime(session.start.wall, use24h: use24h),
                    maxLines: 1,
                    style: caption,
                  ),
                ),
                Expanded(
                  child: Text(
                    formatTime(session.end.wall, use24h: use24h),
                    maxLines: 1,
                    textAlign: TextAlign.end,
                    style: caption,
                  ),
                ),
                const SizedBox(width: Space.s4),
                Icon(Ph.sunHorizon, size: 16, color: c.textMuted),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class HypnogramPainter extends CustomPainter {
  HypnogramPainter({
    required this.segments,
    required this.rows,
    required this.start,
    required this.end,
    required this.highlight,
    required this.colorOf,
    required this.connector,
  });

  final List<SleepSegment> segments;
  final List<SleepStage> rows;
  final DateTime start;
  final DateTime end;
  final SleepStage? highlight;
  final Color Function(SleepStage) colorOf;
  final Color connector;

  @override
  void paint(Canvas canvas, Size size) {
    final total = end.difference(start).inSeconds;
    if (total <= 0 || rows.isEmpty) return;
    final rowH = size.height / rows.length;
    final blockH = rowH - 8;
    double x(DateTime t) =>
        (t.difference(start).inSeconds / total).clamp(0.0, 1.0) * size.width;
    double rowTop(SleepStage s) {
      final i = rows.indexOf(s);
      return (i < 0 ? rows.length - 1 : i) * rowH + 4;
    }

    final line = Paint()
      ..color = connector
      ..strokeWidth = 1;
    for (var i = 0; i < segments.length; i++) {
      final s = segments[i];
      if (i > 0) {
        final prev = segments[i - 1];
        final cx = x(s.start.instant);
        final a = rowTop(prev.stage) + blockH / 2;
        final b = rowTop(s.stage) + blockH / 2;
        canvas.drawLine(Offset(cx, a), Offset(cx, b), line);
      }
    }
    for (final s in segments) {
      final left = x(s.start.instant);
      final right = x(s.end.instant);
      final dim = highlight != null && highlight != s.stage;
      final color = colorOf(s.stage);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            left,
            rowTop(s.stage),
            (right - left).clamp(1.0, size.width),
            blockH,
          ),
          const Radius.circular(Radii.stageBlock),
        ),
        Paint()..color = dim ? color.withValues(alpha: 0.3) : color,
      );
    }
  }

  @override
  bool shouldRepaint(HypnogramPainter old) =>
      old.segments != segments ||
      old.highlight != highlight ||
      old.connector != connector;
}

/// Stage name (`label`, `textMuted`) · duration (`value`) · percentage (`caption`, stage
/// colour) · a small RangeBar against the user's typical minutes. Tapping highlights the stage.
class StageTile extends StatelessWidget {
  const StageTile({
    super.key,
    required this.stage,
    required this.minutes,
    required this.percent,
    this.typical,
    this.selected = false,
    this.onTap,
  });

  final SleepStage stage;
  final int minutes;
  final int percent;
  final TypicalRange? typical;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = stageColor(c, stage);
    final t = typical;
    final verdict = t?.verdictFor(minutes) ?? Verdict.noBaseline;
    final semantics = rangeSemantics(
      value: '${stage.label} ${formatDuration(minutes)}, $percent%',
      verdict: verdict,
      typical: t,
      format: (v) => formatDuration(v.round()),
    );
    return Semantics(
      button: onTap != null,
      selected: selected,
      label: semantics,
      onTap: onTap,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: Radii.surfaceRadius,
          boxShadow: selected ? const [] : c.surfaceShadow,
        ),
        child: Material(
          color: selected ? c.sunken : c.surface,
          borderRadius: Radii.surfaceRadius,
          child: InkWell(
            borderRadius: Radii.surfaceRadius,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(Space.s16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    stage.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: BasalType.label.copyWith(color: c.textMuted),
                  ),
                  const SizedBox(height: Space.s4),
                  Text(
                    formatDuration(minutes),
                    style: BasalType.value.copyWith(color: c.text),
                  ),
                  Text(
                    '$percent%',
                    style: BasalType.caption.copyWith(color: color),
                  ),
                  const SizedBox(height: Space.s8),
                  RangeBar(
                    color: color,
                    value: minutes.toDouble(),
                    low: t?.low,
                    high: t?.high,
                    outOfRange: verdict.outOfRange,
                    semanticLabel: semantics,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A 6px rounded bar of the night's stage proportions (Today, Last night). Its meaning is in
/// the row's semantics label ([describe]).
class StageBar extends StatelessWidget {
  const StageBar({super.key, required this.summary});

  final SleepSummary summary;

  static const height = 6.0;

  /// "Stages: Awake 18m, REM 1h 55m, Light 3h 29m, Deep 1h 36m".
  static String describe(SleepSummary s) =>
      'Stages: ${[for (final st in s.rows) '${st.label} ${formatDuration(s.minutesIn(st))}'].join(', ')}';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      label: describe(summary),
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: CustomPaint(
          painter: StageBarPainter(
            parts: [
              for (final s in summary.rows)
                if (summary.minutesIn(s) > 0)
                  (stageColor(c, s), summary.minutesIn(s)),
            ],
            empty: c.sunken,
          ),
        ),
      ),
    );
  }
}

class StageBarPainter extends CustomPainter {
  StageBarPainter({required this.parts, required this.empty});

  final List<(Color, int)> parts;
  final Color empty;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.clipRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(size.height / 2)),
    );
    final total = parts.fold(0, (sum, p) => sum + p.$2);
    if (total == 0) {
      canvas.drawRect(rect, Paint()..color = empty);
      return;
    }
    var x = 0.0;
    for (final (color, minutes) in parts) {
      final w = size.width * minutes / total;
      canvas.drawRect(
        Rect.fromLTWH(x, 0, w, size.height),
        Paint()..color = color,
      );
      x += w;
    }
  }

  @override
  bool shouldRepaint(StageBarPainter old) =>
      old.parts.length != parts.length ||
      old.empty != empty ||
      [for (var i = 0; i < parts.length; i++) parts[i] != old.parts[i]]
          .any((changed) => changed);
}
