# Compose

A pure Dart library for layer composition in Focale and Focale Convert.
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
