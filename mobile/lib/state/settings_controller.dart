import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import '../api/models.dart';
import '../api/repository.dart';
import '../auth/storage.dart';

/// The step goal stepper: changes show at once and save with a 600 ms debounce (one PUT for a
/// burst of taps). [onSaved] runs after each successful save, so every screen reloads the
/// new goal, even when the save is the flush on leaving Settings.
class StepGoalController extends ChangeNotifier {
  StepGoalController(this._repo, {this.onSaved});

  final Repository _repo;
  final VoidCallback? onSaved;

  static const debounce = Duration(milliseconds: 600);

  int? goal;
  Object? error;
  bool saveFailed = false;

  Timer? _timer;
  bool _disposed = false;

  Future<void> load() async {
    try {
      goal = (await _repo.settings()).stepGoal;
      error = null;
    } on Object catch (e) {
      error = e;
    }
    _notify();
  }

  bool get canDecrease => (goal ?? 0) > Settings.minGoal;
  bool get canIncrease => (goal ?? Settings.maxGoal) < Settings.maxGoal;

  void change(int delta) {
    final g = goal;
    if (g == null) return;
    final next = (g + delta).clamp(Settings.minGoal, Settings.maxGoal);
    if (next == g) return;
    goal = next;
    saveFailed = false;
    _notify();
    _timer?.cancel();
    _timer = Timer(debounce, _save);
  }

  Future<void> _save() async {
    final g = goal;
    if (g == null) return;
    try {
      await _repo.putSettings(Settings(stepGoal: g));
      onSaved?.call();
    } on Object {
      saveFailed = true;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// A pending change is saved right away when the screen closes.
  @override
  void dispose() {
    if (_timer?.isActive ?? false) {
      _timer!.cancel();
      _save();
    }
    _disposed = true;
    super.dispose();
  }
}

/// The theme override from Settings (System, Light, Dark), persisted on the device.
class Appearance extends ChangeNotifier {
  Appearance(this._prefs);

  final Prefs _prefs;
  ThemeMode mode = ThemeMode.system;

  Future<void> load() async {
    final stored = await _prefs.read(Prefs.themeMode);
    mode = ThemeMode.values.firstWhere(
      (m) => m.name == stored,
      orElse: () => ThemeMode.system,
    );
    notifyListeners();
  }

  Future<void> set(ThemeMode m) async {
    if (m == mode) return;
    mode = m;
    notifyListeners();
    await _prefs.write(Prefs.themeMode, m.name);
  }
}
