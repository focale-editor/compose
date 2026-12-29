import 'dart:math' as math;

import 'package:compose/src/blend.dart';
import 'package:compose/src/coverage.dart';

/// The per-pixel maths behind the adjustments.
///
/// Pure functions on straight working RGB triples. An editor and a portable
/// scene can share them, so that both agree on what "vibrance" means.
abstract final class AdjustmentOps {
  /// Rec. 709 luminance, the weighting used wherever an adjustment needs to
  /// know how bright a colour looks rather than how large its numbers are.
  static double luminance(ComposeRgb color) => AlphaCoverage.luminance(color.$1, color.$2, color.$3);

  /// Clamps [value] to the 0 to 1 range.
  static double clamp01(double value) => value <= 0 ? 0 : (value >= 1 ? 1 : value);

  /// Clamps every channel of [color] to the 0 to 1 range.
  static ComposeRgb clampRgb(ComposeRgb color) {
    final (r, g, b) = color;
    return (clamp01(r), clamp01(g), clamp01(b));
  }

  /// Linearly interpolates from [from] to [to] by [amount].
  static ComposeRgb mix(ComposeRgb from, ComposeRgb to, double amount) {
    final (r0, g0, b0) = from;
    final (r1, g1, b1) = to;
    return (r0 + (r1 - r0) * amount, g0 + (g1 - g0) * amount, b0 + (b1 - b0) * amount);
  }

  /// Rescales [color] so that it carries [target] luminance.
  ///
  /// Used by the adjustments that offer "preserve luminosity": they change what
  /// colour a pixel is without changing how bright it reads.
  static ComposeRgb withLuminance(ComposeRgb color, double target) {
    final double current = luminance(color);
    if (current <= 1e-6) {
      return (target, target, target);
    }
    final double scale = target / current;
    final (r, g, b) = color;
    return (r * scale, g * scale, b * scale);
  }

  // ---------------------------------------------------------------- HSL ----

  /// Converts a normalized RGB color to hue, saturation, and lightness.
  static (double, double, double) rgbToHsl(ComposeRgb color) {
    final (r, g, b) = color;
    final double maximum = math.max(r, math.max(g, b));
    final double minimum = math.min(r, math.min(g, b));
    final double lightness = (maximum + minimum) / 2;

    if (maximum == minimum) {
      return (0, 0, lightness);
    }

    final double delta = maximum - minimum;
    final double saturation = lightness > 0.5 ? delta / (2 - maximum - minimum) : delta / (maximum + minimum);

    double hue;
    if (maximum == r) {
      hue = (g - b) / delta + (g < b ? 6 : 0);
    } else if (maximum == g) {
      hue = (b - r) / delta + 2;
    } else {
      hue = (r - g) / delta + 4;
    }
    return (hue / 6, saturation, lightness);
  }

  /// Converts hue, saturation, and lightness to a normalized RGB color.
  static ComposeRgb hslToRgb(double h, double s, double l) {
    if (s == 0) {
      return (l, l, l);
    }
    final double q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    final double p = 2 * l - q;
    return (_hueToChannel(p, q, h + 1 / 3), _hueToChannel(p, q, h), _hueToChannel(p, q, h - 1 / 3));
  }

  /// Computes one RGB channel during HSL conversion.
  static double _hueToChannel(double p, double q, double t) {
    var value = t;
    if (value < 0) {
      value += 1;
    }
    if (value > 1) {
      value -= 1;
    }
    if (value < 1 / 6) {
      return p + (q - p) * 6 * value;
    }
    if (value < 1 / 2) {
      return q;
    }
    if (value < 2 / 3) {
      return p + (q - p) * (2 / 3 - value) * 6;
    }
    return p;
  }

  /// Hue rotation, saturation and lightness, in HSL space.
  ///
  /// HSL rather than a colour matrix: a matrix approximates hue rotation and
  /// drifts noticeably on saturated colours, which is exactly where users look.
  static ComposeRgb hueSaturation(
    ComposeRgb color, {
    required double hueTurns,
    required double saturation,
    required double lightness,
  }) {
    var (double h, double s, double l) = rgbToHsl(color);

    if (hueTurns != 0) {
      h = (h + hueTurns) % 1.0;
      if (h < 0) {
        h += 1;
      }
    }
    if (saturation != 0) {
      s = saturation >= 0 ? s + (1 - s) * saturation : s * (1 + saturation);
    }
    if (lightness != 0) {
      l = lightness >= 0 ? l + (1 - l) * lightness : l * (1 + lightness);
    }
    return hslToRgb(h, clamp01(s), clamp01(l));
  }

  // --------------------------------------------------------------- CMYK ----

  /// Naive CMYK, with no profile and no ink behaviour.
  ///
  /// Selective colour is the only caller, and it needs a space where "add
  /// yellow to the reds" means something — not a printable separation. A real
  /// CMYK conversion needs a colour-managed pipeline the engine does not have.
  static (double, double, double, double) rgbToCmyk(ComposeRgb color) {
    final (r, g, b) = color;
    final double k = 1.0 - math.max(r, math.max(g, b));
    if (k >= 1 - 1e-6) {
      return (0, 0, 0, 1.0);
    }
    final double scale = 1 - k;
    return ((1 - r - k) / scale, (1 - g - k) / scale, (1 - b - k) / scale, k);
  }

  /// Converts normalized CMYK inks to a normalized RGB color.
  static ComposeRgb cmykToRgb(double c, double m, double y, double k) {
    final double scale = 1 - clamp01(k);
    return ((1 - clamp01(c)) * scale, (1 - clamp01(m)) * scale, (1 - clamp01(y)) * scale);
  }

  // -------------------------------------------------------- decomposition ----

  /// Splits [color] into the white, secondary and primary it is made of.
  ///
  /// Any RGB colour is an amount of white, plus an amount of one secondary
  /// (cyan, magenta or yellow), plus an amount of one primary. Both black and
  /// white and selective colour need exactly this: it is what lets "the reds"
  /// mean a region of colour space rather than a channel.
  ///
  /// Returns the white level, the secondary amount and its index, and the
  /// primary amount and its index. Primary indices are 0 red, 1 green, 2 blue;
  /// secondary indices are 0 cyan, 1 magenta, 2 yellow.
  static (double, double, int, double, int) decompose(ComposeRgb color) {
    final (r, g, b) = color;
    // Channels are ordered by comparison. Recovering the middle one as
    // `r + g + b - maximum - minimum` and matching it back with `==` fails
    // whenever the sum rounds, and then names the wrong secondary.
    final (int primary, double maximum, int secondary, double middle, double minimum) = r >= g && r >= b
        ? (g >= b ? (0, r, 2, g, b) : (0, r, 1, b, g))
        : g >= b
        ? (r >= b ? (1, g, 2, r, b) : (1, g, 0, b, r))
        : (r >= g ? (2, b, 1, r, g) : (2, b, 0, g, r));
    return (minimum, middle - minimum, secondary, maximum - middle, primary);
  }

  // ---------------------------------------------------------- adjustments ----

  /// Photoshop's black and white: six weights over the six colour ranges.
  ///
  /// [weights] is red, yellow, green, cyan, blue, magenta.
  static double blackAndWhite(ComposeRgb color, List<double> weights) {
    final (double white, double secondaryAmount, int secondary, double primaryAmount, int primary) = decompose(color);
    // Weight order interleaves primaries and secondaries: red, yellow, green,
    // cyan, blue, magenta. A primary sits at 2×index, a secondary between the
    // two primaries it is made of.
    const primaryWeight = [0, 2, 4];
    const secondaryWeight = [3, 5, 1];
    return white +
        secondaryAmount * weights[secondaryWeight[secondary]] +
        primaryAmount * weights[primaryWeight[primary]];
  }

  /// Boosts the colours that are least saturated, leaving the rest alone.
  ///
  /// That is the whole difference from plain saturation, and the reason it is
  /// the one to reach for on skin: what is already vivid does not get more so.
  static ComposeRgb vibrance(ComposeRgb color, {required double vibrance, required double saturation}) {
    final (r, g, b) = color;
    final double maximum = math.max(r, math.max(g, b));
    final double average = (r + g + b) / 3;
    final double current = clamp01((maximum - average) * 2);

    final double amount = saturation + vibrance * (1 - current);
    if (amount == 0) {
      return color;
    }

    final double grey = luminance(color);
    final double factor = 1 + amount;
    return (grey + (r - grey) * factor, grey + (g - grey) * factor, grey + (b - grey) * factor);
  }

  /// Tints [color] towards a filter colour, as a piece of glass would.
  static ComposeRgb photoFilter(
    ComposeRgb color,
    ComposeRgb filter, {
    required double density,
    required bool preserveLuminosity,
  }) {
    final (r, g, b) = color;
    final (fr, fg, fb) = filter;
    final ComposeRgb filtered = mix(color, (r * fr, g * fg, b * fb), density);
    return preserveLuminosity ? withLuminance(filtered, luminance(color)) : filtered;
  }

  /// Shifts the inks of the colour ranges [color] belongs to.
  ///
  /// [amounts] holds nine ranges of four values — cyan, magenta, yellow, black
  /// — in catalogue order: reds, yellows, greens, cyans, blues, magentas,
  /// whites, neutrals, blacks.
  static ComposeRgb selectiveColor(ComposeRgb color, List<double> amounts, {required bool absolute}) {
    final (double white, double secondaryAmount, int secondary, double primaryAmount, int primary) = decompose(color);
    final double maximum = white + secondaryAmount + primaryAmount;

    // Range order in the catalogue interleaves the two families, so a primary
    // and a secondary each map to their own slot.
    const primaryRange = [0, 2, 4];
    const secondaryRange = [3, 5, 1];

    final int primarySlot = primaryRange[primary];
    final int secondarySlot = secondaryRange[secondary];
    final double whites = white > 0.5 ? (white - 0.5) * 2 : 0;
    final double blacks = maximum < 0.5 ? (0.5 - maximum) * 2 : 0;
    final double neutrals = math.max(0, 1 - whites - blacks);

    var (double c, double m, double y, double k) = rgbToCmyk(color);
    // At most five ranges weigh in, visited in catalogue order because a
    // relative shift reads the ink the ranges before it left.
    for (var step = 0; step < 5; step++) {
      final int range = switch (step) {
        0 => math.min(primarySlot, secondarySlot),
        1 => math.max(primarySlot, secondarySlot),
        2 => 6,
        3 => 7,
        _ => 8,
      };
      final double weight = switch (range) {
        6 => whites,
        7 => neutrals,
        8 => blacks,
        _ => range == primarySlot ? primaryAmount : secondaryAmount,
      };
      if (weight <= 0) {
        continue;
      }
      final int offset = range * 4;
      // Relative shifts a proportion of the ink already there, so a range with
      // no cyan gains none; absolute adds the same amount everywhere.
      c += weight * (absolute ? amounts[offset] : c * amounts[offset]);
      m += weight * (absolute ? amounts[offset + 1] : m * amounts[offset + 1]);
      y += weight * (absolute ? amounts[offset + 2] : y * amounts[offset + 2]);
      k += weight * (absolute ? amounts[offset + 3] : k * amounts[offset + 3]);
    }
    return cmykToRgb(c, m, y, k);
  }

  /// Replaces the colours near [target] and leaves the rest alone.
  static ComposeRgb replaceColor(
    ComposeRgb color,
    ComposeRgb target, {
    required double fuzziness,
    required double hueTurns,
    required double saturation,
    required double lightness,
  }) {
    final (r, g, b) = color;
    final (tr, tg, tb) = target;
    final double distance = math.max((r - tr).abs(), math.max((g - tg).abs(), (b - tb).abs())) * 255;
    if (fuzziness <= 0) {
      return distance <= 0
          ? hueSaturation(color, hueTurns: hueTurns, saturation: saturation, lightness: lightness)
          : color;
    }

    final double weight = clamp01(1 - distance / fuzziness);
    if (weight <= 0) {
      return color;
    }
    // Feathered rather than binary: a hard cut-off leaves a visible edge
    // wherever the target colour shades into its surroundings.
    final ComposeRgb shifted = hueSaturation(color, hueTurns: hueTurns, saturation: saturation, lightness: lightness);
    return mix(color, shifted, weight);
  }

  /// The three tonal weights colour balance splits a channel into.
  ///
  /// The constants are GIMP's: they overlap enough that a shift in the shadows
  /// fades into the midtones instead of banding where the ranges meet.
  static (double, double, double) toneWeights(double value) {
    const a = 0.25;
    const b = 0.333;
    const scale = 0.7;
    final double shadows = clamp01((value - b) / -a + 0.5) * scale;
    final double midtones = clamp01((value - b) / a + 0.5) * clamp01((value + b - 1) / -a + 0.5) * scale;
    final double highlights = clamp01((value + b - 1) / a + 0.5) * scale;
    return (shadows, midtones, highlights);
  }
}

/// Reinhard's colour transfer, resolved once for a whole image.
///
/// Each channel is shifted so its mean lands on the reference's and scaled so
/// its spread matches. The 8-bit baker, the high-precision baker and frozen
/// adjustment layers all evaluate this one class, so a document gives the same
/// result whatever depth or path renders it.
final class MatchColorTransfer {
  /// The spread below which a channel counts as flat, in 0..1.
  ///
  /// A flat channel has no spread worth rescaling: dividing by it would blow
  /// its noise up by orders of magnitude, so only its level moves.
  static const double flatDeviation = 1e-4;

  /// The multiplier applied to the red channel.
  final double redScale;

  /// The multiplier applied to the green channel.
  final double greenScale;

  /// The multiplier applied to the blue channel.
  final double blueScale;

  /// The value added to the red channel after scaling.
  final double redOffset;

  /// The value added to the green channel after scaling.
  final double greenOffset;

  /// The value added to the blue channel after scaling.
  final double blueOffset;

  /// Scales the matched colour's luminance.
  final double luminanceScale;

  /// Mixes the result back towards the original colour, 0..1.
  final double fade;

  /// Whether the pixel's own luminance is held steady, taking only its colour.
  final bool neutralize;

  /// Resolves the transfer from the reference statistics to the target ones.
  ///
  /// Each list holds one value per red, green and blue channel, in 0..1.
  factory MatchColorTransfer({
    required List<double> sourceMean,
    required List<double> sourceDeviation,
    required List<double> targetMean,
    required List<double> targetDeviation,
    required double colorIntensity,
    required double luminanceScale,
    required double fade,
    required bool neutralize,
  }) {
    double scaleOf(int channel) => targetDeviation[channel] <= flatDeviation
        ? 1
        : sourceDeviation[channel] / targetDeviation[channel] * colorIntensity;
    final double redScale = scaleOf(0);
    final double greenScale = scaleOf(1);
    final double blueScale = scaleOf(2);
    return MatchColorTransfer._(
      redScale: redScale,
      greenScale: greenScale,
      blueScale: blueScale,
      redOffset: sourceMean[0] - targetMean[0] * redScale,
      greenOffset: sourceMean[1] - targetMean[1] * greenScale,
      blueOffset: sourceMean[2] - targetMean[2] * blueScale,
      luminanceScale: luminanceScale,
      fade: fade,
      neutralize: neutralize,
    );
  }

  /// Initializes a transfer from its resolved coefficients.
  const MatchColorTransfer._({
    required this.redScale,
    required this.greenScale,
    required this.blueScale,
    required this.redOffset,
    required this.greenOffset,
    required this.blueOffset,
    required this.luminanceScale,
    required this.fade,
    required this.neutralize,
  });

  /// Transfers [original], without clamping the result.
  ComposeRgb apply(ComposeRgb original) {
    final (double red, double green, double blue) = original;
    ComposeRgb color = (red * redScale + redOffset, green * greenScale + greenOffset, blue * blueScale + blueOffset);
    if (neutralize) {
      // Hold the pixel's own brightness and take only the colour, which is
      // what makes this remove a cast rather than relight the picture.
      color = AdjustmentOps.withLuminance(color, AdjustmentOps.luminance(original));
    }
    if (luminanceScale != 1) {
      color = AdjustmentOps.withLuminance(color, AdjustmentOps.luminance(color) * luminanceScale);
    }
    if (fade > 0) {
      color = AdjustmentOps.mix(color, original, fade);
    }
    return color;
  }
}
