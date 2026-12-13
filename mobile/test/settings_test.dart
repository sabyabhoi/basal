// Settings: step goal debounce, disconnect keep/delete, theme override, account.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:basal/ui/theme/theme.dart';

import 'support/fake_server.dart';
import 'support/harness.dart';

void main() {
  testWidgets('step goal: taps show at once, one debounced PUT', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);
    await openSettings(tester);
    expect(find.text('8,000'), findsOne);

    final plus = find.bySemanticsLabel('Increase step goal by 500');
    await tapVisible(tester, plus);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(plus);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(plus);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('9,500'), findsOne);
    expect(server.count('PUT /api/settings'), 0);
    await tester.pump(const Duration(milliseconds: 400));
    expect(server.count('PUT /api/settings'), 1);
    expect(server.bodies['PUT /api/settings']!.single, {'step_goal': 9500});
    final put = server.requests.lastWhere((r) => r.method == 'PUT');
    expect(put.headers['Content-Type'], startsWith('application/json'));
    expect(jsonDecode(put.body), {'step_goal': 9500});

    // Back on Today, the ring label follows the new goal.
    server.seedToday(today);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('of 9,500'), findsOne);
  });

  testWidgets('going back right after a change still shows the new goal', (
    tester,
  ) async {
    final server = FakeServer()
      ..seedToday(today)
      ..seedSteps(today);
    await pumpApp(tester, server);
    await openSettings(tester);

    await tapVisible(
      tester,
      find.bySemanticsLabel('Increase step goal by 500'),
    );
    await tester.pump();
    // Back before the 600 ms debounce: leaving flushes the PUT, and the save bumps the
    // connection revision, so Today (and Steps, when shown) reload after it lands.
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(server.bodies['PUT /api/settings']!.single, {'step_goal': 8500});
    expect(find.text('of 8,500'), findsOne);
    await openTab(tester, 'Steps');
    expect(find.text('of 8,500'), findsOne);
  });

  testWidgets('step goal stays within 1,000 to 50,000', (tester) async {
    final server = FakeServer()
      ..stepGoal = 1500
      ..seedToday(today);
    await pumpApp(tester, server);
    await openSettings(tester);

    final minus = find.bySemanticsLabel('Decrease step goal by 500');
    await tapVisible(tester, minus);
    await tester.pump();
    expect(find.text('1,000'), findsOne);
    await tester.tap(minus);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1,000'), findsOne);
    expect(server.bodies['PUT /api/settings']!.single, {'step_goal': 1000});
  });

  for (final delete in [false, true]) {
    testWidgets('disconnect ${delete ? 'and delete' : 'keeping data'}', (
      tester,
    ) async {
      final server = FakeServer()..seedToday(today);
      await pumpApp(tester, server);
      await openSettings(tester);

      await tapVisible(tester, find.text('Disconnect'));
      await tester.pumpAndSettle();
      expect(find.text('Keep my data'), findsOne);
      expect(find.text('Delete my data too'), findsOne);
      await tapVisible(
        tester,
        find.text(delete ? 'Delete my data too' : 'Keep my data'),
      );
      await tester.pumpAndSettle();

      final req = server.requests.lastWhere((r) => r.method == 'DELETE');
      expect(req.url.path, '/api/google/connection');
      expect(req.url.queryParameters, {'delete_data': '$delete'});
      expect(find.text('Connect your Fitbit'), findsOne);
      expect(find.text('Settings'), findsNothing);
    });
  }

  testWidgets('Disconnect reads in error, Sync now in accent', (tester) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);
    await openSettings(tester);

    Color colorOf(String label) =>
        tester.widget<Text>(find.text(label)).style!.color!;
    expect(colorOf('Disconnect'), BasalColors.light.error);
    expect(colorOf('Sync now'), BasalColors.light.accent);
  });

  testWidgets('disconnect can be cancelled inline', (tester) async {
    final server = FakeServer()..seedToday(today);
    await pumpApp(tester, server);
    await openSettings(tester);

    await tapVisible(tester, find.text('Disconnect'));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Keep my data'), findsNothing);
    expect(server.log, isNot(contains('DELETE /api/google/connection')));
  });

  testWidgets('theme override applies and persists across launches', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today);
    final h = await pumpApp(tester, server);
    await openSettings(tester);

    await tapVisible(tester, find.text('Dark'));
    await tester.pumpAndSettle();

    expect(h.prefs.values['theme_mode'], 'dark');
    expect(
      Theme.of(tester.element(find.text('Appearance'))).brightness,
      Brightness.dark,
    );

    await pumpApp(tester, server, prefs: h.prefs);
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );
    expect(
      Theme.of(tester.element(find.text('Today', skipOffstage: false).first))
          .brightness,
      Brightness.dark,
    );
  });

  testWidgets('account rows, sync now, reconnect when needed, sign out', (
    tester,
  ) async {
    final server = FakeServer()
      ..status = 'needs_reauth'
      ..seedToday(today);
    final h = await pumpApp(tester, server);
    await openSettings(tester);

    expect(find.text(FakeServer.email), findsOne);
    expect(find.text('test'), findsOne);
    expect(find.text('Needs reconnecting'), findsOne);
    expect(find.text('Reconnect'), findsOne);
    await tapVisible(tester, find.text('Sign out'));
    await tester.pumpAndSettle();

    expect(find.text('Sign in'), findsOne);
    expect(h.tokens.token, isNull);
    expect(server.log, contains('POST /api/auth/logout'));
  });

  testWidgets('about links open in the browser', (tester) async {
    final server = FakeServer()..seedToday(today);
    final h = await pumpApp(tester, server);
    await openSettings(tester);

    await tapVisible(tester, find.text('Scores explained'));
    await tester.pump();
    await tapVisible(tester, find.text('Source code'));
    await tester.pump();

    expect(h.links.first.path, endsWith('docs/scores.md'));
    expect(h.links.last.host, 'github.com');
  });
}
