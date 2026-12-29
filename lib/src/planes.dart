import 'dart:typed_data';

import 'package:compose/src/blend.dart';
import 'package:compose/src/blending.dart';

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

  /// Reads the silhouette before applying any effects or group opacity.
  static Float64List alpha(Float64List pixels, int channels, {double opacity = 1}) {
    if (channels < 2 || pixels.length % channels != 0) {
      throw ArgumentError('Invalid pixel layout.');
    }
    final Float64List coverage = Float64List(pixels.length ~/ channels);
    for (int i = 0; i < coverage.length; i++) {
      coverage[i] = pixels[(i + 1) * channels - 1] * opacity;
    }
    return coverage;
  }

  /// Erases a knockout shape from all premultiplied components.
  static void erase(Float64List pixels, Float64List shape, int channels) {
    if (channels < 2 || pixels.length != shape.length * channels) {
      throw ArgumentError('Invalid knockout shape.');
    }
    for (int i = 0; i < pixels.length; i++) {
      pixels[i] *= 1 - shape[i ~/ channels];
    }
  }

  /// Interpolates a changed backdrop through a clipping or pass-through mask.
  ///
  /// The changed plane already contains the original backdrop. Source-over
  /// would apply its alpha twice.
  static Float64List interpolate(
    Float64List destination,
    Float64List changed, {
    required int channels,
    Float64List? coverage,
    double opacity = 1,
  }) {
    _validate(destination, changed, channels, coverage);
    for (int i = 0; i < destination.length; i++) {
      final double amount = (coverage?[i ~/ channels] ?? 1) * opacity;
      destination[i] += (changed[i] - destination[i]) * amount;
    }
    return destination;
  }

  /// Prepares an adjusted backdrop for replacement while retaining its original alpha at blend time.
  static Float64List replacement(Float64List changed, int channels) {
    if (channels < 2 || changed.length % channels != 0) {
      throw ArgumentError('Invalid pixel layout.');
    }
    for (int offset = 0; offset < changed.length; offset += channels) {
      final double alpha = changed[offset + channels - 1];
      if (alpha > 0) {
        for (int channel = 0; channel < channels - 1; channel++) {
          changed[offset + channel] /= alpha;
        }
      }
      changed[offset + channels - 1] = 1;
    }
    return changed;
  }

  /// Restores excluded channels of straight working RGBA after effects.
  ///
  /// Preserve the original premultiplied contribution when the new alpha differs.
  static void restoreChannels(
    Float64List after,
    Float64List before, {
    required bool red,
    required bool green,
    required bool blue,
  }) {
    _validate(after, before, 4, null);
    for (int offset = 0; offset < after.length; offset += 4) {
      final double alpha = after[offset + 3];
      if (alpha <= 0) {
        continue;
      }
      final double ratio = before[offset + 3] / alpha;
      if (!red) {
        after[offset] = before[offset] * ratio;
      }
      if (!green) {
        after[offset + 1] = before[offset + 1] * ratio;
      }
      if (!blue) {
        after[offset + 2] = before[offset + 2] * ratio;
      }
    }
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
      if (alpha <= 0 || preserveAlpha && baseAlpha <= 0) {
        continue;
      }
      final double weight = alpha / originalAlpha * (preserveAlpha ? baseAlpha : 1);
      for (int channel = 0; channel < alphaIndex; channel++) {
        destination[offset + channel] = destination[offset + channel] * (1 - alpha) + source[offset + channel] * weight;
      }
      destination[offset + alphaIndex] = preserveAlpha ? baseAlpha : alpha + baseAlpha * (1 - alpha);
    }
    return destination;
  }

  /// Blends two equally sized alpha-last regions, returning the modified destination.
  ///
  /// [left] and [top] locate the top-left pixel in document coordinates.
  /// [maximum] bounds separable blends before opacity, allowing extended RGB.
  /// Use [subtractive] for ink channels. Whole-colour modes require additive
  /// RGB and must be converted by the caller when a device profile is involved.
  /// [backdrop] supplies the colours seen by the blend function when they
  /// differ from [destination], such as those below the layer's own shadow.
  static Float64List blend(
    Float64List destination,
    Float64List source, {
    required int width,
    int channels = 4,
    bool subtractive = false,
    int left = 0,
    int top = 0,
    ComposeMode mode = .normal,
    double opacity = 1,
    bool preserveAlpha = false,
    Float64List? coverage,
    Float64List? backdrop,
    double maximum = 1,
  }) {
    if (channels < 2 || width < 1 || destination.length % (width * channels) != 0) {
      throw ArgumentError.value(width, 'width');
    }
    if (mode == .normal) {
      return over(
        destination,
        source,
        channels: channels,
        opacity: opacity,
        coverage: coverage,
        preserveAlpha: preserveAlpha,
      );
    }
    _validate(destination, source, channels, coverage);
    if (backdrop != null) {
      _validate(destination, backdrop, channels, null);
    }
    final Float64List reference = backdrop ?? destination;
    final int last = channels - 1;
    final bool whole = BlendMath.usesWholeColor(mode);
    if (whole && (channels != 4 || subtractive)) {
      throw ArgumentError('Whole-colour blending requires additive RGB.');
    }
    for (int offset = 0; offset < destination.length; offset += channels) {
      final int pixel = offset ~/ channels;
      final double original = source[offset + last];
      final double base = destination[offset + last];
      final double alpha = original * opacity * (coverage?[pixel] ?? 1);
      if (alpha <= 0 || preserveAlpha && base <= 0) {
        continue;
      }
      if (mode == .dissolve) {
        if (BlendMath.dissolveNoise(left + pixel % width, top + pixel ~/ width) >= alpha) {
          continue;
        }
        final double weight = 1 / original * (preserveAlpha ? base : 1);
        for (int c = 0; c < last; c++) {
          destination[offset + c] = source[offset + c] * weight;
        }
        destination[offset + last] = preserveAlpha ? base : 1;
        continue;
      }
      final double below = reference[offset + last];
      final ComposeRgb? rgb = whole ? BlendMath.blend(mode, _straight(reference, offset, below), _straight(source, offset, original)) : null;
      for (int c = 0; c < last; c++) {
        final double upper = source[offset + c] / original;
        final double lower = below == 0 ? 0 : reference[offset + c] / below;
        final double mixed = rgb == null
            ? (subtractive ? 1 - BlendMath.blendComponent(mode, 1 - lower, 1 - upper) : BlendMath.blendComponent(mode, lower, upper, maximum: maximum))
            : (c == 0
                  ? rgb.$1
                  : c == 1
                  ? rgb.$2
                  : rgb.$3);
        destination[offset + c] = preserveAlpha ? destination[offset + c] * (1 - alpha) + mixed * alpha * base : destination[offset + c] * (1 - alpha) + alpha * ((1 - below) * upper + below * mixed);
      }
      destination[offset + last] = preserveAlpha ? base : alpha + base * (1 - alpha);
    }
    return destination;
  }

  /// Blends two regions with the encodings and alpha rules of [rules].
  ///
  /// The other parameters have the same meaning as in [blend]. Whole-colour
  /// modes require additive RGB or an explicit [LayerBlending.function].
  ///
  /// [gate] adjusts the opacity of a pixel from the straight colours of the
  /// backdrop and the source. [restore] changes a straight result from the
  /// backdrop colour and its share of the resulting alpha.
  static Float64List blendInSpaces(
    Float64List destination,
    Float64List source, {
    required LayerBlending rules,
    required int width,
    int channels = 4,
    bool subtractive = false,
    int left = 0,
    int top = 0,
    ComposeMode mode = .normal,
    double opacity = 1,
    bool preserveAlpha = false,
    Float64List? coverage,
    Float64List? backdrop,
    double maximum = 1,
    double Function(List<double> base, List<double> top, double amount)? gate,
    List<double> Function(List<double> result, List<double> base, double share)? restore,
  }) {
    if (channels < 2 || width < 1 || destination.length % (width * channels) != 0) {
      throw ArgumentError.value(width, 'width');
    }
    _validate(destination, source, channels, coverage);
    if (backdrop != null) {
      _validate(destination, backdrop, channels, null);
    }
    final BlendFunction? function = rules.function;
    final bool whole = function == null && BlendMath.usesWholeColor(mode);
    if (whole && (channels != 4 || subtractive)) {
      throw ArgumentError('Whole-colour blending requires additive RGB.');
    }
    final bool keepAlpha = preserveAlpha || rules.clipToBackdrop;
    final Float64List reference = backdrop ?? destination;
    final int last = channels - 1;
    final TransferCurve(:ComponentTransfer linearize, :ComponentTransfer encode) = rules.transfer;

    /// Reads one straight pixel, or zeros where it is transparent.
    List<double> straight(Float64List data, int offset, double alpha) => [
      for (int c = 0; c < last; c++)
        if (alpha == 0) 0 else data[offset + c] / alpha,
    ];

    /// Prepares the components received by the blend formula.
    List<double> operand(List<double> color) => rules.linearBlend ? [for (int c = 0; c < last; c++) linearize(color[c], c)] : color;

    /// Applies the formula of the layer.
    List<double> mix(List<double> base, List<double> top) {
      if (function != null) {
        return function(base, top);
      }
      if (mode == .normal || mode == .dissolve) {
        return top;
      }
      if (whole) {
        final ComposeRgb rgb = BlendMath.blend(mode, (base[0], base[1], base[2]), (top[0], top[1], top[2]));
        return [rgb.$1, rgb.$2, rgb.$3];
      }
      return [
        for (int c = 0; c < last; c++)
          if (subtractive) 1 - BlendMath.blendComponent(mode, 1 - base[c], 1 - top[c]) else BlendMath.blendComponent(mode, base[c], top[c], maximum: maximum),
      ];
    }

    for (int offset = 0; offset < destination.length; offset += channels) {
      final int pixel = offset ~/ channels;
      final double original = source[offset + last];
      final double baseAlpha = destination[offset + last];
      final double below = reference[offset + last];
      final List<double> upper = straight(source, offset, original);
      final List<double> lower = straight(destination, offset, baseAlpha);
      final List<double> seen = identical(reference, destination) ? lower : straight(reference, offset, below);
      double amount = opacity * (coverage?[pixel] ?? 1);
      if (gate != null) {
        amount = gate(seen, upper, amount);
      }
      final double shared = (original < baseAlpha ? original : baseAlpha) * amount;
      final double legacy = baseAlpha + (1 - baseAlpha) * shared;
      double alpha = rules.legacyAlpha ? (legacy == 0 ? 0 : shared / legacy) : original * amount;
      if (alpha <= 0 || keepAlpha && baseAlpha <= 0) {
        continue;
      }
      if (mode == .dissolve) {
        if (BlendMath.dissolveNoise(left + pixel % width, top + pixel ~/ width) >= alpha) {
          continue;
        }
        alpha = 1;
      }
      final double resultAlpha = keepAlpha ? baseAlpha : alpha + baseAlpha * (1 - alpha);
      final List<double> mixed = mix(operand(seen), operand(upper));
      final bool linear = rules.linearComposite;
      for (int c = 0; c < last; c++) {
        final double stored = rules.linearBlend ? encode(mixed[c], c) : mixed[c];
        final double over = linear ? linearize(upper[c], c) : upper[c];
        final double under = linear ? linearize(lower[c], c) : lower[c];
        final double overlap = linear ? linearize(stored, c) : stored;
        final double premultiplied = keepAlpha ? baseAlpha * (under * (1 - alpha) + overlap * alpha) : under * baseAlpha * (1 - alpha) + alpha * ((1 - below) * over + below * overlap);
        final double value = resultAlpha == 0 ? 0 : premultiplied / resultAlpha;
        destination[offset + c] = (linear ? encode(value, c) : value) * resultAlpha;
      }
      destination[offset + last] = resultAlpha;
      if (restore == null) {
        continue;
      }
      final List<double> restored = restore(
        straight(destination, offset, resultAlpha),
        seen,
        baseAlpha / resultAlpha,
      );
      for (int c = 0; c < last; c++) {
        destination[offset + c] = restored[c] * resultAlpha;
      }
    }
    return destination;
  }

  /// Reads RGB without dividing a transparent pixel by zero.
  static ComposeRgb _straight(Float64List data, int index, double alpha) => alpha == 0 ? (0, 0, 0) : (data[index] / alpha, data[index + 1] / alpha, data[index + 2] / alpha);

  /// Rejects inconsistent planes before modifying the caller's destination.
  static void _validate(Float64List destination, Float64List source, int channels, Float64List? coverage) {
    if (channels < 2 || destination.length != source.length || source.length % channels != 0 || coverage != null && coverage.length * channels != source.length) {
      throw ArgumentError('Incompatible composition planes.');
    }
  }
}
