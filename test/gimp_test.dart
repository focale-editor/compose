import 'package:compose/compose.dart';
import 'package:compose/gimp.dart';
import 'package:test/test.dart';

void main() {
  test('GIMP layer identifiers are unique and unknown values stay unsupported', () {
    expect(GimpBlendMode.values, hasLength(27));
    for (final GimpBlendMode entry in GimpBlendMode.values) {
      expect(GimpBlendMode.fromId(entry.id), entry);
    }
    for (final int id in [-1, 1, 5, 27, 62, 222]) {
      expect(GimpBlendMode.fromId(id), isNull);
    }
  });

  test('plain layers export only exact modern or legacy equivalents', () {
    for (final GimpBlendMode entry in GimpBlendMode.values) {
      if (entry.formula == null && entry != .passThrough) {
        expect(GimpBlendMode.standard(entry.mode, legacy: entry.isLegacy), entry);
      }
    }
    expect(GimpBlendMode.standard(.normal)?.id, 28);
    expect(GimpBlendMode.standard(.normal, legacy: true)?.id, 0);
    expect(GimpBlendMode.fromId(61), GimpBlendMode.passThrough);
    expect(GimpBlendMode.standard(.overlay, legacy: true), isNull);
    expect(GimpBlendMode.standard(.linearLight), isNull);
    expect(GimpBlendMode.standard(.dissolve), isNull);
  });

  test('extended operations preserve distinct formulas and AUTO space defaults', () {
    expect(GimpBlendMode.fromId(47)?.mode, ComposeMode.linearLight);
    expect(GimpBlendMode.fromId(50)?.mode, ComposeMode.linearLight);
    expect(GimpBlendMode.fromId(47)?.formula, ExtendedBlend.grainMerge);
    expect(GimpBlendMode.fromId(50)?.formula, ExtendedBlend.linearLight);
    expect(GimpBlendMode.fromId(26)?.formula, ExtendedBlend.lchColor);
    expect(GimpBlendMode.values.where((entry) => entry.usesPerceptualBlend).map((entry) => entry.id), unorderedEquals([23, 31, 32, 42, 43, 44, 47, 50, 52]));
  });
}
