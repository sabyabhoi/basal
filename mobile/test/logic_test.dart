// Pure logic: formats, range-bar maths, parsing and copy.
import 'package:basal/api/models.dart';
import 'package:basal/auth/oauth.dart';
import 'package:basal/auth/session.dart';
import 'package:basal/format/copy.dart';
import 'package:basal/format/format.dart';
import 'package:basal/format/range_math.dart';
import 'package:basal/state/trend_controller.dart';
import 'package:basal/ui/screens/sign_in_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('formats', () {
    test('durations', () {
      expect(formatDuration(432), '7h 12m');
      expect(formatDuration(240), '4h 0m');
      expect(formatDuration(56), '56m');
      expect(formatDuration(0), '0m');
      expect(formatDuration(-5), '0m');
    });

    test('signed temperature delta', () {
      expect(formatSignedTemp(0.4), '+0.4 °C');
      expect(formatSignedTemp(-0.34), '\u22120.3 °C');
      expect(formatSignedTemp(0.04), '0.0 °C');
      expect(formatSignedTemp(1.25), '+1.3 °C');
    });

    test('numbers and distance use locale grouping', () {
      expect(formatNumber(8412), '8,412');
      expect(formatNumber(57.6), '58');
      expect(formatDistance(6120), '6.1 km');
    });

    test('dates: Today, Yesterday, weekday, then year for past years', () {
      final today = DateTime(2026, 12, 14);
      expect(formatDayLabel(DateTime(2026, 12, 14), today), 'Today');
      expect(formatDayLabel(DateTime(2026, 12, 13), today), 'Yesterday');
      expect(formatDayLabel(DateTime(2026, 12, 8), today), 'Tue, Dec 8');
      expect(formatDayLabel(DateTime(2025, 12, 8), today), 'Dec 8, 2025');
      expect(formatPagerLabel(DateTime(2026, 12, 14), today), 'Today, Dec 14');
      expect(
        formatPagerLabel(DateTime(2026, 12, 13), today),
        'Yesterday, Dec 13',
      );
    });

    test('times follow the 12/24-hour setting', () {
      final t = DateTime(2026, 12, 13, 23, 42);
      expect(formatTime(t, use24h: false), '11:42\u202fPM');
      expect(formatTime(t, use24h: true), '23:42');
    });

    test('ago', () {
      expect(formatAgo(const Duration(seconds: 20)), 'just now');
      expect(formatAgo(const Duration(minutes: 12)), '12 min ago');
      expect(formatAgo(const Duration(hours: 3)), '3 h ago');
      expect(formatAgo(const Duration(days: 2)), '2 days ago');
    });

    test('vital values', () {
      expect(formatVitalValue(VitalMetric.restingHr, 57.6), '58');
      expect(formatVitalValue(VitalMetric.spo2, 96.44), '96.4');
      expect(formatVitalValue(VitalMetric.skinTemp, -0.2), '\u22120.2');
      expect(vitalUnit(VitalMetric.breathingRate), 'br/min');
    });

    test('rate limit minutes round up', () {
      expect(
        rateLimitMessage(const Duration(seconds: 700)),
        'Too many attempts. Try again in 12 minutes.',
      );
      expect(
        rateLimitMessage(const Duration(seconds: 30)),
        'Too many attempts. Try again in 1 minute.',
      );
    });
  });

  group('range bar maths', () {
    test('track spans the observed range', () {
      final g = RangeGeometry(
        value: 58,
        low: 54,
        high: 61,
        observedMin: 50,
        observedMax: 70,
      );
      expect(g.min, 50);
      expect(g.max, 70);
      expect(g.bandStart, closeTo(0.2, 1e-9));
      expect(g.bandEnd, closeTo(0.55, 1e-9));
      expect(g.dot, closeTo(0.4, 1e-9));
    });

    test('the track grows to include a value outside the observed range', () {
      final g = RangeGeometry(
        value: 80,
        low: 54,
        high: 61,
        observedMin: 50,
        observedMax: 70,
      );
      expect(g.max, 80);
      expect(g.dot, 1);
    });

    test('no observed range pads around the band (steps)', () {
      final g = RangeGeometry(value: 8000, low: 6000, high: 10000);
      expect(g.min, 4000);
      expect(g.max, 12000);
      expect(g.dot, closeTo(0.5, 1e-9));
    });

    test('a flat range does not divide by zero', () {
      final g = RangeGeometry(value: 5, observedMin: 5, observedMax: 5);
      expect(g.dot, closeTo(0.5, 1e-9));
      expect(g.bandStart, isNull);
    });

    test('no value draws no dot', () {
      expect(RangeGeometry(low: 1, high: 2).dot, isNull);
      expect(RangeGeometry().dot, isNull);
    });
  });

  group('parsing', () {
    test('timestamps keep the wall clock of their offset', () {
      final s = Stamp.parse('2026-12-14T06:41:00+05:30');
      expect(s.wall, DateTime(2026, 12, 14, 6, 41));
      expect(s.instant, DateTime.utc(2026, 12, 14, 1, 11));
      expect(Stamp.parse('2026-12-14T06:41:00Z').wall.hour, 6);
    });

    test('dates round-trip', () {
      expect(formatDate(parseDate('2026-01-05')), '2026-01-05');
    });

    test('a connection warns 24 h before the refresh token expires', () {
      Connection c(String? exp) => Connection.fromJson({
        'status': 'connected',
        'connected_at': null,
        'last_sync_at': null,
        'last_sync_error': null,
        'syncing': false,
        'backfill_complete': true,
        'missing_scopes': <String>[],
        'refresh_token_expires_at': exp,
      });
      final now = DateTime.utc(2026, 12, 14, 10);
      expect(c('2026-12-15T09:00:00Z').expiresSoon(now), isTrue);
      expect(c('2026-12-16T09:00:00Z').expiresSoon(now), isFalse);
      expect(c(null).expiresSoon(now), isFalse);
    });

    test('OAuth callbacks', () {
      final ok = OAuthCallback.parse('basal://oauth?status=pending&ticket=t-9');
      expect(ok.ticket, 't-9');
      final denied = OAuthCallback.parse(
        'basal://oauth?status=error&reason=denied',
      );
      expect(denied.ticket, isNull);
      expect(denied.reason, 'denied');
      expect(
        connectFailureMessage('weird'),
        "That didn't go through. Try again.",
      );
      // A callback that claims success without a ticket links nothing.
      expect(
        OAuthCallback.parse('basal://oauth?status=connected&ticket=x').ticket,
        isNull,
      );
    });

    test('unknown vitals are skipped, unknown series metrics fall back', () {
      final json = {
        'date': '2026-12-14',
        'sleep_score': {
          'value': null,
          'label': null,
          'headline': '',
          'unavailable_reason': 'no_sleep',
          'average': null,
          'components': <Object>[],
        },
        'last_sleep': null,
        'steps': {
          'count': null,
          'goal': 8000,
          'distance_m': null,
          'typical': null,
          'observed': null,
          'verdict': 'no_data',
          'baseline_days': 0,
        },
        'vitals': [
          {
            'metric': 'resting_hr',
            'value': 58,
            'unit': 'bpm',
            'typical': null,
            'observed': null,
            'verdict': 'no_baseline',
            'baseline_days': 3,
          },
          {
            'metric': 'core_temp',
            'value': 37,
            'unit': '°C',
            'typical': null,
            'observed': null,
            'verdict': 'no_baseline',
            'baseline_days': 3,
          },
        ],
        'last_sync_at': null,
      };
      json['recovery_score'] = json['sleep_score']!;
      final t = Today.fromJson(json);
      expect(t.vitals.single.metric, VitalMetric.restingHr);
      final s = Series.fromJson({
        'metric': 'vo2_max',
        'unit': 'score',
        'from': '2026-12-14',
        'to': '2026-12-14',
        'average': null,
        'points': <Object>[],
      }, requested: SeriesMetric.hrv);
      expect(s.metric, SeriesMetric.hrv);
    });

    test('server URLs', () {
      expect(
        normalizeServerUrl(' basal.example.com/ '),
        'https://basal.example.com',
      );
      expect(
        normalizeServerUrl('http://10.0.2.2:3310'),
        'http://10.0.2.2:3310',
      );
      expect(serverHost('https://basal.sabyabhoi.com'), 'basal.sabyabhoi.com');
      expect(serverHost('http://10.0.2.2:3310'), '10.0.2.2:3310');
    });

    test('release builds only sign in over https (or to this device)', () {
      bool release(String url) => isAllowedServer(url, debug: false);
      expect(release('https://basal.example.com'), isTrue);
      expect(release('http://basal.example.com'), isFalse);
      expect(release('http://192.168.1.5:3310'), isFalse);
      expect(release('http://nas.local'), isFalse);
      expect(release('http://localhost:3310'), isTrue);
      expect(release('http://127.0.0.1:3310'), isTrue);
      expect(release('http://[::1]:3310'), isTrue);
      expect(release('ftp://basal.example.com'), isFalse);
      // Debug builds may use a LAN dev server.
      expect(isAllowedServer('http://192.168.1.5:3310', debug: true), isTrue);
    });

    test('trend periods end on the anchor day', () {
      final to = DateTime(2026, 12, 14);
      expect(Period.week.from(to), DateTime(2026, 12, 8));
      expect(Period.month.from(to), DateTime(2026, 11, 15));
      expect(Period.quarter.from(to), DateTime(2026, 9, 16));
      expect(Period.half.from(to), DateTime(2026, 6, 18));
    });
  });

  group('copy', () {
    VitalReading r(VitalMetric m, Verdict v) => VitalReading(
      metric: m,
      value: v == Verdict.noData ? null : 1,
      unit: '',
      typical: null,
      observed: null,
      verdict: v,
      baselineDays: 30,
    );

    test('vitals summary', () {
      final within = [for (final m in VitalMetric.values) r(m, Verdict.within)];
      expect(
        vitalsSummary(within, 'today'),
        'All five vitals are within your usual.',
      );
      final oneLow = [
        for (final m in VitalMetric.values)
          r(m, m == VitalMetric.hrv ? Verdict.below : Verdict.within),
      ];
      expect(
        vitalsSummary(oneLow, 'today'),
        'HRV is below your usual. The others are within it.',
      );
      final none = [for (final m in VitalMetric.values) r(m, Verdict.noData)];
      expect(vitalsSummary(none, 'Dec 13'), 'No vitals recorded for Dec 13.');
    });

    test('scope lists read naturally', () {
      expect(scopeList(['sleep']), 'sleep');
      expect(scopeList(['activity', 'sleep']), 'activity and sleep');
      expect(
        scopeList(['activity', 'health_metrics', 'sleep']),
        'activity, health metrics and sleep',
      );
    });

    test('no copy uses an em dash or an exclamation mark', () {
      final strings = [
        for (final m in VitalMetric.values) vitalAbout(m),
        for (final r in [
          'denied',
          'account_not_linked',
          'missing_scopes',
          null,
        ])
          connectFailureMessage(r),
      ];
      for (final s in strings) {
        expect(s, isNot(contains('\u2014')));
        expect(s, isNot(contains('!')));
      }
    });
  });
}
