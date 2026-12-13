import 'package:flutter/foundation.dart';

import '../api/models.dart';
import '../api/repository.dart';
import 'resource.dart';

/// Trend periods on the SegmentedPill. The window ends on the selected day.
enum Period {
  week('1W', 7, 'last 7 days'),
  month('1M', 30, 'last 30 days'),
  quarter('3M', 90, 'last 90 days'),
  half('6M', 180, 'last 180 days');

  const Period(this.label, this.days, this.phrase);
  final String label;
  final int days;
  final String phrase;

  /// The inclusive `from` date of a window ending on [to].
  DateTime from(DateTime to) => DateTime(to.year, to.month, to.day - days + 1);
}

/// One TrendChart's data: `GET /api/series/{metric}?from&to` for a period ending on [anchor].
class TrendController extends ChangeNotifier {
  TrendController(
    this._repo, {
    required this._metric,
    required this._anchor,
    required DateTime Function() now,
    this.period = Period.month,
  }) {
    series = Resource(
      () => _repo.series(_metric, period.from(_anchor), _anchor),
      now: now,
    )..addListener(notifyListeners);
  }

  final Repository _repo;
  late final Resource<Series> series;

  SeriesMetric _metric;
  DateTime _anchor;
  Period period;

  SeriesMetric get metric => _metric;
  DateTime get anchor => _anchor;

  Future<void> load() => series.load();

  void setPeriod(Period p) {
    if (p == period) return;
    period = p;
    series.load(clear: true);
  }

  void setMetric(SeriesMetric m) {
    if (m == _metric) return;
    _metric = m;
    series.load(clear: true);
  }

  /// Loads the window ending on [d]: a new day drops the old series first, the same day
  /// reloads in place.
  void loadFor(DateTime d) {
    if (d == _anchor) {
      series.load();
      return;
    }
    _anchor = d;
    series.load(clear: true);
  }

  @override
  void dispose() {
    series.dispose();
    super.dispose();
  }
}
