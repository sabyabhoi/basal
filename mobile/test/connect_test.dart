// Connect your Fitbit: the pending-ticket callback, POST /api/google/complete and each of its
// outcomes, callback errors, not_configured, and the import that follows.
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_server.dart';
import 'support/harness.dart';

FakeServer _disconnected() => FakeServer()
  ..status = 'disconnected'
  ..lastSyncAt = null;

void main() {
  testWidgets('pending: completes the ticket, then Today shows importing', (
    tester,
  ) async {
    final server = _disconnected()..syncPolls = 1000;
    final oauth = FakeOAuth();
    await pumpApp(tester, server, oauth: oauth);

    expect(find.text('Connect your Fitbit'), findsOne);
    expect(find.text('Your data is stored on test, not shared.'), findsOne);
    await tester.tap(find.text('Connect with Google'));
    await tester.pump();
    await tester.pump();

    expect(server.log, contains('POST /api/google/connect'));
    expect(oauth.launched.single, startsWith('https://accounts.google.com/'));
    expect(server.bodies['POST /api/google/complete']!.single, {
      'ticket': FakeServer.ticket,
    });
    final complete = server.requests.firstWhere(
      (r) => r.url.path == '/api/google/complete',
    );
    expect(complete.headers['Authorization'], 'Bearer ${FakeServer.token}');
    expect(complete.headers['Content-Type'], startsWith('application/json'));
    expect(find.text('Importing your last 90 days'), findsOne);
    expect(find.text('Syncing…'), findsOne);
    expect(
      find.text('This takes a minute or two. Recent days appear first.'),
      findsOne,
    );

    // Polls every 3 s while importing; data fills in as each poll returns.
    final polls = server.count('GET /api/connection');
    server.seedToday(today);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(server.count('GET /api/connection'), polls + 1);

    server
      ..syncing = false
      ..backfillComplete = true;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Importing your last 90 days'), findsNothing);
    expect(find.text('Recovered'), findsOne);
  });

  const messages = {
    'denied':
        'You cancelled the Google step. Basal needs access to read your data.',
    'account_not_linked': "This Google account isn't set up in Google Health yet. Open the Google Health app, sign in, then try again.",
    'missing_scopes': 'Basal needs at least one of sleep, activity or health metrics. Try again and leave the boxes ticked.',
    'invalid_state': "That didn't go through. Try again.",
    'exchange_failed': "That didn't go through. Try again.",
  };

  // Errors the callback itself reports (before any ticket).
  for (final reason in ['denied', 'invalid_state']) {
    testWidgets('callback error $reason stays and explains', (tester) async {
      final server = _disconnected();
      final oauth = FakeOAuth(
        callback: 'basal://oauth?status=error&reason=$reason',
      );
      await pumpApp(tester, server, oauth: oauth);

      await tester.tap(find.text('Connect with Google'));
      await tester.pumpAndSettle();

      expect(find.text('Connect your Fitbit'), findsOne);
      expect(find.text(messages[reason]!), findsOne);
      expect(server.log, isNot(contains('POST /api/google/complete')));
    });
  }

  // Errors from POST /api/google/complete: 404 invalid_state, 400 with a reason.
  for (final reason in [
    'invalid_state',
    'account_not_linked',
    'missing_scopes',
    'exchange_failed',
  ]) {
    testWidgets('complete fails with $reason: stays and explains', (
      tester,
    ) async {
      final server = _disconnected()..completeFails = reason;
      await pumpApp(tester, server);

      await tester.tap(find.text('Connect with Google'));
      await tester.pumpAndSettle();

      expect(server.count('POST /api/google/complete'), 1);
      expect(find.text('Connect your Fitbit'), findsOne);
      expect(find.text(messages[reason]!), findsOne);
    });
  }

  testWidgets('an odd server reply never leaves the button spinning', (
    tester,
  ) async {
    final server = _disconnected()
      ..brokenConnect = true
      ..completeStartsBackfill = false;
    final oauth = FakeOAuth();
    await pumpApp(tester, server, oauth: oauth);

    await tester.tap(find.text('Connect with Google'));
    await tester.pumpAndSettle();

    expect(find.text("That didn't go through. Try again."), findsOne);
    expect(oauth.launched, isEmpty);
    // Not stuck: a second tap tries again.
    server.brokenConnect = false;
    await tester.tap(find.text('Connect with Google'));
    await tester.pumpAndSettle();
    expect(oauth.launched, hasLength(1));
  });

  testWidgets('browser closed: silent, re-checks the connection', (
    tester,
  ) async {
    final server = _disconnected();
    final oauth = FakeOAuth(callback: null);
    await pumpApp(tester, server, oauth: oauth);
    final before = server.count('GET /api/connection');

    await tester.tap(find.text('Connect with Google'));
    await tester.pumpAndSettle();

    expect(server.count('GET /api/connection'), before + 1);
    expect(find.text('Connect your Fitbit'), findsOne);
    expect(find.textContaining('Try again'), findsNothing);
  });

  testWidgets('browser closed but it worked: re-check routes to Today', (
    tester,
  ) async {
    final server = _disconnected()..seedToday(today);
    final oauth = FakeOAuth(
      callback: null,
      onLaunch: () => server.status = 'connected',
    );
    await pumpApp(tester, server, oauth: oauth);

    await tester.tap(find.text('Connect with Google'));
    await tester.pumpAndSettle();

    expect(find.text('Recovered'), findsOne);
  });

  testWidgets('not_configured replaces the button with the setup guide', (
    tester,
  ) async {
    final server = _disconnected()..notConfigured = true;
    final h = await pumpApp(tester, server);

    expect(
      find.text(
        "This server isn't set up for Google Health yet. If you run it, see the setup guide.",
      ),
      findsOne,
    );
    expect(find.text('Connect with Google'), findsNothing);
    await tester.tap(find.text('Setup guide'));
    await tester.pump();
    expect(h.links.single.path, endsWith('docs/google-health-setup.md'));
  });

  testWidgets('a 503 from connect also shows the setup note', (tester) async {
    final server = _disconnected();
    await pumpApp(tester, server);
    server.notConfigured = true; // connect answers 503

    await tester.tap(find.text('Connect with Google'));
    await tester.pumpAndSettle();

    expect(find.textContaining("This server isn't set up"), findsOne);
  });
}
