import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/copy.dart';
import '../../format/format.dart';
import '../../state/resource.dart';
import '../../state/trend_controller.dart';
import '../components/layout.dart';
import '../components/metric_row.dart';
import '../components/mini_charts.dart';
import '../components/skeleton.dart';
import '../theme/theme.dart';
import 'signed_in.dart';
import 'trend_section.dart';

/// Vital detail (pushed): value and verdict, "Your usual", the trend, intraday heart rate for
/// resting HR, and a static "About this".
class VitalDetailScreen extends StatefulWidget {
  const VitalDetailScreen({
    super.key,
    required this.services,
    required this.reading,
    required this.day,
  });

  final Services services;
  final VitalReading reading;
  final DateTime day;

  @override
  State<VitalDetailScreen> createState() => _VitalDetailScreenState();
}

class _VitalDetailScreenState extends State<VitalDetailScreen> {
  Services get s => widget.services;
  VitalMetric get metric => widget.reading.metric;

  late final TrendController _trend = TrendController(
    s.repo,
    metric: metric.series,
    anchor: widget.day,
    now: s.now,
  );
  late final Resource<HeartRateDay>? _heart = metric == VitalMetric.restingHr
      ? Resource(() => s.repo.heartRate(widget.day), now: s.now)
      : null;
  SeriesPoint? _selected;

  @override
  void initState() {
    super.initState();
    _trend.load();
    _heart?.load();
  }

  @override
  void dispose() {
    _trend.dispose();
    _heart?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final r = widget.reading;
    final sel = _selected;
    final value = sel != null ? sel.value : r.value;
    final verdict = sel != null ? sel.verdict : r.verdict;
    final when = formatDayLabel(sel?.date ?? widget.day, s.day.today);
    final t = r.typical;
    String fmt(double v) => formatVitalValue(metric, v);
    final heart = _heart;
    return Scaffold(
      appBar: AppBar(title: Text(vitalName(metric))),
      body: ListView(
        padding: const EdgeInsets.only(top: Space.s8, bottom: Space.s48),
        children: [
          ContentColumn(
            children: [
              Semantics(
                container: true,
                label: value == null
                    ? '${vitalName(metric)}, $when, no reading'
                    : '${vitalName(metric)}, $when, ${rangeSemantics(value: '${fmt(value)} ${vitalUnit(metric)}', verdict: verdict, typical: t, format: fmt)}',
                excludeSemantics: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      when,
                      style: BasalType.caption.copyWith(color: c.textMuted),
                    ),
                    if (value == null)
                      Text(
                        'No reading',
                        style: BasalType.title.copyWith(color: c.textMuted),
                      )
                    else
                      ValueUnit(
                        value: fmt(value),
                        unit: vitalUnit(metric),
                        hero: true,
                      ),
                    if (value != null && verdict == Verdict.within)
                      Text(
                        'Within usual',
                        style: BasalType.labelStrong.copyWith(color: c.text),
                      )
                    else if (value != null)
                      VerdictTag(
                        verdict: verdict,
                        baselineDays: sel == null ? r.baselineDays : null,
                      ),
                    if (t != null) ...[
                      const SizedBox(height: Space.s8),
                      Text(
                        'Your usual: ${formatRange(fmt, t.low, t.high)} ${vitalUnit(metric)}',
                        style: BasalType.body.copyWith(color: c.textMuted),
                      ),
                    ],
                  ],
                ),
              ),
              Section(
                title: 'Trend',
                child: TrendSection(
                  controller: _trend,
                  color: c.vitals,
                  today: s.day.today,
                  onSelect: (p) => setState(() => _selected = p),
                ),
              ),
              if (heart != null)
                Section(
                  title:
                      'Heart rate, ${formatDayLabel(widget.day, s.day.today)}',
                  child: ListenableBuilder(
                    listenable: heart,
                    builder: (context, _) {
                      final d = heart.data;
                      if (d == null) {
                        return heart.error != null
                            ? Text(
                                "Couldn't load heart rate for this day.",
                                style: BasalType.body.copyWith(
                                  color: c.textMuted,
                                ),
                              )
                            : const SkeletonPulse(
                                child: SkeletonBox(height: 140),
                              );
                      }
                      if (d.buckets.isEmpty) {
                        return Text(
                          'No heart rate recorded for this day.',
                          style: BasalType.body.copyWith(color: c.textMuted),
                        );
                      }
                      return IntradayChart(day: d);
                    },
                  ),
                ),
              Section(
                title: 'About this',
                child: Prose(
                  vitalAbout(metric),
                  style: BasalType.body.copyWith(color: c.text),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
