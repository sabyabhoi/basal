import 'package:flutter/foundation.dart';

import '../format/format.dart';

/// The Day every tab shows. Shared: changing it on one tab changes it everywhere. "Today" is
/// the device's date (`now`), never the server's.
class SelectedDay extends ChangeNotifier {
  SelectedDay(this.now) : _day = dateOnly(now());

  final DateTime Function() now;

  /// After this long in the background the app comes back on today.
  static const resetAfter = Duration(hours: 1);

  DateTime _day;
  DateTime? _leftAt;

  DateTime get day => _day;
  DateTime get today => dateOnly(now());
  bool get isToday => _day == today;

  void select(DateTime d) {
    final next = dateOnly(d);
    final clamped = next.isAfter(today) ? today : next;
    if (clamped == _day) return;
    _day = clamped;
    notifyListeners();
  }

  void previous() => select(DateTime(_day.year, _day.month, _day.day - 1));
  void next() => select(DateTime(_day.year, _day.month, _day.day + 1));

  /// The app went to the background.
  void paused() => _leftAt ??= now();

  /// The app came back. Resets to today after more than [resetAfter] away.
  void resumed() {
    final left = _leftAt;
    _leftAt = null;
    if (left != null && now().difference(left) > resetAfter) select(today);
  }
}
