import 'package:material_ui/material_ui.dart';

import '../../api/api.dart';
import '../../api/models.dart';
import '../../format/copy.dart';
import '../../format/format.dart';
import '../../state/resource.dart';
import '../components/day_pager.dart';
import '../components/hypnogram.dart';
import '../components/insight_block.dart';
import '../components/layout.dart';
import '../components/metric_row.dart';
import '../components/score_ring.dart';
import '../components/skeleton.dart';
import '../components/status.dart';
import '../theme/theme.dart';
import 'home_shell.dart';
import 'recovery_screen.dart';
import 'settings_screen.dart';
import 'shared.dart';
import 'signed_in.dart';

/// Today (docs/ux.md): sky wash, header with DayPager and avatar, SyncLine, banner slot, the
/// ring trio, the recovery insight, last night, vitals and steps.
class TodayScreen extends StatefulWidget {
  const TodayScreen({
    super.key,
    required this.services,
    required this.openSleep,
    required this.openSteps,
    this.active = true,
  });

  final Services services;
  final VoidCallback openSleep;
  final VoidCallback openSteps;

  /// The tab is on screen (hidden tabs load when shown).
  final bool active;

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen>
    with FollowsDayAndSync<TodayScreen> {
  @override
  Services get services => widget.services;

  @override
  bool get isActive => widget.active;

  late final Resource<Today> _today = Resource(
    () => services.repo.today(services.day.day),
    now: services.now,
  );

  @override
  void initState() {
    super.initState();
    followDayAndSync();
  }

  @override
  void didUpdateWidget(TodayScreen old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) activeChanged();
  }

  @override
  void initialLoad() => _today.load();

  @override
  void onDayChanged() => _today.load(clear: true);

  @override
  void onSynced() => _today.load();

  @override
  void dispose() {
    unfollowDayAndSync();
    _today.dispose();
    super.dispose();
  }

  /// Settings saves the step goal itself and bumps the connection revision, so every tab
  /// reloads after the save lands, not when the pop starts.
  void _openSettings() => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => SettingsScreen(services: services)),
  );

  @override
  Widget build(BuildContext context) {
    final s = services;
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([_today, s.connection, s.connect]),
        builder: (context, _) {
          final conn = s.connection.connection;
          final data = _today.data;
          final importing = s.connection.importing;
          final banner = conn == null ? null : connectionBanner(conn, s.now());
          return TabBody(
            services: s,
            wash: true,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: DayPager(day: s.day),
                    ),
                  ),
                  const SizedBox(width: Space.s8),
                  _Avatar(
                    email: s.session.user?.email ?? '',
                    onTap: _openSettings,
                  ),
                ],
              ),
              const SizedBox(height: Space.s4),
              SyncLine(
                connection: conn,
                now: s.now(),
                syncing: s.connection.syncing || importing,
                staleSince: _today.error != null && data != null
                    ? _today.loadedAt
                    : null,
                offline: _today.error is NetworkException,
                onRetry: s.connection.syncNow,
              ),
              if (banner != null) ...[
                const SizedBox(height: Space.s16),
                InlineBanner(
                  icon: Ph.warningCircle,
                  text: banner,
                  actionLabel: 'Reconnect',
                  onAction: s.connect.connect,
                  busy: s.connect.busy,
                  footnote: s.connect.message,
                ),
              ],
              if (importing) ...[
                const SizedBox(height: Space.s24),
                const _Importing(),
              ],
              const SizedBox(height: Space.s24),
              if (data == null)
                _today.error != null
                    ? LoadFailed(onRetry: _today.load)
                    : const _TodaySkeleton()
              else if (importing && data.isEmpty)
                const _TodaySkeleton()
              else
                _TodayContent(
                  services: s,
                  today: data,
                  openSleep: widget.openSleep,
                  openSteps: widget.openSteps,
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.email, required this.onTap});

  final String email;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final initial = email.isEmpty ? '?' : email.characters.first.toUpperCase();
    return Semantics(
      button: true,
      label: 'Settings',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: c.surface,
        shape: CircleBorder(side: BorderSide(color: c.border)),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox.square(
            dimension: Space.touch,
            child: Center(
              child: Text(
                initial,
                style: BasalType.label.copyWith(color: c.text),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Importing extends StatelessWidget {
  const _Importing();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Importing your last 90 days',
          style: BasalType.title.copyWith(color: c.text),
        ),
        const SizedBox(height: Space.s8),
        Prose(
          'This takes a minute or two. Recent days appear first.',
          style: BasalType.body.copyWith(color: c.textMuted),
        ),
      ],
    );
  }
}

class _TodaySkeleton extends StatelessWidget {
  const _TodaySkeleton();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget ring() => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CustomPaint(
          size: const Size.square(ScoreRing.smallSize),
          painter: ScoreRingPainter(
            progress: null,
            average: null,
            stroke: ScoreRing.smallStroke,
            track: c.track,
            fill: c.track,
            tick: c.track,
          ),
        ),
        const SizedBox(height: Space.s8),
        const SkeletonBox(width: 48, height: 16),
      ],
    );
    return SkeletonPulse(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Panel(
            padding: const EdgeInsets.all(Space.s16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [ring(), ring(), ring()],
            ),
          ),
          sectionGap,
          const SkeletonBox(width: 140, height: 24),
          groupGap,
          const SkeletonBox(height: 48),
          sectionGap,
          const SkeletonBox(height: 96, radius: Radii.surface),
          sectionGap,
          const SkeletonBox(height: 320, radius: Radii.surface),
        ],
      ),
    );
  }
}

class _TodayContent extends StatelessWidget {
  const _TodayContent({
    required this.services,
    required this.today,
    required this.openSleep,
    required this.openSteps,
  });

  final Services services;
  final Today today;
  final VoidCallback openSleep;
  final VoidCallback openSteps;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = today;
    final recovery = t.recoveryScore;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (t.isEmpty) ...[
          Prose(
            'Nothing synced for ${formatShortDate(t.date)} yet. Your Fitbit syncs through the Google Health app.',
            style: BasalType.body.copyWith(color: c.textMuted),
          ),
          const SizedBox(height: Space.s16),
        ],
        _RingTrio(
          today: t,
          onSleep: openSleep,
          onSteps: openSteps,
          onRecovery: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => RecoveryScreen(services: services),
            ),
          ),
        ),
        sectionGap,
        InsightBlock(
          title: recovery.label ?? 'Recovery',
          sentence: recovery.headline,
          components: recovery.components,
        ),
        sectionGap,
        Section(
          title: 'Last night',
          child: _LastNight(
            summary: t.lastSleep,
            date: t.date,
            onTap: openSleep,
          ),
        ),
        sectionGap,
        Section(
          title: 'Vitals',
          child: PanelRows(
            indent: Space.s16,
            children: [
              for (final v in t.vitals)
                VitalRow(services: services, reading: v),
            ],
          ),
        ),
        sectionGap,
        Section(
          title: 'Steps',
          child: Panel(
            child: _StepsRow(steps: t.steps, onTap: openSteps),
          ),
        ),
      ],
    );
  }
}

/// Sleep · Recovery · Steps in one surface. At large text sizes they stack.
class _RingTrio extends StatelessWidget {
  const _RingTrio({
    required this.today,
    required this.onSleep,
    required this.onRecovery,
    required this.onSteps,
  });

  final Today today;
  final VoidCallback onSleep;
  final VoidCallback onRecovery;
  final VoidCallback onSteps;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final steps = today.steps;
    final rings = [
      _tap(
        onSleep,
        scoreRing(name: 'Sleep', score: today.sleepScore, color: c.sleep),
      ),
      _tap(
        onRecovery,
        scoreRing(
          name: 'Recovery',
          score: today.recoveryScore,
          color: c.recovery,
        ),
      ),
      _tap(
        onSteps,
        ScoreRing(
          color: c.steps,
          progress: steps.count == null ? null : steps.count! / steps.goal,
          value: steps.count == null ? null : formatNumber(steps.count!),
          label: 'of ${formatNumber(steps.goal)}',
          reason: 'No steps yet',
          semanticLabel: steps.count == null
              ? 'Steps, none recorded, goal ${formatNumber(steps.goal)}'
              : 'Steps ${formatNumber(steps.count!)} of ${formatNumber(steps.goal)}',
        ),
      ),
    ];
    return Panel(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.s8,
        vertical: Space.s16,
      ),
      child: context.largeText
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < rings.length; i++) ...[
                  if (i > 0) const SizedBox(height: Space.s16),
                  rings[i],
                ],
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [for (final r in rings) Expanded(child: r)],
            ),
    );
  }

  /// One node for screen readers: the ring's label, a button, and the tap action.
  Widget _tap(VoidCallback onTap, Widget child) => MergeSemantics(
    child: Semantics(
      button: true,
      child: InkWell(
        borderRadius: Radii.surfaceRadius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.s4),
          child: child,
        ),
      ),
    ),
  );
}

/// A small ScoreRing for a Score: "Recovery 72 of 100, Recovered".
ScoreRing scoreRing({
  required String name,
  required Score score,
  required Color color,
  bool hero = false,
  bool onWash = false,
}) {
  final v = score.value;
  final avg = score.average;
  return ScoreRing(
    color: color,
    hero: hero,
    onWash: onWash,
    progress: v == null ? null : v / 100,
    average: avg == null ? null : avg / 100,
    value: v?.toString(),
    label: hero ? score.label : name,
    reason: scoreReason(score),
    semanticLabel: v == null
        ? '$name, no score, ${scoreReason(score)}'
        : '$name $v of 100${score.label == null ? '' : ', ${score.label}'}',
  );
}

class _LastNight extends StatelessWidget {
  const _LastNight({
    required this.summary,
    required this.date,
    required this.onTap,
  });

  final SleepSummary? summary;
  final DateTime date;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = summary;
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    if (s == null) {
      return Panel(
        padding: const EdgeInsets.all(Space.s16),
        child: Text(
          'No sleep recorded for the night ending ${formatShortDate(date)}.',
          style: BasalType.body.copyWith(color: c.textMuted),
        ),
      );
    }
    final range =
        '${formatTime(s.start.wall, use24h: use24h)} to ${formatTime(s.end.wall, use24h: use24h)}';
    return Panel(
      child: Semantics(
        button: true,
        label:
            'Last night, $range, ${formatDuration(s.asleepMin)} asleep. '
            '${StageBar.describe(s)}. Opens Sleep',
        onTap: onTap,
        excludeSemantics: true,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(Space.s16),
            child: Row(
              children: [
                Icon(Ph.moonStars, size: 20, color: c.sleep),
                const SizedBox(width: Space.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        range,
                        style: BasalType.label.copyWith(color: c.textMuted),
                      ),
                      const SizedBox(height: Space.s4),
                      ValueUnit(
                        value: formatDuration(s.asleepMin),
                        unit: 'asleep',
                      ),
                      const SizedBox(height: Space.s8),
                      StageBar(summary: s),
                    ],
                  ),
                ),
                const SizedBox(width: Space.s8),
                Icon(Ph.caretRight, size: 20, color: c.textFaint),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StepsRow extends StatelessWidget {
  const _StepsRow({required this.steps, required this.onTap});

  final StepsSummary steps;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final count = steps.count;
    final distance = steps.distanceM;
    return MetricRow(
      icon: Ph.sneakerMove,
      color: c.steps,
      label: 'Steps',
      value: count == null ? null : formatNumber(count),
      verdict: steps.verdict,
      baselineDays: steps.baselineDays,
      semanticLabel: stepsSemantics(steps),
      rangeBar: count == null ? null : StepsRangeBar(steps: steps),
      below: distance == null
          ? null
          : Text(
              formatDistance(distance),
              style: BasalType.caption.copyWith(color: c.textMuted),
            ),
      onTap: onTap,
    );
  }
}
