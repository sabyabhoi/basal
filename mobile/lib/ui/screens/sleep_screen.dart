import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/copy.dart';
import '../../format/format.dart';
import '../../state/resource.dart';
import '../../state/trend_controller.dart';
import '../components/day_pager.dart';
import '../components/hypnogram.dart';
import '../components/insight_block.dart';
import '../components/layout.dart';
import '../components/range_bar.dart';
import '../components/segmented_pill.dart';
import '../components/skeleton.dart';
import '../components/status.dart';
import '../theme/theme.dart';
import 'home_shell.dart';
import 'shared.dart';
import 'signed_in.dart';
import 'trend_section.dart';

/// The Sleep tab (docs/ux.md): the night ending on the selected day.
class SleepScreen extends StatefulWidget {
  const SleepScreen({super.key, required this.services, this.active = true});

  final Services services;

  /// The tab is on screen (hidden tabs load when shown).
  final bool active;

  @override
  State<SleepScreen> createState() => _SleepScreenState();
}

class _SleepScreenState extends State<SleepScreen>
    with FollowsDayAndSync<SleepScreen> {
  @override
  Services get services => widget.services;

  @override
  bool get isActive => widget.active;

  late final Resource<SleepDetail> _sleep = Resource(
    () => services.repo.sleep(services.day.day),
    now: services.now,
  );
  late final TrendController _trend = TrendController(
    services.repo,
    metric: SeriesMetric.sleepDuration,
    anchor: services.day.day,
    now: services.now,
  );
  SleepStage? _highlight;

  @override
  void initState() {
    super.initState();
    followDayAndSync();
  }

  @override
  void didUpdateWidget(SleepScreen old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) activeChanged();
  }

  @override
  void initialLoad() {
    _sleep.load();
    _trend.loadFor(services.day.day);
  }

  @override
  void onDayChanged() {
    _highlight = null;
    _sleep.load(clear: true);
    _trend.loadFor(services.day.day);
  }

  @override
  void onSynced() {
    _sleep.load();
    _trend.load();
  }

  @override
  void dispose() {
    unfollowDayAndSync();
    _sleep.dispose();
    _trend.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = services;
    return Scaffold(
      body: ListenableBuilder(
        listenable: _sleep,
        builder: (context, _) {
          final d = _sleep.data;
          final session = d?.session;
          final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
          return TabBody(
            services: s,
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: DayPager(day: s.day),
              ),
              const SizedBox(height: Space.s16),
              Semantics(
                header: true,
                child: Text(
                  'Sleep',
                  style: BasalType.headline.copyWith(color: c.text),
                ),
              ),
              if (session != null)
                Text(
                  '${formatTime(session.start.wall, use24h: use24h)} to ${formatTime(session.end.wall, use24h: use24h)}',
                  style: BasalType.caption.copyWith(color: c.textMuted),
                ),
              const SizedBox(height: Space.s24),
              if (d == null)
                _sleep.error != null
                    ? LoadFailed(onRetry: _sleep.load)
                    : const SkeletonPulse(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SkeletonBox(width: 120, height: 60),
                            sectionGap,
                            SkeletonBox(height: 112, radius: Radii.surface),
                            sectionGap,
                            SkeletonBox(height: 240, radius: Radii.surface),
                          ],
                        ),
                      )
              else
                ..._content(context, d),
              sectionGap,
              Section(
                title: 'Trend',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListenableBuilder(
                      listenable: _trend,
                      builder: (context, _) => SegmentedPill<SeriesMetric>(
                        options: const [
                          SeriesMetric.sleepDuration,
                          SeriesMetric.sleepScore,
                        ],
                        labelOf: (m) => m == SeriesMetric.sleepDuration
                            ? 'Duration'
                            : 'Score',
                        selected: _trend.metric,
                        onChanged: _trend.setMetric,
                        semanticLabel: 'Trend metric',
                      ),
                    ),
                    groupGap,
                    TrendSection(
                      controller: _trend,
                      color: c.sleep,
                      today: s.day.today,
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _content(BuildContext context, SleepDetail d) {
    final c = context.colors;
    final score = d.score;
    final session = d.session;
    final v = score.value;
    return [
      Semantics(
        label: v == null
            ? 'Sleep score, none, ${scoreReason(score)}'
            : 'Sleep score $v of 100${score.label == null ? '' : ', ${score.label}'}',
        excludeSemantics: true,
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: Space.s12,
          children: [
            Text(
              v?.toString() ?? '–',
              style: BasalType.display.copyWith(
                color: v == null ? c.textMuted : c.text,
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: Space.s8),
              child: Text(
                score.label ?? scoreReason(score),
                style: BasalType.title.copyWith(color: c.textMuted),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: Space.s8),
      Prose(score.headline, style: BasalType.bodyLarge.copyWith(color: c.text)),
      sectionGap,
      if (session == null)
        EmptyFrame(
          message:
              'No sleep recorded for the night ending ${formatShortDate(d.date)}.',
        )
      else if (!session.processed)
        const EmptyFrame(
          message:
              'Google is still working out your sleep stages. Check back soon.',
        )
      else
        Hypnogram(session: session, highlight: _highlight),
      if (session != null) ...[
        sectionGap,
        _StageTiles(
          session: session,
          typical: d.typicalStages,
          highlight: _highlight,
          onTap: (stage) =>
              setState(() => _highlight = _highlight == stage ? null : stage),
        ),
        sectionGap,
        Section(
          title: 'Details',
          child: _Details(session: session, typicalAsleep: d.typicalAsleep),
        ),
      ],
      if (score.components.isNotEmpty) ...[
        groupGap,
        ScoreDisclosure(components: score.components),
      ],
    ];
  }
}

class _StageTiles extends StatelessWidget {
  const _StageTiles({
    required this.session,
    required this.typical,
    required this.highlight,
    required this.onTap,
  });

  final SleepSession session;
  final Map<SleepStage, TypicalRange> typical;
  final SleepStage? highlight;
  final ValueChanged<SleepStage> onTap;

  @override
  Widget build(BuildContext context) {
    final rows = session.rows;
    final total = rows.fold(0, (sum, s) => sum + session.minutesIn(s));
    final columns = context.largeText ? 1 : 2;
    return LayoutBuilder(
      builder: (context, box) {
        final w = (box.maxWidth - Space.s12 * (columns - 1)) / columns;
        return Wrap(
          spacing: Space.s12,
          runSpacing: Space.s12,
          children: [
            for (final s in rows)
              SizedBox(
                width: w,
                child: StageTile(
                  stage: s,
                  minutes: session.minutesIn(s),
                  percent: total == 0
                      ? 0
                      : (100 * session.minutesIn(s) / total).round(),
                  typical: typical[s],
                  selected: highlight == s,
                  onTap: session.processed ? () => onTap(s) : null,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _Details extends StatelessWidget {
  const _Details({required this.session, required this.typicalAsleep});

  final SleepSession session;
  final TypicalRange? typicalAsleep;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = typicalAsleep;
    final verdict = t?.verdictFor(session.asleepMin) ?? Verdict.noBaseline;
    final asleepSemantics = rangeSemantics(
      value: '${formatDuration(session.asleepMin)} asleep',
      verdict: verdict,
      typical: t,
      format: (v) => formatDuration(v.round()),
    );
    final fall = session.minutesToFallAsleep;
    return PanelRows(
      children: [
        _DetailRow(
          label: 'Time in bed',
          value: formatDuration(session.inBedMin),
        ),
        _DetailRow(
          label: 'Time asleep',
          value: formatDuration(session.asleepMin),
          detail: t == null
              ? 'Learning your usual'
              : 'Usual ${formatRange((v) => formatDuration(v.round()), t.low, t.high)}',
          semantics: 'Time asleep, $asleepSemantics',
          below: RangeBar(
            color: c.sleep,
            value: session.asleepMin.toDouble(),
            low: t?.low,
            high: t?.high,
            outOfRange: verdict.outOfRange,
            semanticLabel: asleepSemantics,
          ),
        ),
        _DetailRow(
          label: 'Efficiency',
          value: '${(session.efficiency * 100).round()}%',
        ),
        _DetailRow(
          label: 'Time to fall asleep',
          value: fall == null ? '–' : formatDuration(fall),
        ),
      ],
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.detail,
    this.below,
    this.semantics,
  });

  final String label;
  final String value;
  final String? detail;
  final Widget? below;
  final String? semantics;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      label: semantics ?? '$label, $value',
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.s16,
            vertical: Space.s12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: BasalType.body.copyWith(color: c.text),
                    ),
                  ),
                  const SizedBox(width: Space.s8),
                  // Natural width, hard against the right edge, so values line up.
                  Text(
                    value,
                    textAlign: TextAlign.end,
                    style: BasalType.value.copyWith(color: c.text),
                  ),
                ],
              ),
              if (detail != null)
                Text(
                  detail!,
                  style: BasalType.caption.copyWith(color: c.textMuted),
                ),
              if (below != null) ...[const SizedBox(height: Space.s8), below!],
            ],
          ),
        ),
      ),
    );
  }
}
