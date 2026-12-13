import 'package:flutter/foundation.dart';

import '../api/api.dart';
import '../api/models.dart';
import 'storage.dart';

enum SessionStatus {
  /// Reading the stored token and asking the server who we are.
  starting,
  loggedOut,
  loggedIn,

  /// A token is stored but the server could not be reached; retry keeps the token.
  unreachable,
}

/// `basal.example.com` -> `https://basal.example.com`; trailing slashes dropped.
String normalizeServerUrl(String input) {
  var url = input.trim();
  if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(url)) {
    url = 'https://$url';
  }
  return url.replaceAll(RegExp(r'/+$'), '');
}

/// The host (and port, when set) the user sees: `basal.sabyabhoi.com`.
String serverHost(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return url;
  return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
}

/// Sign-in state for the whole app: one Server, one stored token the server accepts.
class Session extends ChangeNotifier {
  Session(this._api, this._tokens, this._prefs, {required this.defaultServer}) {
    _api.tokenProvider = _tokens.read;
    _api.onUnauthorized = _expire;
  }

  final Api _api;
  final TokenStore _tokens;
  final Prefs _prefs;

  /// From `--dart-define=DEFAULT_SERVER_URL`.
  final String defaultServer;

  SessionStatus status = SessionStatus.starting;
  User? user;

  String get serverUrl => _api.baseUrl;

  /// Restores the chosen server and checks the stored token on launch. No token, an
  /// unreadable one or a 401 means logged out.
  Future<void> start() async {
    status = SessionStatus.starting;
    notifyListeners();
    _api.baseUrl = (await _prefs.read(Prefs.serverUrl)) ?? defaultServer;
    if (await _tokens.read() == null) return _set(SessionStatus.loggedOut);
    try {
      final me = await _api.get('/api/auth/me');
      user = User.fromJson(me! as Json);
      _set(SessionStatus.loggedIn);
    } on UnauthorizedException {
      // _expire already ran.
    } on Object {
      // No network, or an unexpected answer: keep the token and offer a retry.
      _set(SessionStatus.unreachable);
    }
  }

  /// Checks that [server] answers `GET /api/healthz` with `{"status":"ok"}`.
  /// Throws [NetworkException] when it does not.
  Future<void> checkServer(String server) async {
    try {
      final res = await _api.send(
        'GET',
        '/api/healthz',
        authed: false,
        server: server,
      );
      if (res is Map && res['status'] == 'ok') return;
      throw NetworkException('not a Basal server');
    } on ApiException catch (e) {
      throw NetworkException(e);
    }
  }

  /// Validates [server], then signs in to it. Throws [ApiException] (401 wrong password),
  /// [RateLimitedException] or [NetworkException] (server unreachable).
  Future<void> login(String email, String password, {String? server}) async {
    final url = normalizeServerUrl(server ?? serverUrl);
    await checkServer(url);
    final res = await _api.send(
      'POST',
      '/api/auth/token',
      body: {'email': email, 'password': password},
      authed: false,
      server: url,
    ) as Json;
    _api.baseUrl = url;
    await _prefs.write(Prefs.serverUrl, url);
    await _tokens.write(res['token'] as String);
    user = User.fromJson(res['user'] as Json);
    _set(SessionStatus.loggedIn);
  }

  /// Always ends logged out and without a token, even when the server call fails.
  Future<void> logout() async {
    try {
      await _api.post('/api/auth/logout');
    } on Object {
      // The token is dropped locally either way; it expires on the server on its own.
    }
    await _tokens.delete();
    user = null;
    _set(SessionStatus.loggedOut);
  }

  Future<void> _expire() async {
    await _tokens.delete();
    user = null;
    _set(SessionStatus.loggedOut);
  }

  void _set(SessionStatus s) {
    status = s;
    notifyListeners();
  }
}
