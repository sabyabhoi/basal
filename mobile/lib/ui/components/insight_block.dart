import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../theme/theme.dart';
import 'layout.dart';

/// The verdict in `title`, a server-built sentence in `bodyLarge`, and the inline "How this is
/// calculated" disclosure with the score's components (no modal).
class InsightBlock extends StatelessWidget {
  const InsightBlock({
    super.key,
    required this.title,
    required this.sentence,
    required this.components,
    this.initiallyExpanded = false,
  });

  final String? title;
  final String sentence;
  final List<ScoreComponent> components;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = title;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (t != null) ...[
          Semantics(
            header: true,
            child: Text(t, style: BasalType.title.copyWith(color: c.text)),
          ),
          const SizedBox(height: Space.s8),
        ],
        Prose(sentence, style: BasalType.bodyLarge.copyWith(color: c.text)),
        if (components.isNotEmpty) ...[
          const SizedBox(height: Space.s8),
          ScoreDisclosure(
            components: components,
            initiallyExpanded: initiallyExpanded,
          ),
        ],
      ],
    );
  }
}

/// "How this is calculated": expands inline into the component rows.
class ScoreDisclosure extends StatefulWidget {
  const ScoreDisclosure({
    super.key,
    required this.components,
    this.initiallyExpanded = false,
  });

  final List<ScoreComponent> components;
  final bool initiallyExpanded;

  @override
  State<ScoreDisclosure> createState() => _ScoreDisclosureState();
}

class _ScoreDisclosureState extends State<ScoreDisclosure> {
  late bool _open = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          label: 'How this is calculated',
          onTap: () => setState(() => _open = !_open),
          excludeSemantics: true,
          child: InkWell(
            customBorder: Radii.pill,
            onTap: () => setState(() => _open = !_open),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: Space.touch),
              child: Row(
                children: [
                  Icon(Ph.info, size: 20, color: c.accent),
                  const SizedBox(width: Space.s8),
                  Flexible(
                    child: Text(
                      'How this is calculated',
                      style: BasalType.label.copyWith(color: c.accent),
                    ),
                  ),
                  const SizedBox(width: Space.s4),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: context.motion(Motion.state),
                    curve: Motion.curve,
                    child: Icon(Ph.caretDown, size: 16, color: c.accent),
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: context.motion(Motion.state),
          curve: Motion.curve,
          alignment: Alignment.topCenter,
          child: _open
              ? Padding(
                  padding: const EdgeInsets.only(top: Space.s8),
                  child: PanelRows(
                    children: [
                      for (final comp in widget.components)
                        _ComponentRow(component: comp),
                    ],
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

class _ComponentRow extends StatelessWidget {
  const _ComponentRow({required this.component});

  final ScoreComponent component;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final weight = '${(component.weight * 100).round()}%';
    return Semantics(
      label:
          '${component.label}, ${component.score} of 100, weight $weight. ${component.detail}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.s16,
          vertical: Space.s12,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: Space.s8,
              children: [
                Text(
                  component.label,
                  style: BasalType.label.copyWith(color: c.text),
                ),
                Text(
                  '${component.score} · weight $weight',
                  style: BasalType.caption.copyWith(color: c.textMuted),
                ),
              ],
            ),
            const SizedBox(height: Space.s4),
            Text(
              component.detail,
              style: BasalType.body.copyWith(color: c.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}
