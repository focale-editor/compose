import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:test/test.dart';

/// Red at the start of a gradient, blue at its end.
void _redToBlue(double position, Float64List output) => output.setAll(0, [1 - position, 0, position, 1]);

/// Keeps a tonal response unchanged.
double _identity(double value) => value;

void main() {
  final ComposeRegion canvas = ComposeRegion(width: 24, height: 20);
  final ComposeRegion bounds = ComposeRegion(left: 5, top: 4, width: 13, height: 11);
  final Uint8List tile = Uint8List.fromList([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 128]);

  /// A grey rectangle carrying [effects].
  Composition styled(List<ComposeEffect> effects) => Composition([
    ComposeLayer(
      bounds: bounds,
      paint: TileSources.rgba8(
        bounds,
        Uint8List.fromList([
          for (int pixel = 0; pixel < bounds.width * bounds.height; pixel++) ...[128, 128, 128, 255],
        ]),
      ),
      effects: effects,
    ),
  ]);

  final ContourCurve ring = ContourCurve(const [ContourPoint(0, 0), ContourPoint(.5, 1), ContourPoint(1, 0)]);
  final ComposePattern pattern = ComposePattern(rgba: tile, width: 3, height: 1);
  const ComposeGradient gradient = ComposeGradient(start: (5, 0), end: (18, 0), sample: _redToBlue);

  /// Builds every kind of paint and effect.
  final Map<String, List<ComposeEffect>> effects = {
    'gradient overlay': [ComposeOverlay(fill: gradient)],
    'pattern overlay': [ComposeOverlay(fill: pattern)],
    'gradient stroke': [ComposeStroke(fill: gradient, outside: 2)],
    'contour-following stroke': [ComposeStroke(burst: _redToBlue, outside: 2, inside: 2)],
    'contoured shadow': [ComposeShadow(color: (0, 0, 0), size: 4, distance: 2, contour: ring.evaluate)],
    'gradient glow': [ComposeGlow(ramp: _redToBlue, size: 4, jitter: .5, noise: .3)],
    'satin': [ComposeSatin(color: (0, 0, 1), size: 3, distance: 3, contour: ring.evaluate)],
    'textured bevel': [
      ComposeBevel(
        highlight: (1, 1, 1),
        shadow: (0, 0, 0),
        size: 4,
        gloss: _identity,
        texture: pattern,
        textureDepth: .5,
      ),
    ],
    'stroke bevel': [
      ComposeBevel(highlight: (1, 1, 1), shadow: (0, 0, 0), size: 3, area: .stroke, outside: 3, gloss: _identity),
    ],
  };
  for (final MapEntry(:String key, :List<ComposeEffect> value) in effects.entries) {
    test('$key draws the same pixels whatever the tile', () {
      final Composition scene = styled(value);
      final Float64List full = scene.render(canvas);
      expect(full, isNot(styled(const []).render(canvas)));
      for (final (int left, int top) in const [(0, 0), (11, 0), (0, 9), (11, 9)]) {
        final ComposeRegion part = ComposeRegion(left: left, top: top, width: 11, height: 9);
        final Float64List pixels = scene.render(part);
        for (int row = 0; row < part.height; row++) {
          for (int column = 0; column < part.width * 4; column++) {
            final double expected = full[((top + row) * canvas.width + left) * 4 + column];
            expect(pixels[row * part.width * 4 + column], closeTo(expected, 1e-9));
          }
        }
      }
    });
  }

  final ContourCurve inverse = ContourCurve(const [ContourPoint(0, 1), ContourPoint(1, 0)]);
  for (final MapEntry(:String key, :ComposeEffect value) in <String, ComposeEffect>{
    'glow': ComposeGlow(size: 1, contour: inverse.evaluate),
    'gradient glow': ComposeGlow(size: 1, contour: inverse.evaluate, ramp: _redToBlue),
    'shadow': ComposeShadow(color: (0, 0, 0), size: 1, distance: 2, angle: 0, contour: inverse.evaluate),
    'bevel': ComposeBevel(
      highlight: (1, 1, 1),
      shadow: (0, 0, 0),
      size: 1,
      area: .outside,
      gloss: _identity,
      contour: inverse.evaluate,
    ),
    'emboss': ComposeBevel(highlight: (1, 1, 1), shadow: (0, 0, 0), size: 1, area: .both, gloss: inverse.evaluate),
  }.entries) {
    test('an inverted $key curve stays within the effect across tile boundaries', () {
      final Composition scene = styled([value]);
      Uint8List render(int size) => scene.rgba8(width: 48, height: 32, maxPixels: 1536, tileSize: size);
      final Uint8List whole = render(48);
      expect(whole.last, 0);
      int visible = 0;
      for (int i = 3; i < whole.length; i += 4) {
        if (whole[i] != 0) {
          visible++;
        }
      }
      expect(visible, greaterThan(bounds.width * bounds.height));
      expect(render(8), whole);
    });
  }

  test('an outer bevel samples the blur beyond its expanded silhouette', () {
    final Composition scene = styled([
      ComposeBevel(
        highlight: (1, 1, 1),
        shadow: (0, 0, 0),
        size: 12,
        depth: .2,
        softness: 1,
        area: .outside,
        gloss: _identity,
        contour: inverse.evaluate,
      ),
    ]);
    Uint8List render(int size) => scene.rgba8(width: 56, height: 24, maxPixels: 1344, tileSize: size);
    final Uint8List whole = render(56);
    expect(whole.last, 0);
    expect(render(8), whole);
  });

  test('a contour-following stroke goes from its inner edge to its outer edge', () {
    final Float64List pixels = styled([ComposeStroke(burst: _redToBlue, outside: 4)]).render(canvas);
    final int row = 9 * canvas.width;
    final int nearest = (row + 4) * 4;
    final int farthest = (row + 1) * 4;
    expect(pixels[nearest], greaterThan(pixels[nearest + 2]));
    expect(pixels[farthest + 2], greaterThan(pixels[farthest]));
  });

  test('a tonal gate hides the dark pixels of a layer', () {
    final Composition scene = Composition([
      ComposeLayer(paint: (_, pixels) => pixels.setAll(0, [0, 0, 1, 1, 0, 0, 1, 1])),
      ComposeLayer(
        paint: (_, pixels) => pixels.setAll(0, [.1, .1, .1, 1, .9, .9, .9, 1]),
        blendGate: const BlendGate(
          gray: TonePair(source: ToneRange(shadowStart: .5, shadowEnd: .5)),
        ),
      ),
    ]);
    final Float64List pixels = scene.render(ComposeRegion(width: 2, height: 1));
    expect(pixels.sublist(0, 4), [0, 0, 1, 1]);
    expect(pixels[4], closeTo(.9, 1e-12));
  });

  test('a contour survives serialization and rejects malformed input', () {
    expect(ContourCurve.fromJson(ring.toJson()), ring);
    expect(ring.hashCode, ContourCurve(ring.points).hashCode);
    expect(ring.evaluate(.5), 1);
    expect(ContourCurve.linear.isLinear, isTrue);
    expect(ContourCurve.fromJson(const [0, 1]), isNull);
  });

  test('invalid paints are refused before rendering', () {
    expect(() => ComposePattern(rgba: tile, width: 2, height: 1), throwsArgumentError);
    expect(() => ComposeShadow(color: (double.nan, 0, 0), size: 1), throwsArgumentError);
    expect(() => ComposeSatin(color: (0, 0, 0), size: 1000, contour: _identity), throwsRangeError);
  });
}
