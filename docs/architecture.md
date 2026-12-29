# Architecture

Compose separates structure, pixel operations and scenes. The scene uses the same public operations as an external renderer, so a fix to a blend or an effect reaches both.

```text
Composition and ComposeLayer          scene.dart, effect.dart
        |
        +-- LayerPlan                 plan.dart      order and clipping
        +-- StylePlan                 style.dart     content and effect passes
        |
        +-- CompositePlanes           planes.dart    premultiplied pixel buffers
        +-- EffectCoverage            effects.dart   shapes of layer effects
        +-- PlaneFill, GradientField  fills.dart     solid, gradient, pattern
        +-- AlphaCoverage             coverage.dart  masks, blur, morphology
        +-- PlaneSampler              sampling.dart  transforms
                |
                +-- BlendMath, ExtendedBlend, BlendGate, ContourCurve,
                    AdjustmentOps, GradientCurveTable
```

`lib/photoshop.dart` is a separate library, so a client that does not read Photoshop files does not import its identifiers.

## Boundaries

Compose owns the arithmetic of layers. The application owns:

- file formats and document serialization;
- colour profiles, and the choice of the working space;
- text shaping and vector rasterization;
- isolates, caches, memory admission and cancellation;
- display and GPU resources.

The core entry point has no external imports. The package resolves PsdKit and XcfKit for two separate entry points, `package:compose/psd.dart` and `package:compose/xcf.dart`. They translate decoded documents to ordinary scenes. Neither adapter performs file I/O or exports codecs through the core. The application decides how to handle a stack that cannot be represented or exceeds its budget.

## Pixel conventions

- Planes are interleaved `Float64List` buffers in row-major order, with alpha last.
- Colours in a plane are premultiplied. Blend formulas, adjustments and fill samplers use straight colours.
- Masks and effect shapes hold one coverage value per pixel, normally from 0 to 1.
- Pixel `(x, y)` covers the square from `(x, y)` to `(x + 1, y + 1)`. Samples are taken at its centre.
- Values are rounded once, when `rgba8` writes its output.
- Input buffers are borrowed. Methods that change a buffer document it, and usually return the same buffer.

## Order of operations

For a layer with effects, the scene:

1. paints the content in the tile and its margin;
2. applies the mask to the content, and to the silhouette unless `maskHidesEffects` is set;
3. paints grouped clipped layers into the content, then clears the backdrop for a knockout layer;
4. applies the fill opacity;
5. evaluates the tonal gate against the backdrop;
6. generates the effects from the silhouette;
7. lets `StylePlan` paint the effects behind, the content, the interior effects and the effects above.

The content blends with the backdrop as it was before the layer's own shadow or glow. Otherwise, a multiplied layer would be darkened by its own shadow.

A layer without effects skips the silhouette and is blended directly.

## Tiles

An effect reads pixels outside the tile that it paints. The scene adds the input margin of the effects around each tile, generates the shapes there, then keeps only the tile. The colour passes are limited to the tile.

By default, tiles measure twice the widest margin, between 128 and 512 pixels per side. Small tiles would read the same margins many times.

The result must not depend on the tile size, apart from floating-point rounding. Three rules make this possible:

- every coordinate, including noise and dithering, refers to the document rather than to the tile;
- an effect declares an extent that covers everything it reads and paints;
- an adjustment sees one pixel, not its neighbours.

## Work estimate

`estimateWork` multiplies the pixels of each intersecting tile, including its margins, by the cost of the layer. The costs are approximate numbers of operations per pixel. They rank scenes and bound their duration, but do not predict a time in milliseconds. An application must measure its own limit.

When a change makes an effect much slower or faster, update its cost.

## Platforms

The same code runs on the Dart VM and in JavaScript, where integers are doubles. Avoid 64-bit integer arithmetic and test both platforms. Results can differ in the last bits of `sin`, `pow` and similar functions, so tests compare values with a tolerance.
