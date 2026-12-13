import 'package:intl/intl.dart';

import '../api/models.dart';

/// Formats from docs/ux.md §Formats. Pure functions; locale comes from `Intl.defaultLocale`.

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// `7h 12m`, `4h 0m`, `56m`.
String formatDuration(int minutes) {
  final m = minutes < 0 ? 0 : minutes;
  final h = m ~/ 60;
  return h > 0 ? '${h}h ${m % 60}m' : '${m}m';
}

/// Locale grouping: `8,412`.
String formatNumber(num n) => NumberFormat.decimalPattern().format(n.round());

/// One decimal with locale separators: `14.2`.
String formatDecimal(num n) {
  final f = NumberFormat.decimalPattern()
    ..minimumFractionDigits = 1
    ..maximumFractionDigits = 1;
  return f.format(n);
}

/// A signed temperature delta without the unit: `+0.4`, `−0.3`, `0.0`.
String formatSignedDelta(double v) {
  final rounded = (v * 10).round() / 10;
  final body = formatDecimal(rounded.abs());
  if (rounded > 0) return '+$body';
  if (rounded < 0) return '\u2212$body';
  return body;
}

/// Skin temperature as a signed delta: `+0.4 °C`.
String formatSignedTemp(double v) => '${formatSignedDelta(v)} °C';

/// `6.1 km`.
String formatDistance(int metres) => '${formatDecimal(metres / 1000)} km';

/// "Today", "Yesterday", "Mon, Dec 8", or "Dec 8, 2025" for past years.
String formatDayLabel(DateTime day, DateTime today) {
  final d = dateOnly(day), t = dateOnly(today);
  final diff = t.difference(d).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  if (d.year != t.year) return DateFormat.yMMMd().format(d);
  return DateFormat.MMMEd().format(d);
}

/// The DayPager label: "Today, Dec 14", "Yesterday, Dec 13", "Mon, Dec 8", "Dec 8, 2025".
String formatPagerLabel(DateTime day, DateTime today) {
  final rel = formatDayLabel(day, today);
  if (rel == 'Today' || rel == 'Yesterday') {
    return '$rel, ${formatShortDate(day)}';
  }
  return rel;
}

/// `Dec 13`.
String formatShortDate(DateTime d) => DateFormat.MMMd().format(d);

/// A clock time, following the device's 12- or 24-hour setting: `11:42 PM` or `23:42`.
String formatTime(DateTime wall, {required bool use24h}) =>
    (use24h ? DateFormat.Hm() : DateFormat.jm()).format(wall);

/// An hour of the day for axis labels: `6 AM` or `06`.
String formatHour(int hour, {required bool use24h}) {
  final d = DateTime(2000, 1, 1, hour);
  return (use24h ? DateFormat.H() : DateFormat.j()).format(d);
}

/// `just now`, `12 min ago`, `3 h ago`, `2 days ago`.
String formatAgo(Duration d) {
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  final days = d.inDays;
  return days == 1 ? '1 day ago' : '$days days ago';
}

/// A vital's value without its unit: `58`, `72`, `96.4`, `14.2`, `+0.4`.
String formatVitalValue(VitalMetric m, double v) => switch (m) {
  VitalMetric.restingHr || VitalMetric.hrv => formatNumber(v),
  VitalMetric.spo2 || VitalMetric.breathingRate => formatDecimal(v),
  VitalMetric.skinTemp => formatSignedDelta(v),
};

/// The unit shown after a vital: `bpm`, `ms`, `%`, `br/min`, `°C`.
String vitalUnit(VitalMetric m) => switch (m) {
  VitalMetric.restingHr => 'bpm',
  VitalMetric.hrv => 'ms',
  VitalMetric.spo2 => '%',
  VitalMetric.breathingRate => 'br/min',
  VitalMetric.skinTemp => '°C',
};

/// A value for any series metric, without its unit (axis labels, callouts, averages).
String formatSeriesValue(SeriesMetric m, double v) => switch (m) {
  SeriesMetric.steps ||
  SeriesMetric.distance ||
  SeriesMetric.sleepScore ||
  SeriesMetric.recoveryScore => formatNumber(v),
  SeriesMetric.sleepDuration => formatDuration(v.round()),
  SeriesMetric.restingHr => formatVitalValue(VitalMetric.restingHr, v),
  SeriesMetric.hrv => formatVitalValue(VitalMetric.hrv, v),
  SeriesMetric.spo2 => formatVitalValue(VitalMetric.spo2, v),
  SeriesMetric.breathingRate => formatVitalValue(VitalMetric.breathingRate, v),
  SeriesMetric.skinTemp => formatVitalValue(VitalMetric.skinTemp, v),
};

/// The unit after a series value, or empty when the value carries it (durations, scores).
String seriesUnit(SeriesMetric m) => switch (m) {
  SeriesMetric.steps => 'steps',
  SeriesMetric.distance => 'm',
  SeriesMetric.sleepDuration || SeriesMetric.sleepScore => '',
  SeriesMetric.recoveryScore => '',
  SeriesMetric.restingHr => 'bpm',
  SeriesMetric.hrv => 'ms',
  SeriesMetric.spo2 => '%',
  SeriesMetric.breathingRate => 'br/min',
  SeriesMetric.skinTemp => '°C',
};

/// `54 to 61` (values formatted like the metric).
String formatRange(String Function(double) f, double low, double high) =>
    '${f(low)} to ${f(high)}';
