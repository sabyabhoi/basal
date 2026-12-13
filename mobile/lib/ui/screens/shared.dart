import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/copy.dart';
import '../../format/format.dart';
import '../components/metric_row.dart';
import '../components/range_bar.dart';
import '../theme/theme.dart';
import 'signed_in.dart';
import 'vital_detail_screen.dart';

IconData vitalIcon(VitalMetric m) => switch (m) {
  VitalMetric.restingHr => Ph.heart,
  VitalMetric.hrv => Ph.waveSine,
  VitalMetric.spo2 => Ph.drop,
  VitalMetric.breathingRate => Ph.wind,
  VitalMetric.skinTemp => Ph.thermometerSimple,
};

/// "58 bpm" / "+0.4 °C".
String vitalWithUnit(VitalMetric m, double v) =>
    '${formatVitalValue(m, v)} ${vitalUnit(m)}';

/// A vital as a MetricRow with its RangeBar; opens Vital detail.
class VitalRow extends StatelessWidget {
  const VitalRow({
    super.key,
    required this.services,
    required this.reading,
    this.below,
  });

  final Services services;
  final VitalReading reading;

  /// A sparkline on the Vitals tab.
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final m = reading.metric;
    final v = reading.value;
    final t = reading.typical;
    final name = vitalName(m);
    String fmt(double x) => formatVitalValue(m, x);
    final semantics = v == null
        ? '$name, no reading'
        : '$name, ${rangeSemantics(value: vitalWithUnit(m, v), verdict: reading.verdict, typical: t, format: fmt, baselineDays: reading.baselineDays)}';
    return MetricRow(
      icon: vitalIcon(m),
      color: c.vitals,
      label: name,
      value: v == null ? null : fmt(v),
      unit: vitalUnit(m),
      verdict: reading.verdict,
      baselineDays: reading.baselineDays,
      semanticLabel: semantics,
      rangeBar: v == null
          ? null
          : RangeBar(
              color: c.vitals,
              value: v,
              low: t?.low,
              high: t?.high,
              observedMin: reading.observed?.min,
              observedMax: reading.observed?.max,
              outOfRange: reading.verdict.outOfRange,
              semanticLabel: semantics,
            ),
      below: below,
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => VitalDetailScreen(
            services: services,
            reading: reading,
            day: services.day.day,
          ),
        ),
      ),
    );
  }
}

String stepsSemantics(StepsSummary s) {
  final count = s.count;
  if (count == null) return 'Steps, no steps recorded';
  return 'Steps, ${rangeSemantics(value: '${formatNumber(count)} steps', verdict: s.verdict, typical: s.typical, format: formatNumber, baselineDays: s.baselineDays)}';
}

/// The steps RangeBar: the band against the 90-day observed range, as for vitals.
class StepsRangeBar extends StatelessWidget {
  const StepsRangeBar({super.key, required this.steps});

  final StepsSummary steps;

  @override
  Widget build(BuildContext context) => RangeBar(
    color: context.colors.steps,
    value: steps.count?.toDouble(),
    low: steps.typical?.low,
    high: steps.typical?.high,
    observedMin: steps.observed?.min,
    observedMax: steps.observed?.max,
    outOfRange: steps.verdict.outOfRange,
    semanticLabel: stepsSemantics(steps),
  );
}

/// The "No sleep recorded" / "Google is still working…" frame where a hypnogram would be.
class EmptyFrame extends StatelessWidget {
  const EmptyFrame({super.key, required this.message, this.height = 112});

  final String message;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      constraints: BoxConstraints(minHeight: height),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(Space.s16),
      decoration: BoxDecoration(
        border: Border.all(color: c.border),
        borderRadius: Radii.surfaceRadius,
      ),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: BasalType.body.copyWith(color: c.textMuted),
      ),
    );
  }
}
