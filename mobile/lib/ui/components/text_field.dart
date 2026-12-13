import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

/// Label above; `sunken` fill, radius 14, 1px `border` outline that becomes 2px `accent` on
/// focus. An error shows below in `error` with a `warning-circle` icon.
class BasalTextField extends StatelessWidget {
  const BasalTextField({
    super.key,
    required this.label,
    required this.controller,
    this.error,
    this.hint,
    this.obscure = false,
    this.keyboardType,
    this.textInputAction,
    this.onSubmitted,
    this.autofillHints,
    this.enabled = true,
    this.fieldKey,
  });

  final String label;
  final TextEditingController controller;
  final String? error;
  final String? hint;
  final bool obscure;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final Iterable<String>? autofillHints;
  final bool enabled;

  /// Key for the inner [TextField] (tests find fields by it).
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
      borderRadius: Radii.inputRadius,
      borderSide: BorderSide(color: color, width: width),
    );
    final err = error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: BasalType.label.copyWith(color: c.textMuted)),
        const SizedBox(height: Space.s8),
        TextField(
          key: fieldKey,
          controller: controller,
          enabled: enabled,
          obscureText: obscure,
          keyboardType: keyboardType,
          textInputAction: textInputAction,
          onSubmitted: onSubmitted,
          autofillHints: autofillHints,
          autocorrect: false,
          enableSuggestions: !obscure,
          style: BasalType.body.copyWith(color: c.text),
          cursorColor: c.accent,
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: c.sunken,
            hintText: hint,
            hintStyle: BasalType.body.copyWith(color: c.textFaint),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: Space.s16,
              vertical: Space.s12 + 2,
            ),
            enabledBorder: border(err != null ? c.error : c.border, 1),
            disabledBorder: border(c.border, 1),
            focusedBorder: border(err != null ? c.error : c.accent, 2),
            border: border(c.border, 1),
          ),
        ),
        if (err != null) ...[const SizedBox(height: Space.s8), FieldError(err)],
      ],
    );
  }
}

/// An inline error line: `warning-circle` icon and the message in `error`.
class FieldError extends StatelessWidget {
  const FieldError(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Ph.warningCircle, size: 16, color: c.error),
          ),
          const SizedBox(width: Space.s8),
          Expanded(
            child: Text(
              message,
              style: BasalType.label.copyWith(color: c.error),
            ),
          ),
        ],
      ),
    );
  }
}
