import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/api.dart';
import '../api/models.dart';
import '../api/repository.dart';

/// The Connection (Google Health link and sync state). Polls `GET /api/connection` every 3 s
/// while a sync or the backfill runs, on resume, and after a pull-to-refresh `POST /api/sync`.
/// Screens watch [revision] and reload their data when it changes.
class ConnectionController extends ChangeNotifier {
  ConnectionController(this._repo);

  final Repository _repo;

  static const pollEvery = Duration(seconds: 3);

  Connection? connection;
  Object? error;

  /// Bumps when synced data may have changed: a sync finished, or an import poll came back.
  int revision = 0;

  /// `POST /api/sync` itself failed (offline, or not connected).
  bool syncRequestFailed = false;

  Timer? _timer;
  bool _awaitingSync = false;
  bool _disposed = false;
  Future<void>? _inFlight;

  bool get syncing => connection?.syncing ?? false;

  /// The first 90-day import is still running.
  bool get importing {
    final c = connection;
    return c != null &&
        c.status == ConnectionStatus.connected &&
        !c.backfillComplete;
  }

  /// Fetches the Connection once (coalesced), then schedules the next poll if needed.
  Future<void> refresh() =>
      _inFlight ??= _refresh().whenComplete(() => _inFlight = null);

  Future<void> _refresh() async {
    _timer?.cancel();
    final before = connection;
    try {
      final c = await _repo.connection();
      if (_disposed) return;
      connection = c;
      error = null;
      final finished = (before?.syncing ?? false) && !c.syncing;
      if (finished ||
          (_awaitingSync && !c.syncing) ||
          (importing && before != null) ||
          (before != null && !before.backfillComplete && c.backfillComplete)) {
        revision++;
      }
      if (!c.syncing) _awaitingSync = false;
    } on UnauthorizedException {
      return; // the session is ending
    } on Object catch (e) {
      if (_disposed) return;
      error = e;
    }
    _schedule();
    notifyListeners();
  }

  void _schedule() {
    _timer?.cancel();
    if (_disposed) return;
    if (syncing || importing || _awaitingSync) {
      _timer = Timer(pollEvery, refresh);
    }
  }

  /// Pull to refresh: starts a sync, then polls until `syncing` is false. Screens reload when
  /// [revision] bumps. Returns once the sync has been requested and the first poll is back.
  Future<void> syncNow() async {
    syncRequestFailed = false;
    await _inFlight; // a poll that started before the sync must not end it
    try {
      await _repo.sync();
      _awaitingSync = true;
    } on UnauthorizedException {
      return;
    } on Object {
      syncRequestFailed = true;
      // Still reload: the user asked for fresh data.
      revision++;
    }
    await refresh();
  }

  /// The app came back to the foreground.
  void resumed() => refresh();

  /// The app went to the background: stop polling until it comes back.
  void paused() => _timer?.cancel();

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
