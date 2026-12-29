/// Builds tiled scenes from XCF drawables. Import separately from the core renderer.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:compose/compose.dart';
import 'package:xcfkit/xcfkit.dart';

/// Builds a scene without reading pixels or following links.
///
/// XCF stores the top layer first. Groups, masks and their offsets stay in
/// document space. Unsupported operations reject the stack before painting.
/// Samples are interpreted as sRGB or linear sRGB, without ICC conversion.
Composition? xcfLayers(XcfDocument document, {required double maxWork}) {
  // XcfKit reports corrected property lengths as compatibility warnings.
  // Rendering only uses validated properties and the pixels inside the file.
  if (document.floatingSelection != null) {
    return null;
  }
  try {
    final Composition scene = Composition(_layers(document, document.layerTree));
    if (scene.layers.isEmpty || scene.estimateWork(width: document.width, height: document.height) > maxWork) {
      return null;
    }
    return scene;
  } on XcfUnsupportedException {
    return null;
  }
}

/// Reads the stored mode, keeping unknown formulas distinct from normal.
const Map<int, ComposeMode> _modes = {
  0: .normal,
  3: .multiply,
  4: .screen,
  6: .difference,
  9: .darken,
  10: .lighten,
  18: .hardLight,
  23: .overlay,
  26: .color,
  28: .normal,
  30: .multiply,
  31: .screen,
  32: .difference,
  33: .linearDodge,
  34: .subtract,
  35: .darken,
  36: .lighten,
  37: .hue,
  40: .luminosity,
  41: .divide,
  42: .colorDodge,
  43: .colorBurn,
  44: .hardLight,
  47: .linearLight,
  50: .linearLight,
  52: .exclusion,
  61: .normal,
};

/// Extended-range formulas specific to the GIMP modes.
const Map<int, ExtendedBlend> _functions = {
  33: .addition,
  34: .subtract,
  37: .hsvHue,
  40: .hsvValue,
  41: .divide,
  42: .dodge,
  43: .burn,
  47: .grainMerge,
  50: .linearLight,
};

/// Resolves GIMP AUTO properties, including signed snapshots.
int _property(XcfLayer layer, int key, int fallback) {
  final int raw = layer.properties.property(key)?.integer ?? 0;
  return raw == 0 ? fallback : raw.toSigned(32).abs();
}

/// Resolves the blend and composite spaces independently.
LayerBlending? _blending(XcfLayer layer) {
  final int id = layer.mode;
  final bool legacy = id < 23;
  final bool normal = id == 0 || id == 28 || id == 61;
  final int composite = _property(layer, XcfPropertyId.compositeMode, normal ? 1 : 2);
  if (composite != 1 && composite != 2) {
    throw const XcfUnsupportedException('Unsupported composite extent');
  }
  bool linear(int space) => switch (space) {
    1 => true,
    2 || 4 => false,
    _ => throw const XcfUnsupportedException('Unsupported colour space'),
  };
  final bool perceptual = const {23, 31, 32, 42, 43, 44, 47, 50, 52}.contains(id);
  final bool lch = id == 26;
  final bool blend = lch || (!normal && linear(_property(layer, XcfPropertyId.blendSpace, legacy || perceptual ? 2 : 1)));
  final bool accumulate = linear(_property(layer, XcfPropertyId.compositeSpace, legacy ? 2 : 1));
  if (normal && !accumulate && composite == 1) {
    return null;
  }
  return LayerBlending(
    function: lch ? _lchColor : _functions[id]?.apply,
    linearBlend: blend,
    linearComposite: accumulate,
    clipToBackdrop: composite == 2,
    legacyAlpha: legacy && !normal,
    transfer: .srgbToe,
  );
}

/// Blends linear sRGB using the backdrop lightness and source chroma and hue.
///
/// In CIE Lab, a* and b* are proportional to f(X) - f(Y) and f(Y) - f(Z).
/// Shifting all three terms by the same amount replaces only L*. The paired
/// sRGB to XYZ matrices use the ICC D50 white point, as in the editor.
List<double> _lchColor(List<double> base, List<double> top) {
  const double delta = 6 / 29;
  const double slope = 3 * delta * delta;
  double pivot(double value) => value > delta * delta * delta ? math.pow(value, 1 / 3).toDouble() : value / slope + 4 / 29;
  double inverse(double value) => value > delta ? value * value * value : slope * (value - 4 / 29);
  double luminance(List<double> rgb) => .22248454022947742 * rgb[0] + .7169050786084579 * rgb[1] + .060610381162065304 * rgb[2];

  final double y = luminance(base);
  final double shift = pivot(y) - pivot(luminance(top));
  final double sourceX = .43604125161605084 * top[0] + .3851129107981557 * top[1] + .14304583758579362 * top[2];
  final double sourceZ = .013920187471375375 * top[0] + .09706723869712407 * top[1] + .713912573831501 * top[2];
  final double x = .9642 * inverse(pivot(sourceX / .9642) + shift);
  final double z = .8249 * inverse(pivot(sourceZ / .8249) + shift);
  return [
    3.13418636423682 * x - 1.617208958998275 * y - .49069406400638405 * z,
    -.9787485041906937 * x + 1.9161300967735857 * y + .03343339915999551 * z,
    .07196392780224675 * x - .22899387345320316 * y + 1.4057537328964438 * z,
  ];
}

/// Preserves group boundaries while skipping hidden subtrees.
Iterable<ComposeLayer> _layers(XcfDocument document, List<XcfLayerNode> nodes) sync* {
  for (final XcfLayerNode node in nodes.reversed) {
    final XcfLayer layer = node.layer;
    if (!layer.visible || layer.opacity == 0) {
      continue;
    }
    final ComposeMode? mode = _modes[layer.mode];
    if (mode == null || layer.showMask || layer.effects.isNotEmpty || !(layer.opacity >= 0 && layer.opacity <= 1)) {
      throw const XcfUnsupportedException('Unsupported XCF layer');
    }
    TilePainter? mask;
    if (layer.mask case final XcfChannel channel when layer.applyMask) {
      if (channel.effects.isNotEmpty || channel.raster.width != layer.width || channel.raster.height != layer.height) {
        throw const XcfUnsupportedException('Unsupported mask');
      }
      mask = _paint(document, layer, channel.raster, mask: true);
    }
    if (layer.isGroup) {
      final bool pass = layer.mode == 61;
      yield ComposeLayer.group(children: _layers(document, node.children), mode: mode, mask: mask, opacity: layer.opacity, passThrough: pass, blending: pass ? null : _blending(layer));
    } else {
      final XcfRaster? raster = layer.raster;
      if (raster == null || layer.mode == 61 || layer.width != raster.width || layer.height != raster.height) {
        throw const XcfUnsupportedException('Missing raster');
      }
      yield ComposeLayer(bounds: _bounds(layer), paint: _paint(document, layer, raster, mask: false), mode: mode, mask: mask, opacity: layer.opacity, blending: _blending(layer));
    }
  }
}

/// XCF stores masks in the same local coordinates as their layer.
ComposeRegion _bounds(XcfLayer layer) => ComposeRegion(left: layer.x, top: layer.y, width: layer.width, height: layer.height);

/// Reads only the intersecting part of the drawable, retaining floating samples.
TilePainter _paint(XcfDocument document, XcfLayer layer, XcfRaster raster, {required bool mask}) {
  final ComposeRegion bounds = _bounds(layer);
  final int stride = document.precision.bytesPerComponent;
  final int channels = mask ? 1 : layer.type.components;
  if (raster.bytesPerPixel != channels * stride) {
    throw const XcfUnsupportedException('Invalid raster layout');
  }
  final Uint8List? palette = !mask && layer.type.colorMode == .indexed ? document.palette : null;
  return (tile, output) {
    final int left = math.max(tile.left, bounds.left);
    final int top = math.max(tile.top, bounds.top);
    final int width = math.min(tile.left + tile.width, bounds.left + bounds.width) - left;
    final int height = math.min(tile.top + tile.height, bounds.top + bounds.height) - top;
    if (width <= 0 || height <= 0) {
      return;
    }
    final ByteData bytes = ByteData.sublistView(raster.readRegion(x: left - bounds.left, y: top - bounds.top, width: width, height: height));
    double sample(int index) {
      final double value = XcfPixels.readSample(bytes, index * stride, document.precision);
      return value.isFinite ? value : 0;
    }

    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final int index = (y * width + x) * channels;
        final int target = (y + top - tile.top) * tile.width + x + left - tile.left;
        if (mask) {
          output[target] = sample(index).clamp(0, 1);
          continue;
        }
        final double alpha = layer.type.hasAlpha ? sample(index + channels - 1).clamp(0, 1) : 1;
        final int entry = palette == null ? 0 : bytes.getUint8(index) * 3;
        if (palette != null && entry + 2 >= palette.length) {
          throw const XcfFormatException('Missing palette colour');
        }
        for (int c = 0; c < 3; c++) {
          final double value = palette == null ? sample(index + (layer.type.colorMode == .rgb ? c : 0)) : palette[entry + c] / 255;
          output[target * 4 + c] = alpha * (document.precision.isLinear ? TransferCurve.srgb.encode(value, c) : value);
        }
        output[target * 4 + 3] = alpha;
      }
    }
  };
}
