// Today: values, verdicts, states, banners, pull to refresh, reduced motion, large text.
import 'dart:async';

import 'package:basal/ui/components/hypnogram.dart';
import 'package:basal/ui/components/score_ring.dart';
import 'package:basal/ui/theme/theme.dart';
import 'package:basal/ui/screens/recovery_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_server.dart';
import 'support/harness.dart';

/// The fill of the ring whose semantics label starts with [name].
double? _ringProgress(WidgetTester tester, String name) {
  final ring = find.byWidgetPredicate(
    (w) => w is ScoreRing && w.semanticLabel.startsWith(name),
  );
  final paint = tester.widget<CustomPaint>(
    find.descendant(of: ring, matching: find.byType(CustomPaint)).first,
  );
  return (paint.painter! as ScoreRingPainter).progress;
}

void main() {
  testWidgets('renders scores, vitals with verdict text, sleep and steps', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);

    expect(find.text('Today, Dec 14'), findsOne);
    expect(find.bySemanticsLabel('Sleep 81 of 100, Good'), findsOne);
    expect(find.bySemanticsLabel('Recovery 72 of 100, Recovered'), findsOne);
    expect(find.bySemanticsLabel('Steps 8,412 of 8,000'), findsOne);
    expect(find.text('of 8,000'), findsOne);
    expect(
      find.text(
        'HRV is 12% above your usual and resting heart rate is steady.',
      ),
      findsOne,
    );
    expect(find.text('7h 12m asleep'), findsOne);
    expect(find.text('58'), findsOne);
    expect(find.text('+0.4'), findsOne);
    expect(find.text('°C'), findsOne);
    expect(find.text('8,412'), findsWidgets);
    expect(find.text('6.1 km'), findsOne);
    // HRV is the one out-of-range vital: text verdict, never colour alone.
    expect(find.textContaining('Above usual'), findsOne);
    expect(
      find.bySemanticsLabel('HRV, 72 ms, above your usual 58 to 68'),
      findsOne,
    );
    expect(
      find.bySemanticsLabel(
        RegExp(r'^Resting heart rate, 58 bpm, within your usual 54 to 61'),
      ),
      findsWidgets,
    );
  });

  testWidgets('vital values line up; the verdict uses a caret icon', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);

    // Units sit in a fixed slot, so every value ends at the same x.
    final rights = {
      for (final v in ['58', '96.4', '14.2', '+0.4'])
        tester.getRect(find.text(v)).right,
    };
    expect(rights, hasLength(1));
    expect(find.byIcon(PhFill.caretUp), findsOne);
    expect(find.textContaining('▲'), findsNothing);
  });

  testWidgets('last night shows the stacked stage bar', (tester) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);

    final bar = find.byType(StageBar);
    expect(tester.getSize(bar).height, StageBar.height);
    expect(tester.getSize(bar).width, greaterThan(100));
    expect(
      find.bySemanticsLabel(
        RegExp(r'^Last night, .*Stages: Awake 18m, REM 1h 35m, Light 4h 0m'),
      ),
      findsOne,
    );
  });

  testWidgets('steps use the server verdict and observed range', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today);
    // The server decides: say "above" even though 8,412 is inside the band here.
    (server.todays[today]!['steps'] as Map)['verdict'] = 'above';
    await pumpApp(tester, server);

    expect(
      find.bySemanticsLabel(RegExp(r'^Steps, 8,412 steps, above your usual')),
      findsOne,
    );
    expect(find.textContaining('Above usual'), findsNWidgets(2));
  });

  testWidgets('How this is calculated expands inline', (tester) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);

    expect(find.text('72 ms against your usual 64 ms'), findsNothing);
    await tapVisible(tester, find.text('How this is calculated'));
    await tester.pumpAndSettle();
    expect(find.text('72 ms against your usual 64 ms'), findsOne);
    expect(find.text('80 · weight 50%'), findsOne);
  });

  testWidgets('building baseline: values show, verdicts say learning', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today, buildingBaseline: true);
    await pumpApp(tester, server);

    expect(find.text('58'), findsOne);
    expect(find.text('Learning your usual · 3 of 7 days'), findsNWidgets(6));
    expect(
      find.bySemanticsLabel(
        'Resting heart rate, 58 bpm, still learning your usual, 3 of 7 days',
      ),
      findsOne,
    );
    expect(find.text('Needs 7 days'), findsOne);
    expect(find.bySemanticsLabel('Recovery, no score, Needs 7 days'), findsOne);
    expect(find.textContaining('Above usual'), findsNothing);
  });

  testWidgets('no data for the day: dashes, reasons and a plain note', (
    tester,
  ) async {
    await pumpApp(tester, FakeServer());

    expect(
      find.text(
        'Nothing synced for Dec 14 yet. Your Fitbit syncs through the Google Health app.',
      ),
      findsOne,
    );
    expect(find.text('No reading'), findsNWidgets(6)); // five vitals and steps
    expect(find.text('No sleep recorded'), findsOne);
    expect(
      find.text('No sleep recorded for the night ending Dec 14.'),
      findsOne,
    );
  });

  testWidgets('pull to refresh posts a sync, polls, then reloads', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);
    final todayLoads = server.count('GET /api/today');
    final polls = server.count('GET /api/connection');

    await tester.fling(find.text('Today, Dec 14'), const Offset(0, 500), 1500);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(server.count('POST /api/sync'), 1);
    expect(server.count('GET /api/connection'), polls + 1);
    expect(find.text('Syncing…'), findsOne);

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(server.count('GET /api/connection'), polls + 2);
    expect(server.count('GET /api/today'), greaterThan(todayLoads));
    expect(find.text('Syncing…'), findsNothing);
  });

  testWidgets('needs_reauth shows the banner and Reconnect runs OAuth', (
    tester,
  ) async {
    final server = FakeServer()
      ..status = 'needs_reauth'
      ..completeStartsBackfill = false
      ..seedToday(today);
    final oauth = FakeOAuth();
    await pumpApp(tester, server, oauth: oauth);

    const text =
        'Basal lost access to your Fitbit data. Reconnect to keep syncing.';
    expect(find.text(text), findsOne);
    await tester.tap(find.text('Reconnect'));
    await tester.pumpAndSettle();

    expect(oauth.launched, hasLength(1));
    expect(find.text(text), findsNothing);
  });

  testWidgets('other connection banners', (tester) async {
    final server = FakeServer()
      ..missingScopes = ['activity', 'sleep']
      ..seedToday(today);
    await pumpApp(tester, server);
    expect(
      find.text(
        "Basal can't read your activity and sleep. Reconnect and allow it.",
      ),
      findsOne,
    );

    server
      ..missingScopes = []
      ..refreshTokenExpiresAt = '2026-12-14T20:00:00+00:00';
    await pumpApp(tester, server);
    expect(
      find.text(
        'Your Google connection expires tomorrow. Reconnect to keep syncing.',
      ),
      findsOne,
    );

    server
      ..refreshTokenExpiresAt = null
      ..status = 'account_not_linked';
    await pumpApp(tester, server);
    expect(
      find.text(
        "Google Health isn't set up for this account. Sign in to the Google Health app, then reconnect.",
      ),
      findsOne,
    );
  });

  testWidgets('a failed last sync is a SyncLine with Retry, not a banner', (
    tester,
  ) async {
    final server = FakeServer()
      ..lastSyncError = 'rate_limited'
      ..seedToday(today);
    await pumpApp(tester, server);

    expect(find.bySemanticsLabel('Last sync failed. Retry'), findsOne);
    await tester.tap(find.bySemanticsLabel('Last sync failed. Retry'));
    await tester.pump();
    await tester.pump();
    expect(server.count('POST /api/sync'), 1);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('offline after a load keeps content and says so', (tester) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);

    server.offline = true;
    await tester.fling(find.text('Today, Dec 14'), const Offset(0, 500), 1500);
    await tester.pumpAndSettle();

    expect(find.textContaining('Offline · showing data from'), findsOne);
    expect(find.text('Recovered'), findsOne);
  });

  testWidgets('a slow answer for an older day never replaces a newer day', (
    tester,
  ) async {
    final server = FakeServer()
      ..seedToday(today)
      ..seedToday(yesterday)
      ..seedToday('2026-12-12');
    final dec13 = server.todays[yesterday]!['recovery_score'] as Map;
    dec13['value'] = 40;
    dec13['label'] = 'Low';
    await pumpApp(tester, server);

    final hold = server.gates['/api/today?date=$yesterday'] = Completer();
    await tester.tap(find.bySemanticsLabel('Previous day').first);
    await tester.pump(); // Dec 13 requested and held
    await tester.tap(find.bySemanticsLabel('Previous day').first);
    await tester.pump(); // Dec 12 requested and answered
    await tester.pump();
    hold.complete(); // the Dec 13 answer arrives last
    await tester.pumpAndSettle();

    expect(find.text('Sat, Dec 12'), findsOne);
    expect(find.bySemanticsLabel('Recovery 72 of 100, Recovered'), findsOne);
    expect(find.bySemanticsLabel(RegExp('^Recovery 40')), findsNothing);
  });

  testWidgets('hidden tabs load nothing until they are shown', (tester) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);

    expect(server.log.where((l) => l.contains('/api/sleep')), isEmpty);
    expect(server.log.where((l) => l.contains('/api/steps')), isEmpty);
    expect(server.log.where((l) => l.contains('/api/series')), isEmpty);
    expect(server.count('GET /api/today'), 1);

    // A sync while Today is on screen reloads only Today.
    await tester.fling(find.text('Today, Dec 14'), const Offset(0, 500), 1500);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(server.log.where((l) => l.contains('/api/sleep')), isEmpty);

    await openTab(tester, 'Sleep');
    expect(server.count('GET /api/sleep'), 1);
  });

  testWidgets('polling stops in the background and resumes on return', (
    tester,
  ) async {
    final server = FakeServer()
      ..seedToday(today)
      ..syncPolls = 1000;
    await pumpApp(tester, server);
    await tester.fling(find.text('Today, Dec 14'), const Offset(0, 500), 1500);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    // A request already on its way may still land; after that, no scheduled polls.
    await tester.pump(const Duration(seconds: 1));
    final polls = server.count('GET /api/connection');
    await tester.pump(const Duration(seconds: 30));
    expect(server.count('GET /api/connection'), polls);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    final resumed = server.count('GET /api/connection');
    expect(resumed, greaterThan(polls));
    await tester.pump(const Duration(seconds: 3));
    expect(server.count('GET /api/connection'), greaterThan(resumed));
    server.syncPolls = 0;
    server.syncing = false;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('after three failed polls the sync wait stops', (tester) async {
    final server = FakeServer()
      ..seedToday(today)
      ..syncPolls = 1000;
    await pumpApp(tester, server);
    await tester.fling(find.text('Today, Dec 14'), const Offset(0, 500), 1500);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    server.offline = true;
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 3));
    }
    final polls = server.count('GET /api/connection');
    await tester.pump(const Duration(seconds: 30));
    expect(server.count('GET /api/connection'), polls);
    await tester.pumpAndSettle();
  });

  testWidgets('a failed first load shows Try again', (tester) async {
    final server = FakeServer()..dataOffline = true;
    await pumpApp(tester, server);

    expect(find.text('Try again'), findsOne);
    server
      ..dataOffline = false
      ..seedToday(today);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(find.text('Recovered'), findsOne);
  });

  testWidgets('tapping the recovery ring opens Recovery detail', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);

    await tester.tap(find.bySemanticsLabel('Recovery 72 of 100, Recovered'));
    await tester.pumpAndSettle();

    expect(find.byType(RecoveryScreen), findsOne);
    expect(find.text('72 ms against your usual 64 ms'), findsOne);
    expect(server.queries('/api/series/recovery_score').single, {
      'from': '2026-11-15',
      'to': today,
    });
  });

  testWidgets('the selected day is shared and resets after an hour away', (
    tester,
  ) async {
    var clock = testNow;
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server, now: () => clock);

    await tester.tap(find.bySemanticsLabel('Previous day').first);
    await tester.pumpAndSettle();
    expect(find.text('Yesterday, Dec 13'), findsWidgets);
    // Hidden tabs load nothing until shown, then load the shared day.
    expect(server.queries('/api/sleep'), isEmpty);
    await openTab(tester, 'Sleep');
    expect(find.text('Yesterday, Dec 13'), findsWidgets);
    expect(server.queries('/api/sleep').single['date'], yesterday);
    await openTab(tester, 'Today');

    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    clock = clock.add(const Duration(minutes: 30));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Yesterday, Dec 13'), findsWidgets);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    clock = clock.add(const Duration(minutes: 61));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Today, Dec 14'), findsWidgets);
  });

  testWidgets('rings sweep in, and render final state under reduced motion', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server, settle: false);
    // Let the data arrive, then one frame into the sweep.
    for (var i = 0; i < 5 && find.byType(ScoreRing).evaluate().isEmpty; i++) {
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 50));
    expect(_ringProgress(tester, 'Recovery'), lessThan(0.72));
    await tester.pumpAndSettle();
    expect(_ringProgress(tester, 'Recovery'), closeTo(0.72, 1e-9));

    await pumpApp(
      tester,
      FakeServer()..seedToday(today),
      media: const MediaQueryData(disableAnimations: true),
      settle: false,
    );
    for (var i = 0; i < 5 && find.byType(ScoreRing).evaluate().isEmpty; i++) {
      await tester.pump();
    }
    expect(_ringProgress(tester, 'Recovery'), closeTo(0.72, 1e-9));
    expect(_ringProgress(tester, 'Sleep'), closeTo(0.81, 1e-9));
  });

  testWidgets('200% text: no overflow, the ring trio stacks', (tester) async {
    final server = FakeServer()
      ..seedToday(today)
      ..status = 'needs_reauth';
    await pumpApp(
      tester,
      server,
      media: const MediaQueryData(textScaler: TextScaler.linear(2)),
    );

    expect(tester.takeException(), isNull);
    final sleep = tester.getCenter(
      find.bySemanticsLabel('Sleep 81 of 100, Good'),
    );
    final recovery = tester.getCenter(
      find.bySemanticsLabel('Recovery 72 of 100, Recovered'),
    );
    expect(recovery.dy, greaterThan(sleep.dy));
    // Scroll through the whole screen so every row is laid out and painted.
    await tester.drag(find.text('Today, Dec 14'), const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
