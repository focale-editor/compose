import 'dart:typed_data';

import 'package:compose/compose.dart';

/// Combines a single raster pixel with generated geometry in document space.
void main() {
  final ComposeRegion bounds = ComposeRegion(width: 1, height: 1);
  final Composition scene = Composition([
    ComposeLayer(paint: TileSources.rgba8(bounds, Uint8List.fromList([0, 0, 255, 255]))),
    ComposeLayer(
      opacity: .5,
      paint: (tile, pixels) {
        for (int y = 0; y < tile.height; y++) {
          for (int x = 0; x < tile.width; x++) {
            if (tile.left + x > tile.top + y) {
              continue;
            }
            final int offset = (y * tile.width + x) * 4;
            pixels[offset] = pixels[offset + 3] = 1;
          }
        }
      },
    ),
  ]);
  print(scene.rgba8(width: 2, height: 1, maxPixels: 2));
}
