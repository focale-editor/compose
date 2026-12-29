import 'dart:math' as math;
import 'dart:typed_data';

import 'package:compose/src/blend.dart';
import 'package:compose/src/blending.dart';
import 'package:compose/src/coverage.dart';
import 'package:compose/src/effect.dart';
import 'package:compose/src/effects.dart';
import 'package:compose/src/fills.dart';
import 'package:compose/src/plan.dart';
import 'package:compose/src/planes.dart';
import 'package:compose/src/sampling.dart';
import 'package:compose/src/style.dart';
import 'package:compose/src/tonal.dart';

/// Pixel rectangle with a document-space origin and exclusive far edges.
final class ComposeRegion {
  /// First column, which can be negative for an effect halo.
  final int left;

  /// First row, which can be negative for an effect halo.
  final int top;

  /// Number of columns.
  final int width;

  /// Number of rows.
  final int height;

  /// Defines an integer region in output pixels.
  ComposeRegion({this.left = 0, this.top = 0, required this.width, required this.height}) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Expected positive dimensions.');
    }
  }

  /// Grows all edges equally to sample effects across adjacent tiles.
  ComposeRegion _expand(int by) => by == 0 ? this : ComposeRegion(left: left - by, top: top - by, width: width + by * 2, height: height + by * 2);

  /// Returns whether any pixel belongs to both regions.
  bool intersects(ComposeRegion other) => left < other.left + other.width && top < other.top + other.height && left + width > other.left && top + height > other.top;

  /// Copies the samples of this region out of a plane covering [source].
  Float64List _crop(ComposeRegion source, Float64List samples, int channels) {
    final Float64List result = Float64List(width * height * channels);
    spans(source, (target, origin, length) {
      result.setRange(target * channels, (target + length) * channels, samples, origin * channels);
    });
    return result;
  }

  /// Visits shared scanline spans with pixel indices in this and the other buffer.
  void spans(ComposeRegion other, void Function(int target, int source, int length) copy) {
    final int start = math.max(left, other.left);
    final int count = math.min(left + width, other.left + other.width) - start;
    if (count <= 0) {
      return;
    }
    final int end = math.min(top + height, other.top + other.height);
    for (int y = math.max(top, other.top); y < end; y++) {
      copy((y - top) * width + start - left, (y - other.top) * other.width + start - other.left, count);
    }
  }
}

/// Fills a zeroed tile with premultiplied RGBA or one channel for a mask.
/// The caller may paint raster samples or rasterize vector geometry on demand.
typedef TilePainter = void Function(ComposeRegion region, Float64List output);

/// Maps one straight working RGB colour, without access to its neighbours.
///
/// The callback clamps its result when the working space is bounded.
typedef ColorAdjustment = ComposeRgb Function(ComposeRgb color);

/// Ready-made tile readers for straight 8-bit sources. Inputs are borrowed.
abstract final class TileSources {
  /// Places straight row-major RGBA samples at their document coordinates.
  static TilePainter rgba8(ComposeRegion bounds, Uint8List bytes) {
    if (bytes.length != bounds.width * bounds.height * 4) {
      throw ArgumentError('Invalid RGBA dimensions.');
    }
    return (region, output) {
      region.spans(bounds, (target, source, length) {
        for (int i = 0; i < length; i++) {
          final int src = (source + i) * 4;
          final int dst = (target + i) * 4;
          final double alpha = bytes[src + 3] / 255;
          for (int c = 0; c < 3; c++) {
            output[dst + c] = bytes[src + c] / 255 * alpha;
          }
          output[dst + 3] = alpha;
        }
      });
    };
  }

  /// Reads separate colour and optional alpha planes without a packed copy.
  ///
  /// The channels are acquired only for intersecting tiles, which lets a
  /// format adapter defer decompression until pixels are actually requested.
  static TilePainter planar8(
    ComposeRegion bounds, {
    required Uint8List Function() red,
    required Uint8List Function() green,
    required Uint8List Function() blue,
    Uint8List Function()? alpha,
  }) => (region, output) {
    if (!region.intersects(bounds)) {
      return;
    }
    final Uint8List r = red();
    final Uint8List g = green();
    final Uint8List b = blue();
    final Uint8List? a = alpha?.call();
    final int count = bounds.width * bounds.height;
    if (r.length != count || g.length != count || b.length != count || a != null && a.length != count) {
      throw ArgumentError('Invalid colour plane dimensions.');
    }
    region.spans(bounds, (target, source, length) {
      for (int i = 0; i < length; i++) {
        final int src = source + i;
        final int dst = (target + i) * 4;
        final double opacity = (a?[src] ?? 255) / 255;
        output[dst] = r[src] / 255 * opacity;
        output[dst + 1] = g[src] / 255 * opacity;
        output[dst + 2] = b[src] / 255 * opacity;
        output[dst + 3] = opacity;
      }
    });
  };

  /// Samples a mask with a constant value outside its saved bounds.
  static TilePainter mask8(ComposeRegion bounds, Uint8List bytes, {int outside = 0, bool inverted = false}) {
    if (bytes.length != bounds.width * bounds.height) {
      throw ArgumentError('Invalid mask dimensions.');
    }
    RangeError.checkValueInInterval(outside, 0, 255, 'outside');
    double value(int sample) => (inverted ? 255 - sample : sample) / 255;
    return (region, output) {
      output.fillRange(0, output.length, value(outside));
      region.spans(bounds, (target, source, length) {
        for (int i = 0; i < length; i++) {
          output[target + i] = value(bytes[source + i]);
        }
      });
    };
  }
}

/// Checks a normalized opacity before rendering.
void _opacity(double value) {
  if (!value.isFinite || value < 0 || value > 1) {
    throw ArgumentError.value(value, 'opacity');
  }
}

/// A layer's content and composition policy, independent of its file format.
final class ComposeLayer {
  /// Content provider, with transparent pixels outside the supplied drawing.
  final TilePainter paint;

  /// Optional exact or conservative extent before adding any effect.
  final ComposeRegion? bounds;

  /// Per-pixel coverage of the content. See [maskHidesEffects].
  final TilePainter? mask;

  /// Colour operation against the current backdrop.
  final ComposeMode mode;

  /// Opacity of the content and its effects.
  final double opacity;

  /// Additional opacity applied only to the fill.
  final double fillOpacity;

  /// Effects generated from the unattenuated silhouette, in painting order.
  final List<ComposeEffect> effects;

  /// Whether the mask cuts the effects instead of shaping them.
  final bool maskHidesEffects;

  /// Whether interior effects join the fill before the layer is blended.
  final bool groupInterior;

  /// Optional visibility limits from the colours of the fill and its backdrop.
  final BlendGate? blendGate;

  /// Optional rules for blending in linear light or like GIMP.
  final LayerBlending? blending;

  /// How this layer participates in sibling clipping and knockout.
  final LayerRules rules;

  /// Colour change applied to the backdrop by an adjustment layer.
  final ColorAdjustment? _adjust;

  /// Children that operate directly on the backdrop of a pass-through group.
  final Composition? _passThrough;

  /// Nested stack of either kind of group, for planning only.
  final Composition? _children;

  /// Creates a compositable leaf from a paint callback.
  ComposeLayer({
    required this.paint,
    this.bounds,
    this.mask,
    this.mode = .normal,
    this.opacity = 1,
    this.fillOpacity = 1,
    Iterable<ComposeEffect> effects = const [],
    this.maskHidesEffects = false,
    this.groupInterior = false,
    this.blendGate,
    this.blending,
    this.rules = const LayerRules(),
  }) : effects = List.unmodifiable(effects),
       _adjust = null,
       _passThrough = null,
       _children = null {
    _opacity(opacity);
    _opacity(fillOpacity);
    _checkBlending();
  }

  /// Recolours the layers below, limited to their existing coverage.
  ///
  /// The result replaces the backdrop through [mask], [mode] and [opacity].
  /// Set [clipped] to adjust only the preceding base. An adjustment never
  /// changes alpha and cannot be a clipping base itself.
  ComposeLayer.adjustment({
    required this._adjust,
    this.mask,
    this.mode = .normal,
    this.opacity = 1,
    bool visible = true,
    bool clipped = false,
  }) : paint = _paintNothing,
       bounds = null,
       fillOpacity = 1,
       effects = const [],
       maskHidesEffects = false,
       groupInterior = false,
       blendGate = null,
       blending = null,
       rules = LayerRules(visible: visible, clipped: clipped, acceptsClipping: false),
       _passThrough = null,
       _children = null {
    _opacity(opacity);
  }

  /// Applies group opacity once, optionally letting children see the backdrop.
  ///
  /// A pass-through group has no independent blend, effect or knockout operation.
  /// Its isolated paint source is used if a clipping base is required.
  factory ComposeLayer.group({
    required Iterable<ComposeLayer> children,
    TilePainter? mask,
    ComposeMode mode = .normal,
    double opacity = 1,
    double fillOpacity = 1,
    Iterable<ComposeEffect> effects = const [],
    bool maskHidesEffects = false,
    bool groupInterior = false,
    BlendGate? blendGate,
    LayerBlending? blending,
    bool passThrough = false,
    LayerRules rules = const LayerRules(),
  }) {
    if (passThrough && (mode != .normal || rules.knockout || fillOpacity != 1 || effects.isNotEmpty || blendGate != null || blending != null)) {
      throw ArgumentError('Pass-through groups require normal blending without effects or knockout.');
    }
    _opacity(opacity);
    _opacity(fillOpacity);
    return ComposeLayer._group(
      Composition(children),
      mask: mask,
      mode: mode,
      opacity: opacity,
      fillOpacity: fillOpacity,
      effects: List.unmodifiable(effects),
      maskHidesEffects: maskHidesEffects,
      groupInterior: groupInterior,
      blendGate: blendGate,
      blending: blending,
      passThrough: passThrough,
      rules: rules,
    );
  }

  /// Retains one immutable plan per nested stack.
  ComposeLayer._group(
    Composition group, {
    required this.mask,
    required this.mode,
    required this.opacity,
    required this.fillOpacity,
    required this.effects,
    required this.maskHidesEffects,
    required this.groupInterior,
    required this.blendGate,
    required this.blending,
    required bool passThrough,
    required this.rules,
  }) : _adjust = null,
       _passThrough = passThrough ? group : null,
       _children = group,
       paint = group._paint,
       bounds = null {
    _checkBlending();
  }

  /// Rejects rules that no format combines with layer effects.
  void _checkBlending() {
    if (blending != null && effects.isNotEmpty) {
      throw ArgumentError('Effects require standard blending.');
    }
  }

  /// Extra pixels read on each side of a tile to evaluate the effects.
  late final int _halo = effects.isEmpty ? 0 : effects.fold(EffectExtent.none, (extent, effect) => extent.union(effect.extent)).input.ceil() + 2;

  /// Reads an optional mask into a fresh tile.
  Float64List? _coverage(ComposeRegion tile) {
    final TilePainter? read = mask;
    if (read == null) {
      return null;
    }
    final Float64List coverage = Float64List(tile.width * tile.height);
    read(tile, coverage);
    return coverage;
  }

  /// Produces the mask-shaped source used by clipping and layer effects.
  Float64List _source(ComposeRegion region) {
    final Float64List pixels = Float64List(region.width * region.height * 4);
    paint(region, pixels);
    if (_coverage(region) case final Float64List coverage) {
      CompositePlanes.mask(pixels, coverage, 4);
    }
    return pixels;
  }

  /// Leaves a tile transparent, for layers without content of their own.
  static void _paintNothing(ComposeRegion region, Float64List output) {}

  /// Replaces the colours of [destination] while preserving its alpha.
  void _applyAdjustment(ComposeRegion tile, Float64List destination, ColorAdjustment adjust) {
    final Float64List changed = CompositePlanes.replacement(Float64List.fromList(destination), 4);
    for (int offset = 0; offset < changed.length; offset += 4) {
      if (destination[offset + 3] <= 0) {
        continue;
      }
      final (double red, double green, double blue) = adjust((
        changed[offset],
        changed[offset + 1],
        changed[offset + 2],
      ));
      changed[offset] = red;
      changed[offset + 1] = green;
      changed[offset + 2] = blue;
    }
    _blend(tile, destination, changed, mode, opacity: opacity, preserveAlpha: true, coverage: _coverage(tile));
  }

  /// Blends the fill and its effects using absolute coordinates.
  void _apply(
    ComposeRegion tile,
    Float64List destination, {
    bool preserveAlpha = false,
    List<ComposeLayer> clipped = const [],
    Float64List? prepared,
    bool hasBackdrop = true,
  }) {
    if (opacity == 0) {
      return;
    }
    if (_passThrough case final Composition group when !preserveAlpha && clipped.isEmpty) {
      if (mask == null && opacity == 1) {
        group._paint(tile, destination, hasBackdrop: hasBackdrop);
      } else {
        final Float64List changed = Float64List.fromList(destination);
        group._paint(tile, changed, hasBackdrop: hasBackdrop);
        CompositePlanes.interpolate(destination, changed, channels: 4, coverage: _coverage(tile), opacity: opacity);
      }
      return;
    }
    if (bounds?.intersects(tile._expand(_halo)) == false) {
      return;
    }
    if (_adjust case final ColorAdjustment adjust) {
      _applyAdjustment(tile, destination, adjust);
      return;
    }
    if (effects.isNotEmpty) {
      _applyStyle(tile, destination, preserveAlpha: preserveAlpha, clipped: clipped);
      return;
    }
    final Float64List pixels = prepared ?? _source(tile);
    _finishFill(tile, destination, pixels, clipped);
    if (blending case final LayerBlending own) {
      final bool detached = !hasBackdrop && own.clipToBackdrop;
      CompositePlanes.blendInSpaces(
        destination,
        pixels,
        rules: detached ? own.isolated : own,
        width: tile.width,
        left: tile.left,
        top: tile.top,
        mode: detached ? .normal : mode,
        opacity: opacity * fillOpacity,
        preserveAlpha: preserveAlpha,
        coverage: blendGate?.coverage(pixels, destination),
      );
      return;
    }
    _blend(
      tile,
      destination,
      pixels,
      mode,
      opacity: opacity * fillOpacity,
      preserveAlpha: preserveAlpha,
      coverage: blendGate?.coverage(pixels, destination),
    );
  }

  /// Paints clipped siblings into the fill, then clears the knockout shape.
  void _finishFill(ComposeRegion tile, Float64List destination, Float64List fill, List<ComposeLayer> clipped) {
    for (final ComposeLayer child in clipped) {
      child._apply(tile, fill, preserveAlpha: true);
    }
    if (rules.knockout) {
      CompositePlanes.erase(destination, CompositePlanes.alpha(fill, 4, opacity: opacity), 4);
    }
  }

  /// Blends one tile-sized plane at its document position.
  static Float64List _blend(
    ComposeRegion tile,
    Float64List destination,
    Float64List source,
    ComposeMode mode, {
    required double opacity,
    required bool preserveAlpha,
    Float64List? backdrop,
    Float64List? coverage,
  }) => CompositePlanes.blend(
    destination,
    source,
    backdrop: backdrop,
    coverage: coverage,
    width: tile.width,
    left: tile.left,
    top: tile.top,
    mode: mode,
    opacity: opacity,
    preserveAlpha: preserveAlpha,
  );

  /// Assembles the fill and its effects through the shared [StylePlan].
  ///
  /// Only the silhouette and coverage planes carry the halo. Coloured planes
  /// are limited to [tile].
  void _applyStyle(
    ComposeRegion tile,
    Float64List destination, {
    required bool preserveAlpha,
    required List<ComposeLayer> clipped,
  }) {
    final ComposeRegion region = tile._expand(_halo);
    final Float64List content = Float64List(region.width * region.height * 4);
    paint(region, content);
    final Float64List alpha = CompositePlanes.alpha(content, 4);
    final Float64List fill = tile._crop(region, content, 4);
    Float64List? tileMask;
    if (_coverage(region) case final Float64List coverage) {
      tileMask = tile._crop(region, coverage, 1);
      CompositePlanes.mask(fill, tileMask, 4);
      if (!maskHidesEffects) {
        AlphaCoverage.intersect(alpha, coverage);
      }
    }
    if (alpha.every((value) => value == 0)) {
      return;
    }
    _finishFill(tile, destination, fill, clipped);
    if (fillOpacity != 1) {
      for (int i = 0; i < fill.length; i++) {
        fill[i] *= fillOpacity;
      }
    }
    final Float64List? gate = blendGate?.coverage(fill, destination);
    if (gate != null && groupInterior) {
      CompositePlanes.mask(fill, gate, 4);
    }
    final Float64List tileAlpha = tile._crop(region, alpha, 1);
    final SampleGrid tileGrid = (
      left: tile.left.toDouble(),
      top: tile.top.toDouble(),
      width: tile.width,
      height: tile.height,
    );
    final EffectCoverage silhouette = EffectCoverage(alpha, (
      left: region.left.toDouble(),
      top: region.top.toDouble(),
      width: region.width,
      height: region.height,
    ));
    // The fill blends with the pixels below its own shadows and glows.
    final Float64List? backdrop = mode != .normal && effects.any((effect) => effect.stage == .behind) ? Float64List.fromList(destination) : null;
    StylePlan(
      groupInterior: groupInterior,
      hasBlendGate: gate != null,
      mode: mode,
      fillOpacity: fillOpacity,
      transparencyShapesLayer: true,
    ).composite<ComposeEffectPlane>(
      destination: destination,
      fill: fill,
      shape: PlaneFill.solid(Float64List(fill.length), const [1, 1, 1], 1, coverage: tileAlpha),
      effects: [for (final ComposeEffect effect in effects) ...effect.render(silhouette, tileGrid)],
      channels: 4,
      opacity: opacity,
      preserveAlpha: preserveAlpha,
      mask: maskHidesEffects ? tileMask : null,
      map: (samples) => samples,
      blend: (target, source, effect, {required opacity, required local, required preserveAlpha}) => _blend(
        tile,
        target,
        source,
        effect?.mode ?? mode,
        opacity: opacity,
        preserveAlpha: preserveAlpha,
        backdrop: effect == null ? backdrop : null,
        coverage: effect == null && !groupInterior ? gate : null,
      ),
    );
  }
}

/// An ordered stack with the bottom layer first. Inputs remain caller-owned.
final class Composition {
  /// Layers in painting order.
  final List<ComposeLayer> layers;

  /// Captures the layer order without copying any source planes.
  Composition(Iterable<ComposeLayer> layers) : layers = List.unmodifiable(layers);

  /// Structural operations reused for every tile of this stack.
  late final LayerPlan<ComposeLayer> plan = LayerPlan(
    length: layers.length,
    layerAt: (i) => layers[i],
    rules: (layer) => layer.rules,
  );

  /// Applies the precomputed clipping runs against the supplied backdrop.
  ///
  /// Without [hasBackdrop], the lowest layer supplies its own alpha.
  void _paint(ComposeRegion region, Float64List output, {bool hasBackdrop = false}) {
    bool composed = hasBackdrop;
    for (final LayerStep<ComposeLayer> step in plan.steps) {
      final ComposeLayer base = step.base;
      if (base.opacity == 0) {
        continue;
      }
      switch (step.policy) {
        case .none:
        case .grouped:
          base._apply(region, output, clipped: step.clipped, hasBackdrop: composed);
        case .individual:
          if (base.bounds?.intersects(region) == false) {
            base._apply(region, output, hasBackdrop: composed);
            composed = true;
            continue;
          }
          final Float64List source = base._source(region);
          final Float64List coverage = CompositePlanes.alpha(source, 4, opacity: base.opacity);
          base._apply(region, output, prepared: base.effects.isEmpty ? source : null, hasBackdrop: composed);
          for (final ComposeLayer child in step.clipped) {
            final Float64List changed = Float64List.fromList(output);
            child._apply(region, changed);
            CompositePlanes.interpolate(output, changed, channels: 4, coverage: coverage);
          }
      }
      composed = true;
    }
  }

  /// Widest halo of this stack, including nested groups.
  late final int _halo = layers.fold(0, (halo, layer) => math.max(halo, layer._halo + (layer._children?._halo ?? 0)));

  /// Resolves the same tile grid for estimation and rendering.
  int _tileSize(int? requested) => RangeError.checkValueInInterval(requested ?? (_halo * 2).clamp(128, 512), 1, 1024, 'tileSize');

  /// Approximate number of arithmetic operations needed by [rgba8].
  ///
  /// Each intersecting tile is processed in full. Supply the same [tileSize]
  /// as for [rgba8] when overriding the default. No pixels are read.
  double estimateWork({required int width, required int height, int? tileSize}) => _work(ComposeRegion(width: width, height: height), _tileSize(tileSize), 0);

  /// Counts intersecting tiles along one axis, clipping the last tile to the canvas.
  static ({int pixels, int count}) _span(int length, int tile, int start, int size) {
    final int end = math.min(start + size, length);
    if (end <= 0 || start >= length) {
      return (pixels: 0, count: 0);
    }
    final int first = math.max(0, start) ~/ tile;
    final int limit = (end + tile - 1) ~/ tile;
    return (pixels: math.min(length, limit * tile) - first * tile, count: limit - first);
  }

  /// Counts the margins of enclosing groups on every tile they paint.
  double _work(ComposeRegion area, int tile, int inheritedHalo) {
    double total = 0;
    for (final LayerStep<ComposeLayer> step in plan.steps) {
      if (step.base.opacity == 0) {
        continue;
      }
      for (final ComposeLayer layer in [step.base, ...step.clipped]) {
        if (layer.opacity == 0) {
          continue;
        }
        final int halo = inheritedHalo + layer._halo;
        final ComposeRegion extent = layer.bounds?._expand(halo) ?? area;
        final ({int pixels, int count}) x = _span(area.width, tile, extent.left, extent.width);
        final ({int pixels, int count}) y = _span(area.height, tile, extent.top, extent.height);
        if (x.count == 0 || y.count == 0) {
          continue;
        }

        // Blending uses the parent tile. Effects and child layers read its expanded source.
        double pixels(int margin) => (x.pixels + 2 * margin * x.count).toDouble() * (y.pixels + 2 * margin * y.count);
        total += pixels(inheritedHalo) * _blendCost(layer);
        if (layer.effects.isNotEmpty) {
          final double effects = layer.effects.fold(0, (sum, effect) => sum + effect.cost);
          total += pixels(halo) * effects;
        }
        if (layer._children case final Composition group) {
          total += group._work(area, tile, halo);
        }
      }
    }
    return total;
  }

  /// Cost per pixel of blending a layer over its backdrop.
  static double _blendCost(ComposeLayer layer) {
    if (layer.blending != null) {
      return 400;
    }
    return layer.mode == .normal && layer._adjust == null ? 40 : 100;
  }

  /// Produces a premultiplied floating tile for further processing.
  Float64List render(ComposeRegion region) {
    final Float64List result = Float64List(region.width * region.height * 4);
    _paint(region, result);
    return result;
  }

  /// Returns straight RGBA8, quantizing only after the entire stack is painted.
  ///
  /// The caller sets the output pixel budget. Temporary planes use at most
  /// [tileSize] pixels per axis plus an effect halo on each side. By default
  /// tiles grow with that halo, so wide effects do not repeat most of the work.
  Uint8List rgba8({required int width, required int height, required int maxPixels, int? tileSize}) {
    final int size = _tileSize(tileSize);
    if (width < 1 || height < 1 || maxPixels < 1 || width > maxPixels ~/ height) {
      throw ArgumentError('Output dimensions exceed the pixel budget.');
    }
    final Uint8List result = Uint8List(4 * width * height);
    for (int y = 0; y < height; y += size) {
      for (int x = 0; x < width; x += size) {
        final ComposeRegion tile = ComposeRegion(
          left: x,
          top: y,
          width: math.min(size, width - x),
          height: math.min(size, height - y),
        );
        final Float64List pixels = render(tile);
        for (int row = 0; row < tile.height; row++) {
          for (int col = 0; col < tile.width; col++) {
            final int src = (row * tile.width + col) * 4;
            final int dst = ((y + row) * width + x + col) * 4;
            final double alpha = pixels[src + 3];
            if (alpha <= 0) {
              continue;
            }
            for (int c = 0; c < 3; c++) {
              result[dst + c] = (pixels[src + c] / alpha * 255).clamp(0, 255).round();
            }
            result[dst + 3] = (alpha * 255).clamp(0, 255).round();
          }
        }
      }
    }
    return result;
  }
}
