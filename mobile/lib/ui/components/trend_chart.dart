import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/copy.dart';
import '../../format/format.dart';
import '../theme/theme.dart';

/// A daily trend drawn with CustomPainter (DESIGN.md §6): a 2px line in the metric colour
/// (4px dots at 31 points or fewer), the rolling baseline band behind it, a dashed `textMuted`
/// period average with an "Avg 58" pill, optional dashed goal line, horizontal grid only.
/// Missing days break the line. Tap or drag selects a point; a callout above the chart shows
/// its value, date and verdict, and [onSelect] lets the header follow.
class TrendChart extends StatefulWidget {
  const TrendChart({
    super.key,
    required this.points,
    required this.color,
    required this.format,
    required this.name,
    required this.periodPhrase,
    required this.today,
    this.unit = '',
    this.average,
    this.goal,
    this.onSelect,
    this.height = 180,
  });

  final List<SeriesPoint> points;
  final Color color;
  final String Function(double) format;
  final String unit;

  /// "Resting heart rate" (for the semantics summary).
  final String name;

  /// "last 30 days".
  final String periodPhrase;
  final DateTime today;
  final double? average;
  final double? goal;
  final ValueChanged<SeriesPoint?>? onSelect;
  final double height;

  @override
  State<TrendChart> createState() => _TrendChartState();
}

class _TrendChartState extends State<TrendChart>
    with SingleTickerProviderStateMixin {
  late final AnimationController _draw = AnimationController(
    vsync: this,
    duration: Motion.sweep,
  );
  int? _selected;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (context.reduceMotion) {
      _draw.value = 1;
    } else {
      _draw.forward();
    }
  }

  @override
  void didUpdateWidget(TrendChart old) {
    super.didUpdateWidget(old);
    if (old.points != widget.points) _selected = null;
  }

  @override
  void dispose() {
    _draw.dispose();
    super.dispose();
  }

  void _selectAt(double dx, double width) {
    final n = widget.points.length;
    if (n == 0) return;
    final plot = width - TrendChartPainter.axisWidth;
    final i = n == 1
        ? 0
        : ((dx / plot) * (n - 1)).round().clamp(0, n - 1).toInt();
    if (i == _selected) return;
    setState(() => _selected = i);
    widget.onSelect?.call(widget.points[i]);
  }

  String _summary() {
    final pts = widget.points.where((p) => p.value != null).toList();
    if (pts.isEmpty) return '${widget.name}, ${widget.periodPhrase}, no data';
    final avg = widget.average;
    final within = pts.where((p) => p.verdict == Verdict.within).length;
    final parts = [
      widget.name,
      widget.periodPhrase,
      if (avg != null) 'average ${widget.format(avg)}',
      'within your usual on $within ${within == 1 ? 'day' : 'days'}',
    ];
    return parts.join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final sel = _selected;
    final point = sel == null ? null : widget.points[sel];
    final scaler = MediaQuery.textScalerOf(context);
    return Semantics(
      label: _summary(),
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(
            child: _Callout(point: point, chart: widget),
          ),
          const SizedBox(height: Space.s8),
          LayoutBuilder(
            builder: (context, box) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _selectAt(d.localPosition.dx, box.maxWidth),
              onHorizontalDragUpdate: (d) =>
                  _selectAt(d.localPosition.dx, box.maxWidth),
              child: AnimatedBuilder(
                animation: _draw,
                builder: (context, _) => CustomPaint(
                  size: Size(box.maxWidth, widget.height),
                  painter: TrendChartPainter(
                    points: widget.points,
                    progress: _draw.value,
                    average: widget.average,
                    goal: widget.goal,
                    selected: sel,
                    format: widget.format,
                    line: widget.color,
                    band: c.band(widget.color),
                    grid: c.border,
                    axis: c.textFaint,
                    muted: c.textMuted,
                    surface: c.surface,
                    pillFill: c.sunken,
                    text: c.text,
                    textScaler: scaler,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Callout extends StatelessWidget {
  const _Callout({required this.point, required this.chart});

  final SeriesPoint? point;
  final TrendChart chart;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final p = point;
    if (p == null) {
      return Text(
        'Tap the chart to see a day',
        style: BasalType.caption.copyWith(color: c.textFaint),
      );
    }
    final v = p.value;
    final verdict = verdictText(p.verdict);
    final unit = chart.unit.isEmpty ? '' : ' ${chart.unit}';
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: v == null ? 'No data' : '${chart.format(v)}$unit',
            style: BasalType.label.copyWith(color: c.text),
          ),
          TextSpan(
            text: ' · ${formatDayLabel(p.date, chart.today)}',
            style: BasalType.caption.copyWith(color: c.textMuted),
          ),
          if (v != null && verdict != null)
            TextSpan(
              text: ' · $verdict',
              style: BasalType.caption.copyWith(color: c.textMuted),
            ),
        ],
      ),
    );
  }
}

class TrendChartPainter extends CustomPainter {
  TrendChartPainter({
    required this.points,
    required this.progress,
    required this.average,
    required this.goal,
    required this.selected,
    required this.format,
    required this.line,
    required this.band,
    required this.grid,
    required this.axis,
    required this.muted,
    required this.surface,
    required this.pillFill,
    required this.text,
    required this.textScaler,
  });

  final List<SeriesPoint> points;

  /// Left-to-right draw-in, 0..1.
  final double progress;
  final double? average;
  final double? goal;
  final int? selected;
  final String Function(double) format;
  final Color line;
  final Color band;
  final Color grid;
  final Color axis;
  final Color muted;
  final Color surface;
  final Color pillFill;
  final Color text;
  final TextScaler textScaler;

  /// Room on the right for the y-axis labels.
  static const axisWidth = 44.0;
  static const _xAxisHeight = 20.0;

  TextPainter _text(String s, Color color) => TextPainter(
    text: TextSpan(
      text: s,
      style: BasalType.caption.copyWith(color: color),
    ),
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
    maxLines: 1,
  )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    final plotW = size.width - axisWidth;
    final plotH = size.height - _xAxisHeight;
    if (plotW <= 0 || plotH <= 0) return;

    final values = <double>[
      for (final p in points) ...[?p.value, ?p.typicalLow, ?p.typicalHigh],
      ?average,
      ?goal,
    ];
    var lo = values.isEmpty ? 0.0 : values.reduce(math.min);
    var hi = values.isEmpty ? 1.0 : values.reduce(math.max);
    if (hi - lo < 1e-9) {
      lo -= 1;
      hi += 1;
    }
    final pad = (hi - lo) * 0.12;
    lo -= pad;
    hi += pad;

    final n = points.length;
    double x(int i) => n <= 1 ? plotW / 2 : plotW * i / (n - 1);
    double y(double v) => plotH - (v - lo) / (hi - lo) * plotH;

    // Horizontal grid and y labels.
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var k = 0; k < 3; k++) {
      final v = lo + pad + (hi - lo - 2 * pad) * k / 2;
      final gy = y(v);
      canvas.drawLine(Offset(0, gy), Offset(plotW, gy), gridPaint);
      final tp = _text(format(v), axis);
      tp.paint(canvas, Offset(plotW + 6, gy - tp.height / 2));
    }

    // X labels: first, middle, last.
    if (n > 0) {
      for (final i in {0, n ~/ 2, n - 1}) {
        final tp = _text(formatShortDate(points[i].date), axis);
        final left = (x(i) - tp.width / 2).clamp(0.0, plotW - tp.width);
        tp.paint(canvas, Offset(left, plotH + 4));
      }
    }

    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, plotW * progress + 4, size.height));

    // Baseline band, broken where the band is missing.
    final bandPaint = Paint()..color = band;
    var run = <int>[];
    void flushBand() {
      if (run.length >= 2) {
        final path = Path()
          ..moveTo(x(run.first), y(points[run.first].typicalHigh!));
        for (final i in run.skip(1)) {
          path.lineTo(x(i), y(points[i].typicalHigh!));
        }
        for (final i in run.reversed) {
          path.lineTo(x(i), y(points[i].typicalLow!));
        }
        path.close();
        canvas.drawPath(path, bandPaint);
      } else if (run.length == 1) {
        final i = run.first;
        canvas.drawRect(
          Rect.fromLTRB(
            x(i) - 2,
            y(points[i].typicalHigh!),
            x(i) + 2,
            y(points[i].typicalLow!),
          ),
          bandPaint,
        );
      }
      run = <int>[];
    }

    for (var i = 0; i < n; i++) {
      if (points[i].typicalLow != null && points[i].typicalHigh != null) {
        run.add(i);
      } else {
        flushBand();
      }
    }
    flushBand();

    // The line: missing days break it, no interpolation.
    final linePaint = Paint()
      ..color = line
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    Path? path;
    for (var i = 0; i < n; i++) {
      final v = points[i].value;
      if (v == null) {
        if (path != null) canvas.drawPath(path, linePaint);
        path = null;
        continue;
      }
      if (path == null) {
        path = Path()..moveTo(x(i), y(v));
      } else {
        path.lineTo(x(i), y(v));
      }
    }
    if (path != null) canvas.drawPath(path, linePaint);

    if (n <= 31) {
      final dot = Paint()..color = line;
      for (var i = 0; i < n; i++) {
        final v = points[i].value;
        if (v != null) canvas.drawCircle(Offset(x(i), y(v)), 2, dot);
      }
    }
    canvas.restore();

    // Goal and period average: dashed lines with pill labels.
    final g = goal;
    if (g != null) {
      _dashed(canvas, y(g), plotW, 'Goal ${format(g)}', left: true);
    }
    final a = average;
    if (a != null) _dashed(canvas, y(a), plotW, 'Avg ${format(a)}');

    // Selected point: a 2px `surface` outline ring.
    final s = selected;
    if (s != null && s < n) {
      final v = points[s].value;
      if (v != null) {
        final o = Offset(x(s), y(v));
        canvas.drawCircle(o, 6, Paint()..color = surface);
        canvas.drawCircle(o, 4, Paint()..color = line);
      }
    }
  }

  void _dashed(
    Canvas canvas,
    double dy,
    double width,
    String label, {
    bool left = false,
  }) {
    final p = Paint()
      ..color = muted
      ..strokeWidth = 1.5;
    for (var dx = 0.0; dx < width; dx += 8) {
      canvas.drawLine(Offset(dx, dy), Offset(math.min(dx + 4, width), dy), p);
    }
    final tp = _text(label, text);
    final w = tp.width + 12, h = tp.height + 4;
    final rect = Rect.fromLTWH(left ? 0 : width - w, dy - h / 2, w, h);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(h / 2)),
      Paint()..color = pillFill,
    );
    tp.paint(canvas, Offset(rect.left + 6, rect.top + 2));
  }

  @override
  bool shouldRepaint(TrendChartPainter old) =>
      old.points != points ||
      old.progress != progress ||
      old.selected != selected ||
      old.average != average ||
      old.goal != goal ||
      old.line != line ||
      old.text != text ||
      old.textScaler != textScaler;
}
