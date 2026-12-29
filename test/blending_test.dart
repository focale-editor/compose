import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:test/test.dart';

/// Fills one pixel with a straight colour.
ComposeLayer _solid(
  ComposeRgb color, {
  double alpha = 1,
  double opacity = 1,
  ComposeMode mode = .normal,
  LayerBlending? blending,
}) => ComposeLayer(
  paint: (_, pixels) => pixels.setAll(0, [color.$1 * alpha, color.$2 * alpha, color.$3 * alpha, alpha]),
  opacity: opacity,
  mode: mode,
  blending: blending,
);

/// Compares floating samples.
Matcher _near(List<double> values, [double tolerance = 1e-9]) => pairwiseCompare<double, double>(
  values,
  (expected, actual) => (expected - actual).abs() < tolerance,
  'close to',
);

void main() {
  final ComposeRegion pixel = ComposeRegion(width: 1, height: 1);

  test('extended formulas keep values outside the display range', () {
    const List<double> base = [.8, .4, .2];
    const List<double> top = [.5, .25, 1];
    expect(ExtendedBlend.addition.apply(base, top), _near([1.3, .65, 1.2]));
    expect(ExtendedBlend.subtract.apply(base, top), _near([.3, .15, -.8]));
    expect(ExtendedBlend.divide.apply(base, top), _near([1.6, 1.6, .2]));
    expect(ExtendedBlend.grainMerge.apply(base, top), _near([.8, .15, .7]));
    expect(ExtendedBlend.linearLight.apply(base, top), _near([.8, -.1, 1.2]));
    expect(ExtendedBlend.hsvValue.apply(base, top), _near([1, .5, .25]));
    expect(ExtendedBlend.lchColor.apply(base, top), [.8, .25, 1]);
    // An empty numerator stays at zero, even over an empty divisor.
    expect(ExtendedBlend.divide.apply(const [0], const [0]), [0]);
  });

  test('the hue formula keeps the value and range of the backdrop', () {
    final List<double> result = ExtendedBlend.hsvHue.apply(const [.8, .4, .2], const [0, .5, 1]);
    expect(result, _near([.2, .5, .8]));
    expect(ExtendedBlend.hsvHue.apply(const [.8, .4, .2], const [.5, .5, .5]), const [.8, .4, .2]);
  });

  test('the linear sRGB chroma formula keeps only the lightness of the backdrop', () {
    const List<double> red = [1, 0, 0];
    // D50 relative luminance of sRGB red.
    expect(ExtendedBlend.lchColorLinearSrgb.apply(red, const [.2, .2, .2]), _near([.222485, .222485, .222485], 1e-4));
    expect(ExtendedBlend.lchColorLinearSrgb.apply(red, red), _near(red, 1e-6));
  });

  test('transfer curves are inverse and differ below zero', () {
    for (final TransferCurve curve in const <TransferCurve>[.srgb, .srgbToe]) {
      for (final double value in const [-.5, -.01, 0, .02, .5, 1.5]) {
        expect(curve.encode(curve.linearize(value, 0), 0), closeTo(value, 1e-9));
      }
    }
    expect(TransferCurve.srgb.linearize(-.5, 0), isNot(closeTo(TransferCurve.srgbToe.linearize(-.5, 0), .01)));
  });

  test('linear accumulation averages light instead of stored values', () {
    final Float64List result = Composition([
      _solid((0, 0, 0)),
      _solid((1, 1, 1), opacity: .5, blending: const LayerBlending(linearComposite: true)),
    ]).render(pixel);
    expect(result, _near([.735357, .735357, .735357, 1], 1e-6));
  });

  test('rules limit a layer to its backdrop, except at the bottom of a stack', () {
    const LayerBlending limited = LayerBlending(clipToBackdrop: true);
    final ComposeLayer top = _solid((1, 0, 0), blending: limited);
    expect(Composition([_solid((0, 0, 1), alpha: .25), top]).render(pixel), _near([.25, 0, 0, .25]));
    expect(Composition([top]).render(pixel), _near([1, 0, 0, 1]));
    // A pass-through group exposes the backdrop of its parent.
    final ComposeLayer open = ComposeLayer.group(children: [top], passThrough: true);
    expect(Composition([_solid((0, 0, 1), alpha: .25), open]).render(pixel), _near([.25, 0, 0, .25]));
    final ComposeLayer isolated = ComposeLayer.group(children: [top]);
    expect(Composition([_solid((0, 0, 1), alpha: .25), isolated]).render(pixel), _near([1, 0, 0, 1]));
  });

  test('neutral rules match the ordinary blend', () {
    for (final ComposeMode mode in ComposeMode.values) {
      List<double> render(LayerBlending? blending) => Composition([
        _solid((.2, .6, .9), alpha: .7),
        _solid((.7, .3, .5), alpha: .8, mode: mode, blending: blending),
      ]).render(pixel);
      expect(render(const LayerBlending()), _near(render(null)), reason: mode.name);
    }
  });

  test('ambiguous rules are refused', () {
    expect(
      () => ComposeLayer(
        paint: (_, _) {},
        effects: [ComposeStroke(outside: 1)],
        blending: const LayerBlending(),
      ),
      throwsArgumentError,
    );
    expect(
      () => ComposeLayer.group(children: const [], passThrough: true, blending: const LayerBlending()),
      throwsArgumentError,
    );
  });

  test('a gradient table follows its curve across a hard edge', () {
    void curve(double position, Float64List output) => output.setAll(0, [position * position, if (position < .3) 0 else 1, 1 - position, 1]);
    final GradientCurveTable table = GradientCurveTable(4, curve, breakpoints: const [.3]);
    final Float64List expected = Float64List(4);
    final Float64List actual = Float64List(4);
    for (int i = 0; i <= 5000; i++) {
      curve(i / 5000, expected);
      table.sample(i / 5000, actual);
      expect(actual, _near(expected, 2 * GradientCurveTable.integerTolerance));
    }
  });
}
