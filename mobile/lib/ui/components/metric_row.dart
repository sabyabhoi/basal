import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/copy.dart';
import '../theme/theme.dart';

/// Icon (metric colour) | label with the RangeBar under it (the text column) | value + unit
/// right-aligned against the chevron, with the verdict right-aligned under the value. Units sit
/// in a fixed-width slot so values line up down a list. Min height 64; the whole row is the tap
/// target. At large text sizes the value wraps; only the label ellipsizes.
class MetricRow extends StatelessWidget {
  const MetricRow({
    super.key,
    required this.icon,
    required this.color,
    required this.label,
    required this.semanticLabel,
    this.value,
    this.unit,
    this.verdict = Verdict.within,
    this.baselineDays,
    this.rangeBar,
    this.below,
    this.onTap,
  });

  final IconData icon;
  final Color color;
  final String label;

  /// Formatted value, or null for "No reading".
  final String? value;
  final String? unit;
  final Verdict verdict;

  /// For "Learning your usual · 3 of 7 days".
  final int? baselineDays;
  final Widget? rangeBar;

  /// Extra content under the RangeBar (a sparkline, a distance caption).
  final Widget? below;
  final VoidCallback? onTap;
  final String semanticLabel;

  static double _measure(BuildContext context, String s, TextStyle style) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return tp.width.ceilToDouble() + 1;
  }

  /// The widest unit (`br/min`), so every unit slot has the same width.
  static double unitSlot(BuildContext context) =>
      _measure(context, 'br/min', BasalType.caption);

  /// Room for a vital value (`+88.8`) and its unit slot. Every row in a list reserves at
  /// least this much, so values and RangeBars line up from row to row.
  static double valueSlot(BuildContext context) =>
      _measure(context, '+88.8', BasalType.value) +
      Space.s4 +
      unitSlot(context);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final v = value;
    final large = context.largeText;
    final Widget valueBlock = v == null
        ? Text(
            'No reading',
            textAlign: TextAlign.end,
            style: BasalType.body.copyWith(color: c.textMuted),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _ValueWithUnit(value: v, unit: unit, wrap: large),
              // Short out-of-range verdicts sit under the value; the long "Learning your
              // usual" line goes in the text column so it never widens the value column.
              if (verdict.outOfRange) VerdictTag(verdict: verdict),
            ],
          );
    final learning = v != null && verdict == Verdict.noBaseline;
    return Semantics(
      button: onTap != null,
      label: semanticLabel,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Space.s16,
              vertical: Space.s12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: Space.s4),
                      child: Icon(icon, size: 20, color: color),
                    ),
                    const SizedBox(width: Space.s12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: Space.s4),
                            child: Text(
                              label,
                              maxLines: large ? 2 : 1,
                              overflow: TextOverflow.ellipsis,
                              style: BasalType.label.copyWith(
                                color: c.textMuted,
                              ),
                            ),
                          ),
                          if (rangeBar != null) ...[
                            const SizedBox(height: Space.s8),
                            rangeBar!,
                          ],
                          if (below != null) ...[
                            const SizedBox(height: Space.s8),
                            below!,
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: Space.s12),
                    // Normal text: the value keeps its natural width, hard against the chevron,
                    // so values line up down a list. Large text: it shares the row and wraps.
                    if (large)
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.topEnd,
                          child: valueBlock,
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          minWidth: (unit ?? '').isEmpty
                              ? 0
                              : MetricRow.valueSlot(context),
                        ),
                        child: Align(
                          alignment: AlignmentDirectional.topEnd,
                          widthFactor: 1,
                          child: valueBlock,
                        ),
                      ),
                    if (onTap != null) ...[
                      const SizedBox(width: Space.s8),
                      Padding(
                        padding: const EdgeInsets.only(top: Space.s4),
                        child: Icon(
                          Ph.caretRight,
                          size: 20,
                          color: c.textFaint,
                        ),
                      ),
                    ],
                  ],
                ),
                // The long "Learning your usual" line runs under the whole row, from the label's
                // start edge, so it neither wraps early nor widens the value column.
                if (learning)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 20 + Space.s12,
                      top: Space.s4,
                    ),
                    child: VerdictTag(
                      verdict: verdict,
                      baselineDays: baselineDays,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `58` in `value` then the unit in `caption`, baseline-aligned, the unit in a fixed slot.
class _ValueWithUnit extends StatelessWidget {
  const _ValueWithUnit({required this.value, this.unit, required this.wrap});

  final String value;
  final String? unit;

  /// Large text: let the unit wrap under the value instead of holding a fixed slot.
  final bool wrap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final valueText = Text(
      value,
      textAlign: TextAlign.end,
      style: BasalType.value.copyWith(color: c.text),
    );
    final u = unit;
    if (u == null || u.isEmpty) return valueText;
    final unitText = Text(
      u,
      maxLines: 1,
      softWrap: false,
      style: BasalType.caption.copyWith(color: c.textMuted),
    );
    if (wrap) {
      return Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.end,
        spacing: Space.s4,
        children: [valueText, unitText],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        valueText,
        const SizedBox(width: Space.s4),
        SizedBox(width: MetricRow.unitSlot(context), child: unitText),
      ],
    );
  }
}

/// The verdict as text. Out of range: a filled caret (▲/▼) in `attention` and "Above usual"
/// in `label` weight 600. No baseline: "Learning your usual · 3 of 7 days" in `textMuted`.
/// Within range: nothing (calm).
class VerdictTag extends StatelessWidget {
  const VerdictTag({super.key, required this.verdict, this.baselineDays});

  final Verdict verdict;
  final int? baselineDays;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = verdictText(verdict);
    if (text == null || verdict == Verdict.within) {
      return const SizedBox.shrink();
    }
    if (verdict == Verdict.noBaseline) {
      return Text(
        learningText(baselineDays),
        textAlign: TextAlign.start,
        style: BasalType.label.copyWith(color: c.textMuted),
      );
    }
    final size = MediaQuery.textScalerOf(context)
        .scale(BasalType.labelStrong.fontSize!);
    return Text.rich(
      TextSpan(
        children: [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: Space.s4),
              child: Icon(
                verdict == Verdict.above ? PhFill.caretUp : PhFill.caretDown,
                size: size,
                color: c.attention,
              ),
            ),
          ),
          TextSpan(
            text: text,
            style: BasalType.labelStrong.copyWith(color: c.text),
          ),
        ],
      ),
      textAlign: TextAlign.end,
    );
  }
}
