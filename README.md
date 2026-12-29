<p align="center">
  <img src="screenshots/overview.png" alt="Focale Compose package illustration" width="180">
</p>

# Focale Compose

Focale Compose blends stacks of image layers in pure Dart. It is the composition engine shared by [Focale](https://focale-editor.app) and Focale Convert, and runs on the Dart VM and in browser workers without Flutter.

## Features

- The 27 Photoshop blend modes, plus the unclipped GIMP formulas and blending in linear light.
- Isolated and pass-through groups, clipping, knockout, masks and Blend If ranges.
- Strokes, shadows, glows, overlays, satin and bevels, with solid, gradient or pattern paints and contour curves.
- Adjustment layers from any function of one colour, with ready-made formulas such as vibrance and selective colour.
- Tiled rendering, with an estimate of the work before any pixel is read.
- Separate building blocks for renderers that keep their own document model, including CMYK, grayscale and HDR planes.

The package does not decode files, shape text, convert colour profiles or display images. The application supplies pixels in one working colour space.

## Installation

[![Latest version](https://img.shields.io/github/v/tag/focale-editor/compose?sort=semver&label=latest%20tag)](https://github.com/focale-editor/compose/releases/latest)

Focale Compose is distributed through Git, not pub.dev. Its API can change between versions, so pin the latest tag shown above:

```yaml
dependencies:
  compose:
    git:
      url: https://github.com/focale-editor/compose.git
      ref: <latest tag>
```

It requires Dart 3.13 or later.

## Usage

This program puts a half-transparent red pixel with a white outline over a blue background:

```dart
import 'dart:typed_data';

import 'package:compose/compose.dart';

void main() {
  final ComposeRegion dot = ComposeRegion(left: 1, top: 1, width: 1, height: 1);
  final Composition scene = Composition([
    ComposeLayer(
      paint: (tile, pixels) {
        for (int offset = 0; offset < pixels.length; offset += 4) {
          pixels[offset + 2] = pixels[offset + 3] = 1;
        }
      },
    ),
    ComposeLayer(
      bounds: dot,
      paint: TileSources.rgba8(dot, Uint8List.fromList([255, 0, 0, 255])),
      fillOpacity: 0.5,
      effects: [ComposeStroke(fill: const ComposeSolid((1, 1, 1)), outside: 1)],
    ),
  ]);
  final Uint8List rgba = scene.rgba8(width: 3, height: 3, maxPixels: 9);
  print(rgba.sublist(4 * 4, 5 * 4)); // [128, 0, 128, 255]
}
```

Layers go from back to front. `rgba8` returns straight 8-bit pixels, and `render` returns one floating-point tile.

## Documentation

- [Scene guide](docs/scenes.md): layers, groups, effects, adjustments and work limits.
- [Renderer integration](docs/integration.md): using the plans and pixel operations from an existing renderer.
- [Architecture](docs/architecture.md): modules, pixel conventions, layer order and tiles.

Use `package:compose/photoshop.dart` for the identifiers of PSD layers, effects, brushes and smart filters.
Use `package:compose/gimp.dart` for GIMP layer modes, including legacy identifiers and extended blend formulas.

## Example and development

The [example](example/compose.dart) combines a raster layer with generated geometry. Run it from a local checkout:

```sh
dart pub get
dart run example/compose.dart
```

See the [contributing guidelines](CONTRIBUTING.md) for development setup and checks.

## License

Focale Compose is available under the [MIT License](LICENSE).

---

Built for **[Focale](https://focale-editor.app)**, an advanced local image editor. Discover what these packages make possible in a real creative workflow.
