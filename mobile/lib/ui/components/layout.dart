import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

/// A grouped surface: `surface`, radius 20, light-mode shadow. Rows inside are split by
/// [Hairline], never by nested surfaces.
class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // A Material, so row ink (pressed highlight) paints on the panel and not under it.
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: Radii.surfaceRadius,
        boxShadow: c.surfaceShadow,
      ),
      child: Material(
        color: c.surface,
        borderRadius: Radii.surfaceRadius,
        clipBehavior: Clip.antiAlias,
        child: padding == null
            ? child
            : Padding(padding: padding!, child: child),
      ),
    );
  }
}

/// A 1px divider in `border`.
class Hairline extends StatelessWidget {
  const Hairline({super.key, this.indent = 0});

  final double indent;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsetsDirectional.only(start: indent),
    child: SizedBox(
      height: 1,
      width: double.infinity,
      child: ColoredBox(color: context.colors.border),
    ),
  );
}

/// Children of a [Panel] separated by hairlines.
class PanelRows extends StatelessWidget {
  const PanelRows({super.key, required this.children, this.indent = 0});

  final List<Widget> children;
  final double indent;

  @override
  Widget build(BuildContext context) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) Hairline(indent: indent),
          children[i],
        ],
      ],
    ),
  );
}

/// A section: a sentence-case heading in `title`, then its content, 12 apart.
class Section extends StatelessWidget {
  const Section({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
  });

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                style: BasalType.title.copyWith(color: context.colors.text),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
      const SizedBox(height: Space.s12),
      child,
    ],
  );
}

/// The single content column: side padding 20, max width 600, centred on tablets.
class ContentColumn extends StatelessWidget {
  const ContentColumn({super.key, required this.children, this.gap});

  final List<Widget> children;

  /// Space between children (defaults to the 32 between sections).
  final double? gap;

  @override
  Widget build(BuildContext context) {
    final g = gap ?? Space.section;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Space.maxContentWidth),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.screen),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) SizedBox(height: g),
                children[i],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Caps prose at about 60 characters per line on wide screens.
class Prose extends StatelessWidget {
  const Prose(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 480),
    child: Text(
      text,
      style: style ?? BasalType.body.copyWith(color: context.colors.text),
    ),
  );
}

/// `58` in `value` (or `display`) followed by its unit in `caption`, baseline-aligned. Wraps
/// rather than truncates.
class ValueUnit extends StatelessWidget {
  const ValueUnit({
    super.key,
    required this.value,
    this.unit,
    this.hero = false,
    this.color,
  });

  final String value;
  final String? unit;
  final bool hero;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final u = unit;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: value,
            style: (hero ? BasalType.display : BasalType.value).copyWith(
              color: color ?? c.text,
            ),
          ),
          if (u != null && u.isNotEmpty)
            TextSpan(
              text: ' $u',
              style: (hero ? BasalType.title : BasalType.caption).copyWith(
                color: c.textMuted,
              ),
            ),
        ],
      ),
    );
  }
}
