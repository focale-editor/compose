import 'dart:math' as math;
import 'dart:typed_data';

import 'package:compose/src/blend.dart';
import 'package:compose/src/coverage.dart';
import 'package:compose/src/effects.dart';
import 'package:compose/src/style.dart';

/// Largest effect size accepted by the portable scene, in pixels.
const double _maximumSize = 256;

/// Largest displacement accepted by the portable scene, in pixels.
///
/// Every tile reads this many extra pixels on each side of its area.
const double _maximumDistance = 1024;

/// Rejects a parameter outside its inclusive range, including NaN.
void _range(double value, double maximum, String name) {
  if (!(value >= 0 && value <= maximum)) throw RangeError.value(value, name, 'Expected 0 to $maximum');
}

/// A solid-colour effect generated from the silhouette of a layer.
///
/// List effects in painting order. [StylePlan] places each one relative to
/// the fill according to its [stage].
sealed class ComposeEffect {
  /// Straight RGB in the document working space.
  final ComposeRgb color;

  /// Coverage multiplier from zero to one.
  final double opacity;

  /// Independent blend operation for this effect.
  final ComposeMode mode;

  /// Checks the properties shared by every effect.
  ComposeEffect({required this.color, required this.opacity, required this.mode}) {
    _range(opacity, 1, 'opacity');
    if (!color.$1.isFinite || !color.$2.isFinite || !color.$3.isFinite) throw ArgumentError('Invalid effect colour.');
  }

  /// Placement relative to the fill.
  EffectStage get stage;

  /// Neighbourhood read and covered by this effect.
  EffectExtent get extent;

  /// Approximate operations per sample, used to bound the work of a scene.
  double get cost;

  /// Generates the coverage on the complete grid of [silhouette].
  Float64List coverage(EffectCoverage silhouette);
}

/// Operations per sample of a dilation followed by a Gaussian.
double _blurCost(double size, double spread) => 40 + 6 * size * (1 - spread);

/// A solid outline drawn above the blended layer.
final class ComposeStroke extends ComposeEffect {
  /// Width outside the silhouette in pixels.
  final double outside;

  /// Width inside the silhouette in pixels.
  final double inside;

  /// Creates a stroke with a bounded neighbourhood on either side of the edge.
  ComposeStroke({required super.color, this.outside = 0, this.inside = 0, super.opacity = 1, super.mode = .normal}) {
    _range(outside, _maximumSize, 'outside');
    _range(inside, _maximumSize, 'inside');
  }

  @override
  EffectStage get stage => .above;

  @override
  EffectExtent get extent => EffectExtent.stroke(math.max(outside, inside));

  @override
  double get cost => 80;

  @override
  Float64List coverage(EffectCoverage silhouette) =>
      AlphaCoverage.stroke(silhouette.alpha, silhouette.grid.width, silhouette.grid.height, outside, inside);
}

/// A displaced, softened copy of the silhouette behind or inside the layer.
final class ComposeShadow extends ComposeEffect {
  /// Combined reach of the dilation and the blur in pixels.
  final double size;

  /// Share of [size] applied as a hard dilation, from zero to one.
  final double spread;

  /// Direction of the light in degrees.
  final double angle;

  /// Displacement away from the light in pixels.
  final double distance;

  /// Reproducible noise from zero to one.
  final double noise;

  /// Whether the shadow falls inside the silhouette.
  final bool inner;

  /// Whether the silhouette hides an outer shadow, even below a clear fill.
  final bool knockout;

  /// Creates a drop shadow, or an inner shadow when [inner] is set.
  ComposeShadow({
    required super.color,
    required this.size,
    this.spread = 0,
    this.angle = 120,
    this.distance = 0,
    this.noise = 0,
    this.inner = false,
    this.knockout = true,
    super.opacity = 1,
    super.mode = .normal,
  }) {
    _range(size, _maximumSize, 'size');
    _range(spread, 1, 'spread');
    _range(distance, _maximumDistance, 'distance');
    _range(noise, 1, 'noise');
    if (!angle.isFinite) throw ArgumentError.value(angle, 'angle');
  }

  @override
  EffectStage get stage => inner ? .above : .behind;

  @override
  EffectExtent get extent => EffectExtent.blur(size: size, distance: distance, interior: inner);

  @override
  double get cost => _blurCost(size, spread);

  @override
  Float64List coverage(EffectCoverage silhouette) => silhouette.shadow(
    size: size,
    spread: spread,
    angle: angle,
    distance: distance,
    inner: inner,
    knockout: knockout,
    noiseAmount: noise,
  );
}

/// A solid glow around the silhouette or along its inner edge.
final class ComposeGlow extends ComposeEffect {
  /// Combined reach of the dilation and the blur in pixels.
  final double size;

  /// Share of [size] applied as a hard dilation, from zero to one.
  final double spread;

  /// Reproducible noise from zero to one.
  final double noise;

  /// Whether the glow stays inside the silhouette.
  final bool inner;

  /// Whether an inner glow radiates from the centre instead of the edge.
  final bool fromCentre;

  /// Whether to use the tighter falloff.
  final bool precise;

  /// Creates an outer glow, or an inner glow when [inner] is set.
  ComposeGlow({
    required super.color,
    required this.size,
    this.spread = 0,
    this.noise = 0,
    this.inner = false,
    this.fromCentre = false,
    this.precise = false,
    super.opacity = 1,
    super.mode = .normal,
  }) {
    _range(size, _maximumSize, 'size');
    _range(spread, 1, 'spread');
    _range(noise, 1, 'noise');
  }

  @override
  EffectStage get stage => inner ? .interior : .behind;

  @override
  EffectExtent get extent => EffectExtent.blur(size: size, interior: inner);

  @override
  double get cost => _blurCost(size, spread);

  @override
  Float64List coverage(EffectCoverage silhouette) {
    final Float64List result = silhouette.glow(
      size: size,
      spread: spread,
      inner: inner,
      fromCentre: fromCentre,
      precise: precise,
    );
    silhouette.noise(result, noise);
    if (inner) AlphaCoverage.intersect(result, silhouette.alpha);
    return result;
  }
}

/// A solid colour laid over the existing pixels of a layer.
final class ComposeOverlay extends ComposeEffect {
  /// Creates an overlay limited to the silhouette.
  ComposeOverlay({required super.color, super.opacity = 1, super.mode = .normal});

  @override
  EffectStage get stage => .overlay;

  @override
  EffectExtent get extent => EffectExtent.none;

  @override
  double get cost => 20;

  @override
  Float64List coverage(EffectCoverage silhouette) => Float64List.fromList(silhouette.alpha);
}
