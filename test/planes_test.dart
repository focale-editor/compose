import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:test/test.dart';

void main() {
  test('partial opacity over a translucent backdrop stays premultiplied', () {
    final Float64List base = Float64List.fromList([0, 0, .5, .5]);
    final Float64List top = Float64List.fromList([.5, 0, 0, .5]);
    expect(CompositePlanes.over(base, top, opacity: .5), [.25, 0, .375, .625]);
    expect(top, [.5, 0, 0, .5]);
  });

  test('preserves gray and CMYK alpha through a fractional mask', () {
    for (final int count in [2, 5]) {
      final Float64List base = Float64List(count)..last = .5;
      final Float64List top = Float64List(count)..fillRange(0, count, 1);
      CompositePlanes.over(base, top, channels: count, coverage: Float64List.fromList([.5]), preserveAlpha: true);
      expect(base.last, .5);
      expect(base.take(count - 1), everyElement(.25));
    }
  });

  test('transparent backdrop preserves unblended source across all modes', () {
    final Float64List source = Float64List.fromList([.75, .25, .5, 1]);
    for (final ComposeMode mode in ComposeMode.values) {
      expect(CompositePlanes.blend(Float64List(4), source, width: 1, mode: mode), source, reason: mode.name);
    }
  });

  test('multiply only affects the overlap of translucent layers', () {
    final Float64List base = Float64List.fromList([.5, .25, 0, .5]);
    final Float64List top = Float64List.fromList([0, .25, .5, .5]);
    expect(CompositePlanes.blend(base, top, width: 1, mode: .multiply), [.25, .3125, .25, .75]);
  });

  test('component limits apply before opacity and can admit HDR highlights', () {
    expect(BlendMath.blendComponent(.linearDodge, .8, .7), 1);
    expect(BlendMath.blendComponent(.linearDodge, .8, .7, maximum: double.infinity), 1.5);
    expect(BlendMath.blend(.luminosity, (0, 0, 0), (1.5, 1.5, 1.5)), (1, 1, 1));
  });

  test('invalid planes fail before changing the backdrop', () {
    final Float64List base = Float64List(4);
    expect(() => CompositePlanes.over(base, Float64List(5)), throwsArgumentError);
    expect(() => CompositePlanes.mask(base, Float64List(2), 4), throwsArgumentError);
    expect(() => AlphaCoverage.morphology(base, 4, 2, 1), throwsArgumentError);
    expect(base, everyElement(0));
  });
}
