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

/// The server address would send the password and token in clear text.
class InsecureServerException implements Exception {
  @override
  String toString() => 'InsecureServerException';
}

/// Release builds only talk https, except to this device (`localhost`, `127.0.0.1`, `::1`,
/// e.g. through a tunnel). Debug builds also allow plain http for a LAN dev server.
bool isAllowedServer(String url, {bool debug = kDebugMode}) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return false;
  if (uri.scheme == 'https') return true;
  if (uri.scheme != 'http') return false;
  return debug || const {'localhost', '127.0.0.1', '::1'}.contains(uri.host);
}

/// Sign-in state for the whole app: one Server, one stored token the server accepts.
class Session extends ChangeNotifier {
  Session(this._api, this._tokens, this._prefs, {required this.defaultServer}) {
    // The token is read from secure storage once and then served from memory: a failed
    // Keychain read mid-session must not turn into a bearer-less request and a sign-out.
    _api.tokenProvider = () async => _token;
    _api.onUnauthorized = _expire;
  }

  final Api _api;
  final TokenStore _tokens;
  final Prefs _prefs;

  /// From `--dart-define=DEFAULT_SERVER_URL`.
  final String defaultServer;

  SessionStatus status = SessionStatus.starting;
  User? user;
  String? _token;

  String get serverUrl => _api.baseUrl;

  /// Restores the chosen server and checks the stored token on launch. No token, an
  /// unreadable one or a 401 means logged out.
  Future<void> start() async {
    status = SessionStatus.starting;
    notifyListeners();
    _api.baseUrl = (await _prefs.read(Prefs.serverUrl)) ?? defaultServer;
    _token = await _tokens.read();
    if (_token == null) return _set(SessionStatus.loggedOut);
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

  /// Validates [server], then signs in to it. Throws [InsecureServerException] (not https),
  /// [ApiException] (401 wrong password), [RateLimitedException] or [NetworkException]
  /// (server unreachable).
  Future<void> login(String email, String password, {String? server}) async {
    final url = normalizeServerUrl(server ?? serverUrl);
    if (!isAllowedServer(url)) throw InsecureServerException();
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
    final token = res['token'] as String;
    await _tokens.write(token);
    _token = token;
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
    _token = null;
    await _tokens.delete();
    user = null;
    _set(SessionStatus.loggedOut);
  }

  Future<void> _expire() async {
    _token = null;
    await _tokens.delete();
    user = null;
    _set(SessionStatus.loggedOut);
  }

  void _set(SessionStatus s) {
    status = s;
    notifyListeners();
  }
}
