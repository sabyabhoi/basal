// Hand-written mirrors of the schemas in docs/openapi.yaml. Field names and nullability follow
// the contract exactly; unknown enum values fall back to a safe member rather than throwing.

typedef Json = Map<String, dynamic>;

double? _numOrNull(Object? v) => (v as num?)?.toDouble();
int? _intOrNull(Object? v) => (v as num?)?.toInt();

/// A `YYYY-MM-DD` civil date as a local midnight [DateTime].
DateTime parseDate(String s) {
  final p = s.split('-');
  return DateTime(int.parse(p[0]), int.parse(p[1]), int.parse(p[2]));
}

/// The `YYYY-MM-DD` form of [d]'s calendar date.
String formatDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// An RFC 3339 timestamp. [instant] is the absolute time (UTC); [wall] is the clock time where
/// the event happened (the offset in the string), which is what the app shows for bed and wake.
class Stamp {
  const Stamp(this.instant, this.wall);

  factory Stamp.parse(String s) {
    final instant = DateTime.parse(s).toUtc();
    final m = RegExp(r'([+-])(\d{2}):?(\d{2})$').firstMatch(s);
    if (m == null) {
      // `Z` (or no offset): the wall clock is UTC.
      final u = instant;
      return Stamp(
        instant,
        DateTime(u.year, u.month, u.day, u.hour, u.minute, u.second),
      );
    }
    final sign = m.group(1) == '-' ? -1 : 1;
    final offset = Duration(
      hours: int.parse(m.group(2)!),
      minutes: int.parse(m.group(3)!),
    );
    final w = instant.add(offset * sign);
    return Stamp(
      instant,
      DateTime(w.year, w.month, w.day, w.hour, w.minute, w.second),
    );
  }

  static Stamp? tryParse(Object? s) => s is String ? Stamp.parse(s) : null;

  final DateTime instant;
  final DateTime wall;
}

class User {
  const User({required this.id, required this.email});

  factory User.fromJson(Json json) =>
      User(id: json['id'] as int, email: json['email'] as String);

  final int id;
  final String email;
}

enum ConnectionStatus {
  notConfigured('not_configured'),
  disconnected('disconnected'),
  connected('connected'),
  needsReauth('needs_reauth'),
  accountNotLinked('account_not_linked');

  const ConnectionStatus(this.wire);
  final String wire;

  static ConnectionStatus parse(Object? s) => values.firstWhere(
    (v) => v.wire == s,
    orElse: () => ConnectionStatus.disconnected,
  );
}

class Connection {
  const Connection({
    required this.status,
    required this.connectedAt,
    required this.lastSyncAt,
    required this.lastSyncError,
    required this.syncing,
    required this.backfillComplete,
    required this.missingScopes,
    required this.refreshTokenExpiresAt,
  });

  factory Connection.fromJson(Json json) => Connection(
    status: ConnectionStatus.parse(json['status']),
    connectedAt: Stamp.tryParse(json['connected_at']),
    lastSyncAt: Stamp.tryParse(json['last_sync_at']),
    lastSyncError: json['last_sync_error'] as String?,
    syncing: json['syncing'] as bool,
    backfillComplete: json['backfill_complete'] as bool,
    missingScopes: [
      for (final s in json['missing_scopes'] as List) s as String,
    ],
    refreshTokenExpiresAt: Stamp.tryParse(json['refresh_token_expires_at']),
  );

  final ConnectionStatus status;
  final Stamp? connectedAt;
  final Stamp? lastSyncAt;

  /// `rate_limited`, `google_unavailable`, `network`, `unknown`, or null after a success.
  final String? lastSyncError;
  final bool syncing;
  final bool backfillComplete;

  /// Subset of `activity`, `health_metrics`, `sleep`.
  final List<String> missingScopes;
  final Stamp? refreshTokenExpiresAt;

  /// The app warns 24 h before a Testing-mode refresh token expires.
  bool expiresSoon(DateTime now) {
    final at = refreshTokenExpiresAt;
    return at != null && at.instant.difference(now).inHours < 24;
  }

  /// Linked to Google Health (possibly needing attention): the main app shows, not Connect.
  bool get isLinked =>
      status == ConnectionStatus.connected ||
      status == ConnectionStatus.needsReauth ||
      status == ConnectionStatus.accountNotLinked;
}

class Settings {
  const Settings({required this.stepGoal});

  factory Settings.fromJson(Json json) =>
      Settings(stepGoal: json['step_goal'] as int);

  static const minGoal = 1000;
  static const maxGoal = 50000;
  static const goalStep = 500;

  final int stepGoal;

  Json toJson() => {'step_goal': stepGoal};
}

enum Verdict {
  below('below'),
  within('within'),
  above('above'),
  noBaseline('no_baseline'),
  noData('no_data');

  const Verdict(this.wire);
  final String wire;

  static Verdict parse(Object? s) =>
      values.firstWhere((v) => v.wire == s, orElse: () => Verdict.noData);

  bool get outOfRange => this == below || this == above;
}

class TypicalRange {
  const TypicalRange({
    required this.low,
    required this.high,
    required this.average,
    required this.days,
  });

  factory TypicalRange.fromJson(Json json) => TypicalRange(
    low: (json['low'] as num).toDouble(),
    high: (json['high'] as num).toDouble(),
    average: (json['average'] as num).toDouble(),
    days: json['days'] as int,
  );

  static TypicalRange? maybe(Object? json) =>
      json is Map<String, dynamic> ? TypicalRange.fromJson(json) : null;

  final double low;
  final double high;
  final double average;
  final int days;

  /// Same rule as the server: below `low`, above `high`, otherwise within.
  Verdict verdictFor(num? value) {
    if (value == null) return Verdict.noData;
    if (value < low) return Verdict.below;
    if (value > high) return Verdict.above;
    return Verdict.within;
  }
}

class ObservedRange {
  const ObservedRange({required this.min, required this.max});

  factory ObservedRange.fromJson(Json json) => ObservedRange(
    min: (json['min'] as num).toDouble(),
    max: (json['max'] as num).toDouble(),
  );

  static ObservedRange? maybe(Object? json) =>
      json is Map<String, dynamic> ? ObservedRange.fromJson(json) : null;

  final double min;
  final double max;
}

enum VitalMetric {
  restingHr('resting_hr'),
  hrv('hrv'),
  spo2('spo2'),
  breathingRate('breathing_rate'),
  skinTemp('skin_temp');

  const VitalMetric(this.wire);
  final String wire;

  /// Null for a vital this app version does not know (a newer server may add one).
  static VitalMetric? tryParse(Object? s) {
    for (final v in values) {
      if (v.wire == s) return v;
    }
    return null;
  }

  SeriesMetric get series => SeriesMetric.tryParse(wire)!;
}

class VitalReading {
  const VitalReading({
    required this.metric,
    required this.value,
    required this.unit,
    required this.typical,
    required this.observed,
    required this.verdict,
    required this.baselineDays,
  });

  factory VitalReading.fromJson(Json json) => VitalReading(
    metric: VitalMetric.tryParse(json['metric'])!,
    value: _numOrNull(json['value']),
    unit: json['unit'] as String,
    typical: TypicalRange.maybe(json['typical']),
    observed: ObservedRange.maybe(json['observed']),
    verdict: Verdict.parse(json['verdict']),
    baselineDays: json['baseline_days'] as int,
  );

  final VitalMetric metric;
  final double? value;
  final String unit;
  final TypicalRange? typical;
  final ObservedRange? observed;
  final Verdict verdict;

  /// Values in the 30-day baseline window; below 7 there is no typical range yet.
  final int baselineDays;
}

class ScoreComponent {
  const ScoreComponent({
    required this.key,
    required this.label,
    required this.weight,
    required this.score,
    required this.detail,
  });

  factory ScoreComponent.fromJson(Json json) => ScoreComponent(
    key: json['key'] as String,
    label: json['label'] as String,
    weight: (json['weight'] as num).toDouble(),
    score: (json['score'] as num).toInt(),
    detail: json['detail'] as String,
  );

  final String key;
  final String label;
  final double weight;
  final int score;
  final String detail;
}

class Score {
  const Score({
    required this.value,
    required this.label,
    required this.headline,
    required this.unavailableReason,
    required this.average,
    required this.components,
  });

  factory Score.fromJson(Json json) => Score(
    value: _intOrNull(json['value']),
    label: json['label'] as String?,
    headline: json['headline'] as String,
    unavailableReason: json['unavailable_reason'] as String?,
    average: _intOrNull(json['average']),
    components: [
      for (final c in json['components'] as List)
        ScoreComponent.fromJson(c as Json),
    ],
  );

  final int? value;
  final String? label;
  final String headline;

  /// `no_sleep`, `building_baseline`, `no_hrv`, `no_resting_hr`, or null.
  final String? unavailableReason;
  final int? average;
  final List<ScoreComponent> components;
}

enum SleepStage {
  awake('awake', 'Awake'),
  rem('rem', 'REM'),
  light('light', 'Light'),
  deep('deep', 'Deep'),
  restless('restless', 'Restless'),
  asleep('asleep', 'Asleep');

  const SleepStage(this.wire, this.label);
  final String wire;
  final String label;

  static SleepStage parse(Object? s) =>
      values.firstWhere((v) => v.wire == s, orElse: () => SleepStage.asleep);

  /// Hypnogram rows, top to bottom.
  static const stageRows = [awake, rem, light, deep];
  static const classicRows = [awake, restless, asleep];
}

class StageMinutes {
  const StageMinutes({required this.stage, required this.minutes});

  factory StageMinutes.fromJson(Json json) => StageMinutes(
    stage: SleepStage.parse(json['stage']),
    minutes: json['minutes'] as int,
  );

  final SleepStage stage;
  final int minutes;
}

class SleepSummary {
  const SleepSummary({
    required this.date,
    required this.start,
    required this.end,
    required this.classic,
    required this.inBedMin,
    required this.asleepMin,
    required this.awakeMin,
    required this.efficiency,
    required this.stages,
  });

  SleepSummary.fromJson(Json json)
    : date = parseDate(json['date'] as String),
      start = Stamp.parse(json['start'] as String),
      end = Stamp.parse(json['end'] as String),
      classic = json['kind'] == 'classic',
      inBedMin = json['in_bed_min'] as int,
      asleepMin = json['asleep_min'] as int,
      awakeMin = json['awake_min'] as int,
      efficiency = (json['efficiency'] as num).toDouble(),
      stages = [
        for (final s in json['stages'] as List)
          StageMinutes.fromJson(s as Json),
      ];

  final DateTime date;
  final Stamp start;
  final Stamp end;

  /// `kind: classic` (Awake, Restless, Asleep) rather than `stages`.
  final bool classic;
  final int inBedMin;
  final int asleepMin;
  final int awakeMin;
  final double efficiency;
  final List<StageMinutes> stages;

  List<SleepStage> get rows =>
      classic ? SleepStage.classicRows : SleepStage.stageRows;

  int minutesIn(SleepStage stage) => stages
      .where((s) => s.stage == stage)
      .fold(0, (sum, s) => sum + s.minutes);
}

class SleepSegment {
  const SleepSegment({
    required this.stage,
    required this.start,
    required this.end,
  });

  factory SleepSegment.fromJson(Json json) => SleepSegment(
    stage: SleepStage.parse(json['stage']),
    start: Stamp.parse(json['start'] as String),
    end: Stamp.parse(json['end'] as String),
  );

  final SleepStage stage;
  final Stamp start;
  final Stamp end;
}

class SleepSession extends SleepSummary {
  SleepSession.fromJson(super.json)
    : minutesToFallAsleep = json['minutes_to_fall_asleep'] as int?,
      processed = json['processed'] as bool,
      segments = [
        for (final s in json['segments'] as List)
          SleepSegment.fromJson(s as Json),
      ],
      super.fromJson();

  final int? minutesToFallAsleep;

  /// False while Google is still computing stages.
  final bool processed;
  final List<SleepSegment> segments;
}

class SleepDetail {
  const SleepDetail({
    required this.date,
    required this.session,
    required this.score,
    required this.typicalAsleep,
    required this.typicalStages,
  });

  factory SleepDetail.fromJson(Json json) => SleepDetail(
    date: parseDate(json['date'] as String),
    session: json['session'] == null
        ? null
        : SleepSession.fromJson(json['session'] as Json),
    score: Score.fromJson(json['score'] as Json),
    typicalAsleep: TypicalRange.maybe(json['typical_asleep']),
    typicalStages: {
      for (final e in (json['typical_stages'] as Map).entries)
        SleepStage.parse(e.key): TypicalRange.fromJson(e.value as Json),
    },
  );

  final DateTime date;
  final SleepSession? session;
  final Score score;
  final TypicalRange? typicalAsleep;
  final Map<SleepStage, TypicalRange> typicalStages;
}

class StepsSummary {
  StepsSummary.fromJson(Json json)
    : count = json['count'] as int?,
      goal = json['goal'] as int,
      distanceM = json['distance_m'] as int?,
      typical = TypicalRange.maybe(json['typical']),
      observed = ObservedRange.maybe(json['observed']),
      verdict = Verdict.parse(json['verdict']),
      baselineDays = json['baseline_days'] as int;

  final int? count;
  final int goal;
  final int? distanceM;
  final TypicalRange? typical;
  final ObservedRange? observed;
  final Verdict verdict;
  final int baselineDays;
}

class StepsDay extends StepsSummary {
  StepsDay.fromJson(super.json)
    : date = parseDate(json['date'] as String),
      hourly = [for (final h in json['hourly'] as List) h as int?],
      super.fromJson();

  final DateTime date;

  /// 24 entries, civil hours 0-23; null for hours with no data yet.
  final List<int?> hourly;
}

class HeartRateBucket {
  const HeartRateBucket({
    required this.start,
    required this.avg,
    required this.min,
    required this.max,
  });

  factory HeartRateBucket.fromJson(Json json) => HeartRateBucket(
    start: Stamp.parse(json['start'] as String),
    avg: (json['avg'] as num).toDouble(),
    min: (json['min'] as num).toInt(),
    max: (json['max'] as num).toInt(),
  );

  final Stamp start;
  final double avg;
  final int min;
  final int max;
}

class HeartRateDay {
  const HeartRateDay({
    required this.date,
    required this.restingHr,
    required this.buckets,
  });

  factory HeartRateDay.fromJson(Json json) => HeartRateDay(
    date: parseDate(json['date'] as String),
    restingHr: _numOrNull(json['resting_hr']),
    buckets: [
      for (final b in json['buckets'] as List)
        HeartRateBucket.fromJson(b as Json),
    ],
  );

  final DateTime date;
  final double? restingHr;
  final List<HeartRateBucket> buckets;
}

class Today {
  const Today({
    required this.date,
    required this.sleepScore,
    required this.recoveryScore,
    required this.lastSleep,
    required this.steps,
    required this.vitals,
    required this.lastSyncAt,
  });

  factory Today.fromJson(Json json) => Today(
    date: parseDate(json['date'] as String),
    sleepScore: Score.fromJson(json['sleep_score'] as Json),
    recoveryScore: Score.fromJson(json['recovery_score'] as Json),
    lastSleep: json['last_sleep'] == null
        ? null
        : SleepSummary.fromJson(json['last_sleep'] as Json),
    steps: StepsSummary.fromJson(json['steps'] as Json),
    vitals: [
      // Vitals this app version does not know are skipped, not fatal.
      for (final v in (json['vitals'] as List).cast<Json>())
        if (VitalMetric.tryParse(v['metric']) != null) VitalReading.fromJson(v),
    ],
    lastSyncAt: Stamp.tryParse(json['last_sync_at']),
  );

  final DateTime date;
  final Score sleepScore;
  final Score recoveryScore;
  final SleepSummary? lastSleep;
  final StepsSummary steps;

  /// Always five entries, in [VitalMetric] order.
  final List<VitalReading> vitals;
  final Stamp? lastSyncAt;

  VitalReading? vital(VitalMetric m) {
    for (final v in vitals) {
      if (v.metric == m) return v;
    }
    return null;
  }

  /// Nothing at all has synced for this day.
  bool get isEmpty =>
      sleepScore.value == null &&
      recoveryScore.value == null &&
      lastSleep == null &&
      steps.count == null &&
      vitals.every((v) => v.value == null);
}

enum SeriesMetric {
  steps('steps'),
  distance('distance'),
  restingHr('resting_hr'),
  hrv('hrv'),
  spo2('spo2'),
  breathingRate('breathing_rate'),
  skinTemp('skin_temp'),
  sleepDuration('sleep_duration'),
  sleepScore('sleep_score'),
  recoveryScore('recovery_score');

  const SeriesMetric(this.wire);
  final String wire;

  static SeriesMetric? tryParse(Object? s) {
    for (final v in values) {
      if (v.wire == s) return v;
    }
    return null;
  }
}

class SeriesPoint {
  const SeriesPoint({
    required this.date,
    required this.value,
    required this.typicalLow,
    required this.typicalHigh,
  });

  factory SeriesPoint.fromJson(Json json) => SeriesPoint(
    date: parseDate(json['date'] as String),
    value: _numOrNull(json['value']),
    typicalLow: _numOrNull(json['typical_low']),
    typicalHigh: _numOrNull(json['typical_high']),
  );

  final DateTime date;
  final double? value;
  final double? typicalLow;
  final double? typicalHigh;

  Verdict get verdict {
    final v = value, lo = typicalLow, hi = typicalHigh;
    if (v == null) return Verdict.noData;
    if (lo == null || hi == null) return Verdict.noBaseline;
    if (v < lo) return Verdict.below;
    if (v > hi) return Verdict.above;
    return Verdict.within;
  }
}

class Series {
  const Series({
    required this.metric,
    required this.unit,
    required this.from,
    required this.to,
    required this.average,
    required this.points,
  });

  /// [requested] is the metric the app asked for; it stands in if the server names one this
  /// app version does not know.
  factory Series.fromJson(Json json, {required SeriesMetric requested}) =>
      Series(
        metric: SeriesMetric.tryParse(json['metric']) ?? requested,
        unit: json['unit'] as String,
        from: parseDate(json['from'] as String),
        to: parseDate(json['to'] as String),
        average: _numOrNull(json['average']),
        points: [
          for (final p in json['points'] as List)
            SeriesPoint.fromJson(p as Json),
        ],
      );

  final SeriesMetric metric;
  final String unit;
  final DateTime from;
  final DateTime to;
  final double? average;
  final List<SeriesPoint> points;
}
