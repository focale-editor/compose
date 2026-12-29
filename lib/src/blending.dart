import 'dart:math' as math;

/// Combines the straight components of two overlapping pixels.
///
/// The backdrop comes first. The result must have the same length and may alias
/// one of the inputs, which stay unchanged.
typedef BlendFunction = List<double> Function(List<double> base, List<double> top);

/// Converts one component of a channel between two encodings.
typedef ComponentTransfer = double Function(double value, int channel);

/// Blend formulas of GIMP that keep values outside the display range.
///
/// Pass [apply] to [LayerBlending.function]. These differ from the related
/// `ComposeMode` operations, which clip their result.
enum ExtendedBlend {
  /// Adds both layers around a neutral midpoint.
  grainMerge,

  /// Takes the chroma of the source and the lightness of the backdrop.
  ///
  /// Requires Lab components, which the caller converts on each side.
  lchColor,

  /// Applies [lchColor] to linear sRGB components, through D50 Lab.
  ///
  /// Set [LayerBlending.linearBlend] so that the formula receives linear light.
  lchColorLinearSrgb,

  /// Takes the hue of the source, with the HSV saturation and value below.
  hsvHue,

  /// Takes the HSV value of the source, with the hue and saturation below.
  hsvValue,

  /// Adds without clipping.
  addition,

  /// Subtracts the source without clipping.
  subtract,

  /// Divides the backdrop by the source.
  divide,

  /// Divides the backdrop by the inverted source.
  dodge,

  /// Divides the inverted backdrop by the source.
  burn,

  /// Adds twice the deviation of the source from the midpoint.
  linearLight;

  /// Evaluates this formula on straight components.
  List<double> apply(List<double> base, List<double> top) => switch (this) {
    .lchColor => [base[0], top[1], top[2]],
    .lchColorLinearSrgb => _lchLinearSrgb(base, top),
    .hsvHue => _hue(base, top),
    .hsvValue => _value(base, top),
    _ => [for (int i = 0; i < base.length; i++) _component(base[i], top[i])],
  };

  /// Evaluates one channel of a separable formula.
  double _component(double base, double top) => switch (this) {
    .grainMerge => base + top - .5,
    .addition => base + top,
    .subtract => base - top,
    .divide => _divide(base, top),
    .dodge => _divide(base, 1 - top),
    .burn => 1 - _divide(1 - base, top),
    .linearLight => base + 2 * top - 1,
    .lchColor || .lchColorLinearSrgb || .hsvHue || .hsvValue => throw StateError('This operation requires complete colour tuples.'),
  };

  /// Divides with bounded results, keeping an empty numerator at zero.
  static double _divide(double a, double b) => a.abs() <= 1e-6 ? 0 : (a / b).clamp(-1e6, 1e6);

  /// Replaces only the Lab lightness of the source, in linear sRGB.
  ///
  /// In CIE Lab, a* and b* are proportional to f(X) - f(Y) and f(Y) - f(Z).
  /// Shifting all three terms by the same amount replaces only L*. The paired
  /// sRGB to XYZ matrices use the ICC D50 white point.
  static List<double> _lchLinearSrgb(List<double> base, List<double> top) {
    const double delta = 6 / 29;
    const double slope = 3 * delta * delta;
    double pivot(double value) => value > delta * delta * delta ? math.pow(value, 1 / 3).toDouble() : value / slope + 4 / 29;
    double inverse(double value) => value > delta ? value * value * value : slope * (value - 4 / 29);
    double luminance(List<double> rgb) => .22248454022947742 * rgb[0] + .7169050786084579 * rgb[1] + .060610381162065304 * rgb[2];

    final double y = luminance(base);
    final double shift = pivot(y) - pivot(luminance(top));
    final double sourceX = .43604125161605084 * top[0] + .3851129107981557 * top[1] + .14304583758579362 * top[2];
    final double sourceZ = .013920187471375375 * top[0] + .09706723869712407 * top[1] + .713912573831501 * top[2];
    final double x = .9642 * inverse(pivot(sourceX / .9642) + shift);
    final double z = .8249 * inverse(pivot(sourceZ / .8249) + shift);
    return [
      3.13418636423682 * x - 1.617208958998275 * y - .49069406400638405 * z,
      -.9787485041906937 * x + 1.9161300967735857 * y + .03343339915999551 * z,
      .07196392780224675 * x - .22899387345320316 * y + 1.4057537328964438 * z,
    ];
  }

  /// Rescales the source around the extremes of the backdrop.
  static List<double> _hue(List<double> base, List<double> top) {
    final double high = base.reduce(math.max);
    final double topHigh = top.reduce(math.max);
    final double range = topHigh - top.reduce(math.min);
    if (range.abs() < 1e-6) {
      return base;
    }
    final double ratio = (high - base.reduce(math.min)) / range;
    return [for (final double value in top) high + (value - topHigh) * ratio];
  }

  /// Scales the backdrop to the largest component of the source.
  static List<double> _value(List<double> base, List<double> top) {
    final double high = base.reduce(math.max);
    final double topHigh = top.reduce(math.max);
    return [
      for (final double value in base)
        if (high.abs() < 1e-6) topHigh else value * topHigh / high,
    ];
  }
}

/// Conversions between stored components and linear light.
final class TransferCurve {
  /// The sRGB curve, reflected for negative values.
  static const TransferCurve srgb = TransferCurve(linearize: _linearize, encode: _encode);

  /// The sRGB curve, with the linear toe extended to negative values.
  ///
  /// GIMP uses this extension for its own blend formulas.
  static const TransferCurve srgbToe = TransferCurve(linearize: _linearizeToe, encode: _encodeToe);

  /// Converts a stored component to linear light.
  final ComponentTransfer linearize;

  /// Converts linear light to a stored component.
  final ComponentTransfer encode;

  /// Pairs two inverse conversions.
  const TransferCurve({required this.linearize, required this.encode});

  /// Linearizes sRGB symmetrically around zero.
  static double _linearize(double value, int channel) => value.abs() <= .04045 ? value / 12.92 : value.sign * math.pow((value.abs() + .055) / 1.055, 2.4).toDouble();

  /// Encodes sRGB symmetrically around zero.
  static double _encode(double value, int channel) => value.abs() <= .0031308 ? value * 12.92 : value.sign * (1.055 * math.pow(value.abs(), 1 / 2.4).toDouble() - .055);

  /// Linearizes sRGB with a straight negative part.
  static double _linearizeToe(double value, int channel) => value < 0 ? value / 12.92 : _linearize(value, channel);

  /// Encodes sRGB with a straight negative part.
  static double _encodeToe(double value, int channel) => value < 0 ? value * 12.92 : _encode(value, channel);
}

/// Rules of a layer that blends or accumulates colours in another encoding.
///
/// Layers without such rules combine stored components directly, as Photoshop
/// does.
final class LayerBlending {
  /// Formula replacing the one of the layer's blend mode.
  final BlendFunction? function;

  /// Whether the blend formula receives linear components.
  final bool linearBlend;

  /// Whether opacity interpolates linear components.
  final bool linearComposite;

  /// Whether to keep the alpha of the backdrop everywhere.
  final bool clipToBackdrop;

  /// Whether to use GIMP's historical opacity rule for overlapping alpha.
  final bool legacyAlpha;

  /// Conversions used by [linearBlend] and [linearComposite].
  final TransferCurve transfer;

  /// Creates independent blend and accumulation rules.
  const LayerBlending({
    this.function,
    this.linearBlend = false,
    this.linearComposite = false,
    this.clipToBackdrop = false,
    this.legacyAlpha = false,
    this.transfer = .srgb,
  });

  /// Rules for the lowest layer of an isolated stack.
  ///
  /// Without a backdrop, [clipToBackdrop] would erase the layer.
  LayerBlending get isolated => clipToBackdrop ? LayerBlending(linearComposite: linearComposite, transfer: transfer) : this;
}
