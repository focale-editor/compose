import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:test/test.dart';

void main() {
  const SampleGrid row = (left: -2.0, top: 4.0, width: 2, height: 1);

  test('integer sampling copies native channels and clears exterior pixels', () {
    final Float64List input = Float64List.fromList([-1, 0, .5, 2, 1, 3, 0, 0, 0, 1]);
    expect(PlaneSampler.resample(input, channels: 5, source: row, region: row), input);
    expect(
      PlaneSampler.resample(input, channels: 5, source: row, region: row, inverse: const InverseTransform(tx: -1)),
      [0, 0, 0, 0, 0, -1, 0, .5, 2, 1],
    );
    expect(() => PlaneSampler.resample(input, channels: 4, source: row, region: row), throwsArgumentError);
  });

  test('bilinear sampling respects fractional origins and off-canvas coverage', () {
    final Float64List samples = Float64List.fromList([.5, 1]);
    expect(
      PlaneSampler.resample(samples, channels: 1, source: row, region: row, inverse: const InverseTransform(tx: .5)),
      [.75, .5],
    );
    expect(
      PlaneSampler.resample(samples, channels: 1, source: row, region: (left: -2.5, top: 4, width: 2, height: 1)),
      [.25, .75],
    );
  });

  test('luminance, inversion, white backing and density are applied in order', () {
    final Float64List result = AlphaCoverage.mask(
      Float64List.fromList([0, 0, 0, .25, 1, 0, 0, 1]),
      channels: 4,
      whiteBackground: true,
      inverted: true,
    );
    expect(result, [.25, 1 - .2126]);
    expect(AlphaCoverage.density(result, .5).first, .625);
    AlphaCoverage.intersect(result, Float64List.fromList([.5, 0]));
    expect(result, [.3125, 0]);
  });

  test('split ranges gate straight colours without flattening native channels', () {
    const BlendGate gate = BlendGate(
      red: TonePair(source: ToneRange(shadowEnd: .5), underlying: ToneRange(highlightStart: .5)),
    );
    final Float64List inks = Float64List.fromList([2, .5, 1, 0, 1]);
    gate.mask(inks, channels: 5, top: Float64List.fromList([.25, 0, 0, 1]), base: Float64List.fromList([.75, 0, 0, 1]));
    expect(inks, [.5, .125, .25, 0, .25]);
    final Float64List after = Float64List.fromList([1, 1, 1, .5]);
    CompositePlanes.restoreChannels(
      after,
      Float64List.fromList([.5, .5, .5, .25]),
      red: false,
      green: true,
      blue: false,
    );
    expect(after, [.25, 1, .25, .5]);
  });

  test('separable blends preserve HDR grayscale and subtractive inks', () {
    final Float64List gray = Float64List.fromList([1.5, 1]);
    CompositePlanes.blend(
      gray,
      Float64List.fromList([1.5, 1]),
      channels: 2,
      width: 1,
      mode: .multiply,
      maximum: double.infinity,
    );
    expect(gray, [2.25, 1]);
    final Float64List inks = Float64List.fromList([.5, 0, 1, .5, 1]);
    CompositePlanes.blend(inks, Float64List.fromList(inks), channels: 5, width: 1, mode: .multiply, subtractive: true);
    expect(inks, [.75, 0, 1, .75, 1]);
    expect(
      () => CompositePlanes.blend(inks, Float64List.fromList(inks), channels: 5, width: 1, mode: .hue),
      throwsArgumentError,
    );
  });
}
