import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/copy.dart';
import '../../format/format.dart';
import '../../state/resource.dart';
import '../../state/trend_controller.dart';
import '../components/day_pager.dart';
import '../components/hourly_bars.dart';
import '../components/layout.dart';
import '../components/metric_row.dart';
import '../components/skeleton.dart';
import '../components/status.dart';
import '../theme/theme.dart';
import 'home_shell.dart';
import 'shared.dart';
import 'signed_in.dart';
import 'trend_section.dart';

/// The Steps tab: count, goal and distance; steps by hour with the now marker; the typical
/// range; the trend with a dashed goal line.
class StepsScreen extends StatefulWidget {
  const StepsScreen({super.key, required this.services, this.active = true});

  final Services services;

  /// The tab is on screen (hidden tabs load when shown).
  final bool active;

  @override
  State<StepsScreen> createState() => _StepsScreenState();
}

class _StepsScreenState extends State<StepsScreen>
    with FollowsDayAndSync<StepsScreen> {
  @override
  Services get services => widget.services;

  @override
  bool get isActive => widget.active;

  late final Resource<StepsDay> _steps = Resource(
    () => services.repo.steps(services.day.day),
    now: services.now,
  );
  late final TrendController _trend = TrendController(
    services.repo,
    metric: SeriesMetric.steps,
    anchor: services.day.day,
    now: services.now,
  );

  @override
  void initState() {
    super.initState();
    followDayAndSync();
  }

  @override
  void didUpdateWidget(StepsScreen old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) activeChanged();
  }

  @override
  void initialLoad() {
    _steps.load();
    _trend.loadFor(services.day.day);
  }

  @override
  void onDayChanged() {
    _steps.load(clear: true);
    _trend.loadFor(services.day.day);
  }

  @override
  void onSynced() {
    _steps.load();
    _trend.load();
  }

  @override
  void dispose() {
    unfollowDayAndSync();
    _steps.dispose();
    _trend.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = services;
    return Scaffold(
      body: ListenableBuilder(
        listenable: _steps,
        builder: (context, _) {
          final d = _steps.data;
          return TabBody(
            services: s,
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: DayPager(day: s.day),
              ),
              const SizedBox(height: Space.s24),
              if (d == null)
                _steps.error != null
                    ? LoadFailed(onRetry: _steps.load)
                    : const SkeletonPulse(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SkeletonBox(width: 160, height: 60),
                            sectionGap,
                            SkeletonBox(height: 160),
                          ],
                        ),
                      )
              else
                ..._content(context, d),
              sectionGap,
              Section(
                title: 'Trend',
                child: TrendSection(
                  controller: _trend,
                  color: c.steps,
                  today: s.day.today,
                  goal: d?.goal.toDouble(),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _content(BuildContext context, StepsDay d) {
    final c = context.colors;
    final count = d.count;
    final distance = d.distanceM;
    final verdict = d.verdict;
    final now = services.now();
    return [
      Semantics(
        container: true,
        label: count == null
            ? 'No steps recorded, goal ${formatNumber(d.goal)}'
            : '${formatNumber(count)} steps of ${formatNumber(d.goal)}'
                  '${distance == null ? '' : ', ${formatDistance(distance)}'}',
        excludeSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              count == null ? '–' : formatNumber(count),
              style: BasalType.display.copyWith(
                color: count == null ? c.textMuted : c.text,
              ),
            ),
            Text(
              'of ${formatNumber(d.goal)}',
              style: BasalType.bodyLarge.copyWith(color: c.textMuted),
            ),
            if (distance != null)
              Text(
                formatDistance(distance),
                style: BasalType.caption.copyWith(color: c.textMuted),
              ),
            if (count != null) ...[
              const SizedBox(height: Space.s4),
              VerdictTag(verdict: verdict, baselineDays: d.baselineDays),
            ],
          ],
        ),
      ),
      if (count != null) ...[
        const SizedBox(height: Space.s16),
        StepsRangeBar(steps: d),
        const SizedBox(height: Space.s8),
        Text(
          d.typical == null
              ? learningText(d.baselineDays)
              : 'Your usual: ${formatRange(formatNumber, d.typical!.low, d.typical!.high)} steps',
          style: BasalType.caption.copyWith(color: c.textMuted),
        ),
      ],
      sectionGap,
      Section(
        title: 'By hour',
        child: HourlyBars(
          hourly: d.hourly,
          color: c.steps,
          nowHour: services.day.isToday ? now.hour : null,
        ),
      ),
    ];
  }
}
