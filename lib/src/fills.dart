import 'dart:math' as math;
import 'dart:typed_data';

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
    if (squareLength == 0) return 0;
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

/// Floating fill operations after the caller has resolved the colour space.
abstract final class PlaneFill {
  /// Fills a premultiplied plane with a straight process colour and optional mask.
  static Float64List solid(Float64List output, List<double> color, double opacity, {Float64List? coverage}) {
    final int channels = color.length + 1;
    if (color.isEmpty ||
        output.length % channels != 0 ||
        coverage != null && coverage.length * channels != output.length) {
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

  /// Bilinearly samples a repeating straight RGBA8 tile across wrapping edges.
  ///
  /// The result is straight RGBA after filtering with premultiplied weights.
  static (double, double, double, double) pattern(Uint8List rgba, int width, int height, double x, double y) {
    if (width <= 0 || height <= 0 || rgba.length != width * height * 4) throw ArgumentError('Invalid pattern tile.');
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
