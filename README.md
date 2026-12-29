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
local content. Compose owns masks, isolation, opacity, effects and blending.

A layer or an isolated group accepts strokes, shadows, glows, overlays, satin
and bevels. `ComposeFill` paints them with a colour, a gradient or a repeating
pattern, and `ContourCurve` reshapes their falloff. A `BlendGate` limits a layer
to a range of tones. List `ComposeEffect` values in painting order. They go through the
same `StylePlan` and coverage kernels as the editor. Call `estimateWork` to
refuse a stack that would take too long before rendering any pixel.

`LayerBlending` makes a layer blend or accumulate in linear light, with the
opacity rules and `ExtendedBlend` formulas of GIMP. It cannot be combined with
effects. Pass `GradientCurveTable.sample` to a large `ComposeGradient` instead
of evaluating a costly curve for each pixel.

`ComposeLayer.adjustment` recolours the layers below it with a function of one
colour. `AdjustmentOps` provides hue and saturation, vibrance, black and white,
photo filter and selective colour. Adjustments that read neighbouring pixels
stay with the caller.

Use `render` to obtain a floating tile or `rgba8` to assemble a bounded output.
See the [example](example/compose.dart) for a raster and a generated shape.
The engine also exposes the lower-level primitives used by the editor's
colour-managed pipeline. File decoding, font shaping and GPU display stay
with the application.

## Integrating an editor

Use `LayerPlan` to resolve the order of siblings without copying pixels or
replacing the editor's document model. The same plan can drive an interactive
canvas or a floating renderer. Each visible base owns its clipped siblings.
A hidden base ends the previous run. A missing reference is skipped.
Pass `topFirst: true` for layer panels that store the uppermost item first.

The portable scene executes that plan with premultiplied RGBA tiles.
`ComposeLayer.group` isolates its children by default. A pass-through group
lets them see the current backdrop and interpolates the result through its mask
and opacity. Set `LayerRules.clipped` on a child to use the preceding base.
See the [clipping tests](test/plan_test.dart) for both blending policies.

For a renderer with native channels and asynchronous sources, call the
individual operations on already admitted buffers.

| Operation | Inputs and ownership |
| --- | --- |
| `CompositePlanes` | Mutates the destination. `blendInSpaces` takes the transfer curves, tonal gate and channel restriction as callbacks. Separable blends support grayscale, HDR and subtractive inks. Whole-colour modes require working RGB. |
| `PlaneSampler` | Maps pixel centres through an inverse transform. Samples beyond the source are transparent. |
| `AlphaCoverage`, `BlendGate` | Work on mask values and straight working colours. Apply mask density after feathering. |
| `EffectExtent`, `EffectCoverage` | Distinguish the required input margin from the visible output margin. Supply the complete neighbourhood before cropping a tile. |
| `StylePlan` | Orders the fill and effect passes. The host supplies colour-aware blending and coordinate mapping. Effect planes are consumed in place. |
| `PlaneFill`, `GradientField` | Run procedural fills and glow ramps over any channel count. The host supplies the sampler, so it keeps its colour management. |

The editor supplies profiles, authored colour stops, textures and local source
pixels. A cache or worker scheduler can reuse the plan for an immutable document
revision. No cache retains an editor resource inside the package.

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
