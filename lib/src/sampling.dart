import 'dart:math' as math;
import 'dart:typed_data';

/// A rectangular sampling grid in continuous document coordinates.
typedef SampleGrid = ({double left, double top, int width, int height});

/// Maps output pixel centres back into the source coordinate system.
final class InverseTransform {
  /// Horizontal scale.
  final double a;

  /// Vertical shear.
  final double b;

  /// Horizontal shear.
  final double c;

  /// Vertical scale.
  final double d;

  /// Horizontal offset.
  final double tx;

  /// Vertical offset.
  final double ty;

  /// Creates an output-to-source mapping, defaulting to identity.
  const InverseTransform({this.a = 1, this.b = 0, this.c = 0, this.d = 1, this.tx = 0, this.ty = 0});

  /// Whether integer-aligned planes can be copied without interpolation.
  bool get isIntegerTranslation =>
      a == 1 && b == 0 && c == 0 && d == 1 && tx == tx.roundToDouble() && ty == ty.roundToDouble();
}

/// Spatial sampling of premultiplied planes, including masks and HDR channels.
abstract final class PlaneSampler {
  /// Samples outside the source as transparent black, preserving every channel.
  static Float64List resample(
    Float64List input, {
    required int channels,
    required SampleGrid source,
    required SampleGrid region,
    InverseTransform inverse = const InverseTransform(),
  }) {
    final int sourceWidth = source.width;
    final int sourceHeight = source.height;
    final int width = region.width;
    final int height = region.height;
    if (channels < 1 ||
        width < 0 ||
        height < 0 ||
        sourceWidth < 0 ||
        sourceHeight < 0 ||
        input.length != sourceWidth * sourceHeight * channels) {
      throw ArgumentError('Invalid sample grid or channel count.');
    }
    final Float64List result = Float64List(width * height * channels);
    if (inverse.isIntegerTranslation) {
      final double dx = region.left + inverse.tx - source.left;
      final double dy = region.top + inverse.ty - source.top;
      if (dx == dx.roundToDouble() && dy == dy.roundToDouble()) {
        final int left = dx.toInt();
        final int top = dy.toInt();
        final int start = math.max(0, -left);
        final int count = (math.min(width, sourceWidth - left) - start) * channels;
        if (count <= 0) return result;
        final int bottom = math.min(height, sourceHeight - top);
        for (int y = math.max(0, -top); y < bottom; y++) {
          final int origin = ((top + y) * sourceWidth + left + start) * channels;
          final int target = (y * width + start) * channels;
          result.setRange(target, target + count, input, origin);
        }
        return result;
      }
    }
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final double px = region.left + x + 0.5;
        final double py = region.top + y + 0.5;
        // Apply translation last to keep tile boundaries numerically stable.
        final double sx = (inverse.a * px + inverse.c * py + inverse.tx) - source.left - 0.5;
        final double sy = (inverse.b * px + inverse.d * py + inverse.ty) - source.top - 0.5;
        final int left = sx.floor();
        final int top = sy.floor();
        final double fx = sx - left;
        final double fy = sy - top;
        final int target = (y * width + x) * channels;
        for (int row = 0; row < 2; row++) {
          final int iy = top + row;
          if (iy < 0 || iy >= sourceHeight) {
            continue;
          }
          for (int column = 0; column < 2; column++) {
            final int ix = left + column;
            final double weight = (column == 0 ? 1 - fx : fx) * (row == 0 ? 1 - fy : fy);
            if (ix < 0 || ix >= sourceWidth || weight == 0) {
              continue;
            }
            final int origin = (iy * sourceWidth + ix) * channels;
            for (int channel = 0; channel < channels; channel++) {
              result[target + channel] += input[origin + channel] * weight;
            }
          }
        }
      }
    }
    return result;
  }
}
