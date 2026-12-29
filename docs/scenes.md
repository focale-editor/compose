# Scene guide

A `Composition` is an immutable list of `ComposeLayer` values, from back to front. This guide covers the portable scene. To reuse only some of its operations, see [Renderer integration](integration.md).

## Supply pixels

Each layer has a `paint` callback. It receives a `ComposeRegion` in document coordinates and a zeroed buffer, which it fills with premultiplied RGBA. `TileSources` covers the usual 8-bit sources:

| Method | Input |
| --- | --- |
| `rgba8` | Straight interleaved RGBA |
| `planar8` | Separate channels, requested only for tiles that need them |
| `mask8` | One coverage byte per pixel, with a constant value outside its bounds |

A callback can also draw text or shapes. The region can have negative coordinates, or go past the canvas, when an effect needs the pixels around a tile. Always draw what belongs there, so that an outline does not follow the edge of the canvas.

Set `bounds` when the extent of the content is known. Tiles that the layer and its effects cannot reach are then skipped. Bounds that are too small cut the content.

## Opacity and masks

`opacity` applies to the whole layer. `fillOpacity` applies to its content but not to its effects.

A `mask` callback writes one coverage value per pixel. By default the mask also shapes the effects. Set `maskHidesEffects` to generate effects from the full content, then cut them with the mask.

`blendGate` hides a layer according to its own tones and those below it, like Blend If in Photoshop.

## Groups and clipping

`ComposeLayer.group` renders its children on a transparent backdrop, then blends the result once. With `passThrough: true`, the children blend directly with the layers below the group. A pass-through group accepts a mask and an opacity, but no blend mode, effects, fill opacity, knockout or tonal gate.

Set `clipped` in `LayerRules` to limit a layer to the first unclipped layer below it:

```dart
final Composition scene = Composition([
  background,
  ComposeLayer(paint: paintShape),
  ComposeLayer(paint: paintTexture, mode: .multiply, rules: const LayerRules(clipped: true)),
]);
```

- By default, clipped layers are painted into their base, which is then blended once. Set `groupClipped: false` on the base to blend each of them with the backdrop instead.
- Layers clipped to a hidden base are hidden too.
- An adjustment layer can be clipped but cannot be a base.

## Effects

Pass effects in painting order. Each one is generated from the silhouette of the layer before `fillOpacity` applies.

| Class | Result |
| --- | --- |
| `ComposeShadow` | Drop shadow, or inner shadow with `inner: true` |
| `ComposeGlow` | Outer or inner glow, with a colour or a gradient |
| `ComposeOverlay` | Paint over the content |
| `ComposeSatin` | Soft sheen from two offset copies |
| `ComposeBevel` | Highlight and shadow of a relief, with an optional texture |
| `ComposeStroke` | Outline, optionally with a gradient that follows the contour |

Overlays and strokes take a `ComposeFill`: `ComposeSolid`, `ComposeGradient` or `ComposePattern`. Gradients and patterns use document coordinates. `ContourCurve.evaluate` can shape the falloff of shadows, glows, satin and bevels:

```dart
final ContourCurve ring = ContourCurve(const [ContourPoint(0, 0), ContourPoint(0.5, 1), ContourPoint(1, 0)]);
final ComposeLayer styled = ComposeLayer(
  paint: paintShape,
  effects: [
    ComposeShadow(color: (0, 0, 0), size: 12, distance: 6, opacity: 0.5, mode: .multiply),
    ComposeGlow(color: (1, 0.9, 0.6), size: 8, contour: ring.evaluate),
    ComposeOverlay(
      fill: ComposeGradient(
        start: (0, 0),
        end: (0, 200),
        sample: (position, output) => output.setAll(0, [position, 0.2, 1 - position, 1]),
      ),
    ),
  ],
);
```

Set `groupInterior` to blend overlays, satin and inner effects with the content before the layer is blended.

A gradient calls `sample` for every pixel. When that curve is slow and the area is large, pass the `sample` method of a `GradientCurveTable` instead, and give the table the position of each colour stop as a breakpoint.

## Adjustment layers

`ComposeLayer.adjustment` changes the colours below it and keeps their alpha:

```dart
final ComposeLayer vivid = ComposeLayer.adjustment(
  adjust: (color) => AdjustmentOps.vibrance(color, vibrance: 0.4, saturation: 0),
  opacity: 0.8,
);
```

The callback sees one straight colour at a time. Adjustments that read neighbouring pixels must be applied by the application.

## Linear light and GIMP layers

`LayerBlending` changes how a layer combines its colours. It can evaluate the blend formula or accumulate opacity in linear light, keep the alpha of the backdrop, and use the historical opacity rule of GIMP. Set `function` to an `ExtendedBlend` formula for the GIMP modes that keep values outside the display range:

```dart
final ComposeLayer grain = ComposeLayer(
  paint: paintTexture,
  blending: LayerBlending(function: ExtendedBlend.grainMerge.apply, transfer: .srgbToe),
);
```

`ExtendedBlend.lchColor` expects Lab components, so its caller must convert both colours. `ExtendedBlend.lchColorLinearSrgb` does the conversion for sRGB layers when `linearBlend` is set. `LayerBlending` cannot be combined with layer effects.

## Limit the work

`rgba8` refuses an output larger than `maxPixels`. A small image can still be slow when it has many wide effects, so compare `estimateWork` with a limit measured on the target device:

```dart
if (scene.estimateWork(width: width, height: height) > workLimit) {
  throw StateError('This image takes too long to render.');
}
final Uint8List pixels = scene.rgba8(width: width, height: height, maxPixels: 24000000);
```

The estimate reads no pixels. If you pass a `tileSize` to `rgba8`, pass the same one to `estimateWork`.

Rendering is synchronous. Run it in an isolate or a web worker to keep an interface responsive.

## Errors

Constructors throw an `ArgumentError` or a `RangeError` for settings that cannot be rendered, such as an opacity above 1 or a blur larger than 256 pixels. An error thrown by a callback reaches the caller of `render` or `rgba8`.
