/// How a stack of clipped siblings interacts with its base.
enum ClipPolicy {
  /// No active sibling uses this layer as a clipping base.
  none,

  /// Paint into the base, preserving its alpha, then blend the group once.
  grouped,

  /// Blend each sibling against the backdrop through the base coverage.
  individual,
}

/// Structural properties of a layer, independent of its pixels and renderer.
final class LayerRules {
  /// Whether this layer contributes to the result.
  final bool visible;

  /// Whether this layer belongs to the nearest preceding base.
  final bool clipped;

  /// Whether this layer can supply coverage to following siblings.
  final bool acceptsClipping;

  /// Whether clipped siblings are blended inside this layer.
  final bool groupClipped;

  /// Whether this layer clears its shape from the backdrop.
  final bool knockout;

  /// Describes a node without taking ownership of its contents.
  const LayerRules({
    this.visible = true,
    this.clipped = false,
    this.acceptsClipping = true,
    this.groupClipped = true,
    this.knockout = false,
  });
}

/// One contributing base and its clipped layers in drawing order.
final class LayerStep<T extends Object> {
  /// Original position of the base in its owner's list.
  final int index;

  /// Borrowed base reference.
  final T base;

  /// Visible clipped siblings, nearest first.
  final List<T> clipped;

  /// Operation to perform for this run.
  final ClipPolicy policy;

  /// Whether to clear the backdrop before blending this base.
  final bool knockout;

  /// Freezes the run so it can be reused by multiple tiles.
  LayerStep._(this.index, this.base, List<T> children, LayerRules rules)
    : clipped = children.isEmpty ? const [] : List.unmodifiable(children),
      knockout = rules.knockout,
      policy = children.isEmpty
          ? .none
          : rules.groupClipped
          ? .grouped
          : .individual;
}

/// Immutable structural decisions for one group, including hidden boundaries.
final class LayerPlan<T extends Object> {
  /// Paint steps, starting at the bottom of the group.
  final List<LayerStep<T>> steps;

  /// Visits each slot once, ignoring missing references but retaining hidden
  /// bases as boundaries. Set [topFirst] for a front-to-back layer list.
  factory LayerPlan({
    required int length,
    required T? Function(int index) layerAt,
    required LayerRules Function(T layer) rules,
    bool topFirst = false,
  }) {
    if (length < 0) {
      throw RangeError.value(length, 'length');
    }
    final List<LayerStep<T>> steps = [];
    final List<T> clipped = [];
    T? base;
    int index = 0;
    LayerRules current = const LayerRules();

    /// Retires a run when the next base starts or the group ends.
    void finish() {
      if (base case final T layer) {
        steps.add(LayerStep._(index, layer, clipped, current));
      }
      clipped.clear();
    }

    for (int position = 0; position < length; position++) {
      final int slot = topFirst ? length - 1 - position : position;
      final T? layer = layerAt(slot);
      if (layer == null) {
        continue;
      }
      final LayerRules rule = rules(layer);
      if (rule.clipped) {
        if (base != null && current.acceptsClipping && rule.visible) {
          clipped.add(layer);
        }
        continue;
      }
      finish();
      index = slot;
      base = rule.visible ? layer : null;
      current = rule;
    }
    finish();
    return LayerPlan._(List.unmodifiable(steps));
  }

  /// Holds the completed plan without a link back to the source collection.
  const LayerPlan._(this.steps);
}
