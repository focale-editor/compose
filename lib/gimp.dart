/// GIMP layer-mode identifiers shared by XCF readers and writers.
library;

import 'package:compose/compose.dart';

/// A GIMP identifier, its portable blend family and any distinct formula.
///
/// Several identifiers share a family. Preserve the original operation when
/// editing an imported layer, especially grain merge and linear light.
enum GimpBlendMode {
  /// Legacy normal.
  legacyNormal(0, .normal),

  /// Legacy multiply.
  legacyMultiply(3, .multiply),

  /// Legacy screen.
  legacyScreen(4, .screen),

  /// Legacy difference.
  legacyDifference(6, .difference),

  /// Legacy darken only.
  legacyDarken(9, .darken),

  /// Legacy lighten only.
  legacyLighten(10, .lighten),

  /// Legacy hard light.
  legacyHardLight(18, .hardLight),

  /// Overlay.
  overlay(23, .overlay),

  /// LCh color, evaluated in Lab.
  lchColor(26, .color, .lchColor),

  /// Modern normal.
  normal(28, .normal),

  /// Multiply.
  multiply(30, .multiply),

  /// Screen.
  screen(31, .screen),

  /// Difference.
  difference(32, .difference),

  /// Unclipped addition.
  addition(33, .linearDodge, .addition),

  /// Unclipped subtraction.
  subtract(34, .subtract, .subtract),

  /// Darken only.
  darken(35, .darken),

  /// Lighten only.
  lighten(36, .lighten),

  /// HSV hue.
  hsvHue(37, .hue, .hsvHue),

  /// HSV value.
  hsvValue(40, .luminosity, .hsvValue),

  /// Extended-range division.
  divide(41, .divide, .divide),

  /// Extended-range color dodge.
  dodge(42, .colorDodge, .dodge),

  /// Extended-range color burn.
  burn(43, .colorBurn, .burn),

  /// Hard light.
  hardLight(44, .hardLight),

  /// Grain merge around a neutral midpoint.
  grainMerge(47, .linearLight, .grainMerge),

  /// Linear light with twice the source deviation.
  linearLight(50, .linearLight, .linearLight),

  /// Exclusion.
  exclusion(52, .exclusion),

  /// Group pass-through, which requires separate handling by the caller.
  passThrough(61, .normal);

  /// The identifier stored in the XCF mode property.
  final int id;

  /// Closest portable blend family.
  final ComposeMode mode;

  /// Operation to preserve when the family alone cannot reproduce the blend.
  final ExtendedBlend? formula;

  /// Associates an on-disk identifier with a portable operation.
  const GimpBlendMode(this.id, this.mode, [this.formula]);

  /// Whether GIMP uses the legacy blend and alpha conventions.
  bool get isLegacy => id < 23;

  /// Whether AUTO selects perceptual RGB for this modern blend operation.
  bool get usesPerceptualBlend => switch (this) {
    overlay || screen || difference || dodge || burn || hardLight || grainMerge || linearLight || exclusion => true,
    _ => false,
  };

  /// Resolves identifiers without relying on declaration order.
  static final Map<int, GimpBlendMode> _byId = {for (final mode in values) mode.id: mode};

  /// Reads a mode, leaving unsupported identifiers to the application.
  static GimpBlendMode? fromId(int id) => _byId[id];

  /// Finds an exact equivalent for a plain blend family on export.
  ///
  /// Group pass-through and extended formulas must be selected explicitly.
  static GimpBlendMode? standard(ComposeMode mode, {bool legacy = false}) =>
      values.where((entry) => entry.mode == mode && entry.isLegacy == legacy && entry.formula == null && entry != passThrough).firstOrNull;
}
