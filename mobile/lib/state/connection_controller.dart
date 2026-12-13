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

  /// After this many failed polls in a row, waiting for a pull-to-refresh sync stops (the
  /// next resume or pull starts again).
  static const maxFailedPolls = 3;

  Connection? connection;
  Object? error;

  /// Bumps when synced data may have changed: a sync finished, an import poll came back, or
  /// the app changed something the screens show ([dataChanged]).
  int revision = 0;

  Timer? _timer;
  bool _awaitingSync = false;
  bool _paused = false;
  bool _disposed = false;
  int _failedPolls = 0;
  Future<void>? _inFlight;

  bool get syncing => connection?.syncing ?? false;

  /// The first 90-day import is still running.
  bool get importing {
    final c = connection;
    return c != null &&
        c.status == ConnectionStatus.connected &&
        !c.backfillComplete;
  }

  /// Fetches the Connection once (coalesced with a poll already in flight), then schedules
  /// the next poll if needed.
  Future<void> refresh() =>
      _inFlight ??= _refresh().whenComplete(() => _inFlight = null);

  /// Like [refresh], but never reuses a poll that started before a change the caller just
  /// made (disconnect, completing the link): it waits for that poll, then fetches again.
  Future<void> reload() async {
    await _inFlight;
    await refresh();
  }

  Future<void> _refresh() async {
    _timer?.cancel();
    final before = connection;
    try {
      final c = await _repo.connection();
      if (_disposed) return;
      connection = c;
      error = null;
      _failedPolls = 0;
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
      if (++_failedPolls >= maxFailedPolls) _awaitingSync = false;
    }
    _schedule();
    notifyListeners();
  }

  void _schedule() {
    _timer?.cancel();
    // Paused, or the server has been unreachable for a while: wait for resume or a pull.
    if (_disposed || _paused || _failedPolls >= maxFailedPolls) return;
    if (syncing || importing || _awaitingSync) {
      _timer = Timer(pollEvery, refresh);
    }
  }

  /// Pull to refresh: starts a sync, then polls until `syncing` is false. Screens reload when
  /// [revision] bumps. Returns once the sync has been requested and the first poll is back.
  Future<void> syncNow() async {
    await _inFlight; // a poll that started before the sync must not end it
    try {
      await _repo.sync();
      _awaitingSync = true;
      _failedPolls = 0;
    } on UnauthorizedException {
      return;
    } on Object {
      // Still reload: the user asked for fresh data, and a failed load says so.
      revision++;
    }
    await refresh();
  }

  /// Something the screens show changed on the server because of this app (the step goal):
  /// every tab reloads.
  void dataChanged() {
    if (_disposed) return;
    revision++;
    notifyListeners();
  }

  /// The app came back to the foreground.
  void resumed() {
    _paused = false;
    refresh();
  }

  /// The app went to the background: stop polling until it comes back, including a poll
  /// that is in flight right now.
  void paused() {
    _paused = true;
    _timer?.cancel();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
