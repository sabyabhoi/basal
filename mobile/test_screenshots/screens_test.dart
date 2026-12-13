// Screenshots of every screen, light and dark, for visual review without an emulator.
// Run with `make screenshots` (or `flutter test test_screenshots` from mobile/). Writes
// ../docs/screenshots/<theme>-<screen>.png at 390x844 logical, 3x.
//
// It pumps the real `App` against the FakeServer seeded with a realistic day, and loads the
// real fonts (Instrument Sans, Phosphor, Material icons) so text is not drawn as test boxes.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:basal/api/models.dart';
import 'package:basal/format/format.dart';
import 'package:basal/ui/app.dart';
import 'package:basal/ui/components/hypnogram.dart';
import 'package:basal/ui/components/layout.dart';
import 'package:basal/ui/components/mini_charts.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/fake_server.dart';

/// 15:20 on Dec 14, 2026. UTC, so the fake's `+00:00` timestamps read as wall time.
final _now = DateTime.utc(2026, 12, 14, 15, 20);
const _day = '2026-12-14';
const _server = 'https://basal.sabyabhoi.com';
const _out = '../docs/screenshots';

/// Loads every font in the asset bundle's FontManifest under its real family name.
Future<void> _loadFonts() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final entry in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(entry['family'] as String);
    for (final font in (entry['fonts'] as List).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}

// ---- Realistic data ------------------------------------------------------------------------

int _dayIndex(DateTime d) => d.difference(DateTime(2026)).inDays;

/// (typical centre, spread) per metric.
const _metric = {
  'resting_hr': (58.0, 2.4),
  'hrv': (63.0, 6.0),
  'spo2': (96.3, 0.6),
  'breathing_rate': (14.2, 0.4),
  'skin_temp': (0.0, 0.25),
  'steps': (8300.0, 2300.0),
  'distance': (6000.0, 1600.0),
  'sleep_duration': (425.0, 32.0),
  'sleep_score': (78.0, 7.0),
  'recovery_score': (66.0, 9.0),
};

/// The selected day's values match Today; other days wobble around the baseline, with a few
/// missing days so gaps show.
const _todayValues = {
  'resting_hr': 58.0,
  'hrv': 72.0,
  'spo2': 96.4,
  'breathing_rate': 14.2,
  'skin_temp': 0.4,
  'steps': 8412.0,
  'distance': 6120.0,
  'sleep_duration': 420.0,
  'sleep_score': 81.0,
  'recovery_score': 72.0,
};

double? _seriesValue(String metric, DateTime d) {
  if (formatDate(d) == _day) return _todayValues[metric];
  final i = _dayIndex(d);
  if (i % 17 == 5) return null;
  final (base, amp) = _metric[metric]!;
  // A different phase per metric, so the sparklines don't all share one shape.
  final phase = _metric.keys.toList().indexOf(metric) * 1.7;
  final wave =
      math.sin(i * 0.9 + phase) * 0.7 + math.sin(i * 2.3 + 1 + phase) * 0.5;
  final v = base + amp * wave;
  return switch (metric) {
    'steps' || 'distance' || 'sleep_duration' => v.roundToDouble(),
    'sleep_score' || 'recovery_score' => v.clamp(0, 100).roundToDouble(),
    _ => v,
  };
}

(double, double) _seriesBand(String metric, DateTime d) {
  final (base, amp) = _metric[metric]!;
  final drift = math.sin(_dayIndex(d) * 0.15) * amp * 0.25;
  return (base + drift - amp * 0.8, base + drift + amp * 0.8);
}

/// A 25-segment stage night from 23:12 to 06:30.
const _plan = [
  ('light', 14),
  ('deep', 38),
  ('light', 12),
  ('rem', 9),
  ('light', 22),
  ('deep', 31),
  ('light', 8),
  ('awake', 3),
  ('light', 15),
  ('rem', 21),
  ('light', 28),
  ('deep', 18),
  ('light', 10),
  ('rem', 26),
  ('awake', 4),
  ('light', 34),
  ('deep', 9),
  ('light', 12),
  ('rem', 31),
  ('light', 25),
  ('awake', 6),
  ('light', 18),
  ('rem', 28),
  ('light', 11),
  ('awake', 5),
];

String _stamp(DateTime t) => '${t.toIso8601String().substring(0, 19)}+00:00';

void _seedSleep(FakeServer s) {
  final start = DateTime.utc(2026, 12, 13, 23, 12);
  var t = start;
  final segments = <Json>[];
  final minutes = <String, int>{};
  for (final (stage, m) in _plan) {
    final end = t.add(Duration(minutes: m));
    segments.add({'stage': stage, 'start': _stamp(t), 'end': _stamp(end)});
    minutes[stage] = (minutes[stage] ?? 0) + m;
    t = end;
  }
  final inBed = t.difference(start).inMinutes;
  final awake = minutes['awake']!;
  final asleep = inBed - awake;
  final restorative = minutes['deep']! + minutes['rem']!;
  final summary = {
    'date': _day,
    'start': _stamp(start),
    'end': _stamp(t),
    'kind': 'stages',
    'in_bed_min': inBed,
    'asleep_min': asleep,
    'awake_min': awake,
    'efficiency': asleep / inBed,
    'stages': [
      for (final st in ['awake', 'rem', 'light', 'deep'])
        {'stage': st, 'minutes': minutes[st]},
    ],
  };
  final score = FakeServer.score(
    value: 81,
    label: 'Good',
    headline:
        '${formatDuration(asleep)} asleep, ${formatDuration(restorative)} of it deep or REM.',
    average: 77,
    components: [
      FakeServer.component(
        'duration',
        'Duration',
        0.5,
        (100 * asleep / 480).round(),
        '${formatDuration(asleep)} asleep against an 8h target',
      ),
      FakeServer.component(
        'efficiency',
        'Efficiency',
        0.2,
        100,
        '${(100 * asleep / inBed).round()}% of time in bed asleep',
      ),
      FakeServer.component(
        'restoration',
        'Restoration',
        0.3,
        100,
        '${(100 * restorative / asleep).round()}% deep or REM, target 40%',
      ),
    ],
  );
  s.sleeps[_day] = {
    'date': _day,
    'session': {
      ...summary,
      'minutes_to_fall_asleep': 11,
      'processed': true,
      'segments': segments,
    },
    'score': score,
    'typical_asleep': FakeServer.typical(395, 455),
    'typical_stages': {
      'awake': FakeServer.typical(10, 30),
      'rem': FakeServer.typical(80, 120),
      'light': FakeServer.typical(190, 250),
      'deep': FakeServer.typical(70, 100),
    },
  };
  s.todays[_day]!['last_sleep'] = summary;
  s.todays[_day]!['sleep_score'] = score;
}

const _hourly = [
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  120,
  860,
  1420,
  380,
  240,
  2650,
  610,
  920,
  1212,
];

void _seedSteps(FakeServer s, {required bool buildingBaseline}) {
  final steps = FakeServer.steps(
    count: 8412,
    goal: s.stepGoal,
    distance: 6120,
    typical: buildingBaseline ? null : FakeServer.typical(6200, 9800),
    min: 2300,
    max: 15600,
    baselineDays: buildingBaseline ? 3 : null,
  );
  s.todays[_day]!['steps'] = steps;
  s.stepDays[_day] = {
    ...steps,
    'date': _day,
    'hourly': [
      for (var h = 0; h < 24; h++) h < _hourly.length ? _hourly[h] : null,
    ],
  };
}

void _seedHeartRate(FakeServer s) {
  final buckets = <Json>[];
  for (var m = 0; m <= 15 * 60 + 15; m += 5) {
    final double avg;
    if (m < 7 * 60) {
      avg = 54 + 3 * math.sin(m / 40) + (m % 90 < 10 ? 4 : 0);
    } else {
      final walk = (m >= 12 * 60 + 20 && m < 12 * 60 + 55) ? 38 : 0;
      final evening = (m >= 15 * 60) ? 24 : 0;
      avg = 70 + 8 * math.sin(m / 55) + 4 * math.sin(m / 7) + walk + evening;
    }
    final h = (m ~/ 60).toString().padLeft(2, '0');
    final mm = (m % 60).toString().padLeft(2, '0');
    buckets.add({
      'start': '${_day}T$h:$mm:00+00:00',
      'avg': double.parse(avg.toStringAsFixed(1)),
      'min': (avg - 4).round(),
      'max': (avg + 7).round(),
    });
  }
  s.heartRates[_day] = {'date': _day, 'resting_hr': 58, 'buckets': buckets};
}

FakeServer _realistic({bool buildingBaseline = false}) {
  final s = FakeServer()
    ..lastSyncAt = '2026-12-14T15:08:00+00:00'
    ..seriesValue = _seriesValue
    ..seriesBand = _seriesBand;
  s.seedToday(_day, buildingBaseline: buildingBaseline);
  _seedSleep(s);
  _seedSteps(s, buildingBaseline: buildingBaseline);
  _seedHeartRate(s);
  return s;
}

// ---- Capture --------------------------------------------------------------------------------

Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 700));
  await tester.pumpAndSettle();
}

Future<void> _shoot(
  WidgetTester tester,
  String name, {
  required bool dark,
  FakeServer? server,
  bool signedIn = true,
  double textScale = 1,
  Future<void> Function(WidgetTester tester)? go,
}) async {
  tester.view
    ..physicalSize = const Size(1170, 2532)
    ..devicePixelRatio = 3
    ..padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3)
    ..viewPadding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
  addTearDown(tester.view.reset);
  // flutter_test draws BoxShadows without blur (debugDisableShadows) for stable goldens;
  // review screenshots need the real soft shadows. Restored before the test ends.
  debugDisableShadows = false;
  if (textScale != 1) {
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }
  final s = server ?? _realistic();
  final boundary = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: App(
        key: UniqueKey(),
        client: s.client,
        tokens: MemoryTokenStore(signedIn ? FakeServer.token : null),
        prefs: MemoryPrefs({
          'server_url': _server,
          if (dark) 'theme_mode': 'dark',
        }),
        oauth: FakeOAuth(),
        defaultServerUrl: _server,
        now: () => _now,
      ),
    ),
  );
  await _settle(tester);
  if (go != null) {
    await go(tester);
    await _settle(tester);
  }
  expect(tester.takeException(), isNull);

  final file = File('$_out/${dark ? 'dark' : 'light'}-$name.png');
  await tester.runAsync(() async {
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await render.toImage(pixelRatio: 3);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    file
      ..createSync(recursive: true)
      ..writeAsBytesSync(png!.buffer.asUint8List());
  });
  debugDisableShadows = true;
  // ignore: avoid_print
  print('wrote ${file.path}');
}

Future<void> _tab(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(of: find.byType(NavigationBar), matching: find.text(label)),
  );
  await _settle(tester);
}

/// Scrolls so [finder] sits at [alignment] of the viewport (0 top, 1 bottom).
Future<void> _scrollTo(
  WidgetTester tester,
  Finder finder, {
  double alignment = 0,
}) async {
  await Scrollable.ensureVisible(
    tester.element(finder.first),
    alignment: alignment,
  );
  await _settle(tester);
}

Finder _section(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(Section));

void main() {
  setUpAll(_loadFonts);

  for (final dark in [false, true]) {
    final theme = dark ? 'dark' : 'light';
    group(theme, () {
      testWidgets(
        'sign-in',
        (t) => _shoot(t, 'sign-in', dark: dark, signedIn: false),
      );

      testWidgets(
        'connect',
        (t) => _shoot(
          t,
          'connect',
          dark: dark,
          server: _realistic()..status = 'disconnected',
        ),
      );

      testWidgets('today', (t) => _shoot(t, 'today', dark: dark));

      testWidgets(
        'today-vitals',
        (t) => _shoot(
          t,
          'today-vitals',
          dark: dark,
          go: (t) => _scrollTo(t, _section('Vitals')),
        ),
      );

      testWidgets(
        'recovery',
        (t) => _shoot(
          t,
          'recovery',
          dark: dark,
          go: (t) async {
            await t.tap(find.bySemanticsLabel('Recovery 72 of 100, Recovered'));
          },
        ),
      );

      testWidgets(
        'sleep',
        (t) => _shoot(t, 'sleep', dark: dark, go: (t) => _tab(t, 'Sleep')),
      );

      testWidgets(
        'sleep-stages',
        (t) => _shoot(
          t,
          'sleep-stages',
          dark: dark,
          go: (t) async {
            await _tab(t, 'Sleep');
            await _scrollTo(t, find.byType(StageTile), alignment: 0.05);
          },
        ),
      );

      testWidgets(
        'vitals',
        (t) => _shoot(t, 'vitals', dark: dark, go: (t) => _tab(t, 'Vitals')),
      );

      testWidgets(
        'vital-resting-hr',
        (t) => _shoot(
          t,
          'vital-resting-hr',
          dark: dark,
          go: (t) async {
            await _tab(t, 'Vitals');
            await t.tap(
              find
                  .bySemanticsLabel(RegExp(r'^Resting heart rate, 58 bpm'))
                  .first,
            );
            await _settle(t);
            await _scrollTo(t, find.byType(IntradayChart), alignment: 0.75);
          },
        ),
      );

      testWidgets(
        'steps',
        (t) => _shoot(t, 'steps', dark: dark, go: (t) => _tab(t, 'Steps')),
      );

      testWidgets(
        'settings',
        (t) => _shoot(
          t,
          'settings',
          dark: dark,
          go: (t) async {
            await t.tap(find.bySemanticsLabel('Settings'));
          },
        ),
      );

      testWidgets(
        'today-building-baseline',
        (t) => _shoot(
          t,
          'today-building-baseline',
          dark: dark,
          server: _realistic(buildingBaseline: true),
        ),
      );

      testWidgets(
        'today-needs-reauth',
        (t) => _shoot(
          t,
          'today-needs-reauth',
          dark: dark,
          server: _realistic()..status = 'needs_reauth',
        ),
      );
    });
  }

  testWidgets(
    'today at 200% text',
    (t) => _shoot(t, 'today-text-200', dark: false, textScale: 2),
  );
}
