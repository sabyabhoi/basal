import 'package:material_ui/material_ui.dart';

/// Phosphor icons (DESIGN.md §5), drawn from the font files that ship in the
/// `phosphor_flutter` package. Its Dart API extends `IconData`, which is a final class from
/// Flutter 3.4x on, so the app defines the glyphs it uses here instead of importing it.
/// Regular weight everywhere; [PhFill] for the selected bottom-nav icon and verdict carets.
abstract final class Ph {
  static const _family = 'PhosphorRegular';
  static const _package = 'phosphor_flutter';

  static const house = IconData(
    0xe2c2,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const moonStars = IconData(
    0xe58e,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const heartbeat = IconData(
    0xe2ac,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const sneakerMove = IconData(
    0xed60,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const batteryMedium = IconData(
    0xe0c6,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const heart = IconData(
    0xe2a8,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const waveSine = IconData(
    0xea9a,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const drop = IconData(
    0xe210,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const wind = IconData(
    0xe5d2,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const thermometerSimple = IconData(
    0xe5cc,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const gearSix = IconData(
    0xe272,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const arrowsClockwise = IconData(
    0xe094,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const info = IconData(
    0xe2ce,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const warningCircle = IconData(
    0xe4e2,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const caretLeft = IconData(
    0xe138,
    fontFamily: _family,
    fontPackage: _package,
    matchTextDirection: true,
  );
  static const caretRight = IconData(
    0xe13a,
    fontFamily: _family,
    fontPackage: _package,
    matchTextDirection: true,
  );
  static const caretDown = IconData(
    0xe136,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const moon = IconData(
    0xe330,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const sunHorizon = IconData(
    0xe5b6,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const hardDrives = IconData(
    0xe2a0,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const trash = IconData(
    0xe4a6,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const minus = IconData(
    0xe32a,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const plus = IconData(
    0xe3d4,
    fontFamily: _family,
    fontPackage: _package,
  );
}

/// Fill weight: the selected bottom-nav destination, and the ▲/▼ carets beside an
/// out-of-range verdict (Instrument Sans has no triangle glyphs).
abstract final class PhFill {
  static const _family = 'PhosphorFill';
  static const _package = 'phosphor_flutter';

  static const house = IconData(
    0xe2c2,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const moonStars = IconData(
    0xe58e,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const heartbeat = IconData(
    0xe2ac,
    fontFamily: _family,
    fontPackage: _package,
  );
  static const sneakerMove = IconData(
    0xed60,
    fontFamily: _family,
    fontPackage: _package,
  );

  /// Above usual.
  static const caretUp = IconData(
    0xe13c,
    fontFamily: _family,
    fontPackage: _package,
  );

  /// Below usual.
  static const caretDown = IconData(
    0xe136,
    fontFamily: _family,
    fontPackage: _package,
  );
}
