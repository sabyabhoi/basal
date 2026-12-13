import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// The server answered with an error status. Bodies are `{ "error": string, "reason"?: string }`.
class ApiException implements Exception {
  ApiException(this.status, this.message, {this.reason});

  final int status;
  final String message;

  /// The machine-readable `reason`, when the server sent one (e.g. `invalid_state`).
  final String? reason;

  @override
  String toString() => 'ApiException($status, $message, $reason)';
}

/// 401 on an authenticated request: the token is gone or expired.
class UnauthorizedException extends ApiException {
  UnauthorizedException(String message) : super(401, message);
}

/// 429: too many attempts. [retryAfter] comes from the `Retry-After` header (seconds).
class RateLimitedException extends ApiException {
  RateLimitedException(String message, this.retryAfter) : super(429, message);

  final Duration? retryAfter;
}

/// The server could not be reached (no network, timeout, bad TLS, not a Basal server).
class NetworkException implements Exception {
  NetworkException(this.cause);

  final Object cause;

  @override
  String toString() => 'NetworkException($cause)';
}

/// JSON over [http.Client] with the bearer header. The only place that talks HTTP.
class Api {
  Api({
    required this.baseUrl,
    required this._client,
    this.timeout = const Duration(seconds: 20),
  });

  /// The server, e.g. `https://basal.sabyabhoi.com`. Changes when the user picks another server.
  String baseUrl;
  final http.Client _client;
  final Duration timeout;

  /// Where the bearer token comes from; null means send no header.
  Future<String?> Function() tokenProvider = () async => null;

  /// Called after a 401 on an authenticated request (the session turns logged out).
  void Function() onUnauthorized = () {};

  /// Sends a request and returns the decoded JSON (null for 204 or an empty body).
  /// Set [authed] to false for the sign-in call, where a 401 means a wrong password.
  /// [server] overrides [baseUrl] (used to check a server before switching to it).
  Future<Object?> send(
    String method,
    String path, {
    Object? body,
    Map<String, String>? query,
    bool authed = true,
    String? server,
  }) async {
    final base = (server ?? baseUrl).replaceAll(RegExp(r'/+$'), '');
    final Uri uri;
    try {
      final parsed = Uri.parse(base + path);
      uri = query == null
          ? parsed
          : parsed.replace(
              queryParameters: {...parsed.queryParameters, ...query},
            );
    } on FormatException catch (e) {
      throw NetworkException(e);
    }
    final request = http.Request(method, uri);
    request.headers['Accept'] = 'application/json';
    // CSRF rule: every non-GET request carries a JSON content type, even with no body.
    if (method != 'GET') request.headers['Content-Type'] = 'application/json';
    if (authed) {
      final token = await tokenProvider();
      if (token != null) request.headers['Authorization'] = 'Bearer $token';
    }
    if (body != null) request.body = jsonEncode(body);

    final http.Response res;
    try {
      res = await http.Response.fromStream(
        await _client.send(request).timeout(timeout),
      );
    } on Exception catch (e) {
      // ClientException, SocketException, TimeoutException, TLS errors, bad URLs.
      throw NetworkException(e);
    } on ArgumentError catch (e) {
      throw NetworkException(e);
    }

    if (res.statusCode >= 200 && res.statusCode < 300) {
      if (res.statusCode == 204 || res.bodyBytes.isEmpty) return null;
      try {
        return jsonDecode(utf8.decode(res.bodyBytes));
      } on FormatException catch (e) {
        // A captive portal or a web page, not a Basal server.
        throw NetworkException(e);
      }
    }

    Object? parsed;
    try {
      parsed = jsonDecode(utf8.decode(res.bodyBytes));
    } on FormatException {
      parsed = null; // proxies may answer with HTML or nothing
    }
    final message = parsed is Map && parsed['error'] is String
        ? parsed['error'] as String
        : (res.reasonPhrase?.isNotEmpty ?? false)
        ? res.reasonPhrase!
        : 'HTTP ${res.statusCode}';

    if (res.statusCode == 401 && authed) {
      onUnauthorized();
      throw UnauthorizedException(message);
    }
    if (res.statusCode == 429) {
      final secs = int.tryParse((res.headers['retry-after'] ?? '').trim());
      throw RateLimitedException(
        message,
        secs == null ? null : Duration(seconds: secs),
      );
    }
    final reason = parsed is Map && parsed['reason'] is String
        ? parsed['reason'] as String
        : null;
    throw ApiException(res.statusCode, message, reason: reason);
  }

  Future<Object?> get(String path, [Map<String, String>? query]) =>
      send('GET', path, query: query);
  Future<Object?> post(String path, [Object? body]) =>
      send('POST', path, body: body);
  Future<Object?> put(String path, Object body) =>
      send('PUT', path, body: body);
  Future<Object?> delete(String path, [Map<String, String>? query]) =>
      send('DELETE', path, query: query);
}
