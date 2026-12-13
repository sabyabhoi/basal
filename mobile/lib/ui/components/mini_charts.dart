import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/format.dart';
import '../theme/theme.dart';

/// A 14-day sparkline under a Vitals row: the band and a 1.5px line, gaps break it.
class Sparkline extends StatelessWidget {
  const Sparkline({super.key, required this.points, required this.color});

  final List<SeriesPoint> points;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ExcludeSemantics(
      child: CustomPaint(
        size: const Size(double.infinity, 28),
        painter: _SparkPainter(points, color, c.band(color)),
      ),
    );
  }
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.points, this.line, this.band);

  final List<SeriesPoint> points;
  final Color line;
  final Color band;

  @override
  void paint(Canvas canvas, Size size) {
    final vals = [
      for (final p in points) ...[?p.value, ?p.typicalLow, ?p.typicalHigh],
    ];
    if (vals.isEmpty || points.length < 2) return;
    var lo = vals.reduce(math.min), hi = vals.reduce(math.max);
    if (hi - lo < 1e-9) {
      lo -= 1;
      hi += 1;
    }
    final n = points.length;
    double x(int i) => size.width * i / (n - 1);
    double y(double v) =>
        size.height - 2 - (v - lo) / (hi - lo) * (size.height - 4);
    final bandPath = Path();
    var open = false;
    final lows = <Offset>[];
    void close() {
      if (open) {
        for (final o in lows.reversed) {
          bandPath.lineTo(o.dx, o.dy);
        }
        bandPath.close();
      }
      open = false;
      lows.clear();
    }

    for (var i = 0; i < n; i++) {
      final p = points[i];
      if (p.typicalLow == null || p.typicalHigh == null) {
        close();
        continue;
      }
      if (!open) {
        bandPath.moveTo(x(i), y(p.typicalHigh!));
        open = true;
      } else {
        bandPath.lineTo(x(i), y(p.typicalHigh!));
      }
      lows.add(Offset(x(i), y(p.typicalLow!)));
    }
    close();
    canvas.drawPath(bandPath, Paint()..color = band);

    final paint = Paint()
      ..color = line
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    Path? path;
    for (var i = 0; i < n; i++) {
      final v = points[i].value;
      if (v == null) {
        if (path != null) canvas.drawPath(path, paint);
        path = null;
      } else if (path == null) {
        path = Path()..moveTo(x(i), y(v));
      } else {
        path.lineTo(x(i), y(v));
      }
    }
    if (path != null) canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_SparkPainter old) =>
      old.points != points || old.line != line;
}

/// The day's heart rate in 5-minute buckets as a thin line, with a dashed resting-HR reference.
class IntradayChart extends StatelessWidget {
  const IntradayChart({super.key, required this.day});

  final HeartRateDay day;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final b = day.buckets;
    final rhr = day.restingHr;
    final label = b.isEmpty
        ? 'Heart rate through the day, no readings'
        : 'Heart rate through the day, '
              '${b.map((e) => e.min).reduce(math.min)} to '
              '${b.map((e) => e.max).reduce(math.max)} bpm'
              '${rhr == null ? '' : ', resting ${formatNumber(rhr)} bpm'}';
    final textScaler = MediaQuery.textScalerOf(context);
    final range = _IntradayPainter.labelRange(day);
    double width(String s) =>
        _IntradayPainter.measure(s, c.text, textScaler).width;
    // Y labels (min, max) in a left gutter, the "Resting 58" pill in a right gutter.
    final left = range == null
        ? 0.0
        : math.max(
                width(formatNumber(range.$1)),
                width(formatNumber(range.$2)),
              ) +
              _IntradayPainter.gap;
    final right = rhr == null
        ? 0.0
        : width('Resting ${formatNumber(rhr)}') + 12 + _IntradayPainter.gap;
    return Semantics(
      label: label,
      container: true,
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CustomPaint(
              size: const Size(double.infinity, 120),
              painter: _IntradayPainter(
                day: day,
                left: left,
                right: right,
                line: c.vitals,
                reference: c.textMuted,
                grid: c.border,
                axis: c.textFaint,
                labelColor: c.text,
                pill: c.track,
                textScaler: textScaler,
              ),
            ),
            const SizedBox(height: Space.s4),
            Padding(
              padding: EdgeInsets.only(left: left, right: right),
              child: Row(
                children: [
                  for (final h in const [0, 6, 12, 18])
                    Expanded(
                      child: Text(
                        formatHour(h, use24h: use24h),
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        style: BasalType.caption.copyWith(color: c.textFaint),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IntradayPainter extends CustomPainter {
  _IntradayPainter({
    required this.day,
    required this.left,
    required this.right,
    required this.line,
    required this.reference,
    required this.grid,
    required this.axis,
    required this.labelColor,
    required this.pill,
    required this.textScaler,
  });

  final HeartRateDay day;

  /// Gutters for the y labels and the resting pill.
  final double left;
  final double right;
  final Color line;
  final Color reference;
  final Color grid;
  final Color axis;
  final Color labelColor;
  final Color pill;
  final TextScaler textScaler;

  static const gap = 6.0;

  static TextPainter measure(String s, Color color, TextScaler scaler) =>
      TextPainter(
        text: TextSpan(
          text: s,
          style: BasalType.caption.copyWith(color: color),
        ),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();

  /// Lowest and highest 5-minute average of the day (the y-axis labels).
  static (double, double)? labelRange(HeartRateDay day) {
    final b = day.buckets;
    if (b.isEmpty) return null;
    return (
      b.map((e) => e.avg).reduce(math.min),
      b.map((e) => e.avg).reduce(math.max),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTRB(left, 0, size.width - right, size.height);
    final b = day.buckets;
    final labels = labelRange(day);
    if (b.isEmpty || labels == null || plot.width <= 0) return;
    final rhr = day.restingHr;
    var (lo, hi) = labels;
    if (rhr != null) {
      lo = math.min(lo, rhr);
      hi = math.max(hi, rhr);
    }
    if (hi - lo < 1) hi = lo + 1;
    final pad = (hi - lo) * 0.1;
    lo -= pad;
    hi += pad;
    double x(DateTime wall) =>
        plot.left + (wall.hour * 60 + wall.minute) / (24 * 60) * plot.width;
    double y(double v) => plot.bottom - (v - lo) / (hi - lo) * plot.height;

    // Min and max: faint grid lines with labels right-aligned in the left gutter.
    for (final v in [labels.$1, labels.$2]) {
      final gy = y(v);
      canvas.drawLine(
        Offset(plot.left, gy),
        Offset(plot.right, gy),
        Paint()
          ..color = grid
          ..strokeWidth = 1,
      );
      final tp = measure(formatNumber(v), axis, textScaler);
      tp.paint(canvas, Offset(plot.left - gap - tp.width, gy - tp.height / 2));
    }

    final paint = Paint()
      ..color = line
      ..strokeWidth = 1.25
      ..style = PaintingStyle.stroke;
    Path? path;
    DateTime? prev;
    for (final e in b) {
      final w = e.start.wall;
      // A gap of more than 15 minutes breaks the line.
      if (path == null ||
          prev == null ||
          e.start.instant.difference(prev).inMinutes > 15) {
        if (path != null) canvas.drawPath(path, paint);
        path = Path()..moveTo(x(w), y(e.avg));
      } else {
        path.lineTo(x(w), y(e.avg));
      }
      prev = e.start.instant;
    }
    if (path != null) canvas.drawPath(path, paint);

    if (rhr != null) {
      final ry = y(rhr);
      final dash = Paint()
        ..color = reference
        ..strokeWidth = 1.5;
      for (var dx = plot.left; dx < plot.right; dx += 8) {
        canvas.drawLine(
          Offset(dx, ry),
          Offset(math.min(dx + 4, plot.right), ry),
          dash,
        );
      }
      final tp = measure(
        'Resting ${formatNumber(rhr)}',
        labelColor,
        textScaler,
      );
      final w = tp.width + 12, h = tp.height + 4;
      final rect = Rect.fromLTWH(plot.right + gap, ry - h / 2, w, h);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(h / 2)),
        Paint()..color = pill,
      );
      tp.paint(canvas, Offset(rect.left + 6, rect.top + 2));
    }
  }

  @override
  bool shouldRepaint(_IntradayPainter old) =>
      old.day != day ||
      old.line != line ||
      old.left != left ||
      old.right != right;
}
