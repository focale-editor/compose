import 'dart:math' as math;
import 'dart:typed_data';

import 'package:compose/src/blend.dart';
import 'package:compose/src/coverage.dart';
import 'package:compose/src/planes.dart';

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
    if (width <= 0 || height <= 0) throw ArgumentError('Expected positive dimensions.');
  }

  /// Grows all edges equally to sample effects across adjacent tiles.
  ComposeRegion _expand(int by) =>
      by == 0 ? this : ComposeRegion(left: left - by, top: top - by, width: width + by * 2, height: height + by * 2);

  /// Returns whether any pixel belongs to both regions.
  bool intersects(ComposeRegion other) =>
      left < other.left + other.width &&
      top < other.top + other.height &&
      left + width > other.left &&
      top + height > other.top;

  /// Visits shared scanline spans with pixel indices in this and the other buffer.
  void spans(ComposeRegion other, void Function(int target, int source, int length) copy) {
    final int start = math.max(left, other.left);
    final int count = math.min(left + width, other.left + other.width) - start;
    if (count <= 0) return;
    final int end = math.min(top + height, other.top + other.height);
    for (int y = math.max(top, other.top); y < end; y++) {
      copy((y - top) * width + start - left, (y - other.top) * other.width + start - other.left, count);
    }
  }
}

/// Fills a zeroed tile with premultiplied RGBA or one channel for a mask.
/// The caller may paint raster samples or rasterize vector geometry on demand.
typedef TilePainter = void Function(ComposeRegion region, Float64List output);

/// Ready-made tile readers for straight 8-bit sources. Inputs are borrowed.
abstract final class TileSources {
  /// Places straight row-major RGBA samples at their document coordinates.
  static TilePainter rgba8(ComposeRegion bounds, Uint8List bytes) {
    if (bytes.length != bounds.width * bounds.height * 4) throw ArgumentError('Invalid RGBA dimensions.');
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
  }) {
    return (region, output) {
      if (!region.intersects(bounds)) return;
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
  }

  /// Samples a mask with a constant value outside its saved bounds.
  static TilePainter mask8(ComposeRegion bounds, Uint8List bytes, {int outside = 0, bool inverted = false}) {
    if (bytes.length != bounds.width * bounds.height) throw ArgumentError('Invalid mask dimensions.');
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

/// A solid stroke applied to the layer silhouette above its blended pixels.
final class ComposeStroke {
  /// Straight RGB in the document working space.
  final ComposeRgb color;

  /// Width outside the silhouette in pixels.
  final double outside;

  /// Width inside the silhouette in pixels.
  final double inside;

  /// Coverage multiplier from zero to one.
  final double opacity;

  /// Independent blend operation for this effect.
  final ComposeMode mode;

  /// Creates a stroke with a bounded neighbourhood on either side of the edge.
  ComposeStroke({required this.color, this.outside = 0, this.inside = 0, this.opacity = 1, this.mode = .normal}) {
    if (!outside.isFinite || outside < 0 || outside > 256) throw RangeError.range(outside, 0, 256, 'outside');
    if (!inside.isFinite || inside < 0 || inside > 256) throw RangeError.range(inside, 0, 256, 'inside');
    _opacity(opacity);
    if (!color.$1.isFinite || !color.$2.isFinite || !color.$3.isFinite) throw ArgumentError('Invalid stroke colour.');
  }

  /// Number of neighbouring pixels required before cropping to the tile.
  int get _halo => math.max(outside, inside).ceil();
}

/// Checks a normalized opacity before rendering.
void _opacity(double value) {
  if (!value.isFinite || value < 0 || value > 1) throw ArgumentError.value(value, 'opacity');
}

/// A layer's content and composition policy, independent of its file format.
final class ComposeLayer {
  /// Content provider, with transparent pixels outside the supplied drawing.
  final TilePainter paint;

  /// Optional exact or conservative extent before adding the stroke.
  final ComposeRegion? bounds;

  /// Per-pixel coverage applied before effects.
  final TilePainter? mask;

  /// Colour operation against the current backdrop.
  final ComposeMode mode;

  /// Opacity of the content and its effects.
  final double opacity;

  /// Additional opacity applied only to the fill.
  final double fillOpacity;

  /// Optional outline generated from the unattenuated silhouette.
  final ComposeStroke? stroke;

  /// Creates a compositable leaf from a paint callback.
  ComposeLayer({
    required this.paint,
    this.bounds,
    this.mask,
    this.mode = .normal,
    this.opacity = 1,
    this.fillOpacity = 1,
    this.stroke,
  }) {
    _opacity(opacity);
    _opacity(fillOpacity);
  }

  /// Paints children in isolation and applies the group opacity exactly once.
  factory ComposeLayer.group({
    required Iterable<ComposeLayer> children,
    TilePainter? mask,
    ComposeMode mode = .normal,
    double opacity = 1,
  }) {
    final List<ComposeLayer> layers = List.unmodifiable(children);
    return ComposeLayer(
      mask: mask,
      mode: mode,
      opacity: opacity,
      paint: (region, output) {
        for (final ComposeLayer child in layers) {
          child._apply(region, output);
        }
      },
    );
  }

  /// Blends a local fill followed by its outline using absolute coordinates.
  void _apply(ComposeRegion tile, Float64List destination) {
    if (opacity == 0) return;
    final ComposeRegion region = tile._expand(stroke?._halo ?? 0);
    if (bounds?.intersects(region) == false) return;
    final int count = region.width * region.height;
    final Float64List pixels = Float64List(count * 4);
    paint(region, pixels);
    if (mask case final TilePainter readMask) {
      final Float64List coverage = Float64List(count);
      readMask(region, coverage);
      CompositePlanes.mask(pixels, coverage, 4);
    }

    /// The halo supplies neighbours for strokes but never contributes twice.
    void blend(Float64List data, ComposeMode operation, double alpha) {
      CompositePlanes.blend(
        destination,
        data,
        width: tile.width,
        left: tile.left,
        top: tile.top,
        mode: operation,
        opacity: opacity * alpha,
      );
    }

    final ComposeStroke? outline = stroke;
    if (outline == null) {
      blend(pixels, mode, fillOpacity);
      return;
    }
    final Float64List cropped = Float64List(destination.length);
    tile.spans(region, (target, source, length) {
      cropped.setRange(4 * target, 4 * (target + length), pixels, 4 * source);
    });
    blend(cropped, mode, fillOpacity);
    final Float64List alpha = Float64List(count);
    for (int i = 0; i < count; i++) {
      alpha[i] = pixels[4 * i + 3];
    }
    final Float64List band = AlphaCoverage.stroke(alpha, region.width, region.height, outline.outside, outline.inside);
    tile.spans(region, (target, source, length) {
      for (int i = 0; i < length; i++) {
        final double a = band[source + i];
        final int index = (target + i) * 4;
        cropped[index] = outline.color.$1 * a;
        cropped[index + 1] = outline.color.$2 * a;
        cropped[index + 2] = outline.color.$3 * a;
        cropped[index + 3] = a;
      }
    });
    blend(cropped, outline.mode, outline.opacity);
  }
}

/// An ordered stack with the bottom layer first. Inputs remain caller-owned.
final class Composition {
  /// Layers in painting order.
  final List<ComposeLayer> layers;

  /// Captures the layer order without copying any source planes.
  Composition(Iterable<ComposeLayer> layers) : layers = List.unmodifiable(layers);

  /// Produces a premultiplied floating tile for further processing.
  Float64List render(ComposeRegion region) {
    final Float64List result = Float64List(region.width * region.height * 4);
    for (final ComposeLayer layer in layers) {
      layer._apply(region, result);
    }
    return result;
  }

  /// Returns straight RGBA8, quantizing only after the entire stack is painted.
  ///
  /// The caller sets the output pixel budget. Temporary planes use at most
  /// [tileSize] pixels per axis plus a stroke halo on each side.
  Uint8List rgba8({required int width, required int height, required int maxPixels, int tileSize = 128}) {
    RangeError.checkValueInInterval(tileSize, 1, 1024, 'tileSize');
    if (width < 1 || height < 1 || maxPixels < 1 || width > maxPixels ~/ height) {
      throw ArgumentError('Output dimensions exceed the pixel budget.');
    }
    final Uint8List result = Uint8List(4 * width * height);
    for (int y = 0; y < height; y += tileSize) {
      for (int x = 0; x < width; x += tileSize) {
        final ComposeRegion tile = ComposeRegion(
          left: x,
          top: y,
          width: math.min(tileSize, width - x),
          height: math.min(tileSize, height - y),
        );
        final Float64List pixels = render(tile);
        for (int row = 0; row < tile.height; row++) {
          for (int col = 0; col < tile.width; col++) {
            final int src = (row * tile.width + col) * 4;
            final int dst = ((y + row) * width + x + col) * 4;
            final double alpha = pixels[src + 3];
            if (alpha <= 0) continue;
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
