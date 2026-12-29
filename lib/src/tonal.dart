import 'dart:math' as math;
import 'dart:typed_data';

import 'package:compose/src/blend.dart';
import 'package:compose/src/coverage.dart';

/// Split shadow and highlight handles controlling a layer's visibility.
final class ToneRange {
  /// Start of the shadow transition.
  final double shadowStart;

  /// End of the shadow transition.
  final double shadowEnd;

  /// Start of the highlight transition.
  final double highlightStart;

  /// End of the highlight transition.
  final double highlightEnd;

  /// Defines the four ordered handles, with a fully open range by default.
  const ToneRange({this.shadowStart = 0, this.shadowEnd = 0, this.highlightStart = 1, this.highlightEnd = 1})
    : assert(
        0 <= shadowStart &&
            shadowStart <= shadowEnd &&
            shadowEnd <= highlightStart &&
            highlightStart <= highlightEnd &&
            highlightEnd <= 1,
      );

  /// Returns the opacity multiplier at a straight working-space sample.
  double coverage(double value) {
    final double tone = value.clamp(0, 1);
    final double shadow = shadowEnd <= shadowStart
        ? (tone < shadowStart ? 0 : 1)
        : ((tone - shadowStart) / (shadowEnd - shadowStart)).clamp(0, 1);
    final double highlight = highlightEnd <= highlightStart
        ? (tone > highlightEnd ? 0 : 1)
        : ((highlightEnd - tone) / (highlightEnd - highlightStart)).clamp(0, 1);
    return math.min(shadow, highlight);
  }
}

/// One pair of Blend If ranges for the fill and its underlying colour.
final class TonePair {
  /// Source range.
  final ToneRange source;

  /// Backdrop range.
  final ToneRange underlying;

  /// Pairs two independently adjustable tone ranges.
  const TonePair({this.source = const ToneRange(), this.underlying = const ToneRange()});

  /// Evaluates both ranges at the selected source and backdrop tone.
  double coverage(double top, double base) => source.coverage(top) * underlying.coverage(base);
}

/// Luminance and channel criteria for Blend If, in working RGB.
final class BlendGate {
  /// Luminance ranges.
  final TonePair gray;

  /// Red ranges.
  final TonePair red;

  /// Green ranges.
  final TonePair green;

  /// Blue ranges.
  final TonePair blue;

  /// Leaves all channels open unless restricted.
  const BlendGate({
    this.gray = const TonePair(),
    this.red = const TonePair(),
    this.green = const TonePair(),
    this.blue = const TonePair(),
  });

  /// Multiplies the initial amount in channel order without intermediate rounding.
  double apply(ComposeRgb top, ComposeRgb base, {double amount = 1}) =>
      amount *
      gray.coverage(
        AlphaCoverage.luminance(top.$1, top.$2, top.$3),
        AlphaCoverage.luminance(base.$1, base.$2, base.$3),
      ) *
      red.coverage(top.$1, base.$1) *
      green.coverage(top.$2, base.$2) *
      blue.coverage(top.$3, base.$3);

  /// Evaluates the gate for premultiplied working RGBA planes.
  ///
  /// Transparent pixels count as black.
  Float64List coverage(Float64List top, Float64List base) {
    if (top.length != base.length || top.length % 4 != 0) throw ArgumentError('Expected matching RGBA planes.');
    ComposeRgb straight(Float64List data, int offset) {
      final double alpha = data[offset + 3];
      return alpha <= 0 ? (0, 0, 0) : (data[offset] / alpha, data[offset + 1] / alpha, data[offset + 2] / alpha);
    }

    return Float64List.fromList([
      for (int offset = 0; offset < top.length; offset += 4) apply(straight(top, offset), straight(base, offset)),
    ]);
  }

  /// Applies a working-space gate to a premultiplied process plane.
  ///
  /// The working colours are straight RGBA. The output may have any number
  /// of native channels, including separate CMYK inks.
  void mask(Float64List pixels, {required int channels, required Float64List top, required Float64List base}) {
    if (channels < 2 ||
        top.length != base.length ||
        top.length % 4 != 0 ||
        pixels.length != top.length ~/ 4 * channels) {
      throw ArgumentError('Mismatched working planes.');
    }
    for (int i = 0; i < top.length; i += 4) {
      final double amount = apply((top[i], top[i + 1], top[i + 2]), (base[i], base[i + 1], base[i + 2]));
      for (int channel = 0; channel < channels; channel++) {
        pixels[i ~/ 4 * channels + channel] *= amount;
      }
    }
  }
}
