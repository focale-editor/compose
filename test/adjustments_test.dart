import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:test/test.dart';

/// Inverts a straight colour.
ComposeRgb _invert(ComposeRgb color) => (1 - color.$1, 1 - color.$2, 1 - color.$3);

/// One pixel of a straight colour with fractional alpha.
ComposeLayer _solid(ComposeRgb color, double alpha) => ComposeLayer(
  paint: (_, pixels) => pixels.setAll(0, [color.$1 * alpha, color.$2 * alpha, color.$3 * alpha, alpha]),
);

/// Compares floating samples without depending on the summation order.
Matcher _near(List<double> values) => pairwiseCompare<double, double>(
  values,
  (expected, actual) => (expected - actual).abs() < 1e-12,
  'close to',
);

void main() {
  final ComposeRegion pixel = ComposeRegion(width: 1, height: 1);

  test('an adjustment recolours translucent pixels without changing their alpha', () {
    final Composition scene = Composition([
      _solid((1, .25, 0), .5),
      ComposeLayer.adjustment(adjust: _invert, opacity: .5),
    ]);
    // Half of the straight colour moves towards (0, .75, 1).
    expect(scene.render(pixel), _near([.25, .25, .25, .5]));
  });

  test('an adjustment follows its mask and blend mode', () {
    final Composition scene = Composition([
      _solid((.5, .25, 1), 1),
      ComposeLayer.adjustment(adjust: _invert, mode: .multiply, mask: (_, coverage) => coverage[0] = .5),
    ]);
    expect(scene.render(pixel), _near([.375, .21875, .5, 1]));
  });

  test('a clipped adjustment only reaches its base, and never becomes one', () {
    final Composition scene = Composition([
      _solid((0, 0, 1), 1),
      _solid((1, 0, 0), .5),
      ComposeLayer.adjustment(adjust: _invert, clipped: true),
    ]);
    expect(scene.render(pixel), _near([0, .5, 1, 1]));
    final Composition orphan = Composition([
      _solid((0, 0, 1), 1),
      ComposeLayer.adjustment(adjust: (color) => color),
      ComposeLayer(paint: (_, _) => fail('Unexpected paint'), rules: const LayerRules(clipped: true)),
    ]);
    expect(orphan.render(pixel), [0, 0, 1, 1]);
  });

  test('transparent pixels and hidden adjustments never call the formula', () {
    ComposeRgb unexpected(ComposeRgb color) => fail('Unexpected colour');
    for (final Composition scene in [
      Composition([ComposeLayer.adjustment(adjust: unexpected)]),
      Composition([_solid((1, 0, 0), 1), ComposeLayer.adjustment(adjust: unexpected, visible: false)]),
      Composition([_solid((1, 0, 0), 1), ComposeLayer.adjustment(adjust: unexpected, opacity: 0)]),
    ]) {
      scene.render(pixel);
    }
  });

  test('formulas keep neutral settings and known colours', () {
    const ComposeRgb color = (.8, .4, .2);
    final (double h, double s, double l) = AdjustmentOps.rgbToHsl(color);
    final ComposeRgb restored = AdjustmentOps.hslToRgb(h, s, l);
    expect([restored.$1, restored.$2, restored.$3], _near([.8, .4, .2]));
    expect(AdjustmentOps.vibrance(color, vibrance: 0, saturation: 0), color);
    final ComposeRgb green = AdjustmentOps.hueSaturation((1, 0, 0), hueTurns: 1 / 3, saturation: 0, lightness: 0);
    expect([green.$1, green.$2, green.$3], _near([0, 1, 0]));
    // Red, yellow, green, cyan, blue and magenta weights.
    const List<double> weights = [.1, .2, .3, .4, .5, .6];
    expect(AdjustmentOps.blackAndWhite((1, 0, 0), weights), .1);
    expect(AdjustmentOps.blackAndWhite((0, 1, 1), weights), .4);
    final ComposeRgb filtered = AdjustmentOps.photoFilter(color, (1, .5, 0), density: .5, preserveLuminosity: true);
    expect(AdjustmentOps.luminance(filtered), closeTo(AdjustmentOps.luminance(color), 1e-12));
    final ComposeRgb selective = AdjustmentOps.selectiveColor(color, List.filled(36, 0), absolute: true);
    expect([selective.$1, selective.$2, selective.$3], _near([.8, .4, .2]));
  });

  test('adjustments are stable across tile boundaries', () {
    final ComposeRegion bounds = ComposeRegion(width: 9, height: 7);
    final Composition scene = Composition([
      ComposeLayer(
        paint: TileSources.rgba8(bounds, Uint8List.fromList(List.generate(9 * 7 * 4, (i) => i * 53 & 255))),
      ),
      ComposeLayer.adjustment(adjust: _invert, mode: .dissolve, opacity: .6),
    ]);
    Uint8List render(int size) => scene.rgba8(width: 9, height: 7, maxPixels: 63, tileSize: size);
    expect(render(2), render(16));
  });
}
