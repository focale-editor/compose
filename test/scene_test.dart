import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:test/test.dart';

/// A solid red rectangle in document coordinates.
ComposeLayer _red(
  ComposeRegion bounds, {
  List<ComposeEffect> effects = const [],
  TilePainter? mask,
  ComposeMode mode = .normal,
}) => ComposeLayer(
  bounds: bounds,
  paint: TileSources.rgba8(
    bounds,
    Uint8List.fromList([
      for (int pixel = 0; pixel < bounds.width * bounds.height; pixel++) ...[255, 0, 0, 255],
    ]),
  ),
  effects: effects,
  mask: mask,
  mode: mode,
);

void main() {
  test('solid strokes sample across tile and document edges', () {
    final ComposeRegion pixel = ComposeRegion(left: 2, top: 1, width: 1, height: 1);
    final Composition scene = Composition([
      _red(pixel, effects: [ComposeStroke(fill: const ComposeSolid((1, 1, 1)), outside: 1)]),
    ]);
    for (final int size in [1, 2, 3, 5]) {
      final Uint8List image = scene.rgba8(width: 5, height: 3, maxPixels: 15, tileSize: size);
      for (int i = 0; i < 15; i++) {
        final List<int> expected = i == 7
            ? [255, 0, 0, 255]
            : i % 5 == 0 || i % 5 == 4
            ? [0, 0, 0, 0]
            : [255, 255, 255, 255];
        expect(image.sublist(i * 4, i * 4 + 4), expected, reason: 'tile size $size, pixel $i');
      }
    }
    final Composition offscreen = Composition([
      _red(
        ComposeRegion(left: -1, width: 1, height: 1),
        effects: [ComposeStroke(fill: const ComposeSolid((0, 1, 0)), outside: 1)],
      ),
    ]);
    expect(offscreen.rgba8(width: 1, height: 1, maxPixels: 1), [0, 255, 0, 255]);
  });

  test('isolated children get one opacity and a positioned inverted group mask', () {
    final ComposeRegion bounds = ComposeRegion(width: 3, height: 1);
    final Composition scene = Composition([
      ComposeLayer.group(
        opacity: .5,
        mask: TileSources.mask8(ComposeRegion(left: 1, width: 1, height: 1), Uint8List.fromList([255]), inverted: true),
        children: [_red(bounds), _red(bounds)],
      ),
    ]);
    expect(scene.rgba8(width: 3, height: 1, maxPixels: 3, tileSize: 2), [255, 0, 0, 128, 0, 0, 0, 0, 255, 0, 0, 128]);
  });

  test('dissolve over generated content is stable across tile boundaries', () {
    final Composition scene = Composition([
      ComposeLayer(
        mode: .dissolve,
        opacity: .4,
        paint: (tile, pixels) {
          pixels.fillRange(0, pixels.length, 1);
        },
      ),
    ]);
    Uint8List render(int size) => scene.rgba8(width: 17, height: 19, maxPixels: 323, tileSize: size);
    expect(render(4), render(32));
    expect(render(1).toSet(), {0, 255});
  });

  test('every effect is stable across tile boundaries, with or without a group', () {
    final List<ComposeEffect> effects = [
      ComposeShadow(color: (0, 0, .4), size: 5, spread: .2, distance: 3.5, angle: 30, noise: .3, mode: .multiply),
      ComposeGlow(color: (1, 1, 0), size: 4, opacity: .7, mode: .screen),
      ComposeOverlay(fill: const ComposeSolid((0, 1, 0)), opacity: .5),
      ComposeGlow(color: (1, 1, 1), size: 3, inner: true, opacity: .6),
      ComposeShadow(color: (0, 0, 0), size: 3, distance: 2, inner: true, opacity: .5),
      ComposeStroke(fill: const ComposeSolid((1, 0, 1)), outside: 2, inside: 1, opacity: .8),
    ];
    final ComposeRegion bounds = ComposeRegion(left: 9, top: 7, width: 13, height: 11);
    for (final ComposeLayer layer in [
      _red(bounds, effects: effects),
      ComposeLayer.group(children: [_red(bounds)], effects: effects, opacity: .7, fillOpacity: .4),
    ]) {
      final Composition scene = Composition([
        _red(ComposeRegion(width: 32, height: 16)),
        layer,
        // A styled clipped sibling follows the alpha of the styled base.
        ComposeLayer(
          paint: _red(ComposeRegion(width: 32, height: 12)).paint,
          mode: .screen,
          opacity: .5,
          effects: [effects[2], effects[5]],
          rules: const LayerRules(clipped: true),
        ),
      ]);
      Uint8List render(int size) => scene.rgba8(width: 32, height: 28, maxPixels: 896, tileSize: size);
      final Uint8List whole = render(64);
      expect(render(5), whole);
      expect(render(16), whole);
      expect(scene.rgba8(width: 32, height: 28, maxPixels: 896), whole);
    }
  });

  test('a blended fill ignores the shadow painted below it', () {
    final ComposeRegion pixel = ComposeRegion(width: 1, height: 1);
    final Composition scene = Composition([
      ComposeLayer(paint: TileSources.rgba8(pixel, Uint8List.fromList([255, 255, 255, 255]))),
      ComposeLayer(
        paint: TileSources.rgba8(pixel, Uint8List.fromList([255, 0, 0, 255])),
        mode: .multiply,
        effects: [ComposeShadow(color: (0, 0, 0), size: 0, knockout: false)],
      ),
    ]);
    expect(scene.rgba8(width: 1, height: 1, maxPixels: 1), [255, 0, 0, 255]);
  });

  test('a mask shapes the effects or cuts them', () {
    final ComposeRegion bounds = ComposeRegion(width: 4, height: 1);
    final TilePainter mask = TileSources.mask8(ComposeRegion(width: 2, height: 1), Uint8List.fromList([255, 255]));
    List<int> alpha({required bool cuts}) {
      final Uint8List image = Composition([
        ComposeLayer(
          paint: TileSources.rgba8(bounds, Uint8List(16)..fillRange(0, 16, 255)),
          mask: mask,
          maskHidesEffects: cuts,
          effects: [ComposeStroke(fill: const ComposeSolid((1, 0, 0)), outside: 1)],
        ),
      ]).rgba8(width: 5, height: 1, maxPixels: 5);
      return [for (int i = 3; i < 20; i += 4) image[i]];
    }

    expect(alpha(cuts: false), [255, 255, 255, 0, 0]);
    expect(alpha(cuts: true), [255, 255, 0, 0, 0]);
  });

  test('estimated work covers entire intersecting tiles and their effect margins', () {
    double work(ComposeRegion bounds, [List<ComposeEffect> effects = const []]) =>
        Composition([_red(bounds, effects: effects)]).estimateWork(width: 256, height: 128);
    final ComposeRegion full = ComposeRegion(width: 256, height: 128);
    expect(work(ComposeRegion(left: 256, width: 10, height: 10)), 0);
    expect(work(ComposeRegion(width: 128, height: 128)), work(full) / 2);
    expect(work(ComposeRegion(width: 1, height: 1)), work(full) / 2);
    expect(work(ComposeRegion(left: 127, width: 2, height: 1)), work(full));
    ComposeEffect shadow(double size) => ComposeShadow(color: (0, 0, 0), size: size);
    expect(work(ComposeRegion(left: 127, width: 1, height: 1), [shadow(5)]), work(full, [shadow(5)]));
    expect(work(full, [shadow(5)]), greaterThan(work(full)));
    expect(work(full, [shadow(50)]), greaterThan(work(full, [shadow(5)])));
  });

  test('a partial corner tile only costs its actual dimensions', () {
    final Composition corner = Composition([_red(ComposeRegion(left: 128, top: 128, width: 1, height: 1))]);
    final Composition pixel = Composition([_red(ComposeRegion(width: 1, height: 1))]);
    expect(corner.estimateWork(width: 129, height: 129), pixel.estimateWork(width: 1, height: 1));
  });

  test('work tracks the pixels requested by the renderer with a custom tile size', () {
    int painted = 0;
    final Composition scene = Composition([
      ComposeLayer(
        bounds: ComposeRegion(left: 7, top: -1, width: 2, height: 6),
        paint: (tile, pixels) => painted += tile.width * tile.height,
      ),
    ]);
    final double estimate = scene.estimateWork(width: 11, height: 17, tileSize: 4);
    expect(painted, 0);
    scene.rgba8(width: 11, height: 17, maxPixels: 187, tileSize: 4);
    expect(painted, 7 * 8);
    expect(estimate, painted * 40);
    expect(() => scene.estimateWork(width: 11, height: 17, tileSize: 0), throwsRangeError);
  });

  test('a group effect reads child pixels just outside the canvas', () {
    double work(int left) => Composition([
      ComposeLayer.group(
        children: [_red(ComposeRegion(left: left, width: 1, height: 1))],
        effects: [ComposeGlow(size: 1)],
      ),
    ]).estimateWork(width: 32, height: 32);
    expect(work(-1), work(0));
    expect(work(-1), greaterThan(work(-20)));
  });

  test('invalid geometry and excess pixel budgets fail before requesting content', () {
    final Composition scene = Composition([ComposeLayer(paint: (_, _) => fail('Unexpected paint'))]);
    expect(() => scene.rgba8(width: 9999, height: 9999, maxPixels: 100), throwsArgumentError);
    expect(() => ComposeStroke(fill: const ComposeSolid((0, 0, 0)), outside: double.infinity), throwsRangeError);
    expect(() => ComposeRegion(width: -1, height: 2), throwsArgumentError);
    expect(() => ComposeLayer(paint: (_, _) {}, opacity: double.nan), throwsArgumentError);
  });
}
