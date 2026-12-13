// Sleep, Vitals (and Vital detail) and Steps tabs.
import 'package:basal/api/models.dart';
import 'package:basal/ui/components/hourly_bars.dart';
import 'package:basal/ui/components/hypnogram.dart';
import 'package:basal/ui/components/trend_chart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_server.dart';
import 'support/harness.dart';

void main() {
  group('Sleep tab', () {
    testWidgets('hypnogram, four stage tiles, and highlight from a tile', (
      tester,
    ) async {
      final server = FakeServer()
        ..seedToday(today)
        ..seedSleep(today);
      await pumpApp(tester, server);
      await openTab(tester, 'Sleep');

      expect(find.byType(Hypnogram), findsOne);
      expect(find.text('81'), findsOne);
      expect(find.text('7h 12m asleep, 3h 12m of it deep or REM.'), findsOne);
      for (final (stage, duration) in [
        ('Awake', '18m'),
        ('REM', '1h 35m'),
        ('Light', '4h 0m'),
        ('Deep', '1h 37m'),
      ]) {
        expect(
          find.bySemanticsLabel(RegExp('^$stage $duration, ')),
          findsOne,
          reason: stage,
        );
      }
      expect(find.text('7h 12m'), findsOne); // time asleep in Details

      await tapVisible(tester, find.bySemanticsLabel(RegExp('^REM 1h 35m')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Hypnogram>(find.byType(Hypnogram)).highlight,
        SleepStage.rem,
      );
    });

    testWidgets('classic sleeps show Awake, Restless and Asleep', (
      tester,
    ) async {
      final server = FakeServer()
        ..seedToday(today, classic: true)
        ..seedSleep(today, classic: true);
      await pumpApp(tester, server);
      await openTab(tester, 'Sleep');

      expect(find.bySemanticsLabel(RegExp('^Restless 32m')), findsOne);
      expect(find.bySemanticsLabel(RegExp(r'^Asleep 6h 40m')), findsOne);
      expect(find.bySemanticsLabel(RegExp('^REM ')), findsNothing);
      expect(find.text('7h 12m asleep, 96% of your time in bed.'), findsOne);
    });

    testWidgets('processed=false explains, and totals still show', (
      tester,
    ) async {
      final server = FakeServer()
        ..seedToday(today)
        ..seedSleep(today, processed: false);
      await pumpApp(tester, server);
      await openTab(tester, 'Sleep');

      expect(
        find.text(
          'Google is still working out your sleep stages. Check back soon.',
        ),
        findsOne,
      );
      expect(find.byType(Hypnogram), findsNothing);
      expect(find.text('7h 12m'), findsOne);
    });

    testWidgets('no sleep: empty frame, and the trend still shows', (
      tester,
    ) async {
      await pumpApp(tester, FakeServer()..seedToday(today));
      await openTab(tester, 'Sleep');

      expect(
        find.text('No sleep recorded for the night ending Dec 14.'),
        findsOne,
      );
      expect(find.byType(TrendChart), findsOne);
    });

    testWidgets('the trend toggles between duration and score', (tester) async {
      final server = FakeServer()..seedSleep(today);
      await pumpApp(tester, server);
      await openTab(tester, 'Sleep');
      expect(server.queries('/api/series/sleep_duration'), hasLength(1));

      await tapVisible(tester, find.text('Score'));
      await tester.pumpAndSettle();

      expect(server.queries('/api/series/sleep_score').single, {
        'from': '2026-11-15',
        'to': today,
      });
    });
  });

  group('Vitals', () {
    testWidgets('summary sentence and five rows with sparklines', (
      tester,
    ) async {
      final server = FakeServer()..seedToday(today);
      await pumpApp(tester, server);
      await openTab(tester, 'Vitals');

      expect(
        find.text('HRV is above your usual. The others are within it.'),
        findsOne,
      );
      final sparks = server.queries('/api/series/hrv');
      expect(sparks.first, {'from': '2026-12-01', 'to': today});
    });

    testWidgets('vital detail: period switch asks for the right from/to', (
      tester,
    ) async {
      final server = FakeServer()..seedToday(today);
      await pumpApp(tester, server);

      await tapVisible(
        tester,
        find.bySemanticsLabel(RegExp(r'^HRV, 72 ms')).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Your usual: 58 to 68 ms'), findsOne);
      expect(find.text('About this'), findsOne);
      List<Map<String, String>> trend() => [
        for (final q in server.queries('/api/series/hrv'))
          if (q['from'] != '2026-12-01') q,
      ];
      expect(trend().last, {'from': '2026-11-15', 'to': today});

      await tester.tap(find.text('1W'));
      await tester.pumpAndSettle();
      expect(trend().last, {'from': '2026-12-08', 'to': today});

      await tester.tap(find.text('3M'));
      await tester.pumpAndSettle();
      expect(trend().last, {'from': '2026-09-16', 'to': today});

      await tester.tap(find.text('6M'));
      await tester.pumpAndSettle();
      expect(trend().last, {'from': '2026-06-18', 'to': today});
      expect(server.queries('/api/heart-rate'), isEmpty);
    });

    testWidgets('resting HR detail shows the day\'s intraday heart rate', (
      tester,
    ) async {
      final server = FakeServer()
        ..seedToday(today)
        ..seedHeartRate(today);
      await pumpApp(tester, server);

      await tapVisible(
        tester,
        find.bySemanticsLabel(RegExp(r'^Resting heart rate, 58 bpm')).first,
      );
      await tester.pumpAndSettle();

      expect(server.queries('/api/heart-rate').single, {'date': today});
      expect(
        find.bySemanticsLabel(
          RegExp(r'^Heart rate through the day, 55 to 80 bpm, resting 58'),
        ),
        findsOne,
      );
    });

    testWidgets('selecting a chart point updates the header', (tester) async {
      final server = FakeServer()
        ..seedToday(today)
        ..seriesValue = (m, d) => d.day == 14 ? 80 : 60;
      await pumpApp(tester, server);
      await tapVisible(
        tester,
        find.bySemanticsLabel(RegExp(r'^HRV, 72 ms')).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('1W'));
      await tester.pumpAndSettle();

      final paint = find.descendant(
        of: find.byType(TrendChart),
        matching: find.byType(CustomPaint),
      );
      await tester.ensureVisible(paint);
      final box = tester.getRect(paint);
      final plot =
          (tester.widget<CustomPaint>(paint).painter! as TrendChartPainter)
              .plotRect(box.size);
      // The last point (today) sits at the right edge of the plot.
      await tester.tapAt(
        box.topLeft + Offset(plot.right - 1, plot.bottom - 20),
      );
      await tester.pumpAndSettle();

      expect(find.text('80 ms'), findsOne);
      expect(find.textContaining('80 ms · Today'), findsOne);
    });
  });

  group('Steps tab', () {
    testWidgets('count, goal, hourly bars with now marker, goal line', (
      tester,
    ) async {
      final server = FakeServer()
        ..seedToday(today)
        ..seedSteps(today);
      await pumpApp(tester, server);
      await openTab(tester, 'Steps');

      expect(find.text('8,412'), findsOne);
      expect(find.text('of 8,000'), findsOne);
      expect(find.text('6.1 km'), findsOne);
      expect(tester.widget<HourlyBars>(find.byType(HourlyBars)).nowHour, 10);
      final painter =
          tester
                  .widget<CustomPaint>(
                    find.descendant(
                      of: find.byType(TrendChart),
                      matching: find.byType(CustomPaint),
                    ),
                  )
                  .painter!
              as TrendChartPainter;
      expect(painter.goal, 8000);
    });
  });
}
