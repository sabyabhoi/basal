// Widget tests: the real `App` against a fake backend (see support/fake_server.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_server.dart';
import 'support/harness.dart';

Future<void> _signIn(WidgetTester tester, String email, String password) async {
  await tester.enterText(find.byKey(const Key('email')), email);
  await tester.enterText(find.byKey(const Key('password')), password);
  await tester.tap(find.text('Sign in'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('signs in after checking the server, then shows Today', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today);
    final h = await pumpApp(tester, server, signedIn: false);

    expect(find.text('Your Fitbit data, on a server you choose.'), findsOne);
    expect(find.text('Server: test'), findsOne);
    await _signIn(tester, FakeServer.email, FakeServer.password);

    final healthz = server.log.indexOf('GET /api/healthz');
    expect(healthz, isNonNegative);
    expect(server.log.indexOf('POST /api/auth/token'), greaterThan(healthz));
    expect(h.tokens.token, FakeServer.token);
    expect(h.prefs.values['server_url'], FakeServer.url);
    expect(find.text('Recovered'), findsOne);
  });

  testWidgets('a wrong password shows the inline error', (tester) async {
    final server = FakeServer();
    final h = await pumpApp(tester, server, signedIn: false);

    await _signIn(tester, FakeServer.email, 'nope');

    expect(find.text('Email or password is incorrect.'), findsOne);
    expect(h.tokens.token, isNull);
  });

  testWidgets('a rate limit shows minutes from Retry-After', (tester) async {
    final server = FakeServer()
      ..rateLimitAfter = 0
      ..retryAfterSecs = 700;
    await pumpApp(tester, server, signedIn: false);

    await _signIn(tester, FakeServer.email, FakeServer.password);

    expect(find.text('Too many attempts. Try again in 12 minutes.'), findsOne);
  });

  testWidgets('an unreachable server shows the error under the server field', (
    tester,
  ) async {
    final server = FakeServer()..offline = true;
    await pumpApp(tester, server, signedIn: false);

    await _signIn(tester, FakeServer.email, FakeServer.password);

    expect(
      find.text(
        "Can't reach this server. Check the address and your connection.",
      ),
      findsOne,
    );
    expect(find.byKey(const Key('server')), findsOne);
    expect(server.log, isNot(contains('POST /api/auth/token')));
  });

  testWidgets('something that is not a Basal server counts as unreachable', (
    tester,
  ) async {
    final server = FakeServer()..notBasal = true;
    await pumpApp(tester, server, signedIn: false);

    await _signIn(tester, FakeServer.email, FakeServer.password);

    expect(find.textContaining("Can't reach this server."), findsOne);
  });

  testWidgets('Change opens an inline server field and signs in there', (
    tester,
  ) async {
    final server = FakeServer()..seedToday(today);
    final h = await pumpApp(tester, server, signedIn: false);

    await tester.tap(find.text('Change'));
    await tester.pumpAndSettle();
    expect(find.text("Self-hosting? Enter your server's address."), findsOne);
    await tester.enterText(
      find.byKey(const Key('server')),
      'http://my-host.local:3310/',
    );
    await _signIn(tester, FakeServer.email, FakeServer.password);

    expect(
      server.requests.first.url.toString(),
      'http://my-host.local:3310/api/healthz',
    );
    expect(h.prefs.values['server_url'], 'http://my-host.local:3310');
    expect(
      server.requests.last.url.host,
      'my-host.local',
      reason: 'data calls go to the new server',
    );
  });

  testWidgets('the account explainer expands inline', (tester) async {
    await pumpApp(tester, FakeServer(), signedIn: false);

    await tester.tap(find.text('How do I get an account?'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Accounts are created by the server owner. If you use the hosted server, you received an invite.',
      ),
      findsOne,
    );
  });

  testWidgets('a stored token that the server rejects signs out', (
    tester,
  ) async {
    final server = FakeServer();
    final h = await pumpApp(tester, server, token: 'expired');

    expect(server.log, contains('GET /api/auth/me'));
    expect(find.text('Sign in'), findsOne);
    expect(h.tokens.token, isNull);
  });
}
