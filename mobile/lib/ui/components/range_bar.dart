import 'package:material_ui/material_ui.dart';

import '../../format/range_math.dart';
import '../theme/theme.dart';

/// The signature RangeBar: a 6px `sunken` track over the observed range, the baseline band as
/// a segment in the metric colour at band opacity, and the value as a 10px dot (`text` within
/// range; `attention` with a 2px `surface` ring when out of range).
class RangeBar extends StatelessWidget {
  const RangeBar({
    super.key,
    required this.color,
    required this.semanticLabel,
    required this.outOfRange,
    this.value,
    this.low,
    this.high,
    this.observedMin,
    this.observedMax,
  });

  final Color color;
  final double? value;
  final double? low;
  final double? high;
  final double? observedMin;
  final double? observedMax;
  final bool outOfRange;

  /// "58 bpm, within your usual 54 to 61".
  final String semanticLabel;

  static const height = 10.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final g = RangeGeometry(
      value: value,
      low: low,
      high: high,
      observedMin: observedMin,
      observedMax: observedMax,
    );
    return Semantics(
      label: semanticLabel,
      container: true,
      child: ExcludeSemantics(
        child: SizedBox(
          height: height + 4,
          width: double.infinity,
          child: CustomPaint(
            painter: RangeBarPainter(
              geometry: g,
              track: c.sunken,
              band: c.band(color),
              dot: outOfRange ? c.attention : c.text,
              ring: outOfRange ? c.surface : null,
            ),
          ),
        ),
      ),
    );
  }
}

class RangeBarPainter extends CustomPainter {
  RangeBarPainter({
    required this.geometry,
    required this.track,
    required this.band,
    required this.dot,
    required this.ring,
  });

  final RangeGeometry geometry;
  final Color track;
  final Color band;
  final Color dot;
  final Color? ring;

  static const _trackHeight = 6.0;
  static const _dot = 10.0;

  @override
  void paint(Canvas canvas, Size size) {
    const inset = _dot / 2 + 2; // the dot and its ring stay inside the bounds
    final w = size.width - inset * 2;
    final cy = size.height / 2;
    final trackRect = RRect.fromLTRBR(
      inset,
      cy - _trackHeight / 2,
      inset + w,
      cy + _trackHeight / 2,
      const Radius.circular(_trackHeight / 2),
    );
    canvas.drawRRect(trackRect, Paint()..color = track);
    final bs = geometry.bandStart, be = geometry.bandEnd;
    if (bs != null && be != null) {
      final left = inset + w * bs;
      final right = inset + w * be;
      canvas.drawRRect(
        RRect.fromLTRBR(
          left,
          cy - _trackHeight / 2,
          right < left + _trackHeight ? left + _trackHeight : right,
          cy + _trackHeight / 2,
          const Radius.circular(_trackHeight / 2),
        ),
        Paint()..color = band,
      );
    }
    final d = geometry.dot;
    if (d != null) {
      final centre = Offset(inset + w * d, cy);
      final r = ring;
      if (r != null) {
        canvas.drawCircle(centre, _dot / 2 + 2, Paint()..color = r);
      }
      canvas.drawCircle(centre, _dot / 2, Paint()..color = dot);
    }
  }

  @override
  bool shouldRepaint(RangeBarPainter old) =>
      old.geometry.dot != geometry.dot ||
      old.geometry.bandStart != geometry.bandStart ||
      old.geometry.bandEnd != geometry.bandEnd ||
      old.track != track ||
      old.band != band ||
      old.dot != dot ||
      old.ring != ring;
}
