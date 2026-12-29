import 'dart:typed_data';

import 'package:compose/src/blend.dart';
import 'package:compose/src/planes.dart';

/// Where an effect belongs relative to the fill.
enum EffectStage {
  /// Shadows and outer glows.
  behind,

  /// Colour, pattern or gradient applied to the existing silhouette.
  overlay,

  /// May be blended inside the layer or directly over the blended layer.
  interior,

  /// Always painted over the blended layer.
  above,
}

/// A prepared local effect. The executor may carry extra colour metadata.
abstract interface class EffectPlane {
  /// Premultiplied samples, consumed in place when assembling the style.
  Float64List get pixels;

  /// Authored opacity before applying the layer opacity.
  double get opacity;

  /// Blend operation for this plane.
  ComposeMode get mode;

  /// Placement relative to the authored fill.
  EffectStage get stage;
}

/// Decisions shared by display and floating effect passes.
final class StylePlan {
  /// Whether the interior effects participate in the layer's own blend.
  final bool groupInterior;

  /// Whether to gate the fill before adding interior effects.
  final bool gateFill;

  /// Whether the already blended fill and interior share one opacity pass.
  final bool groupOpacity;

  /// Whether normal overlays can replace colour while preserving shape.
  final bool recolor;

  /// Determines the placement of opacity, tonal gates and interior effects.
  const StylePlan({
    required this.groupInterior,
    required bool hasBlendGate,
    required ComposeMode mode,
    required double fillOpacity,
    required bool transparencyShapesLayer,
  }) : gateFill = groupInterior && hasBlendGate,
       groupOpacity = !groupInterior && mode != ComposeMode.dissolve,
       recolor = fillOpacity == 1 && transparencyShapesLayer;

  /// Composites prepared planes in paint order, mutating the supplied buffers.
  ///
  /// The caller applies [gateFill] before this call and restores excluded channels
  /// afterwards. [map] changes from layer to output coordinates. [blend] receives
  /// a null effect for the fill, whose reference backdrop must remain unchanged.
  Float64List composite<T extends EffectPlane>({
    required Float64List destination,
    required Float64List fill,
    required Float64List shape,
    required List<T> effects,
    required int channels,
    required double opacity,
    required bool preserveAlpha,
    Float64List? mask,
    required Float64List Function(Float64List samples) map,
    required Float64List Function(
      Float64List target,
      Float64List source,
      T? effect, {
      required double opacity,
      required bool local,
      required bool preserveAlpha,
    })
    blend,
  }) {
    if (channels < 2 || fill.length % channels != 0 || fill.length != shape.length || effects.any((effect) => effect.pixels.length != fill.length)) {
      throw ArgumentError('Incompatible effect planes.');
    }
    Float64List styledFill = fill;
    final List<T> interior = [];
    bool normalPrefix = true;
    for (final T effect in effects) {
      if (mask != null) {
        CompositePlanes.mask(effect.pixels, mask, channels);
      }
      final bool overlay = effect.stage == .overlay;
      if (!overlay && effect.stage != .interior) {
        continue;
      }
      if (overlay && effect.mode != .normal) {
        normalPrefix = false;
      }
      final bool replace = overlay && effect.mode == .normal && recolor && (groupInterior || normalPrefix);
      if (replace) {
        // Source-atop already accounts for fractional coverage at the edge.
        for (int offset = 0; offset < effect.pixels.length; offset += channels) {
          final double alpha = shape[offset + channels - 1];
          if (alpha <= 0) {
            continue;
          }
          for (int channel = 0; channel < channels; channel++) {
            effect.pixels[offset + channel] /= alpha;
          }
        }
      }
      if (replace || groupInterior) {
        styledFill = blend(styledFill, effect.pixels, effect, opacity: effect.opacity, local: true, preserveAlpha: replace);
      } else {
        interior.add(effect);
      }
    }

    Float64List output = destination;

    /// Maps each independent effect only when its destination is ready.
    void paint(T effect, double scale) {
      output = blend(
        output,
        map(effect.pixels),
        effect,
        opacity: effect.opacity * scale,
        local: false,
        preserveAlpha: preserveAlpha,
      );
    }

    for (final T effect in effects) {
      if (effect.stage == .behind) {
        paint(effect, opacity);
      }
    }
    final Float64List? before = groupOpacity ? Float64List.fromList(output) : null;
    final double strength = groupOpacity ? 1 : opacity;
    output = blend(output, map(styledFill), null, opacity: strength, local: false, preserveAlpha: preserveAlpha);
    for (final T effect in interior) {
      paint(effect, strength);
    }
    if (before != null) {
      for (int i = 0; i < output.length; i++) {
        output[i] = before[i] + (output[i] - before[i]) * opacity;
      }
    }
    for (final T effect in effects) {
      if (effect.stage == .above) {
        paint(effect, opacity);
      }
    }
    return output;
  }
}
