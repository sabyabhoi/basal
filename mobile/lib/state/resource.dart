import 'package:flutter/foundation.dart';

/// One screen's data from one endpoint. A failed reload keeps the last loaded [data] on screen
/// (with [error] set), so a network blip never blanks a screen. Stale answers are dropped.
class Resource<T> extends ChangeNotifier {
  Resource(this._fetch, {required this._now});

  final Future<T> Function() _fetch;
  final DateTime Function() _now;

  T? data;
  Object? error;
  bool loading = false;

  /// When [data] was last loaded (for "Offline · showing data from 9:14 AM").
  DateTime? loadedAt;

  int _generation = 0;
  bool _disposed = false;

  /// Loads again. [clear] drops the old data first (the key, such as the day, changed).
  Future<void> load({bool clear = false}) async {
    final gen = ++_generation;
    if (clear) {
      data = null;
      loadedAt = null;
    }
    loading = true;
    error = null;
    _notify();
    try {
      final d = await _fetch();
      if (gen != _generation) return;
      data = d;
      loadedAt = _now();
    } on Object catch (e) {
      if (gen != _generation) return;
      error = e;
    }
    loading = false;
    _notify();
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
