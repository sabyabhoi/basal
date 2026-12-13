import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/copy.dart';
import '../theme/theme.dart';
import 'layout.dart';

/// Icon (metric colour) · label · value + unit · RangeBar beneath the label · chevron. Out of
/// range adds the verdict in `label` weight 600 by the value. Min height 64; the whole row is
/// the tap target. Values wrap at large text sizes; only the label ellipsizes.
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
    this.verdictDetail,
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

  /// Appended to a "Learning your usual" verdict, e.g. "3 of 7 days".
  final String? verdictDetail;
  final Widget? rangeBar;

  /// Extra content under the RangeBar (a sparkline, a distance caption).
  final Widget? below;
  final VoidCallback? onTap;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final v = value;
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
            child: Row(
              children: [
                Icon(icon, size: 20, color: color),
                const SizedBox(width: Space.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: BasalType.label.copyWith(
                                color: c.textMuted,
                              ),
                            ),
                          ),
                          const SizedBox(width: Space.s8),
                          Flexible(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                if (v == null)
                                  Text(
                                    'No reading',
                                    textAlign: TextAlign.end,
                                    style: BasalType.body.copyWith(
                                      color: c.textMuted,
                                    ),
                                  )
                                else
                                  ValueUnit(value: v, unit: unit),
                                if (v != null)
                                  VerdictTag(
                                    verdict: verdict,
                                    detail: verdictDetail,
                                  ),
                              ],
                            ),
                          ),
                        ],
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
                if (onTap != null) ...[
                  const SizedBox(width: Space.s8),
                  Icon(Ph.caretRight, size: 20, color: c.textFaint),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The verdict as text. Out of range: an `attention` dot and ▲/▼ glyph with "Above usual" in
/// `label` weight 600. No baseline: "Learning your usual" in `textMuted`. Within: nothing.
class VerdictTag extends StatelessWidget {
  const VerdictTag({super.key, required this.verdict, this.detail});

  final Verdict verdict;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = verdictText(verdict);
    if (text == null || verdict == Verdict.within) {
      return const SizedBox.shrink();
    }
    if (verdict == Verdict.noBaseline) {
      final d = detail;
      return Text(
        d == null ? text : '$text · $d',
        textAlign: TextAlign.end,
        style: BasalType.label.copyWith(color: c.textMuted),
      );
    }
    return Text.rich(
      TextSpan(
        children: [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Container(
              width: 6,
              height: 6,
              margin: const EdgeInsetsDirectional.only(end: Space.s4),
              decoration: BoxDecoration(
                color: c.attention,
                shape: BoxShape.circle,
              ),
            ),
          ),
          TextSpan(
            text: verdict == Verdict.above ? '▲ ' : '▼ ',
            style: BasalType.caption.copyWith(color: c.attention),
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
