import 'dart:math' as math;
import 'dart:typed_data';

import 'package:compose/src/blend.dart';
import 'package:compose/src/coverage.dart';
import 'package:compose/src/sampling.dart';

/// Part of a silhouette receiving bevel lighting.
enum ReliefArea {
  /// Only the visible interior.
  inside,

  /// Only the exterior.
  outside,

  /// Both sides of the edge.
  both,

  /// The given stroke band.
  stroke;

  /// Dilation applied before smoothing the relief.
  double _growth(double size, double outside) => switch (this) {
    .outside => size,
    .stroke => outside,
    _ => 0.0,
  };
}

/// Floating coverage shared by layer effects before colour and blending.
///
/// The caller provides enough neighbouring pixels around [grid] for the
/// largest blur, displacement and stroke. Each effect leaves [alpha] intact.
final class EffectCoverage {
  /// Borrowed silhouette in layer space.
  final Float64List alpha;

  /// Extent of the silhouette, including any halo.
  final SampleGrid grid;

  /// Creates an evaluator for the given source alpha.
  EffectCoverage(this.alpha, this.grid) {
    if (grid.width < 0 || grid.height < 0 || alpha.length != grid.width * grid.height) {
      throw ArgumentError('The silhouette does not match the sample grid.');
    }
  }

  /// Resolves the shadow displacement for a light angle in degrees.
  static (double, double) lightOffset(double angle, double distance) {
    final double radians = angle * math.pi / 180;
    return (-math.cos(radians) * distance, math.sin(radians) * distance);
  }

  /// Computes the relief displacement at the authored light altitude.
  static double reliefDistance(double size, double depth, double altitude) => size * depth.abs() * (1 - altitude / 90).clamp(0.15, 1);

  /// Translates a silhouette in the direction opposite to the light.
  Float64List _shift(Float64List samples, double angle, double distance) {
    final (double x, double y) = lightOffset(angle, distance);
    return PlaneSampler.resample(
      samples,
      channels: 1,
      source: grid,
      region: grid,
      inverse: InverseTransform(tx: -x, ty: -y),
    );
  }

  /// Combines the hard spread with the remaining Gaussian falloff.
  Float64List _grow(double spread, double size, {required bool shrink, bool precise = false}) {
    final double soft = size * (1 - spread) / (precise ? 2 : 1);
    final Float64List expanded = AlphaCoverage.morphology(alpha, grid.width, grid.height, size - soft, shrink: shrink);
    return AlphaCoverage.gaussian(expanded, grid.width, grid.height, soft / 2);
  }

  /// Applies a contour without extending an outer effect into empty space.
  ///
  /// Inner effects use a separate silhouette mask, so their curves can still
  /// map zero to a visible value inside the layer.
  static void _shape(
    Float64List coverage,
    double Function(double)? contour, {
    bool invert = false,
    bool preserveZero = false,
  }) {
    if (contour == null && !invert) {
      return;
    }
    for (int i = 0; i < coverage.length; i++) {
      if (preserveZero && coverage[i] == 0) {
        continue;
      }
      final double value = invert ? 1 - coverage[i] : coverage[i];
      coverage[i] = contour == null ? value : contour(value);
    }
  }

  /// Applies reproducible effect noise in absolute layer coordinates.
  void noise(Float64List coverage, double amount) {
    if (coverage.length != alpha.length) {
      throw ArgumentError('Invalid noise plane.');
    }
    if (amount <= 0) {
      return;
    }
    for (int i = 0; i < coverage.length; i++) {
      coverage[i] *= 1 - amount * BlendMath.dissolveNoise(grid.left.toInt() + i % grid.width, grid.top.toInt() + i ~/ grid.width);
    }
  }

  /// Builds a drop shadow or an inner shadow and applies its silhouette mask.
  Float64List shadow({
    required double size,
    required double spread,
    required double angle,
    required double distance,
    bool inner = false,
    bool knockout = true,
    double Function(double)? contour,
    double noiseAmount = 0,
  }) {
    final Float64List result = _shift(_grow(spread, size, shrink: inner), angle, distance);
    _shape(result, contour, invert: inner, preserveZero: !inner);
    noise(result, noiseAmount);
    if (inner || knockout) {
      AlphaCoverage.intersect(result, alpha, outside: !inner);
    }
    return result;
  }

  /// Returns a glow falloff ready for a colour ramp or an interior mask.
  Float64List glow({
    required double size,
    required double spread,
    bool inner = false,
    bool fromCentre = false,
    bool precise = false,
    double Function(double)? contour,
  }) {
    final Float64List result = _grow(inner && fromCentre ? 1 : spread, size, shrink: inner, precise: precise);
    _shape(result, contour, invert: inner && !fromCentre, preserveZero: !inner);
    return result;
  }

  /// Intersects two opposite displacements to obtain a satin silhouette.
  Float64List satin({
    required double size,
    required double angle,
    required double distance,
    required double Function(double) contour,
    required bool invert,
  }) {
    final Float64List blurred = AlphaCoverage.gaussian(alpha, grid.width, grid.height, size / 2);
    final Float64List result = _shift(blurred, angle, distance);
    final Float64List opposite = _shift(blurred, angle, -distance);
    for (int i = 0; i < result.length; i++) {
      final double a = result[i];
      final double b = opposite[i];
      final double shaped = contour(a + b - 2 * a * b);
      result[i] = (invert ? 1 - shaped : shaped) * alpha[i];
    }
    return result;
  }

  /// Emits the highlight then the shadow of a bevel or emboss effect.
  ///
  /// The caller can colour each plane before the next one is computed.
  Iterable<({bool highlight, Float64List coverage})> bevel({
    required ReliefArea area,
    required double size,
    required double depth,
    required double altitude,
    required double angle,
    required bool inward,
    required double softness,
    required double soften,
    required double Function(double) gloss,
    double Function(double)? contour,
    double outside = 0,
    double inside = 0,
  }) sync* {
    if (size <= 0 || depth <= 0) {
      return;
    }
    final double reach = reliefDistance(size, depth, altitude);
    final double sigma = (size * softness + soften) / 2;
    final double growth = area._growth(size, outside);
    final Float64List grown = AlphaCoverage.morphology(alpha, grid.width, grid.height, growth);
    final Float64List shape = AlphaCoverage.gaussian(grown, grid.width, grid.height, sigma);
    final Float64List shaped = Float64List.fromList(shape);
    _shape(shaped, contour);
    final Float64List? stroke = area == .stroke ? AlphaCoverage.stroke(alpha, grid.width, grid.height, outside, inside) : null;
    for (final bool highlight in [true, false]) {
      final Float64List displaced = _shift(shape, angle, highlight == inward ? -reach : reach);
      final Float64List coverage = Float64List(alpha.length);
      for (int i = 0; i < coverage.length; i++) {
        // Either the profile or the gloss curve can lift zero.
        if (shape[i] == 0) {
          continue;
        }
        final double band = gloss(shaped[i] * (1 - displaced[i]));
        coverage[i] =
            band *
            switch (area) {
              .inside => alpha[i],
              .outside => 1 - alpha[i],
              .stroke => stroke![i],
              .both => 1.0,
            };
      }
      yield (highlight: highlight, coverage: coverage);
    }
  }

  /// Computes one band of a stroke gradient between signed contour distances.
  void ring(Float64List output, {required double inner, required double outer}) {
    if (output.length != alpha.length || identical(output, alpha)) {
      throw ArgumentError('Invalid ring buffer.');
    }
    final Float64List upper = AlphaCoverage.morphology(alpha, grid.width, grid.height, outer.abs(), shrink: outer < 0);
    final Float64List lower = AlphaCoverage.morphology(alpha, grid.width, grid.height, inner.abs(), shrink: inner < 0);
    for (int i = 0; i < output.length; i++) {
      output[i] = upper[i] * (1 - lower[i]);
    }
  }

  /// Emits the bands of a gradient that follows the contour of a stroke.
  ///
  /// Bands go from the inner edge to the outer one, with the gradient position
  /// of their centre. Each iteration overwrites the same coverage buffer.
  Iterable<({double position, Float64List coverage})> burst({required double outside, required double inside}) sync* {
    final double size = outside + inside;
    final int rings = size.round().clamp(1, _maximumRings);
    final Float64List coverage = Float64List(alpha.length);
    for (int index = 0; index < rings; index++) {
      final double inner = -inside + index * size / rings;
      ring(coverage, inner: inner, outer: inner + size / rings);
      yield (position: (index + 0.5) / rings, coverage: coverage);
    }
  }

  /// Prepares one of the two textured planes of a bevel from a pattern.
  ///
  /// [pattern] holds straight working RGBA. Blend the [darken] plane with
  /// multiply, then the other one with screen. A negative [depth] inverts the
  /// relief, like [invert].
  static Float64List texture(Float64List pattern, {required double depth, required bool invert, required bool darken}) {
    if (pattern.length % 4 != 0) {
      throw ArgumentError('Expected straight RGBA samples.');
    }
    final double strength = depth.abs();
    final bool inverted = (depth < 0) != invert;
    final double bias = strength > 1
        ? (1 - strength) / 2
        : darken
        ? 1 - strength
        : 0;
    final Float64List result = Float64List.fromList(pattern);
    for (int offset = 0; offset < result.length; offset += 4) {
      for (int channel = offset; channel < offset + 3; channel++) {
        result[channel] = (bias + strength * (inverted ? 1 - pattern[channel] : pattern[channel])).clamp(0, 1);
      }
    }
    return result;
  }
}

/// Largest number of colour bands in a contour-following stroke gradient.
const int _maximumRings = 24;

/// Conservative margins in layer coordinates for effect rendering.
final class EffectExtent {
  /// Neighbouring source pixels needed to evaluate a requested tile.
  final double input;

  /// Visible pixels extending outside the original silhouette.
  final double output;

  /// Empty margin for pointwise and inactive operations.
  static const EffectExtent none = EffectExtent._(0, 0);

  /// Shared blur convention expressed in standard deviations per size unit.
  static const double sigmaPerSize = .5;

  /// Stores the independent source and output margins.
  const EffectExtent._(this.input, this.output);

  /// Bounds a displaced glow or shadow, including interior-only effects.
  ///
  /// The input bound includes four sigmas. A three-sigma tail bounds the
  /// display surface, with a minimum reach of one morphology radius.
  factory EffectExtent.blur({required double size, double distance = 0, bool interior = false}) {
    final double reach = size <= 0 ? 0 : size * math.max(1, 3 * sigmaPerSize);
    return EffectExtent._(distance.abs() + size * 2, interior ? 0 : distance.abs() + reach);
  }

  /// Conservative reach for all three stroke alignments.
  const EffectExtent.stroke(double size) : this._(size, size);

  /// Includes dilation, the Gaussian radius and the maximum light displacement.
  ///
  /// Defaults to a smooth outer bevel when the relief style is unknown.
  factory EffectExtent.bevel({
    required double size,
    required double depth,
    required double soften,
    ReliefArea area = .outside,
    double softness = .5,
    double outside = 0,
  }) {
    final double growth = area._growth(size, outside).ceilToDouble();
    final double radius = (3 * (size * softness + soften) / 2).ceilToDouble();
    final double reach = growth + radius;
    return EffectExtent._(reach + size * depth.abs(), reach);
  }

  /// Combines independent effects over the same source silhouette.
  EffectExtent union(EffectExtent other) => EffectExtent._(math.max(input, other.input), math.max(output, other.output));
}
