import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/copy.dart';
import '../../format/format.dart';
import '../../state/resource.dart';
import '../components/layout.dart';
import '../components/mini_charts.dart';
import '../components/skeleton.dart';
import '../components/status.dart';
import '../theme/theme.dart';
import 'home_shell.dart';
import 'shared.dart';
import 'signed_in.dart';

/// The Vitals tab: a summary sentence and the five vitals, each with a 14-day sparkline.
class VitalsScreen extends StatefulWidget {
  const VitalsScreen({super.key, required this.services, this.active = true});

  final Services services;

  /// The tab is on screen (hidden tabs load when shown).
  final bool active;

  @override
  State<VitalsScreen> createState() => _VitalsScreenState();
}

class _VitalsScreenState extends State<VitalsScreen>
    with FollowsDayAndSync<VitalsScreen> {
  @override
  Services get services => widget.services;

  @override
  bool get isActive => widget.active;

  static const sparkDays = 14;

  late final Resource<Today> _today = Resource(
    () => services.repo.today(services.day.day),
    now: services.now,
  );
  late final Resource<Map<VitalMetric, Series>> _sparks = Resource(
    _loadSparks,
    now: services.now,
  );

  Future<Map<VitalMetric, Series>> _loadSparks() async {
    final to = services.day.day;
    final from = DateTime(to.year, to.month, to.day - sparkDays + 1);
    final all = await Future.wait([
      for (final m in VitalMetric.values)
        services.repo.series(m.series, from, to),
    ]);
    return {
      for (var i = 0; i < VitalMetric.values.length; i++)
        VitalMetric.values[i]: all[i],
    };
  }

  @override
  void initState() {
    super.initState();
    followDayAndSync();
  }

  @override
  void didUpdateWidget(VitalsScreen old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) activeChanged();
  }

  @override
  void initialLoad() {
    _today.load();
    _sparks.load();
  }

  @override
  void onDayChanged() {
    _today.load(clear: true);
    _sparks.load(clear: true);
  }

  @override
  void onSynced() {
    _today.load();
    _sparks.load();
  }

  @override
  void dispose() {
    unfollowDayAndSync();
    _today.dispose();
    _sparks.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = services;
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([_today, _sparks]),
        builder: (context, _) {
          final t = _today.data;
          final sparks = _sparks.data;
          final dayPhrase = s.day.isToday
              ? 'today'
              : formatShortDate(s.day.day);
          return TabBody(
            services: s,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'Vitals',
                  style: BasalType.headline.copyWith(color: c.text),
                ),
              ),
              Text(
                formatPagerLabel(s.day.day, s.day.today),
                style: BasalType.caption.copyWith(color: c.textMuted),
              ),
              const SizedBox(height: Space.s16),
              if (t == null)
                _today.error != null
                    ? LoadFailed(onRetry: _today.load)
                    : const SkeletonPulse(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SkeletonBox(height: 44),
                            sectionGap,
                            SkeletonBox(height: 420, radius: Radii.surface),
                          ],
                        ),
                      )
              else ...[
                Prose(
                  vitalsSummary(t.vitals, dayPhrase),
                  style: BasalType.bodyLarge.copyWith(color: c.text),
                ),
                const SizedBox(height: Space.s24),
                PanelRows(
                  indent: Space.s16,
                  children: [
                    for (final v in t.vitals)
                      VitalRow(
                        services: s,
                        reading: v,
                        below: sparks?[v.metric] == null
                            ? null
                            : Sparkline(
                                points: sparks![v.metric]!.points,
                                color: c.vitals,
                              ),
                      ),
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
