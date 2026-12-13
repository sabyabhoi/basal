import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

/// A `sunken` pill track holding options (`1W 1M 3M 6M`, System/Light/Dark). The `surface`
/// thumb slides to the selection in 200 ms (at once under reduced motion).
class SegmentedPill<T> extends StatelessWidget {
  const SegmentedPill({
    super.key,
    required this.options,
    required this.labelOf,
    required this.selected,
    required this.onChanged,
    this.semanticLabel,
  });

  final List<T> options;
  final String Function(T) labelOf;
  final T selected;
  final ValueChanged<T> onChanged;

  /// What the control picks ("Trend period").
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final index = options.indexOf(selected);
    final n = options.length;
    return Semantics(
      label: semanticLabel,
      container: true,
      child: DecoratedBox(
        decoration: ShapeDecoration(color: c.sunken, shape: Radii.pill),
        child: Stack(
          children: [
            Positioned.fill(
              child: AnimatedAlign(
                duration: context.motion(Motion.state),
                curve: Motion.curve,
                alignment: Alignment(n <= 1 ? 0 : -1 + 2 * index / (n - 1), 0),
                child: FractionallySizedBox(
                  widthFactor: 1 / n,
                  heightFactor: 1,
                  // Only the thumb is inset; each segment's tap target is the full 44px.
                  child: Padding(
                    padding: const EdgeInsets.all(Space.s4),
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: c.surface,
                        shape: Radii.pill,
                        shadows: c.thumbShadow,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Row(
              children: [
                for (final o in options)
                  Expanded(
                    child: Semantics(
                      button: true,
                      selected: o == selected,
                      label: labelOf(o),
                      onTap: () => onChanged(o),
                      excludeSemantics: true,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onChanged(o),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: Space.touch,
                          ),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: Space.s8,
                                vertical: Space.s4,
                              ),
                              child: Text(
                                labelOf(o),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: BasalType.label.copyWith(
                                  color: o == selected ? c.text : c.textMuted,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
