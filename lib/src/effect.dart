import 'dart:math' as math;
import 'dart:typed_data';

import 'package:compose/src/blend.dart';
import 'package:compose/src/coverage.dart';
import 'package:compose/src/effects.dart';
import 'package:compose/src/fills.dart';
import 'package:compose/src/planes.dart';
import 'package:compose/src/sampling.dart';
import 'package:compose/src/style.dart';

/// Largest effect size accepted by the portable scene, in pixels.
const double _maximumSize = 256;

/// Largest displacement accepted by the portable scene, in pixels.
///
/// Every tile reads this many extra pixels on each side of its area.
const double _maximumDistance = 1024;

/// Rejects a parameter outside its inclusive range, including NaN.
void _range(double value, double maximum, String name) {
  if (!(value >= 0 && value <= maximum)) {
    throw RangeError.value(value, name, 'Expected 0 to $maximum');
  }
}

/// Checks that a colour can be blended.
void _color(ComposeRgb color) {
  if (!color.$1.isFinite || !color.$2.isFinite || !color.$3.isFinite) {
    throw ArgumentError('Invalid effect colour.');
  }
}

/// Paint for an overlay, a stroke or a bevel texture, in document coordinates.
sealed class ComposeFill {
  /// Allows constant fills.
  const ComposeFill();

  /// Paints premultiplied RGBA on [tile].
  Float64List renderFill(SampleGrid tile);
}

/// A single opaque colour.
final class ComposeSolid extends ComposeFill {
  /// Straight RGB in the document working space.
  final ComposeRgb color;

  /// Creates a uniform fill.
  const ComposeSolid(this.color);

  @override
  Float64List renderFill(SampleGrid tile) => PlaneFill.solid(Float64List(tile.width * tile.height * 4), [color.$1, color.$2, color.$3], 1);
}

/// A gradient between two points of the document.
final class ComposeGradient extends ComposeFill {
  /// Geometry around the line from [start] to [end].
  final GradientField field;

  /// First point of the gradient line.
  final (double, double) start;

  /// Last point of the gradient line.
  final (double, double) end;

  /// Colours along the line, as straight RGBA.
  ///
  /// Use the `sample` method of a `GradientCurveTable` over large areas.
  final RampSampler sample;

  /// Whether to alternate two close levels to hide banding.
  final bool dither;

  /// Creates a gradient. Reverse it by reversing [sample].
  const ComposeGradient({
    this.field = .linear,
    required this.start,
    required this.end,
    required this.sample,
    this.dither = false,
  });

  @override
  Float64List renderFill(SampleGrid tile) => PlaneFill.generate(
    Float64List(tile.width * tile.height * 4),
    channels: 4,
    region: tile,
    sample: (x, y, outputX, outputY, output) {
      final double position = field.position(x - start.$1, y - start.$2, end.$1 - start.$1, end.$2 - start.$2);
      sample(position.clamp(0, 1), output);
      if (!dither) {
        return;
      }
      final double level = GradientField.dither(outputX, outputY);
      for (int channel = 0; channel < 3; channel++) {
        output[channel] *= level;
      }
    },
  );
}

/// A repeating tile of straight RGBA8 samples.
final class ComposePattern extends ComposeFill {
  /// Borrowed samples of one tile.
  final Uint8List rgba;

  /// Tile columns.
  final int width;

  /// Tile rows.
  final int height;

  /// Maps document coordinates to tile pixels.
  final InverseTransform inverse;

  /// Creates a pattern, by default anchored at the document origin.
  ComposePattern({
    required this.rgba,
    required this.width,
    required this.height,
    this.inverse = const InverseTransform(),
  }) {
    if (width <= 0 || height <= 0 || rgba.length != width * height * 4) {
      throw ArgumentError('Invalid pattern tile.');
    }
  }

  @override
  Float64List renderFill(SampleGrid tile) => PlaneFill.generate(
    Float64List(tile.width * tile.height * 4),
    channels: 4,
    region: tile,
    inverse: inverse,
    sample: (x, y, _, _, output) {
      final (double red, double green, double blue, double alpha) = PlaneFill.pattern(rgba, width, height, x, y);
      output[0] = red;
      output[1] = green;
      output[2] = blue;
      output[3] = alpha;
    },
  );
}

/// Premultiplied RGBA pixels of one effect pass.
final class ComposeEffectPlane implements EffectPlane {
  @override
  final Float64List pixels;

  @override
  final double opacity;

  @override
  final ComposeMode mode;

  @override
  final EffectStage stage;

  /// Prepares a pass for [StylePlan.composite].
  const ComposeEffectPlane({required this.pixels, required this.opacity, required this.mode, required this.stage});
}

/// An effect generated from the silhouette of a layer.
///
/// List effects in painting order. [StylePlan] places each one relative to
/// the fill according to its [stage].
sealed class ComposeEffect {
  /// Coverage multiplier from zero to one.
  final double opacity;

  /// Independent blend operation for this effect.
  final ComposeMode mode;

  /// Checks the properties shared by every effect.
  ComposeEffect({required this.opacity, required this.mode}) {
    _range(opacity, 1, 'opacity');
  }

  /// Placement relative to the fill.
  EffectStage get stage;

  /// Neighbourhood read and covered by this effect.
  EffectExtent get extent;

  /// Approximate operations per sample, used to bound the work of a scene.
  double get cost;

  /// Renders the passes of this effect on [tile], in painting order.
  ///
  /// [silhouette] covers the tile and the neighbourhood of [extent].
  Iterable<ComposeEffectPlane> render(EffectCoverage silhouette, SampleGrid tile);

  /// Limits a coverage plane to the pixels of [tile].
  static Float64List _crop(Float64List coverage, EffectCoverage silhouette, SampleGrid tile) => PlaneSampler.resample(coverage, channels: 1, source: silhouette.grid, region: tile);

  /// Wraps the only pass of this effect.
  Iterable<ComposeEffectPlane> _single(Float64List pixels) => [
    ComposeEffectPlane(pixels: pixels, opacity: opacity, mode: mode, stage: stage),
  ];

  /// Paints [color] through [coverage], which spans the whole silhouette.
  static Float64List _solid(ComposeRgb color, Float64List coverage, EffectCoverage silhouette, SampleGrid tile) => PlaneFill.solid(
    Float64List(tile.width * tile.height * 4),
    [color.$1, color.$2, color.$3],
    1,
    coverage: _crop(coverage, silhouette, tile),
  );
}

/// Operations per sample of a dilation followed by a Gaussian.
double _blurCost(double size, double spread) => 40 + 6 * size * (1 - spread);

/// An outline drawn above the blended layer.
final class ComposeStroke extends ComposeEffect {
  /// Paint of the outline, unless [burst] is set.
  final ComposeFill fill;

  /// Colours from the inner edge to the outer one, following the contour.
  final RampSampler? burst;

  /// Width outside the silhouette in pixels.
  final double outside;

  /// Width inside the silhouette in pixels.
  final double inside;

  /// Creates a stroke with a bounded neighbourhood on either side of the edge.
  ComposeStroke({
    this.fill = const ComposeSolid((0, 0, 0)),
    this.burst,
    this.outside = 0,
    this.inside = 0,
    super.opacity = 1,
    super.mode = .normal,
  }) {
    _range(outside, _maximumSize, 'outside');
    _range(inside, _maximumSize, 'inside');
  }

  @override
  EffectStage get stage => .above;

  @override
  EffectExtent get extent => EffectExtent.stroke(math.max(outside, inside));

  @override
  double get cost => burst == null ? 100 : 100 * (outside + inside).clamp(1, 24);

  @override
  Iterable<ComposeEffectPlane> render(EffectCoverage silhouette, SampleGrid tile) {
    final SampleGrid grid = silhouette.grid;
    if (burst case final RampSampler sample) {
      final Float64List pixels = Float64List(tile.width * tile.height * 4);
      final Float64List color = Float64List(4);
      for (final (:double position, :Float64List coverage) in silhouette.burst(outside: outside, inside: inside)) {
        sample(position, color);
        CompositePlanes.over(
          pixels,
          PlaneFill.solid(
            Float64List(pixels.length),
            color.sublist(0, 3),
            color[3],
            coverage: ComposeEffect._crop(coverage, silhouette, tile),
          ),
        );
      }
      return _single(pixels);
    }
    final Float64List band = AlphaCoverage.stroke(silhouette.alpha, grid.width, grid.height, outside, inside);
    return _single(CompositePlanes.mask(fill.renderFill(tile), ComposeEffect._crop(band, silhouette, tile), 4));
  }
}

/// A displaced, softened copy of the silhouette behind or inside the layer.
final class ComposeShadow extends ComposeEffect {
  /// Straight RGB in the document working space.
  final ComposeRgb color;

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

  /// Reshapes the falloff, for example with a `ContourCurve`.
  final double Function(double)? contour;

  /// Whether the shadow falls inside the silhouette.
  final bool inner;

  /// Whether the silhouette hides an outer shadow, even below a clear fill.
  final bool knockout;

  /// Creates a drop shadow, or an inner shadow when [inner] is set.
  ComposeShadow({
    required this.color,
    this.contour,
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
    _color(color);
    if (!angle.isFinite) {
      throw ArgumentError.value(angle, 'angle');
    }
  }

  @override
  EffectStage get stage => inner ? .above : .behind;

  @override
  EffectExtent get extent => EffectExtent.blur(size: size, distance: distance, interior: inner);

  @override
  double get cost => _blurCost(size, spread);

  @override
  Iterable<ComposeEffectPlane> render(EffectCoverage silhouette, SampleGrid tile) {
    final Float64List coverage = silhouette.shadow(
      size: size,
      spread: spread,
      angle: angle,
      distance: distance,
      inner: inner,
      knockout: knockout,
      contour: contour,
      noiseAmount: noise,
    );
    return _single(ComposeEffect._solid(color, coverage, silhouette, tile));
  }
}

/// A solid glow around the silhouette or along its inner edge.
final class ComposeGlow extends ComposeEffect {
  /// Straight RGB in the document working space, unless [ramp] is set.
  final ComposeRgb color;

  /// Colours from full coverage to the end of the falloff.
  final RampSampler? ramp;

  /// Random displacement along [ramp], from zero to one.
  final double jitter;

  /// Combined reach of the dilation and the blur in pixels.
  final double size;

  /// Share of [size] applied as a hard dilation, from zero to one.
  final double spread;

  /// Reproducible noise from zero to one.
  final double noise;

  /// Reshapes the falloff, for example with a `ContourCurve`.
  final double Function(double)? contour;

  /// Whether the glow stays inside the silhouette.
  final bool inner;

  /// Whether an inner glow radiates from the centre instead of the edge.
  final bool fromCentre;

  /// Whether to use the tighter falloff.
  final bool precise;

  /// Creates an outer glow, or an inner glow when [inner] is set.
  ComposeGlow({
    this.color = (1, 1, 1),
    this.ramp,
    this.jitter = 0,
    this.contour,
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
    _range(jitter, 1, 'jitter');
    _color(color);
  }

  @override
  EffectStage get stage => inner ? .interior : .behind;

  @override
  EffectExtent get extent => EffectExtent.blur(size: size, interior: inner);

  @override
  double get cost => _blurCost(size, spread);

  @override
  Iterable<ComposeEffectPlane> render(EffectCoverage silhouette, SampleGrid tile) {
    final Float64List coverage = silhouette.glow(
      size: size,
      spread: spread,
      inner: inner,
      fromCentre: fromCentre,
      precise: precise,
      contour: contour,
    );
    final RampSampler? sample = ramp;
    // The gradient reads the clean falloff. Noise only thins its result.
    final Float64List limit = sample == null
        ? coverage
        : inner
        ? Float64List.fromList(silhouette.alpha)
        : (Float64List(coverage.length)..fillRange(0, coverage.length, 1));
    silhouette.noise(limit, noise);
    if (sample == null) {
      if (inner) {
        AlphaCoverage.intersect(limit, silhouette.alpha);
      }
      return _single(ComposeEffect._solid(color, limit, silhouette, tile));
    }
    final Float64List pixels = PlaneFill.ramp(
      ComposeEffect._crop(coverage, silhouette, tile),
      channels: 4,
      region: tile,
      sample: sample,
      jitter: jitter,
    );
    return _single(CompositePlanes.mask(pixels, ComposeEffect._crop(limit, silhouette, tile), 4));
  }
}

/// A fill laid over the existing pixels of a layer.
final class ComposeOverlay extends ComposeEffect {
  /// Paint limited to the silhouette.
  final ComposeFill fill;

  /// Creates a colour, gradient or pattern overlay.
  ComposeOverlay({required this.fill, super.opacity = 1, super.mode = .normal});

  @override
  EffectStage get stage => .overlay;

  @override
  EffectExtent get extent => EffectExtent.none;

  @override
  double get cost => 40;

  @override
  Iterable<ComposeEffectPlane> render(EffectCoverage silhouette, SampleGrid tile) => _single(CompositePlanes.mask(fill.renderFill(tile), ComposeEffect._crop(silhouette.alpha, silhouette, tile), 4));
}

/// A soft sheen from two opposite copies of the silhouette.
final class ComposeSatin extends ComposeEffect {
  /// Straight RGB in the document working space.
  final ComposeRgb color;

  /// Reach of the blur in pixels.
  final double size;

  /// Direction of the displacement in degrees.
  final double angle;

  /// Displacement of each copy in pixels.
  final double distance;

  /// Whether to paint the complement of the sheen.
  final bool invert;

  /// Shapes the overlap of the two copies.
  final double Function(double) contour;

  /// Creates a sheen inside the silhouette.
  ComposeSatin({
    required this.color,
    required this.size,
    required this.contour,
    this.angle = 19,
    this.distance = 0,
    this.invert = false,
    super.opacity = 1,
    super.mode = .normal,
  }) {
    _range(size, _maximumSize, 'size');
    _range(distance, _maximumDistance, 'distance');
    if (!angle.isFinite) {
      throw ArgumentError.value(angle, 'angle');
    }
    _color(color);
  }

  @override
  EffectStage get stage => .interior;

  @override
  EffectExtent get extent => EffectExtent.blur(size: size, distance: distance, interior: true);

  @override
  double get cost => _blurCost(size, 0);

  @override
  Iterable<ComposeEffectPlane> render(EffectCoverage silhouette, SampleGrid tile) {
    final Float64List coverage = silhouette.satin(
      size: size,
      angle: angle,
      distance: distance,
      contour: contour,
      invert: invert,
    );
    return _single(ComposeEffect._solid(color, coverage, silhouette, tile));
  }
}

/// A lit relief along the edges of a layer.
///
/// [mode] and [opacity] apply to the highlight. The shadow has its own.
final class ComposeBevel extends ComposeEffect {
  /// Straight RGB of the lit side.
  final ComposeRgb highlight;

  /// Straight RGB of the shaded side.
  final ComposeRgb shadow;

  /// Opacity of the shaded side.
  final double shadowOpacity;

  /// Blend operation of the shaded side.
  final ComposeMode shadowMode;

  /// Part of the silhouette receiving the light.
  final ReliefArea area;

  /// Width of the relief in pixels.
  final double size;

  /// Strength of the relief, where one is neutral.
  final double depth;

  /// Direction of the light in degrees.
  final double angle;

  /// Height of the light in degrees.
  final double altitude;

  /// Whether the relief is carved instead of raised.
  final bool inward;

  /// Share of [size] used as a blur.
  final double softness;

  /// Additional blur in pixels.
  final double soften;

  /// Shapes the light across the relief.
  final double Function(double) gloss;

  /// Reshapes the profile of the edge.
  final double Function(double)? contour;

  /// Outer width of the band lit by [ReliefArea.stroke].
  final double outside;

  /// Inner width of the band lit by [ReliefArea.stroke].
  final double inside;

  /// Optional relief pattern inside the silhouette.
  final ComposePattern? texture;

  /// Strength of [texture]. Negative values invert it.
  final double textureDepth;

  /// Whether to invert [texture].
  final bool textureInverted;

  /// Creates a relief with independent highlight and shadow passes.
  ComposeBevel({
    required this.highlight,
    required this.shadow,
    required this.size,
    required this.gloss,
    this.shadowOpacity = 1,
    this.shadowMode = .normal,
    this.area = .inside,
    this.depth = 1,
    this.angle = 120,
    this.altitude = 30,
    this.inward = false,
    this.softness = 0.5,
    this.soften = 0,
    this.contour,
    this.outside = 0,
    this.inside = 0,
    this.texture,
    this.textureDepth = 1,
    this.textureInverted = false,
    super.opacity = 1,
    super.mode = .normal,
  }) {
    _range(shadowOpacity, 1, 'shadowOpacity');
    _range(size, _maximumSize, 'size');
    _range(size * depth, _maximumDistance, 'size * depth');
    _range(softness, 1, 'softness');
    _range(soften, _maximumSize, 'soften');
    _range(outside, _maximumSize, 'outside');
    _range(inside, _maximumSize, 'inside');
    _range(altitude, 90, 'altitude');
    if (!angle.isFinite || !textureDepth.isFinite) {
      throw ArgumentError('Invalid relief.');
    }
    _color(highlight);
    _color(shadow);
  }

  @override
  EffectStage get stage => .above;

  @override
  EffectExtent get extent => EffectExtent.bevel(
    size: size,
    depth: depth,
    soften: soften,
    area: area,
    softness: softness,
    outside: outside,
  ).union(EffectExtent.stroke(area == .stroke ? math.max(outside, inside) : 0));

  @override
  double get cost => _blurCost(size * softness + soften, 0) + (texture == null ? 100 : 200);

  @override
  Iterable<ComposeEffectPlane> render(EffectCoverage silhouette, SampleGrid tile) sync* {
    if (size <= 0 || depth <= 0 || area == .stroke && outside + inside <= 0) {
      return;
    }
    final Iterable<({bool highlight, Float64List coverage})> sides = silhouette.bevel(
      area: area,
      size: size,
      depth: depth,
      altitude: altitude,
      angle: angle,
      inward: inward,
      softness: softness,
      soften: soften,
      gloss: gloss,
      contour: contour,
      outside: outside,
      inside: inside,
    );
    for (final (highlight: bool lit, :Float64List coverage) in sides) {
      yield ComposeEffectPlane(
        pixels: ComposeEffect._solid(lit ? highlight : shadow, coverage, silhouette, tile),
        opacity: lit ? opacity : shadowOpacity,
        mode: lit ? mode : shadowMode,
        stage: stage,
      );
    }
    final ComposePattern? pattern = texture;
    if (pattern == null || textureDepth == 0) {
      return;
    }
    final Float64List straight = pattern.renderFill(tile);
    for (int offset = 0; offset < straight.length; offset += 4) {
      final double alpha = straight[offset + 3];
      if (alpha <= 0) {
        continue;
      }
      for (int channel = 0; channel < 3; channel++) {
        straight[offset + channel] /= alpha;
      }
    }
    final Float64List limit = ComposeEffect._crop(silhouette.alpha, silhouette, tile);
    for (final bool darken in [true, false]) {
      final Float64List pixels = EffectCoverage.texture(
        straight,
        depth: textureDepth,
        invert: textureInverted,
        darken: darken,
      );
      // Return to premultiplied samples, then cut them to the silhouette.
      for (int offset = 0; offset < pixels.length; offset += 4) {
        for (int channel = 0; channel < 3; channel++) {
          pixels[offset + channel] *= pixels[offset + 3];
        }
      }
      yield ComposeEffectPlane(
        pixels: CompositePlanes.mask(pixels, limit, 4),
        opacity: 1,
        mode: darken ? .multiply : .screen,
        stage: stage,
      );
    }
  }
}
