import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/copy.dart';
import '../../format/format.dart';
import '../../state/trend_controller.dart';
import '../components/buttons.dart';
import '../components/segmented_pill.dart';
import '../components/skeleton.dart';
import '../components/trend_chart.dart';
import '../theme/theme.dart';

/// A SegmentedPill (1W 1M 3M 6M) above a TrendChart. Switching period cross-fades over 200 ms.
class TrendSection extends StatelessWidget {
  const TrendSection({
    super.key,
    required this.controller,
    required this.color,
    required this.today,
    this.goal,
    this.onSelect,
  });

  final TrendController controller;
  final Color color;
  final DateTime today;
  final double? goal;
  final ValueChanged<SeriesPoint?>? onSelect;

  static const chartHeight = 180.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final res = controller.series;
        final data = res.data;
        final metric = controller.metric;
        final Widget body;
        if (data != null) {
          body = TrendChart(
            // Metric and period only: a reload of the same window updates the chart in
            // place (no cross-fade or draw-in replay, selection cleared on new points).
            key: ValueKey((metric, controller.period)),
            points: data.points,
            average: data.average,
            goal: goal,
            color: color,
            format: (v) => formatSeriesValue(metric, v),
            unit: seriesUnit(metric),
            name: seriesName(metric),
            periodPhrase: controller.period.phrase,
            today: today,
            onSelect: onSelect,
            height: chartHeight,
          );
        } else if (res.error != null) {
          body = Column(
            key: const ValueKey('error'),
            children: [
              Text(
                "Couldn't load this trend.",
                style: BasalType.body.copyWith(color: c.textMuted),
              ),
              LinkButton(label: 'Try again', onPressed: controller.load),
            ],
          );
        } else {
          body = const SkeletonPulse(
            key: ValueKey('loading'),
            child: SkeletonBox(height: chartHeight + 40, radius: Radii.input),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedPill<Period>(
              options: Period.values,
              labelOf: (p) => p.label,
              selected: controller.period,
              onChanged: controller.setPeriod,
              semanticLabel: 'Trend period',
            ),
            const SizedBox(height: Space.s16),
            AnimatedSwitcher(
              duration: context.motion(Motion.state),
              switchInCurve: Motion.curve,
              switchOutCurve: Motion.curve,
              child: body,
            ),
          ],
        );
      },
    );
  }
}
