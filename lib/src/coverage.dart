import 'dart:math' as math;
import 'dart:typed_data';

/// Checks plane geometry before allocating a work buffer.
void _check(Float64List samples, int width, int height) {
  if (width < 0 || height < 0 || samples.length != width * height) {
    throw ArgumentError('Expected one coverage sample per pixel.');
  }
}

/// Operations on one floating coverage sample per pixel.
abstract final class AlphaCoverage {
  /// Rec. 709 luminance of the supplied components, retaining any premultiplication.
  static double luminance(double red, double green, double blue) => red * 0.2126 + green * 0.7152 + blue * 0.0722;

  /// Converts premultiplied grayscale or RGB masks to one coverage per pixel.
  ///
  /// With a white backing, transparent pixels contribute the missing luminance.
  static Float64List mask(
    Float64List pixels, {
    required int channels,
    bool whiteBackground = false,
    bool inverted = false,
  }) {
    if ((channels != 2 && channels != 4) || pixels.length % channels != 0) {
      throw ArgumentError('Expected grayscale-alpha or RGBA mask samples.');
    }
    final Float64List coverage = Float64List(pixels.length ~/ channels);
    for (int i = 0; i < coverage.length; i++) {
      final int base = i * channels;
      double value = channels == 2 ? pixels[base] : luminance(pixels[base], pixels[base + 1], pixels[base + 2]);
      if (whiteBackground) {
        value += 1 - pixels[base + channels - 1];
      }
      value = value.clamp(0, 1);
      coverage[i] = inverted ? 1 - value : value;
    }
    return coverage;
  }

  /// Weakens the mask after feathering and mapping to the target grid.
  static Float64List density(Float64List coverage, double amount) {
    for (int pixel = 0; pixel < coverage.length; pixel++) {
      coverage[pixel] = 1 - amount + amount * coverage[pixel];
    }
    return coverage;
  }

  /// Intersects coverage with another silhouette, optionally taking its exterior.
  static void intersect(Float64List coverage, Float64List mask, {bool outside = false}) {
    if (coverage.length != mask.length) {
      throw ArgumentError('Mismatched mask sizes.');
    }
    for (int pixel = 0; pixel < coverage.length; pixel++) {
      coverage[pixel] *= outside ? 1 - mask[pixel] : mask[pixel];
    }
  }

  /// Expands or contracts alpha with a separable rectangular neighbourhood.
  ///
  /// A monotone index queue visits each finite coverage sample at most twice
  /// per axis, independent of radius. Exterior samples remain transparent.
  static Float64List morphology(Float64List alpha, int width, int height, double radius, {bool shrink = false}) {
    _check(alpha, width, height);
    if (!radius.isFinite) {
      throw ArgumentError.value(radius, 'radius');
    }
    if (radius <= 0 || alpha.isEmpty) {
      return Float64List.fromList(alpha);
    }
    final int reach = math.min(radius.ceil(), math.max(width, height));
    final Float64List horizontal = Float64List(alpha.length);
    final Float64List output = Float64List(alpha.length);
    final Int32List queue = Int32List(math.max(width, height));
    for (int y = 0; y < height; y++) {
      _extremaLine(alpha, horizontal, queue, y * width, 1, width, reach, shrink);
    }
    for (int x = 0; x < width; x++) {
      _extremaLine(horizontal, output, queue, x, width, height, reach, shrink);
    }
    return output;
  }

  /// Slides one extremum over a row or column without allocating per pixel.
  static void _extremaLine(
    Float64List input,
    Float64List output,
    Int32List queue,
    int start,
    int stride,
    int length,
    int reach,
    bool shrink,
  ) {
    int head = 0;
    int tail = 0;
    int next = 0;
    for (int position = 0; position < length; position++) {
      final int end = math.min(length - 1, position + reach);
      while (next <= end) {
        final double sample = input[start + next * stride];
        while (tail > head) {
          final double previous = input[start + queue[tail - 1] * stride];
          // compareTo retains the original min/max convention for signed zero.
          final int order = sample.compareTo(previous);
          if (shrink ? order > 0 : order < 0) {
            break;
          }
          tail--;
        }
        queue[tail++] = next++;
      }
      while (queue[head] < position - reach) {
        head++;
      }
      final double sample = input[start + queue[head] * stride];
      output[start + position * stride] = shrink ? math.min(position < reach || position + reach >= length ? 0 : 1, sample) : math.max(0, sample);
    }
  }

  /// Produces a stroke band using alpha compositing rather than subtraction.
  static Float64List stroke(Float64List alpha, int width, int height, double grow, double shrink) {
    final Float64List outer = morphology(alpha, width, height, grow);
    final Float64List inner = morphology(alpha, width, height, shrink, shrink: true);
    for (int pixel = 0; pixel < outer.length; pixel++) {
      outer[pixel] *= 1 - inner[pixel];
    }
    return outer;
  }

  /// Blurs coverage with a normalized, separable Gaussian and transparent edges.
  static Float64List gaussian(Float64List input, int width, int height, double sigma) {
    _check(input, width, height);
    if (sigma <= 0) {
      return input;
    }
    final GaussianPass pass = GaussianPass(input, width, height, sigma);
    pass.advance(height);
    return pass.output;
  }
}

/// Owns both separable passes so a browser yield never changes sampling.
final class GaussianPass {
  /// Original, unmodified coverage.
  final Float64List input;

  /// Number of samples in a scanline.
  final int width;

  /// Number of scanlines.
  final int height;

  /// Three standard deviations on either side of the current pixel.
  final int radius;

  /// Normalized coefficients in the original summation order.
  final Float64List weights;

  /// First-pass coverage.
  final Float64List horizontal;

  /// Final coverage.
  final Float64List output;

  /// Next output row to evaluate.
  int _next = 0;

  /// First row outside the completed horizontal pass.
  int _prepared = 0;

  /// Number of repeated scanlines immediately before the newest row.
  int _sameRows = 0;

  /// Allocates one intermediate plane and one result.
  factory GaussianPass(Float64List input, int width, int height, double sigma) {
    _check(input, width, height);
    if (!sigma.isFinite || sigma <= 0 || sigma > 65536) {
      throw ArgumentError.value(sigma, 'sigma');
    }
    return GaussianPass._(input, width, height, sigma);
  }

  /// Allocates reusable buffers for validated geometry.
  GaussianPass._(this.input, this.width, this.height, double sigma)
    : radius = (sigma * 3).ceil(),
      weights = _weights(sigma),
      horizontal = Float64List(input.length),
      output = Float64List(input.length);

  /// Normalizes once for both axes.
  static Float64List _weights(double sigma) {
    final int radius = (sigma * 3).ceil();
    final Float64List weights = Float64List(2 * radius + 1);
    for (int index = -radius; index <= radius; index++) {
      weights[index + radius] = math.exp(-index * index / (2 * sigma * sigma));
    }
    final double sum = weights.fold(0, (total, value) => total + value);
    for (int index = 0; index < weights.length; index++) {
      weights[index] /= sum;
    }
    return weights;
  }

  /// Completes rows up to [end], retaining the horizontal halo between slices.
  void advance(int end) {
    RangeError.checkValueInInterval(end, _next, height, 'end');
    for (; _next < end; _next++) {
      final int last = _next + radius;
      while (_prepared <= last && _prepared < height) {
        _horizontalRow(_prepared++);
      }
      // Both vertical windows must be complete and identical to reuse a row.
      if (last < height && _sameRows > 2 * radius) {
        output.setRange(_next * width, (_next + 1) * width, output, (_next - 1) * width);
      } else {
        _verticalRow(_next);
      }
    }
  }

  /// Reuses identical scanlines, common in masks with flat interiors.
  void _horizontalRow(int y) {
    final int row = y * width;
    if (y > 0 && _matchesPreviousRow(input, row, width)) {
      horizontal.setRange(row, row + width, horizontal, row - width);
      _sameRows++;
    } else {
      _sameRows = 0;
      for (int x = 0; x < width; x++) {
        final int end = math.min(radius, width - x - 1);
        double value = 0;
        for (int dx = math.max(-radius, -x); dx <= end; dx++) {
          value += input[row + x + dx] * weights[dx + radius];
        }
        horizontal[row + x] = value;
      }
    }
  }

  /// Detects repeated scanlines without allocating row views.
  static bool _matchesPreviousRow(Float64List input, int row, int width) {
    for (int x = 0; x < width; x++) {
      if (input[row + x] != input[row - width + x]) {
        return false;
      }
    }
    return true;
  }

  /// Accumulates contiguous scanlines in the original coefficient order.
  void _verticalRow(int y) {
    final int start = math.max(-radius, -y);
    final int end = math.min(radius, height - y - 1);
    final int row = y * width;
    for (int dy = start; dy <= end; dy++) {
      final double weight = weights[dy + radius];
      final int source = (y + dy) * width;
      for (int x = 0; x < width; x++) {
        output[row + x] += horizontal[source + x] * weight;
      }
    }
  }
}
