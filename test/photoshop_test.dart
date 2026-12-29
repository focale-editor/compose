import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:compose/photoshop.dart';
import 'package:test/test.dart';

void main() {
  test('layer, brush, effect and filter identifiers retain independent vocabularies', () {
    for (final ComposeMode mode in ComposeMode.values) {
      expect(PhotoshopBlendModes.fromLayerRecord(PhotoshopBlendModes.toLayerRecord(mode)), mode);
      expect(PhotoshopBlendModes.fromBrush(PhotoshopBlendModes.toBrush(mode)), mode);
      expect(PhotoshopBlendModes.fromLayerEffect(PhotoshopBlendModes.toLayerEffect(mode)), mode);
      expect(PhotoshopBlendModes.fromSmartFilter(PhotoshopBlendModes.toSmartFilter(mode)), mode);
    }
    expect(PhotoshopBlendModes.fromLayerRecord('pass'), isNull);
    expect(PhotoshopBlendModes.fromLayerRecord('Nrml'), isNull);
    expect(PhotoshopBlendModes.fromLayerEffect('Nrml'), ComposeMode.normal);
  });

  test('planar inputs stay lazy outside the region and match packed samples', () {
    final ComposeRegion bounds = ComposeRegion(left: 2, width: 2, height: 1);
    int reads = 0;
    Uint8List red() {
      reads++;
      return Uint8List.fromList([200, 30]);
    }

    final Composition scene = Composition([
      ComposeLayer(
        paint: TileSources.planar8(
          bounds,
          red: red,
          green: () => Uint8List(2),
          blue: () => Uint8List(2),
          alpha: () => Uint8List.fromList([128, 255]),
        ),
      ),
    ]);
    scene.render(ComposeRegion(width: 1, height: 1));
    expect(reads, 0);
    expect(scene.rgba8(width: 4, height: 1, maxPixels: 4), [...List.filled(8, 0), 200, 0, 0, 128, 30, 0, 0, 255]);
    expect(reads, 1);
  });
}
