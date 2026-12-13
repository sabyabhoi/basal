import 'dart:async';
import 'dart:convert';

import 'package:basal/api/models.dart';
import 'package:basal/auth/oauth.dart';
import 'package:basal/auth/storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// An in-memory token store (the real one is the Keychain / Keystore).
class MemoryTokenStore implements TokenStore {
  MemoryTokenStore([this.token]);

  String? token;

  @override
  Future<String?> read() async => token;

  @override
  Future<void> write(String token) async => this.token = token;

  @override
  Future<void> delete() async => token = null;
}

class MemoryPrefs implements Prefs {
  MemoryPrefs([Map<String, String>? values]) : values = values ?? {};

  final Map<String, String> values;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

/// Stands in for the system browser: records the consent URL and returns [callback] (null is
/// "browser closed"; the default is the success redirect with a ticket). [onLaunch] runs
/// first, so a test can change the server behind the app's back.
class FakeOAuth implements OAuthLauncher {
  FakeOAuth({
    this.callback = 'basal://oauth?status=pending&ticket=${FakeServer.ticket}',
    this.onLaunch,
  });

  String? callback;
  void Function()? onLaunch;
  final launched = <String>[];

  @override
  Future<String?> launch(String authorizeUrl) async {
    launched.add(authorizeUrl);
    onLaunch?.call();
    return callback;
  }
}

/// A fake of the endpoints in docs/openapi.yaml that the app uses. Bearer auth, the CSRF
/// content-type rule, seedable data, and a request log ([log] is `"METHOD /path"`, [requests]
/// keeps the full URIs).
class FakeServer {
  FakeServer() {
    client = MockClient(_handle);
  }

  static const email = 'me@example.com';
  static const password = 'correct horse battery';
  static const token = 'tok-1';
  static const ticket = 'ticket-1';
  static const url = 'http://test';

  late final http.Client client;

  final log = <String>[];
  final requests = <http.Request>[];
  final bodies = <String, List<Object?>>{};

  /// Every request fails like a lost connection.
  bool offline = false;

  /// `GET /api/healthz` answers with something that is not a Basal server.
  bool notBasal = false;

  /// Failed sign-ins before the server answers 429.
  int rateLimitAfter = 5;
  int retryAfterSecs = 700;
  int _failures = 0;

  /// Data reads (today, sleep, steps, heart rate, series) fail like a lost connection, while
  /// auth and the Connection still answer.
  bool dataOffline = false;

  /// Holds requests until the completer completes. Keyed by `"/api/path?query"` for one
  /// request or `"/api/path"` for every request to a path (for testing races).
  final gates = <String, Completer<void>>{};

  // Connection state.
  String status = 'connected';
  bool syncing = false;
  bool backfillComplete = true;
  String? lastSyncAt = '2026-12-14T09:50:00+00:00';
  String? lastSyncError;
  List<String> missingScopes = [];
  String? refreshTokenExpiresAt;

  /// `GET /api/connection` calls left before a running sync finishes.
  int syncPolls = 2;
  int _pollsLeft = 0;

  /// The server has no Google OAuth client.
  bool notConfigured = false;

  /// `POST /api/google/connect` answers 200 without an `authorize_url` (an odd server).
  bool brokenConnect = false;

  /// How `POST /api/google/complete` ends: null links the account; `invalid_state` answers
  /// 404; any other reason answers 400 with that `reason`.
  String? completeFails;

  /// Completing starts the 90-day backfill (`backfill_complete: false`, syncing).
  bool completeStartsBackfill = true;

  int stepGoal = 8000;

  final todays = <String, Json>{};
  final sleeps = <String, Json>{};
  final stepDays = <String, Json>{};
  final heartRates = <String, Json>{};

  /// Per-metric value for a series day; null leaves a gap. Defaults to a gentle wave.
  double? Function(String metric, DateTime day)? seriesValue;

  /// Per-metric baseline band `(low, high)` for a series day. Defaults to ±5% of a constant.
  (double, double)? Function(String metric, DateTime day)? seriesBand;

  int count(String line) => log.where((l) => l == line).length;

  /// Query parameters of every request to [path].
  List<Map<String, String>> queries(String path) => [
    for (final r in requests)
      if (r.url.path == path) r.url.queryParameters,
  ];

  Future<http.Response> _handle(http.Request req) async {
    final path = req.url.path;
    final line = '${req.method} $path';
    log.add(line);
    requests.add(req);
    if (offline) throw http.ClientException('offline', req.url);
    if (req.method != 'GET' &&
        !(req.headers['Content-Type'] ?? '').startsWith('application/json')) {
      return _error(400, 'non-GET requests must send application/json');
    }
    Object? body;
    if (req.body.isNotEmpty) {
      body = jsonDecode(req.body);
      (bodies[line] ??= []).add(body);
    }

    if (line == 'GET /api/healthz') {
      return notBasal
          ? http.Response('<html>hello</html>', 200)
          : _json({'status': 'ok'});
    }
    if (line == 'POST /api/auth/token') {
      if (_failures >= rateLimitAfter) {
        return http.Response(
          jsonEncode({'error': 'too many attempts'}),
          429,
          headers: {
            'content-type': 'application/json',
            'retry-after': '$retryAfterSecs',
          },
        );
      }
      final b = body! as Map;
      if (b['email'] != email || b['password'] != password) {
        _failures++;
        return _error(401, 'invalid email or password');
      }
      return _json({'token': token, 'user': _user});
    }

    if (req.headers['Authorization'] != 'Bearer $token') {
      return _error(401, 'unauthorized');
    }
    if (dataOffline &&
        req.method == 'GET' &&
        !{'/api/connection', '/api/auth/me', '/api/settings'}.contains(path)) {
      throw http.ClientException('offline', req.url);
    }
    final gate = gates['$path?${req.url.query}'] ?? gates[path];
    if (gate != null) await gate.future;
    final q = req.url.queryParameters;

    switch (line) {
      case 'GET /api/auth/me':
        return _json(_user);
      case 'POST /api/auth/logout':
        return http.Response('', 204);
      case 'GET /api/connection':
        if (syncing && --_pollsLeft <= 0) {
          syncing = false;
          lastSyncAt = '2026-12-14T09:59:00+00:00';
        }
        return _json(connectionJson());
      case 'POST /api/google/connect':
        if (notConfigured) {
          return _error(503, 'google health is not configured');
        }
        if (brokenConnect) return _json(<String, Object>{});
        return _json({
          'authorize_url': 'https://accounts.google.com/o/oauth2/v2/auth?client_id=x&state=s1',
        });
      case 'POST /api/google/complete':
        if ((body as Map?)?['ticket'] != ticket) {
          return _json({
            'error': 'unknown ticket',
            'reason': 'invalid_state',
          }, 404);
        }
        final fail = completeFails;
        if (fail != null) {
          return _json({
            'error': 'could not link',
            'reason': fail,
          }, fail == 'invalid_state' ? 404 : 400);
        }
        status = 'connected';
        if (completeStartsBackfill) {
          backfillComplete = false;
          syncing = true;
          _pollsLeft = syncPolls;
        }
        return _json(connectionJson());
      case 'DELETE /api/google/connection':
        status = 'disconnected';
        syncing = false;
        return http.Response('', 204);
      case 'POST /api/sync':
        if (status != 'connected') {
          return _error(400, 'fitbit is not connected');
        }
        final already = syncing;
        syncing = true;
        _pollsLeft = syncPolls;
        return _json({'status': already ? 'already_running' : 'started'}, 202);
      case 'GET /api/settings':
        return _json({'step_goal': stepGoal});
      case 'PUT /api/settings':
        final goal = (body! as Map)['step_goal'] as int;
        if (goal < 1000 || goal > 50000) return _error(400, 'bad step goal');
        stepGoal = goal;
        return _json({'step_goal': stepGoal});
      case 'GET /api/today':
        final day = {...todays[q['date']] ?? emptyToday(q['date']!)};
        // The goal is a setting, so it is always the current one.
        day['steps'] = {...day['steps'] as Map, 'goal': stepGoal};
        return _json(day);
      case 'GET /api/sleep':
        return _json(sleeps[q['date']] ?? noSleep(q['date']!));
      case 'GET /api/steps':
        return _json({
          ...stepDays[q['date']] ?? emptySteps(q['date']!),
          'goal': stepGoal,
        });
      case 'GET /api/heart-rate':
        return _json(
          heartRates[q['date']] ??
              {'date': q['date'], 'resting_hr': null, 'buckets': <Object>[]},
        );
    }
    if (req.method == 'GET' && path.startsWith('/api/series/')) {
      return _json(_series(path.substring('/api/series/'.length), q));
    }
    return _error(404, 'not found');
  }

  Map<String, Object?> get _user => {'id': 1, 'email': email};

  Json connectionJson() => {
    'status': notConfigured ? 'not_configured' : status,
    'connected_at': status == 'disconnected'
        ? null
        : '2026-12-01T08:00:00+00:00',
    'last_sync_at': lastSyncAt,
    'last_sync_error': lastSyncError,
    'syncing': syncing,
    'backfill_complete': backfillComplete,
    'missing_scopes': missingScopes,
    'refresh_token_expires_at': refreshTokenExpiresAt,
  };

  Json _series(String metric, Map<String, String> q) {
    final from = parseDate(q['from']!);
    final to = parseDate(q['to']!);
    final unit = switch (metric) {
      'steps' => 'steps',
      'distance' => 'm',
      'resting_hr' => 'bpm',
      'hrv' => 'ms',
      'spo2' => '%',
      'breathing_rate' => 'br/min',
      'skin_temp' => '°C',
      'sleep_duration' => 'min',
      _ => 'score',
    };
    final base = switch (metric) {
      'steps' => 8000.0,
      'distance' => 6000.0,
      'resting_hr' => 58.0,
      'hrv' => 64.0,
      'spo2' => 96.0,
      'breathing_rate' => 14.0,
      'skin_temp' => 0.0,
      'sleep_duration' => 430.0,
      _ => 70.0,
    };
    final points = <Json>[];
    var sum = 0.0;
    var n = 0;
    for (
      var d = from;
      !d.isAfter(to);
      d = DateTime(d.year, d.month, d.day + 1)
    ) {
      final v = seriesValue != null
          ? seriesValue!(metric, d)
          : base + base * 0.05 * ((d.day % 7) - 3) / 3;
      if (v != null) {
        sum += v;
        n++;
      }
      final band = seriesBand?.call(metric, d);
      points.add({
        'date': formatDate(d),
        'value': v,
        'typical_low': band?.$1 ?? base * 0.95,
        'typical_high': band?.$2 ?? base * 1.05,
      });
    }
    return {
      'metric': metric,
      'unit': unit,
      'from': q['from'],
      'to': q['to'],
      'average': n == 0 ? null : sum / n,
      'points': points,
    };
  }

  // ---- Seed builders -------------------------------------------------------------------

  static Json typical(
    double low,
    double high, {
    double? average,
    int days = 30,
  }) => {
    'low': low,
    'high': high,
    'average': average ?? (low + high) / 2,
    'days': days,
  };

  static Json score({
    int? value,
    String? label,
    String headline = '',
    String? reason,
    int? average,
    List<Json> components = const [],
  }) => {
    'value': value,
    'label': label,
    'headline': headline,
    'unavailable_reason': reason,
    'average': average,
    'components': components,
  };

  static Json component(
    String key,
    String label,
    double weight,
    int score,
    String detail,
  ) => {
    'key': key,
    'label': label,
    'weight': weight,
    'score': score,
    'detail': detail,
  };

  /// The server's verdict rule for a value against a typical range.
  static String verdictOf(num? value, Json? typical) {
    if (value == null) return 'no_data';
    if (typical == null) return 'no_baseline';
    if (value < (typical['low'] as num)) return 'below';
    if (value > (typical['high'] as num)) return 'above';
    return 'within';
  }

  static Json vital(
    String metric,
    double? value, {
    Json? typical,
    double? min,
    double? max,
    String? verdict,
    int? baselineDays,
  }) {
    final unit = switch (metric) {
      'resting_hr' => 'bpm',
      'hrv' => 'ms',
      'spo2' => '%',
      'breathing_rate' => 'br/min',
      _ => '°C',
    };
    return {
      'metric': metric,
      'value': value,
      'unit': unit,
      'typical': typical,
      'observed': min == null ? null : {'min': min, 'max': max},
      'verdict': verdict ?? verdictOf(value, typical),
      'baseline_days': baselineDays ?? (typical == null ? 0 : 30),
    };
  }

  /// A `StepsSummary`: the verdict follows the server's rule from [typical].
  static Json steps({
    required int? count,
    required int goal,
    int? distance,
    Json? typical,
    double? min,
    double? max,
    int? baselineDays,
  }) => {
    'count': count,
    'goal': goal,
    'distance_m': distance,
    'typical': typical,
    'observed': min == null ? null : {'min': min, 'max': max},
    'verdict': verdictOf(count, typical),
    'baseline_days': baselineDays ?? (typical == null ? 0 : 30),
  };

  /// The default night: 23:42 to 07:12, 7h 12m asleep, Awake 18m, REM 1h 35m, Light 4h 0m,
  /// Deep 1h 37m.
  static Json sleepSummary(String date, {bool classic = false}) {
    final d = parseDate(date);
    final prev = DateTime(d.year, d.month, d.day - 1);
    return {
      'date': date,
      'start': '${formatDate(prev)}T23:42:00+00:00',
      'end': '${date}T07:12:00+00:00',
      'kind': classic ? 'classic' : 'stages',
      'in_bed_min': 450,
      'asleep_min': 432,
      'awake_min': 18,
      'efficiency': 0.96,
      'stages': classic
          ? [
              {'stage': 'awake', 'minutes': 18},
              {'stage': 'restless', 'minutes': 32},
              {'stage': 'asleep', 'minutes': 400},
            ]
          : [
              {'stage': 'awake', 'minutes': 18},
              {'stage': 'rem', 'minutes': 95},
              {'stage': 'light', 'minutes': 240},
              {'stage': 'deep', 'minutes': 97},
            ],
    };
  }

  static Json sleepSession(
    String date, {
    bool classic = false,
    bool processed = true,
  }) {
    final summary = sleepSummary(date, classic: classic);
    final start = DateTime.parse(summary['start'] as String);
    final plan = classic
        ? [('asleep', 200), ('restless', 32), ('awake', 18), ('asleep', 200)]
        : [
            ('light', 60),
            ('deep', 60),
            ('rem', 45),
            ('awake', 18),
            ('light', 100),
            ('deep', 37),
            ('rem', 50),
            ('light', 80),
          ];
    final segments = <Json>[];
    var t = start;
    for (final (stage, minutes) in plan) {
      final end = t.add(Duration(minutes: minutes));
      segments.add({
        'stage': stage,
        'start': '${t.toIso8601String().substring(0, 19)}+00:00',
        'end': '${end.toIso8601String().substring(0, 19)}+00:00',
      });
      t = end;
    }
    return {
      ...summary,
      'minutes_to_fall_asleep': 9,
      'processed': processed,
      'segments': processed ? segments : <Json>[],
    };
  }

  /// A typical day: Sleep 81, Recovery 72, 8,412 steps, HRV above usual, the rest within.
  Json seedToday(
    String date, {
    bool buildingBaseline = false,
    bool classic = false,
  }) {
    Json? t(double low, double high) =>
        buildingBaseline ? null : typical(low, high);
    final today = {
      'date': date,
      'sleep_score': score(
        value: 81,
        label: 'Good',
        headline: '7h 12m asleep, 3h 12m of it deep or REM.',
        average: buildingBaseline ? null : 77,
        components: [
          component(
            'duration',
            'Duration',
            0.5,
            90,
            '7h 12m asleep against an 8h target',
          ),
          component(
            'efficiency',
            'Efficiency',
            0.2,
            100,
            '96% of time in bed asleep',
          ),
          component(
            'restoration',
            'Restoration',
            0.3,
            100,
            '44% deep or REM, target 40%',
          ),
        ],
      ),
      'recovery_score': buildingBaseline
          ? score(
              headline: 'Basal needs 7 days of HRV and resting heart rate to score recovery. 3 of 7 so far.',
              reason: 'building_baseline',
            )
          : score(
              value: 72,
              label: 'Recovered',
              headline: 'HRV is 12% above your usual and resting heart rate is steady.',
              average: 65,
              components: [
                component(
                  'hrv',
                  'HRV',
                  0.5,
                  80,
                  '72 ms against your usual 64 ms',
                ),
                component(
                  'resting_hr',
                  'Resting heart rate',
                  0.25,
                  60,
                  '58 bpm against your usual 58 bpm',
                ),
                component('sleep', 'Sleep', 0.25, 81, 'Sleep score 81'),
              ],
            ),
      'last_sleep': sleepSummary(date, classic: classic),
      'steps': steps(
        count: 8412,
        goal: stepGoal,
        distance: 6120,
        typical: t(6000, 9500),
        min: 2100,
        max: 14800,
        baselineDays: buildingBaseline ? 3 : null,
      ),
      'vitals': [
        for (final (metric, value, low, high, min, max) in [
          ('resting_hr', 58.0, 54.0, 61.0, 52.0, 66.0),
          ('hrv', 72.0, 58.0, 68.0, 45.0, 80.0),
          ('spo2', 96.4, 95.2, 97.4, 94.0, 98.0),
          ('breathing_rate', 14.2, 13.6, 14.8, 12.8, 15.6),
          ('skin_temp', 0.4, -0.3, 0.5, -1.0, 1.2),
        ])
          vital(
            metric,
            value,
            typical: t(low, high),
            min: min,
            max: max,
            baselineDays: buildingBaseline ? 3 : null,
          ),
      ],
      'last_sync_at': lastSyncAt,
    };
    todays[date] = today;
    return today;
  }

  Json emptyToday(String date) => {
    'date': date,
    'sleep_score': score(
      headline: 'No sleep recorded for this night.',
      reason: 'no_sleep',
    ),
    'recovery_score': score(
      headline: 'No HRV reading for this day yet.',
      reason: 'no_hrv',
    ),
    'last_sleep': null,
    'steps': steps(count: null, goal: stepGoal),
    'vitals': [for (final m in VitalMetric.values) vital(m.wire, null)],
    'last_sync_at': lastSyncAt,
  };

  void seedSleep(String date, {bool classic = false, bool processed = true}) {
    sleeps[date] = {
      'date': date,
      'session': sleepSession(date, classic: classic, processed: processed),
      'score': score(
        value: 81,
        label: 'Good',
        headline: classic
            ? '7h 12m asleep, 96% of your time in bed.'
            : '7h 12m asleep, 3h 12m of it deep or REM.',
        average: 77,
        components: [
          component(
            'duration',
            'Duration',
            0.5,
            90,
            '7h 12m asleep against an 8h target',
          ),
          component(
            'efficiency',
            'Efficiency',
            0.2,
            100,
            '96% of time in bed asleep',
          ),
        ],
      ),
      'typical_asleep': typical(400, 460),
      'typical_stages': classic
          ? <String, Object>{}
          : {
              'awake': typical(10, 30),
              'rem': typical(80, 110),
              'light': typical(200, 260),
              'deep': typical(60, 90),
            },
    };
  }

  Json noSleep(String date) => {
    'date': date,
    'session': null,
    'score': score(
      headline: 'No sleep recorded for this night.',
      reason: 'no_sleep',
    ),
    'typical_asleep': null,
    'typical_stages': <String, Object>{},
  };

  void seedSteps(String date) {
    stepDays[date] = {
      'date': date,
      ...steps(
        count: 8412,
        goal: stepGoal,
        distance: 6120,
        typical: typical(6000, 9500),
        min: 2100,
        max: 14800,
      ),
      'hourly': [
        for (var h = 0; h < 24; h++)
          h < 7 ? 0 : (h <= 10 ? 900 + h * 10 : null),
      ],
    };
  }

  Json emptySteps(String date) => {
    'date': date,
    ...steps(count: null, goal: stepGoal),
    'hourly': List<int?>.filled(24, null),
  };

  void seedHeartRate(String date) {
    heartRates[date] = {
      'date': date,
      'resting_hr': 58,
      'buckets': [
        for (var i = 0; i < 120; i++)
          {
            'start':
                '${date}T${(i * 5 ~/ 60).toString().padLeft(2, '0')}:${(i * 5 % 60).toString().padLeft(2, '0')}:00+00:00',
            'avg': 60 + (i % 12),
            'min': 55,
            'max': 80,
          },
      ],
    };
  }

  http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  http.Response _error(int status, String message) =>
      _json({'error': message}, status);
}
