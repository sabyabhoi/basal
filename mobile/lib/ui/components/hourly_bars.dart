import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../format/format.dart';
import '../theme/theme.dart';

/// 24 bars with 4px top corners in the metric colour. Hours after now are `sunken` stubs; the
/// current hour gets an `accent` "now" tick under the axis.
class HourlyBars extends StatelessWidget {
  const HourlyBars({
    super.key,
    required this.hourly,
    required this.color,
    this.nowHour,
    this.height = 140,
  });

  /// 24 entries; null for hours with no data yet.
  final List<int?> hourly;
  final Color color;

  /// The current hour when the day is today, else null.
  final int? nowHour;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final peak = hourly.whereType<int>().fold(0, math.max);
    var busiest = -1;
    for (var h = 0; h < hourly.length; h++) {
      if ((hourly[h] ?? -1) == peak && peak > 0) busiest = h;
    }
    final total = hourly.whereType<int>().fold(0, (a, b) => a + b);
    final label = total == 0
        ? 'Steps by hour, none recorded yet'
        : 'Steps by hour, ${formatNumber(total)} in total, '
              'busiest hour ${formatHour(busiest, use24h: use24h)} with ${formatNumber(peak)}';
    return Semantics(
      label: label,
      container: true,
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CustomPaint(
              size: Size(double.infinity, height),
              painter: HourlyBarsPainter(
                hourly: hourly,
                nowHour: nowHour,
                bar: color,
                stub: c.sunken,
                axis: c.border,
                now: c.accent,
              ),
            ),
            const SizedBox(height: Space.s4),
            Row(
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
          ],
        ),
      ),
    );
  }
}

class HourlyBarsPainter extends CustomPainter {
  HourlyBarsPainter({
    required this.hourly,
    required this.nowHour,
    required this.bar,
    required this.stub,
    required this.axis,
    required this.now,
  });

  final List<int?> hourly;
  final int? nowHour;
  final Color bar;
  final Color stub;
  final Color axis;
  final Color now;

  static const _tick = 6.0;

  @override
  void paint(Canvas canvas, Size size) {
    final plotH = size.height - _tick - 2;
    final slot = size.width / 24;
    final w = math.max(2.0, slot - 3);
    final peak = hourly.whereType<int>().fold(1, math.max);
    canvas.drawLine(
      Offset(0, plotH),
      Offset(size.width, plotH),
      Paint()
        ..color = axis
        ..strokeWidth = 1,
    );
    for (var h = 0; h < 24; h++) {
      final left = h * slot + (slot - w) / 2;
      final future = nowHour != null && h > nowHour!;
      final v = h < hourly.length ? hourly[h] : null;
      final double barH = future
          ? 3
          : v == null || v == 0
          ? 0
          : math.max(3, plotH * v / peak);
      if (barH <= 0) continue;
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(left, plotH - barH, w, barH),
          topLeft: const Radius.circular(Radii.bar),
          topRight: const Radius.circular(Radii.bar),
        ),
        Paint()..color = future ? stub : bar,
      );
    }
    final nh = nowHour;
    if (nh != null) {
      final cx = nh * slot + slot / 2;
      canvas.drawLine(
        Offset(cx, plotH + 2),
        Offset(cx, plotH + 2 + _tick),
        Paint()
          ..color = now
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(HourlyBarsPainter old) =>
      old.hourly != hourly ||
      old.nowHour != nowHour ||
      old.bar != bar ||
      old.stub != stub;
}
