import 'package:material_ui/material_ui.dart';

import '../../api/api.dart';
import '../../api/models.dart';
import '../../api/repository.dart';
import '../../auth/oauth.dart';
import '../../auth/session.dart';
import '../../state/connect_controller.dart';
import '../../state/connection_controller.dart';
import '../../state/selected_day.dart';
import '../../state/settings_controller.dart';
import '../app.dart';
import '../components/buttons.dart';
import '../components/layout.dart';
import '../components/skeleton.dart';
import '../components/status.dart';
import '../theme/theme.dart';
import 'connect_screen.dart';
import 'home_shell.dart';

/// What every signed-in screen needs. Built once per Session in [SignedIn] and passed down by
/// constructor.
class Services {
  Services({
    required this.repo,
    required this.session,
    required this.connection,
    required this.connect,
    required this.day,
    required this.appearance,
    required this.now,
    required this.openLink,
  });

  final Repository repo;
  final Session session;
  final ConnectionController connection;
  final ConnectController connect;
  final SelectedDay day;
  final Appearance appearance;
  final DateTime Function() now;
  final LinkOpener openLink;

  /// Opens [url] in the browser; a failure to open is ignored (there is nothing to retry).
  Future<void> open(String url) async {
    try {
      await openLink(Uri.parse(url));
    } on Object {
      // No browser available.
    }
  }
}

/// Signed in: loads the Connection and routes to Connect your Fitbit or the main tabs. Owns the
/// app-lifetime controllers and the lifecycle hooks (resume, background).
class SignedIn extends StatefulWidget {
  const SignedIn({
    super.key,
    required this.api,
    required this.session,
    required this.appearance,
    required this.oauth,
    required this.now,
    required this.openLink,
  });

  final Api api;
  final Session session;
  final Appearance appearance;
  final OAuthLauncher oauth;
  final DateTime Function() now;
  final LinkOpener openLink;

  @override
  State<SignedIn> createState() => _SignedInState();
}

class _SignedInState extends State<SignedIn> with WidgetsBindingObserver {
  late final Repository _repo = Repository(widget.api);
  late final ConnectionController _connection = ConnectionController(_repo);
  late final ConnectController _connect = ConnectController(
    _repo,
    widget.oauth,
    _connection,
  );
  late final SelectedDay _day = SelectedDay(widget.now);
  late final Services _services = Services(
    repo: _repo,
    session: widget.session,
    connection: _connection,
    connect: _connect,
    day: _day,
    appearance: widget.appearance,
    now: widget.now,
    openLink: widget.openLink,
  );
  bool _wasLinked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _connection.addListener(_onConnection);
    _connection.refresh();
  }

  /// Leaving the linked state (disconnect) closes pushed screens such as Settings.
  void _onConnection() {
    final linked = _connection.connection?.isLinked ?? false;
    if (_wasLinked && !linked && mounted) {
      Navigator.of(context).popUntil((r) => r.isFirst);
    }
    if (_connection.connection != null) _wasLinked = linked;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _day.resumed();
        _connection.resumed();
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        _day.paused();
        _connection.paused();
      default:
        break;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connection.removeListener(_onConnection);
    _connect.dispose();
    _connection.dispose();
    _day.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _connection,
      builder: (context, _) {
        final c = _connection.connection;
        if (c == null) {
          return _connection.error == null
              ? const _Loading()
              : _Failed(services: _services);
        }
        if (!c.isLinked) return ConnectScreen(services: _services);
        return HomeShell(services: _services);
      },
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: SafeArea(
      child: SkeletonPulse(
        child: ContentColumn(
          children: [
            SizedBox(height: Space.s16),
            SkeletonBox(height: 44, width: 200),
            SkeletonBox(height: 140, radius: Radii.surface),
            SkeletonBox(height: 220, radius: Radii.surface),
          ],
        ),
      ),
    ),
  );
}

class _Failed extends StatelessWidget {
  const _Failed({required this.services});

  final Services services;

  @override
  Widget build(BuildContext context) {
    final e = services.connection.error;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: ContentColumn(
              gap: Space.s8,
              children: [
                LoadFailed(
                  message: e is NetworkException
                      ? "Can't reach this server. Check the address and your connection."
                      : "Couldn't load your Fitbit connection.",
                  onRetry: services.connection.refresh,
                ),
                Center(
                  child: LinkButton(
                    label: 'Sign out',
                    onPressed: services.session.logout,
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

/// True when a Connection needs the Reconnect action (Settings and banners).
bool needsReconnect(Connection c, DateTime now) =>
    c.status == ConnectionStatus.needsReauth ||
    c.status == ConnectionStatus.accountNotLinked ||
    c.expiresSoon(now) ||
    c.missingScopes.isNotEmpty;
