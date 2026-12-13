// End to end: the real `App`, a real http.Client and the real backend (with a fake Google
// server behind it). Run through `make e2e` (e2e/run.sh), which starts the backend on
// E2E_SERVER_URL, creates the e2e user and then runs:
//
//   flutter test test_e2e --dart-define=E2E_SERVER_URL=http://127.0.0.1:3398 \
//     --dart-define=E2E_EMAIL=e2e@basal.test --dart-define=E2E_PASSWORD=e2e-password-123
//
// Plain `flutter test` only looks in test/, so this never runs by accident.
import 'dart:io';

import 'package:basal/auth/oauth.dart';
import 'package:basal/auth/storage.dart';
import 'package:basal/ui/app.dart';
import 'package:basal/ui/components/score_ring.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

const serverUrl = String.fromEnvironment('E2E_SERVER_URL');
const email = String.fromEnvironment('E2E_EMAIL');
const password = String.fromEnvironment('E2E_PASSWORD');

class _MemoryTokens implements TokenStore {
  String? token;

  @override
  Future<String?> read() async => token;

  @override
  Future<void> write(String token) async => this.token = token;

  @override
  Future<void> delete() async => token = null;
}

class _MemoryPrefs implements Prefs {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

/// Does what the system browser would: follows the consent redirects (fake Google, then the
/// backend's callback) by hand until one points at `basal://`, and returns that URL.
class _RedirectFollower implements OAuthLauncher {
  final visited = <Uri>[];

  @override
  Future<String?> launch(String authorizeUrl) async {
    final client = HttpClient();
    var uri = Uri.parse(authorizeUrl);
    try {
      for (var hop = 0; hop < 10; hop++) {
        visited.add(uri);
        final req = await client.getUrl(uri);
        req.followRedirects = false;
        final res = await req.close();
        await res.drain<void>();
        final location = res.headers.value(HttpHeaders.locationHeader);
        if (location == null) return null;
        final next = uri.resolve(location);
        if (next.scheme == 'basal') return next.toString();
        uri = next;
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }
}

/// Pumps (letting real network I/O run between frames) until [done] is true, or fails after
/// [timeout]. App timers (the 3 s Connection poll) advance with the pumped fake time.
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  required String what,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 250));
    if (done()) return;
  }
  fail('Timed out after ${timeout.inSeconds} s waiting for $what');
}

Future<void> _waitFor(WidgetTester tester, Finder finder, {String? what}) =>
    _pumpUntil(
      tester,
      () => finder.evaluate().isNotEmpty,
      what: what ?? finder.toString(),
    );

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(finder);
  await tester.pump();
}

void main() {
  if (serverUrl.isEmpty) {
    test(
      'full flow against a real backend',
      () {},
      skip:
          'E2E_SERVER_URL is not set. Run `make e2e` from the repo root '
          '(it starts the backend and passes the dart-defines).',
    );
    return;
  }

  setUpAll(() {
    // flutter_test answers every real HTTP request with 400; this test needs the network.
    HttpOverrides.global = null;
  });

  testWidgets('sign in, connect, import, read Today and Sleep, disconnect', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final client = http.Client();
    addTearDown(client.close);
    final oauth = _RedirectFollower();
    await tester.pumpWidget(
      App(
        client: client,
        tokens: _MemoryTokens(),
        prefs: _MemoryPrefs(),
        oauth: oauth,
        defaultServerUrl: 'https://basal.invalid',
        // The fake Google seeds data on UTC dates with offset 0.
        now: () => DateTime.now().toUtc(),
      ),
    );
    await _waitFor(tester, find.text('Sign in'));

    // Sign in to the e2e server through the inline server field.
    await _tap(tester, find.text('Change'));
    await tester.enterText(find.byKey(const Key('server')), serverUrl);
    await tester.enterText(find.byKey(const Key('email')), email);
    await tester.enterText(find.byKey(const Key('password')), password);
    await _tap(tester, find.text('Sign in'));
    await _waitFor(tester, find.text('Connect your Fitbit'));

    // Connect: consent redirects, the pending ticket, POST /api/google/complete.
    await _tap(tester, find.text('Connect with Google'));
    // The import can be quick against the fake Google, so accept either the importing state
    // or a finished Today: what matters is leaving Connect your Fitbit.
    await _pumpUntil(
      tester,
      () => find.text('Connect your Fitbit').evaluate().isEmpty,
      what: 'the link to complete',
    );
    expect(oauth.visited, isNotEmpty);
    expect(find.textContaining("didn't go through"), findsNothing);

    // Wait for the 90-day import to finish and Today to fill in.
    await _pumpUntil(
      tester,
      () =>
          find.text('Importing your last 90 days').evaluate().isEmpty &&
          find.text('7h 12m asleep').evaluate().isNotEmpty,
      what: 'the import to finish',
      timeout: const Duration(seconds: 90),
    );

    expect(find.text('8,412'), findsWidgets);
    expect(
      find.bySemanticsLabel(RegExp(r'^Resting heart rate, 58 bpm, ')),
      findsOne,
    );
    expect(
      find.bySemanticsLabel(RegExp(r'^HRV, 72 ms, above your usual')),
      findsOne,
    );
    expect(find.textContaining('Above usual'), findsWidgets);
    expect(find.text('7h 12m asleep'), findsOne);
    final recovery = tester.widget<ScoreRing>(
      find.byWidgetPredicate(
        (w) => w is ScoreRing && w.semanticLabel.startsWith('Recovery'),
      ),
    );
    expect(recovery.value, isNotNull, reason: recovery.semanticLabel);

    // Sleep tab: the same night, with its four stages.
    await _tap(
      tester,
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Sleep'),
      ),
    );
    await _waitFor(tester, find.text('7h 12m'), what: 'the sleep details');
    for (final tile in [
      'Awake 18m',
      'REM 1h 35m',
      'Light 4h 0m',
      'Deep 1h 37m',
    ]) {
      expect(find.bySemanticsLabel(RegExp('^$tile, ')), findsOne, reason: tile);
    }

    // Settings: disconnect, keeping the data, routes back to Connect your Fitbit.
    await _tap(
      tester,
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Today'),
      ),
    );
    await _tap(tester, find.bySemanticsLabel('Settings'));
    await _waitFor(tester, find.text('Disconnect'));
    await _tap(tester, find.text('Disconnect'));
    await _tap(tester, find.text('Keep my data'));
    await _waitFor(tester, find.text('Connect your Fitbit'));

    // Close the app and let in-flight requests finish: their 20 s timeouts are fake timers,
    // and flutter_test fails a test that ends with timers pending.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pump(const Duration(seconds: 25));
  });
}
