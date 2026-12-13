import 'package:material_ui/material_ui.dart';

import '../../format/format.dart';
import '../../state/selected_day.dart';
import '../theme/theme.dart';
import 'buttons.dart';

/// `‹  Today, Dec 14 ▾  ›`. The chevrons are 44px pill buttons, the centre opens a date picker,
/// and the forward chevron is disabled on today. Changes the shared [SelectedDay].
class DayPager extends StatelessWidget {
  const DayPager({super.key, required this.day});

  final SelectedDay day;

  /// How far back the picker goes (the backfill is 90 days; older data may exist).
  static const pickerYears = 2;

  Future<void> _pick(BuildContext context) async {
    final today = day.today;
    final picked = await showDatePicker(
      context: context,
      initialDate: day.day,
      firstDate: DateTime(today.year - pickerYears, today.month, today.day),
      lastDate: today,
      helpText: 'Choose a day',
    );
    if (picked != null) day.select(picked);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListenableBuilder(
      listenable: day,
      builder: (context, _) {
        final label = formatPagerLabel(day.day, day.today);
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            RoundIconButton(
              icon: Ph.caretLeft,
              semanticLabel: 'Previous day',
              onPressed: day.previous,
            ),
            Flexible(
              child: Semantics(
                button: true,
                label: '$label, choose a day',
                onTap: () => _pick(context),
                excludeSemantics: true,
                child: InkWell(
                  customBorder: Radii.pill,
                  onTap: () => _pick(context),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: Space.touch),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Space.s8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: BasalType.label.copyWith(color: c.text),
                            ),
                          ),
                          const SizedBox(width: Space.s4),
                          Icon(Ph.caretDown, size: 16, color: c.textMuted),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            RoundIconButton(
              icon: Ph.caretRight,
              semanticLabel: 'Next day',
              onPressed: day.isToday ? null : day.next,
            ),
          ],
        );
      },
    );
  }
}
