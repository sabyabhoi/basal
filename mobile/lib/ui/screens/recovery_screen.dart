import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/format.dart';
import '../../state/resource.dart';
import '../../state/trend_controller.dart';
import '../components/insight_block.dart';
import '../components/layout.dart';
import '../components/skeleton.dart';
import '../components/status.dart';
import '../theme/theme.dart';
import 'shared.dart';
import 'signed_in.dart';
import 'today_screen.dart';
import 'trend_section.dart';

/// Recovery detail (pushed): the one centred hero ring on the sky wash, the insight with its
/// components open, the recovery trend, and the HRV and resting HR inputs.
class RecoveryScreen extends StatefulWidget {
  const RecoveryScreen({super.key, required this.services});

  final Services services;

  @override
  State<RecoveryScreen> createState() => _RecoveryScreenState();
}

class _RecoveryScreenState extends State<RecoveryScreen> {
  Services get s => widget.services;
  late final DateTime _day = s.day.day;
  late final Resource<Today> _today = Resource(
    () => s.repo.today(_day),
    now: s.now,
  );
  late final TrendController _trend = TrendController(
    s.repo,
    metric: SeriesMetric.recoveryScore,
    anchor: _day,
    now: s.now,
  );

  @override
  void initState() {
    super.initState();
    _today.load();
    _trend.load();
  }

  @override
  void dispose() {
    _today.dispose();
    _trend.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final top = MediaQuery.paddingOf(context).top;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('Recovery'),
      ),
      body: ListenableBuilder(
        listenable: _today,
        builder: (context, _) {
          final t = _today.data;
          return ListView(
            padding: EdgeInsets.zero,
            children: [
              SkyWash(
                topInset: top,
                child: Padding(
                  padding: EdgeInsets.only(
                    top: top + kToolbarHeight + Space.s8,
                    bottom: Space.s48,
                  ),
                  child: ContentColumn(
                    children: [
                      if (t == null)
                        _today.error != null
                            ? LoadFailed(onRetry: _today.load)
                            : const SkeletonPulse(
                                child: Center(
                                  child: SkeletonBox(
                                    width: 200,
                                    height: 200,
                                    radius: 100,
                                  ),
                                ),
                              )
                      else ...[
                        Column(
                          children: [
                            scoreRing(
                              name: 'Recovery',
                              score: t.recoveryScore,
                              color: c.recovery,
                              hero: true,
                              onWash: true,
                            ),
                            const SizedBox(height: Space.s8),
                            Text(
                              formatDayLabel(t.date, s.day.today),
                              style: BasalType.caption.copyWith(
                                color: c.textMuted,
                              ),
                            ),
                          ],
                        ),
                        InsightBlock(
                          title: t.recoveryScore.label,
                          sentence: t.recoveryScore.headline,
                          components: t.recoveryScore.components,
                          initiallyExpanded: true,
                        ),
                      ],
                      Section(
                        title: 'Recovery trend',
                        child: TrendSection(
                          controller: _trend,
                          color: c.recovery,
                          today: s.day.today,
                        ),
                      ),
                      if (t != null)
                        Section(
                          title: 'Inputs',
                          child: PanelRows(
                            indent: Space.s16,
                            children: [
                              for (final m in const [
                                VitalMetric.hrv,
                                VitalMetric.restingHr,
                              ])
                                if (t.vital(m) case final r?)
                                  VitalRow(services: s, reading: r),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
