import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:test/test.dart';

/// One local sample for verifying pass order and opacity.
final class _Effect implements EffectPlane {
  @override
  final EffectStage stage;

  @override
  final ComposeMode mode;

  @override
  final Float64List pixels;

  @override
  double get opacity => 1;

  /// Provides a red premultiplied pixel with fractional coverage.
  _Effect(this.stage, {this.mode = .normal}) : pixels = Float64List.fromList([.5, 0, 0, .5]);
}

void main() {
  const SampleGrid row = (width: 3, height: 1, left: -1.0, top: 0.0);

  test('an inner effect enlarges the source halo without growing visible bounds', () {
    final EffectExtent inner = EffectExtent.blur(size: 6, distance: 3, interior: true);
    expect(inner.input, 15);
    expect(inner.output, 0);
    final EffectExtent combined = inner
        .union(EffectExtent.blur(size: 2, distance: 1))
        .union(const EffectExtent.stroke(5));
    expect(combined.input, 15);
    expect(combined.output, 5);
    final EffectExtent bevel = EffectExtent.bevel(size: 3, depth: -4, soften: 2);
    expect(bevel.output, 9); // Three pixels of dilation and six of blur.
    expect(combined.union(bevel).input, 21);
  });

  test('a displaced shadow uses transparent edges and leaves the source intact', () {
    final Float64List alpha = Float64List.fromList([0, 1, 0]);
    final EffectCoverage effects = EffectCoverage(alpha, row);
    expect(effects.shadow(size: 0, spread: 0, angle: 0, distance: 1), [1, 0, 0]);
    expect(effects.shadow(size: 0, spread: 0, angle: 0, distance: .5, inner: true), [0, .5, 0]);
    expect(effects.shadow(size: 0, spread: 0, angle: 0, distance: 0), [0, 0, 0]);
    expect(effects.shadow(size: 0, spread: 0, angle: 0, distance: 0, knockout: false), alpha);
    expect(alpha, [0, 1, 0]);
  });

  test('glow, satin, stroke bands and contours operate on floating coverage', () {
    final Float64List alpha = Float64List.fromList([0, .5, 0]);
    final EffectCoverage effects = EffectCoverage(alpha, row);
    expect(effects.glow(size: 1, spread: 1, contour: (value) => value * value), [.25, .25, .25]);
    expect(effects.glow(size: 0, spread: 0, inner: true), [1, .5, 1]);
    expect(effects.satin(size: 0, angle: 0, distance: 0, contour: (value) => value, invert: false), [0, .25, 0]);
    final Float64List ring = Float64List(3);
    effects.ring(ring, inner: 0, outer: 1);
    expect(ring, [.5, .25, .5]);
    expect(alpha, [0, .5, 0]);
  });

  test('inner contours still map a zero falloff inside the silhouette', () {
    final EffectCoverage effects = EffectCoverage(Float64List.fromList([0, 1, 0]), row);
    double inverse(double value) => 1 - value;
    expect(effects.shadow(size: 0, spread: 0, angle: 0, distance: 0, inner: true, contour: inverse), [0, 1, 0]);
    expect(effects.glow(size: 1, spread: 1, inner: true, fromCentre: true, contour: inverse)[1], 1);
  });

  test('noise is stable across adjacent tiles', () {
    final Float64List whole = Float64List.fromList([1, 1, 1]);
    EffectCoverage(Float64List(3), row).noise(whole, .7);
    for (int i = 0; i < 3; i++) {
      final Float64List one = Float64List.fromList([1]);
      EffectCoverage(Float64List(1), (left: i - 1.0, top: 0, width: 1, height: 1)).noise(one, .7);
      expect(one.single, whole[i]);
    }
  });

  test('bevel light and shadow are emitted in order on the selected area', () {
    final EffectCoverage effects = EffectCoverage(Float64List.fromList([0, 1, 0]), row);
    final List<({bool highlight, Float64List coverage})> planes = effects
        .bevel(
          area: .inside,
          size: 1,
          depth: 1,
          altitude: 0,
          angle: 0,
          inward: false,
          softness: 0,
          soften: 0,
          gloss: (value) => value,
        )
        .toList();
    expect(planes.map((plane) => plane.highlight), [true, false]);
    for (final ({bool highlight, Float64List coverage}) plane in planes) {
      expect(plane.coverage, [0, 1, 0]);
    }
  });

  test('normal overlays recolour a translucent edge exactly once', () {
    const StylePlan style = StylePlan(
      groupInterior: true,
      hasBlendGate: true,
      mode: .multiply,
      fillOpacity: 1,
      transparencyShapesLayer: true,
    );
    expect(style.gateFill, isTrue);
    final Float64List output = style.composite<_Effect>(
      destination: Float64List(4),
      fill: Float64List.fromList([0, 0, .5, .5]),
      shape: Float64List.fromList([0, 0, .5, .5]),
      effects: [_Effect(.overlay)],
      channels: 4,
      opacity: .5,
      preserveAlpha: false,
      map: (samples) => samples,
      blend: (target, source, effect, {required opacity, required local, required preserveAlpha}) =>
          CompositePlanes.over(target, source, opacity: opacity, preserveAlpha: preserveAlpha),
    );
    expect(output, [.25, 0, 0, .25]);
  });

  test('separate effects use the original backdrop, grouped opacity and paint order', () {
    const StylePlan style = StylePlan(
      groupInterior: false,
      hasBlendGate: true,
      mode: .normal,
      fillOpacity: 1,
      transparencyShapesLayer: true,
    );
    expect(style.gateFill, isFalse);
    final List<(EffectStage?, double)> calls = [];
    final Float64List output = style.composite<_Effect>(
      destination: Float64List(4),
      fill: Float64List(4),
      shape: Float64List(4),
      effects: [
        _Effect(.above),
        _Effect(.overlay, mode: .multiply),
        _Effect(.overlay),
        _Effect(.behind),
        _Effect(.interior),
      ],
      channels: 4,
      opacity: .5,
      preserveAlpha: false,
      map: (samples) => samples,
      blend: (target, source, effect, {required opacity, required local, required preserveAlpha}) {
        calls.add((effect?.stage, opacity));
        if (effect == null) target[0] = 1;
        return target;
      },
    );
    expect(calls, [
      (EffectStage.behind, .5),
      (null, 1.0),
      (EffectStage.overlay, 1.0),
      (EffectStage.overlay, 1.0),
      (EffectStage.interior, 1.0),
      (EffectStage.above, .5),
    ]);
    expect(output.first, .5);
    expect(
      const StylePlan(
        groupInterior: false,
        hasBlendGate: false,
        mode: .dissolve,
        fillOpacity: 1,
        transparencyShapesLayer: true,
      ).groupOpacity,
      isFalse,
    );
  });

  test('procedural fills preserve process inks, coverage and periodic coordinates', () {
    expect(PlaneFill.solid(Float64List(5), [1, .5, 2, 0], .5, coverage: Float64List.fromList([.5])), [
      .25,
      .125,
      .5,
      0,
      .25,
    ]);
    final Uint8List tile = Uint8List.fromList([255, 0, 0, 255, 0, 255, 0, 0]);
    expect(PlaneFill.pattern(tile, 2, 1, -2, .5), (1.0, 0.0, 0.0, .5));
    expect(GradientField.linear.position(-1, 0, 2, 0), -.5);
    expect(GradientField.reflected.position(-1, 0, 2, 0), .5);
    expect(GradientField.radial.position(3, 4, 0, 5), 1);
    expect(GradientField.angled.position(0, -1, 1, 0), .75);
    expect(GradientField.diamond.position(1, 1, 2, 0), closeTo(1, 1e-14));
    expect(GradientField.dither(-1, 9), GradientField.dither(15, -7));
  });
}
