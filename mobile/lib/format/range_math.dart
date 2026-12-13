/// Where things sit on a RangeBar track, as fractions 0..1 of its width. Pure, so it is tested
/// without widgets.
class RangeGeometry {
  const RangeGeometry._(
    this.min,
    this.max,
    this.bandStart,
    this.bandEnd,
    this.dot,
  );

  /// The track spans the observed range (lowest to highest in the last 90 days). It always
  /// grows to include the value and the typical band, and gets a small margin when every
  /// value is the same so the dot is not pinned to an edge. With no observed range (steps)
  /// the track is built around the band and the value.
  factory RangeGeometry({
    double? value,
    double? low,
    double? high,
    double? observedMin,
    double? observedMax,
  }) {
    final known = [?value, ?low, ?high, ?observedMin, ?observedMax];
    if (known.isEmpty) {
      return const RangeGeometry._(0, 1, null, null, null);
    }
    var lo = known.reduce((a, b) => a < b ? a : b);
    var hi = known.reduce((a, b) => a > b ? a : b);
    if (observedMin == null || observedMax == null) {
      // No observed range: pad by half the band (or 10% of the value) on each side.
      final pad = (low != null && high != null && high > low)
          ? (high - low) / 2
          : (hi.abs() * 0.1).clamp(1, double.infinity).toDouble();
      lo -= pad;
      hi += pad;
    }
    if (hi - lo < 1e-9) {
      final pad = lo.abs() * 0.05 + 1;
      lo -= pad;
      hi += pad;
    }
    double f(double v) => ((v - lo) / (hi - lo)).clamp(0.0, 1.0);
    return RangeGeometry._(
      lo,
      hi,
      low == null ? null : f(low),
      high == null ? null : f(high),
      value == null ? null : f(value),
    );
  }

  final double min;
  final double max;

  /// The baseline band segment, or null without a typical range.
  final double? bandStart;
  final double? bandEnd;

  /// The current value's dot, or null without a value.
  final double? dot;
}
