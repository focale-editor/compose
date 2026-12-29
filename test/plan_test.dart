import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:test/test.dart';

/// Creates a one-pixel source with straight RGB and fractional alpha.
ComposeLayer _solid(
  ComposeRgb color, {
  double alpha = 1,
  LayerRules rules = const LayerRules(),
  ComposeMode mode = .normal,
}) => ComposeLayer(
  rules: rules,
  mode: mode,
  paint: (_, pixels) => pixels.setAll(0, [color.$1 * alpha, color.$2 * alpha, color.$3 * alpha, alpha]),
);

void main() {
  const LayerRules clipped = LayerRules(clipped: true);
  final ComposeRegion pixel = ComposeRegion(width: 1, height: 1);
  test('plans both storage orders with hidden and missing sibling boundaries', () {
    final List<String?> layers = ['orphan', 'base', null, 'clip', 'hidden', 'ignored', 'adjust', 'ignored', 'top'];
    for (final bool reversed in [false, true]) {
      final List<String?> input = reversed ? layers.reversed.toList() : layers;
      final LayerPlan<String> plan = LayerPlan(
        length: input.length,
        layerAt: (i) => input[i],
        topFirst: reversed,
        rules: (layer) => switch (layer) {
          'orphan' || 'ignored' || 'clip' => clipped,
          'hidden' => const LayerRules(visible: false),
          'adjust' => const LayerRules(acceptsClipping: false),
          _ => const LayerRules(),
        },
      );
      expect(plan.steps.map((step) => step.base), ['base', 'adjust', 'top']);
      expect(plan.steps.first.index, reversed ? 7 : 1);
      expect(plan.steps.first.clipped, ['clip']);
      expect(plan.steps.map((step) => step.policy), [ClipPolicy.grouped, ClipPolicy.none, ClipPolicy.none]);
      expect(() => plan.steps.first.clipped.clear(), throwsUnsupportedError);
    }
  });

  test('grouped clipping preserves the base alpha before blending once', () {
    final Composition scene = Composition([
      _solid((1, 0, 0), alpha: .5),
      _solid((0, 1, 0), rules: clipped),
      _solid((0, 0, 1), rules: clipped, alpha: .5),
    ]);
    expect(scene.render(pixel), [0, .25, .25, .5]);
  });

  test('individual clipping interpolates against the rendered backdrop', () {
    final Composition scene = Composition([
      _solid((0, 0, 1)),
      _solid((1, 0, 0), alpha: .5, rules: const LayerRules(groupClipped: false)),
      _solid((0, 1, 0), rules: clipped),
    ]);
    expect(scene.render(pixel), [.25, .5, .25, 1]);
  });

  test('pass-through sees the backdrop before group opacity and masking', () {
    final Composition scene = Composition([
      _solid((0, 0, 1)),
      ComposeLayer.group(
        children: [_solid((1, 0, 0), mode: .multiply)],
        passThrough: true,
        opacity: .5,
        mask: (_, coverage) => coverage[0] = .5,
      ),
    ]);
    expect(scene.render(pixel), [0, 0, .75, 1]);
  });

  test('a knockout uses shape coverage even with transparent fill', () {
    final Composition scene = Composition([
      _solid((1, 0, 1)),
      ComposeLayer(paint: _solid((1, 1, 1), alpha: .5).paint, fillOpacity: 0, rules: const LayerRules(knockout: true)),
    ]);
    expect(scene.render(pixel), [.5, 0, .5, .5]);
  });

  test('replacement and coverage preserve HDR and extra process channels', () {
    final Float64List samples = Float64List.fromList([.5, 0, .25, 1, .5]);
    expect(CompositePlanes.alpha(samples, 5), [.5]);
    expect(CompositePlanes.replacement(samples, 5), [1, 0, .5, 2, 1]);
    expect(() => CompositePlanes.erase(samples, Float64List(2), 5), throwsArgumentError);
    expect(() => CompositePlanes.interpolate(samples, Float64List(3), channels: 5), throwsArgumentError);
  });
}
