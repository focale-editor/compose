# Renderer integration

An application with its own document model, native channels or asynchronous sources can use the parts of Compose without building a `Composition`. Focale does this for its colour-managed renderer.

## Pixel planes

`CompositePlanes` works in place on interleaved, premultiplied `Float64List` buffers with alpha last. Both buffers must use the same colour space and the same size:

```dart
final Float64List background = Float64List.fromList([0, 0, 1, 1]);
final Float64List red = Float64List.fromList([0.5, 0, 0, 0.5]);
CompositePlanes.over(background, red);
print(background); // [0.5, 0.0, 0.5, 1.0]
```

| Operation | Use |
| --- | --- |
| `over`, `blend` | Place a layer with an opacity and coverage |
| `blendInSpaces` | Blend with linear light, legacy alpha rules, or callbacks for profiles and tonal gates |
| `mask`, `erase` | Apply coverage or a knockout shape |
| `interpolate` | Fade a changed backdrop, for pass-through groups and individually blended clipping |
| `replacement` | Prepare an adjusted backdrop for blending |

Most blend modes work on each channel. They accept grayscale, multichannel and ink buffers: pass `subtractive: true` for CMYK, and `maximum: double.infinity` for HDR. Hue, saturation, colour, luminosity, darker colour and lighter colour need additive RGB. Convert device colours before using them.

## Layer order

`LayerPlan` decides which layers contribute, and to which base each clipped layer belongs. It reads your nodes through callbacks and copies no pixels:

```dart
final LayerPlan<Node> plan = LayerPlan(
  length: nodes.length,
  layerAt: (index) => nodes[index],
  rules: (node) => LayerRules(visible: node.visible, clipped: node.clipped),
  topFirst: true,
);
for (final LayerStep<Node> step in plan.steps) {
  switch (step.policy) {
    case .none:
      paint(step.base);
    case .grouped:
      paintInto(step.base, step.clipped);
    case .individual:
      paintThrough(step.base, step.clipped);
  }
}
```

Return `null` from `layerAt` for a missing node. A hidden base ends the previous run, and the layers clipped to it are dropped.

The plan depends only on the structure of the document. Keep it for as long as that structure does not change.

## Coverage and sampling

- `AlphaCoverage` handles masks: luminance, Gaussian blur, dilation, erosion and stroke bands. Apply mask density after feathering.
- `PlaneSampler` resamples a plane through an output-to-source transform. Samples outside the source are transparent.
- `BlendGate` evaluates tonal limits on straight working RGB.

## Layer effects

1. Combine the `EffectExtent` of each effect. `input` is the margin to read around the output, and `output` is the margin that an effect can cover.
2. Build an `EffectCoverage` from the alpha of the layer, including that margin.
3. Generate the coverage of each effect, then colour it with `PlaneFill`.
4. Wrap the colours in `EffectPlane` objects with their mode, opacity and stage.
5. Call `StylePlan.composite`, which orders the content and the effects and calls your `blend` and `map` callbacks.

`composite` changes the effect planes that it receives, so do not reuse them. When `gateFill` is true, apply the tonal gate to the content before the call.

`PlaneFill.generate` and `PlaneFill.ramp` accept any number of channels. Their samplers write straight components, so an application can keep exact inks and convert profiles itself.

## Keep both renderers in agreement

If an application uses its own renderer and also needs the portable scene, render the same stacks with both and compare the pixels. Focale does this for groups, clipping, masks, effects, adjustments and linear blending. Allow for the precision in which each renderer stores its output.

## Document adapters

Decode files with PsdKit or XcfKit in the application, using input and memory limits suited to the target device. Import only the adapter for the document in hand. Keep the backing storage alive until rendering finishes.

- `package:compose/psd.dart` exposes `photoshopLayers(document, maxLayerBytes: bytes, maxLayerWork: work)`. It accepts 8-bit RGB and grayscale PSD and PSB documents. It reads stored raster channels, masks, groups, clipping, split tonal ranges, common layer effects, solid, pattern and gradient fills and selected colour adjustments. Vector masks and operations that require missing pixels can still require a merged image.
- `package:compose/xcf.dart` exposes `xcfLayers(document, maxWork: work)`. Use `XcfCodec.open` for lazy tile access. It supports RGB, grayscale and indexed rasters, groups, masks, offsets, opacity and selected GIMP blend modes including LCh Color. Linked layers use their stored pixels. XcfKit compatibility warnings about corrected metadata lengths do not prevent rendering. Floating selections, live filters and unsupported blend spaces require a different renderer.

Both functions return a nullable `Composition`. Treat a null result as unavailable. Decode errors can also surface later while sampling a tile. The adapters assume sRGB primaries and do not apply ICC profiles. Effects and gradients can differ from their source application.
