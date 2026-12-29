import 'dart:math' as math;

/// Three straight colour components in the same working RGB space.
typedef ComposeRgb = (double, double, double);

/// Operations on the overlapping colours of two layers.
/// Opacity and coverage are applied separately from these functions.
enum ComposeMode {
  /// Normal blending.
  normal,

  /// Dissolve blending.
  dissolve,

  /// Darken blending.
  darken,

  /// Multiply blending.
  multiply,

  /// Color burn blending.
  colorBurn,

  /// Linear burn blending.
  linearBurn,

  /// Darker color blending.
  darkerColor,

  /// Lighten blending.
  lighten,

  /// Screen blending.
  screen,

  /// Color dodge blending.
  colorDodge,

  /// Linear dodge blending.
  linearDodge,

  /// Lighter color blending.
  lighterColor,

  /// Overlay blending.
  overlay,

  /// Soft light blending.
  softLight,

  /// Hard light blending.
  hardLight,

  /// Vivid light blending.
  vividLight,

  /// Linear light blending.
  linearLight,

  /// Pin light blending.
  pinLight,

  /// Hard mix blending.
  hardMix,

  /// Difference blending.
  difference,

  /// Exclusion blending.
  exclusion,

  /// Subtract blending.
  subtract,

  /// Divide blending.
  divide,

  /// Hue blending.
  hue,

  /// Saturation blending.
  saturation,

  /// Color blending.
  color,

  /// Luminosity blending.
  luminosity,
}

/// Applies a separable operation to all three components.
ComposeRgb _perChannel(ComposeRgb base, ComposeRgb top, double Function(double base, double top) blend) =>
    (blend(base.$1, top.$1), blend(base.$2, top.$2), blend(base.$3, top.$3));

/// Restricts a channel to display range.
double _clamp(double value) => value <= 0 ? 0 : (value >= 1 ? 1 : value);

/// Scalar and whole-colour blending shared by the editor and portable renderer.
abstract final class BlendMath {
  /// Returns the sum used by darker and lighter colour modes.
  static double channelTotal(ComposeRgb color) => color.$1 + color.$2 + color.$3;

  /// Samples dissolve in document coordinates, independent of tile boundaries.
  static double dissolveNoise(int x, int y) {
    double px = _fract(x * 0.1031);
    double py = _fract(y * 0.1031);
    double pz = px;

    final double dot = px * (py + 33.33) + py * (pz + 33.33) + pz * (px + 33.33);
    px += dot;
    py += dot;
    pz += dot;

    return _fract((px + py) * pz);
  }

  /// Fractional part of [value], matching GLSL's `fract` for non-negative
  /// image coordinates and the positive intermediates used by the hash.
  static double _fract(double value) => value - value.floorToDouble();

  /// Whether a blend depends on the whole colour rather than one component.
  static bool usesWholeColor(ComposeMode mode) => switch (mode) {
    ComposeMode.hue ||
    ComposeMode.saturation ||
    ComposeMode.color ||
    ComposeMode.luminosity ||
    ComposeMode.darkerColor ||
    ComposeMode.lighterColor => true,
    _ => false,
  };

  /// Evaluates a process component with the layer compositor's blend bounds.
  ///
  /// Apply these limits before opacity. Floating RGB/grayscale pass infinity
  /// as [maximum]; modes with intrinsic unit bounds retain those bounds.
  static double blendComponent(ComposeMode mode, double base, double top, {double maximum = 1}) {
    final double value = switch (mode) {
      ComposeMode.multiply => base * top,
      ComposeMode.screen => base + top - base * top,
      ComposeMode.linearDodge => base + top,
      ComposeMode.linearBurn => base + top - 1,
      ComposeMode.subtract => base - top,
      ComposeMode.difference => (base - top).abs(),
      ComposeMode.exclusion => base + top - 2 * base * top,
      _ => blend(mode, (base, base, base), (top, top, top)).$1,
    };
    return value.clamp(0, maximum);
  }

  /// Evaluates straight RGB before opacity, masking and alpha composition.
  static ComposeRgb blend(ComposeMode mode, ComposeRgb base, ComposeRgb top) => switch (mode) {
    ComposeMode.normal || ComposeMode.dissolve => top,
    ComposeMode.darken => _perChannel(base, top, (b, t) => b < t ? b : t),
    ComposeMode.multiply => _perChannel(base, top, (b, t) => b * t),
    ComposeMode.colorBurn => _perChannel(base, top, _colorBurn),
    ComposeMode.linearBurn => _perChannel(base, top, (b, t) => (b + t - 1).clamp(0, 1)),
    ComposeMode.darkerColor => channelTotal(base) <= channelTotal(top) ? base : top,
    ComposeMode.lighten => _perChannel(base, top, (b, t) => b > t ? b : t),
    ComposeMode.screen => _perChannel(base, top, (b, t) => 1 - (1 - b) * (1 - t)),
    ComposeMode.colorDodge => _perChannel(base, top, _colorDodge),
    ComposeMode.linearDodge => _perChannel(base, top, (b, t) => (b + t).clamp(0, 1)),
    ComposeMode.lighterColor => channelTotal(base) >= channelTotal(top) ? base : top,
    ComposeMode.overlay => _perChannel(base, top, _overlay),
    ComposeMode.softLight => _perChannel(base, top, _softLight),
    ComposeMode.hardLight => _perChannel(base, top, (b, t) => _overlay(t, b)),
    ComposeMode.vividLight => _perChannel(
      base,
      top,
      (b, t) => t < 0.5 ? _colorBurn(b, 2 * t) : _colorDodge(b, 2 * (t - 0.5)),
    ),
    ComposeMode.linearLight => _perChannel(base, top, (b, t) => _clamp(b + 2 * t - 1)),
    ComposeMode.pinLight => _perChannel(
      base,
      top,
      (b, t) => t < 0.5 ? (b < 2 * t ? b : 2 * t) : (b > 2 * t - 1 ? b : 2 * t - 1),
    ),
    ComposeMode.hardMix => _perChannel(base, top, (b, t) => b + t >= 1 ? 1.0 : 0.0),
    ComposeMode.difference => _perChannel(base, top, (b, t) => (b - t).abs()),
    ComposeMode.exclusion => _perChannel(base, top, (b, t) => b + t - 2 * b * t),
    ComposeMode.subtract => _perChannel(base, top, (b, t) => (b - t).clamp(0, 1)),
    ComposeMode.divide => _perChannel(base, top, (b, t) => t <= 0 ? 1.0 : _clamp(b / t)),
    ComposeMode.hue => _blendHue(base, top),
    ComposeMode.saturation => _blendSaturation(base, top),
    ComposeMode.color => _blendColor(base, top),
    ComposeMode.luminosity => _blendLuminosity(base, top),
  };

  /// Overlay blend of one channel.
  static double _overlay(double base, double top) => base < 0.5 ? 2 * base * top : 1 - 2 * (1 - base) * (1 - top);

  /// Color Burn blend of one channel.
  static double _colorBurn(double base, double top) {
    if (base >= 1) {
      return 1;
    }
    if (top <= 0) {
      return 0;
    }
    return 1 - _clamp((1 - base) / top);
  }

  /// Color Dodge blend of one channel.
  static double _colorDodge(double base, double top) {
    if (base <= 0) {
      return 0;
    }
    if (top >= 1) {
      return 1;
    }
    return _clamp(base / (1 - top));
  }

  /// Soft Light blend of one channel.
  static double _softLight(double base, double top) {
    if (top <= 0.5) {
      return base - (1 - 2 * top) * base * (1 - base);
    }
    final double d = base <= 0.25 ? ((16 * base - 12) * base + 4) * base : math.sqrt(base);
    return base + (2 * top - 1) * (d - base);
  }

  /// Takes hue from [top] and saturation and lightness from [base].
  static ComposeRgb _blendHue(ComposeRgb base, ComposeRgb top) => _setLuminance(
    _setSaturation(top, _saturation(base)),
    _blendLuminance(base),
  );

  /// Takes saturation from [top] and hue and lightness from [base].
  static ComposeRgb _blendSaturation(ComposeRgb base, ComposeRgb top) => _setLuminance(
    _setSaturation(base, _saturation(top)),
    _blendLuminance(base),
  );

  /// Takes hue and saturation from [top] and lightness from [base].
  static ComposeRgb _blendColor(ComposeRgb base, ComposeRgb top) => _setLuminance(
    top,
    _blendLuminance(base),
  );

  /// Takes lightness from [top] and hue and saturation from [base].
  static ComposeRgb _blendLuminosity(ComposeRgb base, ComposeRgb top) => _setLuminance(
    base,
    _blendLuminance(top),
  );

  /// Returns the PDF blend-model luminance used by non-separable modes.
  static double _blendLuminance(ComposeRgb color) => 0.3 * color.$1 + 0.59 * color.$2 + 0.11 * color.$3;

  /// Returns the distance between a colour's lightest and darkest channels.
  static double _saturation(ComposeRgb color) {
    final double minimum = math.min(color.$1, math.min(color.$2, color.$3));
    final double maximum = math.max(color.$1, math.max(color.$2, color.$3));
    return maximum - minimum;
  }

  /// Replaces [color]'s saturation while retaining its channel ordering.
  static ComposeRgb _setSaturation(ComposeRgb color, double saturation) {
    final double minimum = math.min(color.$1, math.min(color.$2, color.$3));
    final double maximum = math.max(color.$1, math.max(color.$2, color.$3));
    if (maximum <= minimum) {
      return (0, 0, 0);
    }
    final double scale = saturation / (maximum - minimum);
    return (
      (color.$1 - minimum) * scale,
      (color.$2 - minimum) * scale,
      (color.$3 - minimum) * scale,
    );
  }

  /// Replaces [color]'s blend luminance and clips it without changing hue.
  static ComposeRgb _setLuminance(ComposeRgb color, double luminance) {
    final double difference = luminance - _blendLuminance(color);
    return _clipColor((
      color.$1 + difference,
      color.$2 + difference,
      color.$3 + difference,
    ));
  }

  /// Pulls out-of-range channels towards [color]'s luminance proportionally.
  ///
  /// Extended neutral colours reach black or white without dividing by a
  /// zero-width range, including ranges collapsed by floating-point rounding.
  static ComposeRgb _clipColor(ComposeRgb color) {
    final double luminance = _blendLuminance(color);
    final double minimum = math.min(color.$1, math.min(color.$2, color.$3));
    final double maximum = math.max(color.$1, math.max(color.$2, color.$3));
    ComposeRgb clipped = color;
    if (minimum < 0) {
      if (luminance <= minimum) {
        return (0, 0, 0);
      }
      final double scale = luminance / (luminance - minimum);
      clipped = (
        luminance + (clipped.$1 - luminance) * scale,
        luminance + (clipped.$2 - luminance) * scale,
        luminance + (clipped.$3 - luminance) * scale,
      );
    }
    if (maximum > 1) {
      if (maximum <= luminance) {
        return (1, 1, 1);
      }
      final double scale = (1 - luminance) / (maximum - luminance);
      clipped = (
        luminance + (clipped.$1 - luminance) * scale,
        luminance + (clipped.$2 - luminance) * scale,
        luminance + (clipped.$3 - luminance) * scale,
      );
    }
    return (
      _clamp(clipped.$1),
      _clamp(clipped.$2),
      _clamp(clipped.$3),
    );
  }
}
