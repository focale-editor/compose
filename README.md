# Focale Compose

Focale Compose is the layer composition engine shared by Focale and Focale Convert.
It runs on the Dart VM and in browser workers. It has no Flutter dependency.

Use the same working colour space for both inputs. Floating pixel planes are
interleaved, premultiplied and alpha-last. Masks use one coverage value per
pixel. Blend functions receive straight components. The caller owns colour
management and chooses when to quantize the result.

```dart
import 'dart:typed_data';

import 'package:compose/compose.dart';

void main() {
  final background = Float64List.fromList([0, 0, 1, 1]);
  final red = Float64List.fromList([0.5, 0, 0, 0.5]);
  CompositePlanes.over(background, red);
  print(background); // [0.5, 0, 0.5, 1.0]
}
```

## Composing a scene

Pass layers in back-to-front order to `Composition`. Supply raster pixels with
`TileSources.rgba8`, or paint text and vector geometry directly into a region
with a `TilePainter`. The latter receives document coordinates, including
negative origins when an outline needs samples past the edge. Paint only the
local content. Compose owns masks, isolation, opacity, strokes and blending.

Use `render` to obtain a floating tile or `rgba8` to assemble a bounded output.
See the [example](example/compose.dart) for a raster and a generated shape.
The engine also exposes the lower-level primitives used by the editor's
colour-managed pipeline. File decoding, font shaping and GPU display stay
with the application.

## Development

This repository is private during development. Consumers pin the full Git
commit in their pubspecs and commit their lockfiles. No pub.dev publication
is configured. Use an untracked `pubspec_overrides.yaml` for local work.

```sh
dart pub get
dart format --output=none --set-exit-if-changed lib test
dart analyze
dart test
```

## License

[MIT](LICENSE)
