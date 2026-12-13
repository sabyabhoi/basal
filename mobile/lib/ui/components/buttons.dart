import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

enum _Kind { primary, secondary, text }

/// Primary: a pill filled with `text`, label in `surface`, 52 tall.
class PrimaryButton extends StatelessWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.loading = false,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool loading;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => _Button(
    kind: _Kind.primary,
    label: label,
    onPressed: onPressed,
    loading: loading,
    icon: icon,
  );
}

/// Secondary: `sunken` fill, `text` label.
class SecondaryButton extends StatelessWidget {
  const SecondaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.loading = false,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool loading;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => _Button(
    kind: _Kind.secondary,
    label: label,
    onPressed: onPressed,
    loading: loading,
    icon: icon,
  );
}

/// Text button: `accent` label, 44 tall touch target. [flush] drops the side padding so the
/// label lines up with the content edge (a link on its own line).
class LinkButton extends StatelessWidget {
  const LinkButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.loading = false,
    this.flush = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool loading;
  final bool flush;

  @override
  Widget build(BuildContext context) => _Button(
    kind: _Kind.text,
    label: label,
    onPressed: onPressed,
    loading: loading,
    flush: flush,
  );
}

class _Button extends StatefulWidget {
  const _Button({
    required this.kind,
    required this.label,
    required this.onPressed,
    required this.loading,
    this.icon,
    this.flush = false,
  });

  final _Kind kind;
  final String label;
  final VoidCallback? onPressed;
  final bool loading;
  final IconData? icon;
  final bool flush;

  @override
  State<_Button> createState() => _ButtonState();
}

class _ButtonState extends State<_Button> {
  bool _pressed = false;
  bool _focused = false;

  bool get _enabled => widget.onPressed != null && !widget.loading;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (bg, fg) = switch (widget.kind) {
      _Kind.primary => (c.text, c.surface),
      _Kind.secondary => (c.sunken, c.text),
      _Kind.text => (Colors.transparent, c.accent),
    };
    final isText = widget.kind == _Kind.text;
    final labelStyle = BasalType.label.copyWith(color: fg);
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.icon != null) ...[
          Icon(widget.icon, size: 20, color: fg),
          const SizedBox(width: Space.s8),
        ],
        Flexible(
          child: Text(
            widget.label,
            style: labelStyle,
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
    final body = Stack(
      alignment: Alignment.center,
      children: [
        // The label keeps its width while loading; the dots sit over it.
        Opacity(opacity: widget.loading ? 0 : 1, child: content),
        if (widget.loading) _DotPulse(color: fg),
      ],
    );
    return Semantics(
      button: true,
      enabled: _enabled,
      label: widget.loading ? '${widget.label}, loading' : null,
      excludeSemantics: widget.loading,
      child: Opacity(
        opacity: widget.onPressed == null ? 0.4 : 1,
        child: AnimatedScale(
          scale: _pressed ? 0.98 : 1,
          duration: context.motion(Motion.press),
          curve: Motion.curve,
          child: FocusableActionDetector(
            enabled: _enabled,
            onShowFocusHighlight: (f) => setState(() => _focused = f),
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  widget.onPressed?.call();
                  return null;
                },
              ),
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: _enabled
                  ? (_) => setState(() => _pressed = true)
                  : null,
              onTapUp: _enabled
                  ? (_) => setState(() => _pressed = false)
                  : null,
              onTapCancel: () => setState(() => _pressed = false),
              onTap: _enabled ? widget.onPressed : null,
              child: Container(
                constraints: BoxConstraints(
                  minHeight: isText ? Space.touch : 52,
                  minWidth: Space.touch,
                ),
                padding: EdgeInsets.symmetric(
                  horizontal: isText
                      ? (widget.flush ? 0 : Space.s8)
                      : Space.s24,
                  vertical: Space.s12,
                ),
                alignment: isText ? null : Alignment.center,
                decoration: ShapeDecoration(
                  color: bg,
                  shape: StadiumBorder(
                    side: _focused
                        ? BorderSide(color: c.accent, width: 2)
                        : BorderSide.none,
                  ),
                ),
                child: body,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Three dots that pulse in turn; static under reduced motion.
class _DotPulse extends StatefulWidget {
  const _DotPulse({required this.color});

  final Color color;

  @override
  State<_DotPulse> createState() => _DotPulseState();
}

class _DotPulseState extends State<_DotPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: Motion.pulse,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.reduceMotion) {
      _c.stop();
      _c.value = 0;
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Opacity(
                opacity: context.reduceMotion
                    ? 1
                    : 0.35 + 0.65 * _phase((_c.value - i / 3) % 1),
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: widget.color,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static double _phase(double t) => t < 0.5 ? t * 2 : (1 - t) * 2;
}

/// A round 44px icon button in a pill (DayPager chevrons, stepper).
class RoundIconButton extends StatelessWidget {
  const RoundIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    required this.semanticLabel,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: semanticLabel,
      onTap: onPressed,
      excludeSemantics: true,
      child: Opacity(
        opacity: onPressed == null ? 0.4 : 1,
        child: Material(
          color: c.sunken,
          shape: Radii.pill,
          child: InkWell(
            customBorder: Radii.pill,
            onTap: onPressed,
            child: SizedBox(
              width: Space.touch,
              height: Space.touch,
              child: Icon(icon, size: 20, color: c.text),
            ),
          ),
        ),
      ),
    );
  }
}
