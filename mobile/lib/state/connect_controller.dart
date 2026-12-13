import 'package:flutter/foundation.dart';

import '../api/api.dart';
import '../api/repository.dart';
import '../auth/oauth.dart';
import 'connection_controller.dart';

/// Connect (or reconnect) your Fitbit: `POST /api/google/connect`, open the consent page,
/// read the `basal://oauth` callback, then re-check the Connection.
class ConnectController extends ChangeNotifier {
  ConnectController(this._repo, this._launcher, this._connection);

  final Repository _repo;
  final OAuthLauncher _launcher;
  final ConnectionController _connection;

  bool busy = false;

  /// The inline message after a failed attempt, or null.
  String? message;

  /// The server has no Google OAuth client (503 from connect).
  bool notConfigured = false;

  bool _disposed = false;

  Future<void> connect() async {
    if (busy) return;
    busy = true;
    message = null;
    _notify();
    try {
      final url = await _repo.googleConnect();
      final callback = await _launcher.launch(url);
      if (callback == null) {
        // Browser closed with no callback: silent, but it may have worked.
        await _connection.reload();
      } else {
        final result = OAuthCallback.parse(callback);
        final ticket = result.ticket;
        if (ticket == null) {
          message = connectFailureMessage(result.reason);
        } else {
          await _repo.googleComplete(ticket);
          await _connection.reload(); // connected, backfill running
        }
      }
    } on UnauthorizedException {
      // The session is ending.
    } on ApiException catch (e) {
      if (e.status == 503) {
        notConfigured = true;
      } else {
        // From complete: 404 invalid_state, 400 account_not_linked / missing_scopes /
        // exchange_failed.
        message = connectFailureMessage(e.reason);
      }
    } on NetworkException {
      message =
          "Can't reach this server. Check the address and your connection.";
    } on Object {
      // An answer we could not read: never leave the button spinning.
      message = "That didn't go through. Try again.";
    } finally {
      busy = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
