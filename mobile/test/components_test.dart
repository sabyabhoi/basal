// Components in isolation: their states (default, pressed, disabled, loading, empty, error),
// semantics and reduced motion.
import 'package:basal/api/models.dart';
import 'package:basal/state/selected_day.dart';
import 'package:basal/ui/components/buttons.dart';
import 'package:basal/ui/components/day_pager.dart';
import 'package:basal/ui/components/hourly_bars.dart';
import 'package:basal/ui/components/insight_block.dart';
import 'package:basal/ui/components/range_bar.dart';
import 'package:basal/ui/components/score_ring.dart';
import 'package:basal/ui/components/segmented_pill.dart';
import 'package:basal/ui/components/skeleton.dart';
import 'package:basal/ui/components/status.dart';
import 'package:basal/ui/components/text_field.dart';
import 'package:basal/ui/theme/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  bool reduceMotion = false,
  Brightness brightness = Brightness.light,
}) => tester.pumpWidget(
  MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: MaterialApp(
      theme: buildTheme(
        brightness == Brightness.light ? BasalColors.light : BasalColors.dark,
      ),
      home: Scaffold(
        body: Padding(padding: const EdgeInsets.all(20), child: child),
      ),
    ),
  ),
);

void main() {
  testWidgets('buttons: pressed scale, disabled opacity, loading keeps width', (
    tester,
  ) async {
    var taps = 0;
    await _pump(
      tester,
      Column(
        children: [
          PrimaryButton(label: 'Sign in', onPressed: () => taps++),
          const SecondaryButton(label: 'Off', onPressed: null),
          PrimaryButton(label: 'Busy', loading: true, onPressed: () => taps++),
        ],
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Sign in')),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final scale = tester.widget<AnimatedScale>(
      find.ancestor(
        of: find.text('Sign in'),
        matching: find.byType(AnimatedScale),
      ),
    );
    expect(scale.scale, 0.98);
    await gesture.up();
    await tester.pump();
    expect(taps, 1);

    final off = tester.widget<Opacity>(
      find.ancestor(of: find.text('Off'), matching: find.byType(Opacity)).last,
    );
    expect(off.opacity, 0.4);

    // Loading: label hidden but laid out (same width), taps ignored.
    final busyLabel = tester.widget<Opacity>(
      find
          .ancestor(of: find.text('Busy'), matching: find.byType(Opacity))
          .first,
    );
    expect(busyLabel.opacity, 0);
    await tester.tap(find.text('Busy'), warnIfMissed: false);
    expect(taps, 1);
    expect(find.bySemanticsLabel('Busy, loading'), findsOne);
  });

  testWidgets('text field: label above, error below with icon', (tester) async {
    await _pump(
      tester,
      BasalTextField(
        label: 'Email',
        controller: TextEditingController(),
        error: 'Enter your email.',
      ),
    );
    expect(find.text('Email'), findsOne);
    expect(find.text('Enter your email.'), findsOne);
    expect(find.byIcon(Ph.warningCircle), findsOne);
  });

  testWidgets('score ring: empty state shows a dash and the reason', (
    tester,
  ) async {
    await _pump(
      tester,
      const ScoreRing(
        color: Color(0xFF000000),
        reason: 'Needs 7 days',
        label: 'Recovery',
        semanticLabel: 'Recovery, no score, Needs 7 days',
      ),
    );
    expect(find.text('–'), findsOne);
    expect(find.text('Needs 7 days'), findsOne);
    expect(find.bySemanticsLabel('Recovery, no score, Needs 7 days'), findsOne);
  });

  testWidgets('range bar: in range is calm, out of range uses attention', (
    tester,
  ) async {
    await _pump(
      tester,
      const Column(
        children: [
          RangeBar(
            key: Key('in'),
            color: Color(0xFFCA4459),
            value: 58,
            low: 54,
            high: 61,
            observedMin: 50,
            observedMax: 70,
            outOfRange: false,
            semanticLabel: '58 bpm, within your usual 54 to 61',
          ),
          RangeBar(
            key: Key('out'),
            color: Color(0xFFCA4459),
            value: 66,
            low: 54,
            high: 61,
            outOfRange: true,
            semanticLabel: '66 bpm, above your usual 54 to 61',
          ),
        ],
      ),
    );
    RangeBarPainter painter(String key) =>
        tester
                .widget<CustomPaint>(
                  find.descendant(
                    of: find.byKey(Key(key)),
                    matching: find.byType(CustomPaint),
                  ),
                )
                .painter!
            as RangeBarPainter;
    expect(painter('in').dot, BasalColors.light.text);
    expect(painter('in').ring, isNull);
    expect(painter('out').dot, BasalColors.light.attention);
    expect(painter('out').ring, BasalColors.light.surface);
    expect(
      find.bySemanticsLabel('58 bpm, within your usual 54 to 61'),
      findsOne,
    );
  });

  testWidgets('segmented pill: selection and semantics', (tester) async {
    var picked = 'B';
    await _pump(
      tester,
      StatefulBuilder(
        builder: (context, setState) => SegmentedPill<String>(
          options: const ['A', 'B', 'C'],
          labelOf: (s) => s,
          selected: picked,
          onChanged: (s) => setState(() => picked = s),
        ),
      ),
    );
    await tester.tap(find.text('C'));
    await tester.pumpAndSettle();
    expect(picked, 'C');
    expect(
      tester.getSemantics(find.bySemanticsLabel('C')),
      matchesSemantics(
        label: 'C',
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        hasTapAction: true,
      ),
    );
    // Each segment's tap target is at least 44px tall.
    expect(
      tester.getSize(find.bySemanticsLabel('A')).height,
      greaterThanOrEqualTo(Space.touch),
    );
  });

  testWidgets('day pager: forward disabled on today, picker opens', (
    tester,
  ) async {
    final day = SelectedDay(() => DateTime(2026, 12, 14, 10));
    await _pump(tester, DayPager(day: day));

    expect(find.text('Today, Dec 14'), findsOne);
    await tester.tap(find.bySemanticsLabel('Next day'));
    expect(day.day, DateTime(2026, 12, 14));
    await tester.tap(find.bySemanticsLabel('Previous day'));
    await tester.pump();
    expect(find.text('Yesterday, Dec 13'), findsOne);

    await tester.tap(find.text('Yesterday, Dec 13'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a day'), findsOne);
    await tester.tap(find.text('8'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(day.day, DateTime(2026, 12, 8));
    expect(find.text('Tue, Dec 8'), findsOne);
  });

  testWidgets('insight block: disclosure expands inline', (tester) async {
    await _pump(
      tester,
      const InsightBlock(
        title: 'Recovered',
        sentence: 'HRV is at your usual and resting heart rate is steady.',
        components: [
          ScoreComponent(
            key: 'hrv',
            label: 'HRV',
            weight: 0.5,
            score: 60,
            detail: '64 ms against your usual 64 ms',
          ),
        ],
      ),
    );
    expect(find.text('64 ms against your usual 64 ms'), findsNothing);
    await tester.tap(find.text('How this is calculated'));
    await tester.pumpAndSettle();
    expect(find.text('64 ms against your usual 64 ms'), findsOne);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('sync line states', (tester) async {
    Connection conn({String? error}) => Connection.fromJson({
      'status': 'connected',
      'connected_at': null,
      'last_sync_at': '2026-12-14T09:48:00Z',
      'last_sync_error': error,
      'syncing': false,
      'backfill_complete': true,
      'missing_scopes': <String>[],
      'refresh_token_expires_at': null,
    });
    final now = DateTime.utc(2026, 12, 14, 10);
    await _pump(tester, SyncLine(connection: conn(), now: now, onRetry: () {}));
    expect(find.text('Synced 12 min ago'), findsOne);

    var retried = false;
    await _pump(
      tester,
      SyncLine(
        connection: conn(error: 'network'),
        now: now,
        onRetry: () => retried = true,
      ),
    );
    await tester.tap(find.bySemanticsLabel('Last sync failed. Retry'));
    expect(retried, isTrue);

    await _pump(
      tester,
      SyncLine(connection: conn(), now: now, onRetry: () {}, syncing: true),
      reduceMotion: true,
    );
    expect(find.text('Syncing…'), findsOne);
    // Static under reduced motion: nothing is left to animate.
    await tester.pumpAndSettle();

    await _pump(
      tester,
      SyncLine(
        connection: conn(),
        now: now,
        onRetry: () {},
        staleSince: DateTime(2026, 12, 14, 9, 14),
        offline: true,
      ),
    );
    expect(find.textContaining('Offline · showing data from 9:14'), findsOne);

    // A server or parse error is not "Offline".
    await _pump(
      tester,
      SyncLine(
        connection: conn(),
        now: now,
        onRetry: () {},
        staleSince: DateTime(2026, 12, 14, 9, 14),
      ),
    );
    expect(
      find.textContaining("Couldn't load · showing data from 9:14"),
      findsOne,
    );
  });

  testWidgets('banner: icon, one sentence, one action', (tester) async {
    var acted = false;
    await _pump(
      tester,
      InlineBanner(
        icon: Ph.warningCircle,
        text:
            'Basal lost access to your Fitbit data. Reconnect to keep syncing.',
        actionLabel: 'Reconnect',
        onAction: () => acted = true,
      ),
    );
    await tester.tap(find.text('Reconnect'));
    expect(acted, isTrue);
  });

  testWidgets('skeleton pulses, but is static under reduced motion', (
    tester,
  ) async {
    await _pump(
      tester,
      const SkeletonPulse(child: SkeletonBox(height: 40)),
      reduceMotion: true,
    );
    await tester.pumpAndSettle(); // would time out if it kept pulsing
    final fade = tester.widget<FadeTransition>(
      find.descendant(
        of: find.byType(SkeletonPulse),
        matching: find.byType(FadeTransition),
      ),
    );
    expect(fade.opacity.value, 1);

    await _pump(tester, const SkeletonPulse(child: SkeletonBox(height: 40)));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.hasRunningAnimations, isTrue);
  });

  testWidgets('hourly bars: future hours are stubs, now tick on today', (
    tester,
  ) async {
    await _pump(
      tester,
      HourlyBars(
        hourly: [for (var h = 0; h < 24; h++) h < 10 ? 500 : null],
        color: BasalColors.light.steps,
        nowHour: 10,
      ),
    );
    expect(
      find.bySemanticsLabel(RegExp(r'^Steps by hour, 5,000 in total')),
      findsOne,
    );
  });

  testWidgets('dark theme builds every token', (tester) async {
    await _pump(
      tester,
      const PrimaryButton(label: 'Go', onPressed: null),
      brightness: Brightness.dark,
    );
    final context = tester.element(find.text('Go'));
    expect(context.colors.bg, const Color(0xFF0A1018));
    expect(context.colors.surfaceShadow, isEmpty);
    expect(Theme.of(context).brightness, Brightness.dark);
  });
}
