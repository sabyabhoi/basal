import 'package:material_ui/material_ui.dart';

import 'colors.dart';

/// The 4pt spacing scale (DESIGN.md §4).
abstract final class Space {
  static const s4 = 4.0;
  static const s8 = 8.0;
  static const s12 = 12.0;
  static const s16 = 16.0;
  static const s20 = 20.0;
  static const s24 = 24.0;
  static const s32 = 32.0;
  static const s48 = 48.0;

  /// Screen side padding.
  static const screen = s20;

  /// Between sections.
  static const section = s32;

  /// Phone-first single column, centred on tablets.
  static const maxContentWidth = 600.0;

  /// Minimum touch target.
  static const touch = 44.0;
}

/// The shape lock (DESIGN.md §4). No other radii.
abstract final class Radii {
  /// Grouped surfaces and sheets.
  static const surface = 20.0;

  /// Sheet top corners.
  static const sheetTop = 28.0;

  /// Text inputs.
  static const input = 14.0;

  /// Chart bars, top corners only.
  static const bar = 4.0;

  /// Hypnogram stage blocks (DESIGN.md §6, Hypnogram).
  static const stageBlock = 3.0;

  static final surfaceRadius = BorderRadius.circular(surface);
  static final inputRadius = BorderRadius.circular(input);

  /// Interactive controls (buttons, pills, chips, the day pager) are full pills.
  static const pill = StadiumBorder();
}

/// Durations and the one easing curve (DESIGN.md §8).
abstract final class Motion {
  /// State changes: pill thumb, tab switch, disclosure, period cross-fade.
  static const state = Duration(milliseconds: 200);

  /// Ring sweep and chart draw-in on first load.
  static const sweep = Duration(milliseconds: 600);

  /// Button press scale.
  static const press = Duration(milliseconds: 100);

  /// Skeleton opacity pulse.
  static const pulse = Duration(milliseconds: 1200);

  /// ease-out-quart, for everything.
  static const curve = Cubic(0.25, 1, 0.5, 1);
}

extension BasalContext on BuildContext {
  BasalColors get colors => Theme.of(this).extension<BasalColors>()!;

  /// Reduced motion: every sweep, draw-in, pulse and rotation renders its final state at once.
  bool get reduceMotion => MediaQuery.disableAnimationsOf(this);

  /// [d], or zero under reduced motion.
  Duration motion(Duration d) => reduceMotion ? Duration.zero : d;

  /// True when the system text size is large enough that rows of tiles should stack.
  bool get largeText => MediaQuery.textScalerOf(this).scale(10) >= 15;
}
