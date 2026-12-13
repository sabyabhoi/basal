import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../api/api.dart';
import '../auth/oauth.dart';
import '../auth/session.dart';
import '../auth/storage.dart';
import '../state/settings_controller.dart';
import 'components/buttons.dart';
import 'components/layout.dart';
import 'screens/signed_in.dart';
import 'screens/sign_in_screen.dart';
import 'theme/theme.dart';

/// Opens an external link (url_launcher in the app, a recorder in tests).
typedef LinkOpener = Future<void> Function(Uri uri);

/// The whole app. Everything it talks to is passed in, so tests can use a fake [http.Client],
/// in-memory stores and a fake [OAuthLauncher].
class App extends StatefulWidget {
  const App({
    super.key,
    required this.client,
    required this.tokens,
    required this.prefs,
    required this.oauth,
    required this.defaultServerUrl,
    this.now = DateTime.now,
    this.openLink,
  });

  final http.Client client;
  final TokenStore tokens;
  final Prefs prefs;
  final OAuthLauncher oauth;
  final String defaultServerUrl;

  /// The device clock: "today" is decided here, never by the server.
  final DateTime Function() now;
  final LinkOpener? openLink;

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  late final Api _api = Api(
    baseUrl: widget.defaultServerUrl,
    client: widget.client,
  );
  late final Session _session = Session(
    _api,
    widget.tokens,
    widget.prefs,
    defaultServer: widget.defaultServerUrl,
  );
  late final Appearance _appearance = Appearance(widget.prefs);
  final _navigator = GlobalKey<NavigatorState>();
  SessionStatus? _lastStatus;

  @override
  void initState() {
    super.initState();
    _session.addListener(_onSession);
    _appearance.load();
    _session.start();
  }

  /// Signing out (or a 401) closes any pushed screens.
  void _onSession() {
    final s = _session.status;
    if (s != _lastStatus && s != SessionStatus.loggedIn) {
      _navigator.currentState?.popUntil((r) => r.isFirst);
    }
    _lastStatus = s;
  }

  @override
  void dispose() {
    _session.removeListener(_onSession);
    _session.dispose();
    _appearance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _appearance,
      builder: (context, _) => MaterialApp(
        title: 'Basal',
        navigatorKey: _navigator,
        debugShowCheckedModeBanner: false,
        theme: buildTheme(BasalColors.light),
        darkTheme: buildTheme(BasalColors.dark),
        themeMode: _appearance.mode,
        // Reduced motion: the theme switch is instant too.
        themeAnimationDuration:
            (MediaQuery.maybeDisableAnimationsOf(context) ??
                View.of(context)
                    .platformDispatcher
                    .accessibilityFeatures
                    .disableAnimations)
            ? Duration.zero
            : Motion.state,
        themeAnimationCurve: Motion.curve,
        home: ListenableBuilder(
          listenable: _session,
          builder: (context, _) => switch (_session.status) {
            SessionStatus.starting => const _Splash(),
            SessionStatus.loggedOut => SignInScreen(session: _session),
            SessionStatus.unreachable => _Unreachable(session: _session),
            SessionStatus.loggedIn => SignedIn(
              key: ValueKey(_session.user?.id),
              api: _api,
              session: _session,
              appearance: _appearance,
              oauth: widget.oauth,
              now: widget.now,
              openLink: widget.openLink ?? (_) async {},
            ),
          },
        ),
      ),
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Text(
        'Basal',
        style: BasalType.headline.copyWith(color: context.colors.textMuted),
      ),
    ),
  );
}

/// A token is stored but the server did not answer.
class _Unreachable extends StatelessWidget {
  const _Unreachable({required this.session});

  final Session session;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: ContentColumn(
              gap: Space.s16,
              children: [
                Text(
                  "Can't reach this server. Check the address and your connection.",
                  textAlign: TextAlign.center,
                  style: BasalType.body.copyWith(color: c.text),
                ),
                Text(
                  serverHost(session.serverUrl),
                  textAlign: TextAlign.center,
                  style: BasalType.caption.copyWith(color: c.textMuted),
                ),
                PrimaryButton(label: 'Try again', onPressed: session.start),
                Center(
                  child: LinkButton(
                    label: 'Sign out',
                    onPressed: session.logout,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
