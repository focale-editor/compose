import 'dart:math' as math;
import 'dart:typed_data';

import 'package:compose/src/sampling.dart';

/// Geometry of a continuous gradient before sampling its colour stops.
enum GradientField {
  /// Signed distance along the gradient line.
  linear,

  /// Symmetric linear gradient about the start point.
  reflected,

  /// Normalized distance to the centre.
  radial,

  /// One revolution around the start point.
  angled,

  /// Manhattan distance in the rotated gradient basis.
  diamond;

  /// Rotation used by the diamond construction.
  static final double _sqrt2 = math.sqrt(2);

  /// Returns an unclamped parameter at a displacement from the start point.
  double position(double x, double y, double dx, double dy) {
    final double squareLength = dx * dx + dy * dy;
    if (squareLength == 0) {
      return 0;
    }
    switch (this) {
      case .linear:
        return (x * dx + y * dy) / squareLength;
      case .reflected:
        return ((x * dx + y * dy) / squareLength).abs();
      case .radial:
        return math.sqrt(x * x + y * y) / math.sqrt(squareLength);
      case .angled:
        return ((math.atan2(y, x) - math.atan2(dy, dx)) / (2 * math.pi)) % 1;
      case .diamond:
        final double angle = math.atan2(dy, dx);
        final double cosA = math.cos(-angle);
        final double sinA = math.sin(-angle);
        final double lx = x * cosA - y * sinA;
        final double ly = x * sinA + y * cosA;
        final double u = (lx + ly) / _sqrt2;
        final double v = (lx - ly) / _sqrt2;
        return math.max(u.abs(), v.abs()) / (math.sqrt(squareLength) / _sqrt2);
    }
  }

  /// Deterministic one-byte dither in the authored coordinate frame.
  static double dither(double left, double top) {
    final int x = left.floor() & 15;
    final int y = top.floor() & 15;
    final int hash = (x * 73 + y * 151 + x * y * 37 + (x ^ y) * 19) & 255;
    return hash < 128 ? 254 / 255 : 1;
  }
}

/// A rectangle in the coordinates of a fill, with exclusive far edges.
typedef FillBounds = ({double left, double top, double right, double bottom});

/// Writes the straight components of a fill, then its alpha, into [sample].
///
/// [x] and [y] locate the pixel centre in the coordinates of the fill.
/// [outputX] and [outputY] locate it on the output grid, where dithering must
/// stay fixed whatever the transform.
typedef FillSampler = void Function(double x, double y, double outputX, double outputY, Float64List sample);

/// Writes the straight components of a gradient, then its alpha.
///
/// The position goes from zero to one.
typedef RampSampler = void Function(double position, Float64List sample);

/// Floating fill operations after the caller has resolved the colour space.
abstract final class PlaneFill {
  /// Fills a premultiplied plane with a straight process colour and optional mask.
  static Float64List solid(Float64List output, List<double> color, double opacity, {Float64List? coverage}) {
    final int channels = color.length + 1;
    if (color.isEmpty || output.length % channels != 0 || coverage != null && coverage.length * channels != output.length) {
      throw ArgumentError('Invalid colour or coverage plane.');
    }
    for (int offset = 0; offset < output.length; offset += channels) {
      final double alpha = opacity * (coverage?[offset ~/ channels] ?? 1);
      for (int channel = 0; channel < color.length; channel++) {
        output[offset + channel] = color[channel] * alpha;
      }
      output[offset + color.length] = alpha;
    }
    return output;
  }

  /// Evaluates a procedural fill at every pixel centre of [region].
  ///
  /// The output is premultiplied. Pixels outside [clip] keep their value.
  static Float64List generate(
    Float64List output, {
    required int channels,
    required SampleGrid region,
    required FillSampler sample,
    InverseTransform inverse = const InverseTransform(),
    FillBounds? clip,
  }) {
    final int width = region.width;
    if (channels < 2 || output.length != width * region.height * channels) {
      throw ArgumentError('The output does not match the fill region.');
    }
    final Float64List straight = Float64List(channels);
    int offset = 0;
    for (int row = 0; row < region.height; row++) {
      final double py = region.top + row + 0.5;
      for (int column = 0; column < width; column++, offset += channels) {
        final double px = region.left + column + 0.5;
        // Apply translation last to keep tile boundaries numerically stable.
        final double x = inverse.a * px + inverse.c * py + inverse.tx;
        final double y = inverse.b * px + inverse.d * py + inverse.ty;
        if (clip != null && !(x >= clip.left && x < clip.right && y >= clip.top && y < clip.bottom)) {
          continue;
        }
        sample(x, y, px, py, straight);
        _store(output, offset, straight, straight[channels - 1]);
      }
    }
    return output;
  }

  /// Colours a glow by mapping its coverage onto a gradient.
  ///
  /// Full coverage reads the start of the gradient. [jitter] displaces each
  /// position with noise tied to the output grid. The gradient alpha replaces
  /// the coverage, apart from a short fade along its outer edge.
  static Float64List ramp(
    Float64List coverage, {
    required int channels,
    required SampleGrid region,
    required RampSampler sample,
    double jitter = 0,
  }) {
    if (channels < 2 || coverage.length != region.width * region.height) {
      throw ArgumentError('The coverage does not match the ramp region.');
    }
    final Float64List output = Float64List(coverage.length * channels);
    final Float64List straight = Float64List(channels);
    final int left = region.left.toInt();
    final int top = region.top.toInt();
    for (int pixel = 0; pixel < coverage.length; pixel++) {
      if (coverage[pixel] <= 0) {
        continue;
      }
      final int x = left + pixel % region.width;
      final int y = top + pixel ~/ region.width;
      final double noise = (math.sin(x * 12.9898 + y * 78.233) * 43758.5453) % 1;
      sample((1 - coverage[pixel] + (noise - 0.5) * jitter).clamp(0, 1), straight);
      _store(output, pixel * channels, straight, straight[channels - 1] * (coverage[pixel] * 255).clamp(0, 1));
    }
    return output;
  }

  /// Premultiplies one straight sample into its output pixel.
  static void _store(Float64List output, int offset, Float64List straight, double alpha) {
    final int last = straight.length - 1;
    for (int channel = 0; channel < last; channel++) {
      output[offset + channel] = straight[channel] * alpha;
    }
    output[offset + last] = alpha;
  }

  /// Bilinearly samples a repeating straight RGBA8 tile across wrapping edges.
  ///
  /// The result is straight RGBA after filtering with premultiplied weights.
  static (double, double, double, double) pattern(Uint8List rgba, int width, int height, double x, double y) {
    if (width <= 0 || height <= 0 || rgba.length != width * height * 4) {
      throw ArgumentError('Invalid pattern tile.');
    }
    final int left = (x - 0.5).floor();
    final int top = (y - 0.5).floor();
    final double fx = x - 0.5 - left;
    final double fy = y - 0.5 - top;
    double red = 0;
    double green = 0;
    double blue = 0;
    double alpha = 0;
    for (int row = 0; row < 2; row++) {
      for (int column = 0; column < 2; column++) {
        final int offset = (((top + row) % height) * width + (left + column) % width) * 4;
        final double weight = (column == 0 ? 1 - fx : fx) * (row == 0 ? 1 - fy : fy);
        final double coverage = weight * rgba[offset + 3] / 255;
        red += rgba[offset] / 255 * coverage;
        green += rgba[offset + 1] / 255 * coverage;
        blue += rgba[offset + 2] / 255 * coverage;
        alpha += coverage;
      }
    }
    return alpha == 0 ? (0, 0, 0, 0) : (red / alpha, green / alpha, blue / alpha, alpha);
  }
}
