import 'dart:typed_data';

import 'package:compose/src/blend.dart';

/// In-place operations on premultiplied floating components with alpha last.
///
/// Callers convert to a common colour space first. No intermediate is rounded
/// to the precision of the output file.
abstract final class CompositePlanes {
  /// Applies a single mask to every component, including alpha.
  static Float64List mask(Float64List pixels, Float64List coverage, int channels, {double opacity = 1}) {
    if (channels < 2 || pixels.length != coverage.length * channels) {
      throw ArgumentError('Coverage and pixel dimensions disagree.');
    }
    for (int offset = 0; offset < pixels.length; offset++) {
      pixels[offset] *= coverage[offset ~/ channels] * opacity;
    }
    return pixels;
  }

  /// Places a source over a destination in RGB, gray or multichannel space.
  ///
  /// With [preserveAlpha] only existing destination coverage receives paint.
  static Float64List over(
    Float64List destination,
    Float64List source, {
    int channels = 4,
    double opacity = 1,
    bool preserveAlpha = false,
    Float64List? coverage,
  }) {
    _validate(destination, source, channels, coverage);
    final int alphaIndex = channels - 1;
    for (int offset = 0; offset < destination.length; offset += channels) {
      final double originalAlpha = source[offset + alphaIndex];
      final double alpha = originalAlpha * opacity * (coverage?[offset ~/ channels] ?? 1);
      final double baseAlpha = destination[offset + alphaIndex];
      if (alpha <= 0 || preserveAlpha && baseAlpha <= 0) continue;
      final double weight = alpha / originalAlpha * (preserveAlpha ? baseAlpha : 1);
      for (int channel = 0; channel < alphaIndex; channel++) {
        destination[offset + channel] = destination[offset + channel] * (1 - alpha) + source[offset + channel] * weight;
      }
      destination[offset + alphaIndex] = preserveAlpha ? baseAlpha : alpha + baseAlpha * (1 - alpha);
    }
    return destination;
  }

  /// Blends two equally sized RGBA regions, returning the modified destination.
  ///
  /// [left] and [top] locate the top-left pixel in document coordinates.
  /// [maximum] bounds separable blends before opacity, allowing extended RGB.
  static Float64List blend(
    Float64List destination,
    Float64List source, {
    required int width,
    int left = 0,
    int top = 0,
    ComposeMode mode = .normal,
    double opacity = 1,
    bool preserveAlpha = false,
    Float64List? coverage,
    double maximum = 1,
  }) {
    if (width < 1 || destination.length % (width * 4) != 0) {
      throw ArgumentError.value(width, 'width');
    }
    if (mode == .normal) {
      return over(destination, source, opacity: opacity, coverage: coverage, preserveAlpha: preserveAlpha);
    }
    _validate(destination, source, 4, coverage);
    final bool whole = BlendMath.usesWholeColor(mode);
    for (int offset = 0; offset < destination.length; offset += 4) {
      final int pixel = offset ~/ 4;
      final double original = source[offset + 3];
      final double base = destination[offset + 3];
      double alpha = original * opacity * (coverage?[pixel] ?? 1);
      if (alpha <= 0 || preserveAlpha && base <= 0) continue;
      if (mode == .dissolve) {
        if (BlendMath.dissolveNoise(left + pixel % width, top + pixel ~/ width) >= alpha) continue;
        alpha = 1;
      }
      final ComposeRgb? rgb = whole
          ? BlendMath.blend(mode, _straight(destination, offset, base), _straight(source, offset, original))
          : null;
      for (int c = 0; c < 3; c++) {
        final double upper = source[offset + c] / original;
        final double lower = base == 0 ? 0 : destination[offset + c] / base;
        final double mixed = rgb == null
            ? (mode == .dissolve ? upper : BlendMath.blendComponent(mode, lower, upper, maximum: maximum))
            : (c == 0
                  ? rgb.$1
                  : c == 1
                  ? rgb.$2
                  : rgb.$3);
        destination[offset + c] = preserveAlpha
            ? destination[offset + c] * (1 - alpha) + mixed * alpha * base
            : destination[offset + c] * (1 - alpha) + alpha * ((1 - base) * upper + base * mixed);
      }
      destination[offset + 3] = preserveAlpha ? base : alpha + base * (1 - alpha);
    }
    return destination;
  }

  /// Reads RGB without dividing a transparent pixel by zero.
  static ComposeRgb _straight(Float64List data, int index, double alpha) =>
      alpha == 0 ? (0, 0, 0) : (data[index] / alpha, data[index + 1] / alpha, data[index + 2] / alpha);

  /// Rejects inconsistent planes before modifying the caller's destination.
  static void _validate(Float64List destination, Float64List source, int channels, Float64List? coverage) {
    if (channels < 2 ||
        destination.length != source.length ||
        source.length % channels != 0 ||
        coverage != null && coverage.length * channels != source.length) {
      throw ArgumentError('Incompatible composition planes.');
    }
  }
}
