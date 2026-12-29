/// Photoshop blend identifiers used by Focale Compose clients.
library;

import 'package:compose/compose.dart';

/// Format-specific Photoshop blend identifiers, with strict reader policies.
///
/// Layer records, effects, brushes and smart filters do not use identical
/// vocabularies. Writers preserve their established identifiers; readers retain
/// their own aliases and leave unknown-value handling to their caller.
abstract final class PhotoshopBlendModes {
  /// PSD layer-record key and compact brush descriptor for every supported mode.
  static (String, String) _keys(ComposeMode mode) => switch (mode) {
    ComposeMode.normal => ('norm', 'Nrml'),
    ComposeMode.dissolve => ('diss', 'Dslv'),
    ComposeMode.darken => ('dark', 'Drkn'),
    ComposeMode.multiply => ('mul ', 'Mltp'),
    ComposeMode.colorBurn => ('idiv', 'CBrn'),
    ComposeMode.linearBurn => ('lbrn', 'LnBr'),
    ComposeMode.darkerColor => ('dkCl', 'DkCl'),
    ComposeMode.lighten => ('lite', 'Lghn'),
    ComposeMode.screen => ('scrn', 'Scrn'),
    ComposeMode.colorDodge => ('div ', 'CDdg'),
    ComposeMode.linearDodge => ('lddg', 'LnDg'),
    ComposeMode.lighterColor => ('lgCl', 'LgCl'),
    ComposeMode.overlay => ('over', 'Ovrl'),
    ComposeMode.softLight => ('sLit', 'SftL'),
    ComposeMode.hardLight => ('hLit', 'HrdL'),
    ComposeMode.vividLight => ('vLit', 'VvLt'),
    ComposeMode.linearLight => ('lLit', 'LnLt'),
    ComposeMode.pinLight => ('pLit', 'PnLt'),
    ComposeMode.hardMix => ('hMix', 'HrdM'),
    ComposeMode.difference => ('diff', 'Dfrn'),
    ComposeMode.exclusion => ('smud', 'Xclu'),
    ComposeMode.subtract => ('fsub', 'Sbtr'),
    ComposeMode.divide => ('fdiv', 'Dvde'),
    ComposeMode.hue => ('hue ', 'H   '),
    ComposeMode.saturation => ('sat ', 'Strt'),
    ComposeMode.color => ('colr', 'Clr '),
    ComposeMode.luminosity => ('lum ', 'Lmns'),
  };

  /// Encodes the four-character key used by a PSD layer record.
  static String toLayerRecord(ComposeMode mode) => _keys(mode).$1;

  /// Reads a PSD layer record, leaving group pass-through to its caller.
  static ComposeMode? fromLayerRecord(String key) => _layerRecords[key];

  /// Encodes a brush texture or dual-brush descriptor.
  static String toBrush(ComposeMode mode) => _keys(mode).$2;

  /// Reads brush descriptors and their historical application-name fallback.
  static ComposeMode? fromBrush(String key) => _brushes[key] ?? _names[key.trim()];

  /// Encodes layer-effect descriptors without changing their short/long IDs.
  static String toLayerEffect(ComposeMode mode) => switch (mode) {
    ComposeMode.linearBurn => 'linearBurn',
    ComposeMode.darkerColor => 'darkerColor',
    ComposeMode.linearDodge => 'linearDodge',
    ComposeMode.lighterColor => 'lighterColor',
    _ => toBrush(mode),
  };

  /// Reads only the aliases historically supported by layer effects.
  static ComposeMode? fromLayerEffect(String key) => _effects[key];

  /// Encodes the stricter vocabulary used by editable smart-filter stacks.
  static String toSmartFilter(ComposeMode mode) => switch (mode) {
    ComposeMode.vividLight => 'vividLight',
    ComposeMode.linearLight => 'linearLight',
    ComposeMode.pinLight => 'pinLight',
    ComposeMode.hardMix => 'hardMix',
    ComposeMode.subtract => 'blendSubtraction',
    ComposeMode.divide => 'blendDivide',
    _ => toLayerEffect(mode),
  };

  /// Reads the exact smart-filter vocabulary, rejecting approximated aliases.
  static ComposeMode? fromSmartFilter(String key) => _smartFilters[key];

  /// Application-name aliases used by the brush reader.
  static final Map<String, ComposeMode> _names = {for (final ComposeMode mode in ComposeMode.values) mode.name: mode};

  /// Inverse layer-record vocabulary, shared with eligibility checks.
  static final Map<String, ComposeMode> _layerRecords = {
    for (final ComposeMode mode in ComposeMode.values) toLayerRecord(mode): mode,
  };

  /// Brush vocabulary with the two historical long-form descriptor aliases.
  static final Map<String, ComposeMode> _brushes = {
    for (final ComposeMode mode in ComposeMode.values) toBrush(mode): mode,
    'linearBurn': ComposeMode.linearBurn,
    'linearDodge': ComposeMode.linearDodge,
  };

  /// Effect aliases include layer keys and names, except subtract and divide.
  static final Map<String, ComposeMode> _effects = {
    ..._layerRecords,
    for (final ComposeMode mode in ComposeMode.values) toLayerEffect(mode): mode,
    for (final ComposeMode mode in ComposeMode.values)
      if (mode != ComposeMode.subtract && mode != ComposeMode.divide) mode.name: mode,
    'blendSubtraction': ComposeMode.subtract,
    'blendDivide': ComposeMode.divide,
  };

  /// Smart filters deliberately accept only the IDs emitted by their writer.
  static final Map<String, ComposeMode> _smartFilters = {
    for (final ComposeMode mode in ComposeMode.values) toSmartFilter(mode): mode,
  };
}
