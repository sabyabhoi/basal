import 'package:basal/ui/app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_server.dart';

/// The device clock in tests: Dec 14, 2026, 10:00.
DateTime testNow = DateTime(2026, 12, 14, 10);
const today = '2026-12-14';
const yesterday = '2026-12-13';

class Harness {
  Harness(this.server, this.tokens, this.prefs, this.oauth, this.links);

  final FakeServer server;
  final MemoryTokenStore tokens;
  final MemoryPrefs prefs;
  final FakeOAuth oauth;
  final List<Uri> links;
}

/// Pumps the real [App] against [server] on a phone-sized screen. Signed in unless
/// [signedIn] is false. [media] overrides platform media settings (text scale, reduced motion).
Future<Harness> pumpApp(
  WidgetTester tester,
  FakeServer server, {
  bool signedIn = true,
  String? token,
  MemoryPrefs? prefs,
  FakeOAuth? oauth,
  MediaQueryData? media,
  bool settle = true,
  DateTime Function()? now,
}) async {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final h = Harness(
    server,
    MemoryTokenStore(token ?? (signedIn ? FakeServer.token : null)),
    prefs ?? MemoryPrefs({'server_url': FakeServer.url}),
    oauth ?? FakeOAuth(),
    [],
  );
  Widget app = App(
    key: UniqueKey(), // a fresh launch each pump
    client: server.client,
    tokens: h.tokens,
    prefs: h.prefs,
    oauth: h.oauth,
    defaultServerUrl: FakeServer.url,
    now: now ?? () => testNow,
    openLink: (uri) async => h.links.add(uri),
  );
  if (media != null) app = MediaQuery(data: media, child: app);
  await tester.pumpWidget(app);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump();
  }
  return h;
}

/// Taps [finder] after scrolling it into view.
Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
}

/// Opens Settings from the avatar on Today.
Future<void> openSettings(WidgetTester tester) async {
  await tester.tap(find.bySemanticsLabel('Settings'));
  await tester.pumpAndSettle();
}

/// Switches the bottom navigation tab.
Future<void> openTab(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(of: find.byType(NavigationBar), matching: find.text(label)),
  );
  await tester.pumpAndSettle();
}
