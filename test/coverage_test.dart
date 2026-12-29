import 'dart:math' as math;
import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:test/test.dart';

/// Compares coverage kernels with direct definitions, including image edges.
void main() {
  for (final (int, int) size in [(1, 1), (1, 9), (11, 1), (13, 9)]) {
    final int width = size.$1;
    final int height = size.$2;
    final math.Random random = math.Random(width * 100 + height);
    final List<Float64List> inputs = [
      Float64List(width * height),
      Float64List(width * height)..fillRange(0, width * height, 1),
      Float64List.fromList([
        for (int pixel = 0; pixel < width * height; pixel++)
          if (pixel.isEven) 0 else 1,
      ]),
      Float64List.fromList([
        for (int pixel = 0; pixel < width * height; pixel++)
          if (pixel.isEven) -0.0 else 0.0,
      ]),
      Float64List.fromList([for (int pixel = 0; pixel < width * height; pixel++) random.nextDouble()]),
      Float64List.fromList([for (int pixel = 0; pixel < width * height; pixel++) random.nextDouble() * 1.5 - 0.25]),
    ];
    for (final bool shrink in [false, true]) {
      test('morphology matches rectangular extrema at $width x $height, shrink=$shrink', () {
        for (final Float64List input in inputs) {
          for (final double radius in [0, 0.2, 1, 1.5, 3, 14, 50]) {
            final Float64List expected = _morphology(input, width, height, radius, shrink: shrink);
            final Float64List actual = AlphaCoverage.morphology(input, width, height, radius, shrink: shrink);
            expect(actual.buffer.asUint8List(), orderedEquals(expected.buffer.asUint8List()), reason: 'radius=$radius');
            expect(identical(actual, input), isFalse);
          }
        }
      });
    }
    test('Gaussian preserves every floating byte at $width x $height', () {
      for (final Float64List input in inputs) {
        for (final double sigma in [0, 0.1, 0.7, 2, 7]) {
          final Float64List expected = _gaussian(input, width, height, sigma);
          final Float64List actual = AlphaCoverage.gaussian(input, width, height, sigma);
          expect(actual.buffer.asUint8List(), orderedEquals(expected.buffer.asUint8List()), reason: 'sigma=$sigma');
        }
      }
    });
  }

  test('repeated rows and changing edges preserve every Gaussian coefficient across slices', () {
    const int width = 17;
    const int height = 87;
    final Float64List input = Float64List.fromList([
      for (int y = 0; y < height; y++)
        for (int x = 0; x < width; x++) (y < 12 || y > 72 ? x + y : x) / 128,
    ]);
    for (final double sigma in [2.0, 7.5, 40.0]) {
      final GaussianPass pass = GaussianPass(input, width, height, sigma);
      for (int end = 1; end <= height; end++) {
        pass.advance(end);
      }
      final Float64List actual = pass.output;
      expect(actual.buffer.asUint8List(), orderedEquals(_gaussian(input, width, height, sigma).buffer.asUint8List()));
    }
  });

  test('coverage kernels leave their inputs unchanged', () {
    final Float64List input = Float64List.fromList([0, 0.125, 0.5, 1, 0.75, 0]);
    final Uint8List before = Uint8List.fromList(input.buffer.asUint8List());
    AlphaCoverage.morphology(input, 3, 2, 2);
    AlphaCoverage.morphology(input, 3, 2, 2, shrink: true);
    AlphaCoverage.gaussian(input, 3, 2, 1);
    expect(input.buffer.asUint8List(), orderedEquals(before));
  });
}

/// Direct square-neighbourhood definition with transparent exterior samples.
Float64List _morphology(Float64List input, int width, int height, double radius, {required bool shrink}) {
  if (radius <= 0) {
    return Float64List.fromList(input);
  }
  final int reach = radius.ceil();
  final Float64List output = Float64List(input.length);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      double value = shrink ? 1 : 0;
      for (int dy = -reach; dy <= reach; dy++) {
        for (int dx = -reach; dx <= reach; dx++) {
          final int sx = x + dx;
          final int sy = y + dy;
          final double sample = sx < 0 || sx >= width || sy < 0 || sy >= height ? 0 : input[sy * width + sx];
          value = shrink ? math.min(value, sample) : math.max(value, sample);
        }
      }
      output[y * width + x] = value;
    }
  }
  return output;
}

/// Original normalized two-pass sum; accumulation order is part of parity.
Float64List _gaussian(Float64List input, int width, int height, double sigma) {
  if (sigma <= 0) {
    return input;
  }
  final int radius = (sigma * 3).ceil();
  final List<double> weights = [
    for (int index = -radius; index <= radius; index++) math.exp(-index * index / (2 * sigma * sigma)),
  ];
  final double sum = weights.fold(0, (total, value) => total + value);
  for (int index = 0; index < weights.length; index++) {
    weights[index] /= sum;
  }
  final Float64List horizontal = Float64List(input.length);
  final Float64List output = Float64List(input.length);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      for (int dx = math.max(-radius, -x); dx <= math.min(radius, width - x - 1); dx++) {
        horizontal[y * width + x] += input[y * width + x + dx] * weights[dx + radius];
      }
    }
  }
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      for (int dy = math.max(-radius, -y); dy <= math.min(radius, height - y - 1); dy++) {
        output[y * width + x] += horizontal[(y + dy) * width + x] * weights[dy + radius];
      }
    }
  }
  return output;
}
