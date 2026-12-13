import '../api/models.dart';
import 'format.dart';

/// UI copy that depends on data. Static screen strings live in the screens; anything shared or
/// computed lives here so it stays consistent (docs/ux.md, DESIGN.md §9).

/// The text verdict shown next to an out-of-range value.
String? verdictText(Verdict v) => switch (v) {
  Verdict.below => 'Below usual',
  Verdict.above => 'Above usual',
  Verdict.within => 'Within usual',
  Verdict.noBaseline => 'Learning your usual',
  Verdict.noData => null,
};

/// "Learning your usual · 3 of 7 days" (docs/ux.md, building baseline).
String learningText(int? baselineDays) => baselineDays == null
    ? 'Learning your usual'
    : 'Learning your usual · ${baselineDays.clamp(0, 7)} of 7 days';

/// Used inside sentences: "within your usual 54 to 61".
String verdictPhrase(Verdict v) => switch (v) {
  Verdict.below => 'below your usual',
  Verdict.above => 'above your usual',
  Verdict.within => 'within your usual',
  Verdict.noBaseline => 'still learning your usual',
  Verdict.noData => 'no reading',
};

String vitalName(VitalMetric m) => switch (m) {
  VitalMetric.restingHr => 'Resting heart rate',
  VitalMetric.hrv => 'HRV',
  VitalMetric.spo2 => 'SpO2',
  VitalMetric.breathingRate => 'Breathing rate',
  VitalMetric.skinTemp => 'Skin temperature',
};

String seriesName(SeriesMetric m) => switch (m) {
  SeriesMetric.steps => 'Steps',
  SeriesMetric.distance => 'Distance',
  SeriesMetric.restingHr => 'Resting heart rate',
  SeriesMetric.hrv => 'HRV',
  SeriesMetric.spo2 => 'SpO2',
  SeriesMetric.breathingRate => 'Breathing rate',
  SeriesMetric.skinTemp => 'Skin temperature',
  SeriesMetric.sleepDuration => 'Sleep duration',
  SeriesMetric.sleepScore => 'Sleep score',
  SeriesMetric.recoveryScore => 'Recovery score',
};

/// "About this" paragraph on Vital detail.
String vitalAbout(VitalMetric m) => switch (m) {
  VitalMetric.restingHr =>
    'Resting heart rate is how fast your heart beats when you are still. '
        'Fitbit works it out from your heart rate while you sleep and rest. '
        'A few beats above your usual can mean stress, illness, alcohol or a hard workout.',
  VitalMetric.hrv =>
    "HRV is the variation between heartbeats, measured as RMSSD during sleep. "
        "Higher than your usual often means you're well recovered. "
        'Lower can follow poor sleep, stress, illness or alcohol.',
  VitalMetric.spo2 =>
    'SpO2 is the share of your blood that carries oxygen. '
        'Fitbit measures it with red and infrared light while you sleep and reports the night average. '
        'Most healthy readings sit between 95 and 100%.',
  VitalMetric.breathingRate =>
    'Breathing rate is how many breaths you take each minute. '
        'Fitbit measures it during deep sleep, when breathing is most regular. '
        'It tends to stay steady from night to night, so a change can be worth noticing.',
  VitalMetric.skinTemp =>
    'Skin temperature is shown as the difference from your own baseline, not as a body temperature. '
        'Fitbit measures it on your wrist during sleep. '
        'Room temperature, bedding, your cycle or illness can all shift it.',
};

/// The reason line under an empty score ring.
String scoreReason(Score s) => switch (s.unavailableReason) {
  'no_sleep' => 'No sleep recorded',
  'building_baseline' => 'Needs 7 days',
  'no_hrv' => 'No HRV reading',
  'no_resting_hr' => 'No resting HR',
  _ => 'No data yet',
};

/// Banner copy for a linked Connection that needs attention, or null when none applies.
String? connectionBanner(Connection c, DateTime now) {
  if (c.status == ConnectionStatus.needsReauth) {
    return 'Basal lost access to your Fitbit data. Reconnect to keep syncing.';
  }
  if (c.status == ConnectionStatus.accountNotLinked) {
    return "Google Health isn't set up for this account. Sign in to the Google Health app, then reconnect.";
  }
  if (c.status != ConnectionStatus.connected) return null;
  if (c.expiresSoon(now)) {
    return 'Your Google connection expires tomorrow. Reconnect to keep syncing.';
  }
  if (c.missingScopes.isNotEmpty) {
    return "Basal can't read your ${scopeList(c.missingScopes)}. Reconnect and allow it.";
  }
  return null;
}

/// `sleep`, `activity and sleep`, `activity, health metrics and sleep`.
String scopeList(List<String> scopes) {
  final names = [
    for (final s in scopes)
      switch (s) {
        'health_metrics' => 'health metrics',
        _ => s,
      },
  ];
  if (names.length <= 1) return names.join();
  return '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
}

/// Connection status in words, for Settings.
String connectionWords(Connection c) => switch (c.status) {
  ConnectionStatus.connected =>
    c.backfillComplete ? 'Connected' : 'Connected, importing your last 90 days',
  ConnectionStatus.needsReauth => 'Needs reconnecting',
  ConnectionStatus.accountNotLinked => 'Google Health not set up',
  ConnectionStatus.disconnected => 'Not connected',
  ConnectionStatus.notConfigured => 'Not set up on this server',
};

/// The Vitals tab summary sentence.
String vitalsSummary(List<VitalReading> vitals, String dayPhrase) {
  if (vitals.every((v) => v.value == null)) {
    return 'No vitals recorded for $dayPhrase.';
  }
  final out = vitals.where((v) => v.verdict.outOfRange).toList();
  final within = vitals.where((v) => v.verdict == Verdict.within).length;
  if (out.isEmpty) {
    if (within == vitals.length) {
      return 'All five vitals are within your usual.';
    }
    return within == 0
        ? 'Basal is still learning your usual for these vitals.'
        : 'Every vital with a usual range is within it.';
  }
  final parts = [
    for (final v in out)
      '${vitalName(v.metric)} is ${verdictPhrase(v.verdict)}.',
  ];
  if (within > 0) parts.add('The others are within it.');
  return parts.join(' ');
}

/// "58 bpm, within your usual 54 to 61" for a RangeBar or a row.
String rangeSemantics({
  required String value,
  required Verdict verdict,
  required String Function(double) format,
  TypicalRange? typical,
  int? baselineDays,
}) {
  if (typical == null || verdict == Verdict.noBaseline) {
    return baselineDays == null
        ? '$value, still learning your usual'
        : '$value, still learning your usual, ${baselineDays.clamp(0, 7)} of 7 days';
  }
  return '$value, ${verdictPhrase(verdict)} '
      '${formatRange(format, typical.low, typical.high)}';
}
