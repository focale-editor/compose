import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:test/test.dart';

/// A solid red rectangle in document coordinates.
ComposeLayer _red(ComposeRegion bounds, {ComposeStroke? stroke, TilePainter? mask, ComposeMode mode = .normal}) =>
    ComposeLayer(
      bounds: bounds,
      paint: TileSources.rgba8(
        bounds,
        Uint8List.fromList([
          for (int pixel = 0; pixel < bounds.width * bounds.height; pixel++) ...[255, 0, 0, 255],
        ]),
      ),
      stroke: stroke,
      mask: mask,
      mode: mode,
    );

void main() {
  test('solid strokes sample across tile and document edges', () {
    final ComposeRegion pixel = ComposeRegion(left: 2, top: 1, width: 1, height: 1);
    final Composition scene = Composition([
      _red(pixel, stroke: ComposeStroke(color: (1, 1, 1), outside: 1)),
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
      _red(ComposeRegion(left: -1, width: 1, height: 1), stroke: ComposeStroke(color: (0, 1, 0), outside: 1)),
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

  test('invalid geometry and excess pixel budgets fail before requesting content', () {
    final Composition scene = Composition([ComposeLayer(paint: (_, _) => fail('Unexpected paint'))]);
    expect(() => scene.rgba8(width: 9999, height: 9999, maxPixels: 100), throwsArgumentError);
    expect(() => ComposeStroke(color: (0, 0, 0), outside: double.infinity), throwsRangeError);
    expect(() => ComposeRegion(width: -1, height: 2), throwsArgumentError);
    expect(() => ComposeLayer(paint: (_, _) {}, opacity: double.nan), throwsArgumentError);
  });
}
