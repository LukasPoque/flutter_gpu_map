import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The materials by name, as text.
final _materials = {
  for (final file in Directory('assets/materials').listSync())
    if (file is File && file.path.endsWith('.fmat'))
      file.uri.pathSegments.last: file.readAsStringSync().replaceAll(
        '\r\n',
        '\n',
      ),
};

/// The function GlobeBend of [source], with the comment above it.
String? _globeBend(String source) => RegExp(
  r'  // Where a point of the flat map lies on the globe.*?\n  }\n',
  dotAll: true,
).firstMatch(source)?.group(0);

void main() {
  // Materials cannot include a file of the package: the engine compiles
  // them with its own shaders alone on the include path.
  test('the bend onto the globe is the same in every material', () {
    final bends = {
      for (final MapEntry(:key, :value) in _materials.entries)
        if (value.contains('GlobeBend')) key: _globeBend(value),
    };
    expect(
      bends.keys,
      unorderedEquals([
        'flat.fmat',
        'globe.fmat',
        'label.fmat',
        'puck.fmat',
        'raster.fmat',
        'terrain.fmat',
        'tiles3d.fmat',
      ]),
    );
    final first = bends['flat.fmat'];
    expect(first, contains('return mix(p, on, t);'));
    for (final MapEntry(:key, :value) in bends.entries) {
      expect(value, first, reason: key);
    }
  });

  test('every material lists its vertex streams', () {
    for (final MapEntry(:key, :value) in _materials.entries) {
      final head = value.substring(0, value.indexOf('material {'));
      expect(head, contains('// Vertex streams'), reason: key);
      expect(head, contains('//   position '), reason: key);
    }
  });

  // An Intel graphics chip blends a pixel with an alpha of exactly 1 at less
  // than half the speed of one with a little less (see flat.fmat).
  test('blended materials stay just below an alpha of 1', () {
    final blended = {
      for (final MapEntry(:key, :value) in _materials.entries)
        if (value.contains('blending: alpha')) key: value,
    };
    expect(
      blended.keys,
      unorderedEquals(['flat.fmat', 'label.fmat', 'puck.fmat', 'raster.fmat']),
    );
    for (final MapEntry(:key, :value) in blended.entries) {
      final outputs = RegExp(
        r'material\.base_color = .*?;',
        dotAll: true,
      ).allMatches(value).map((match) => match.group(0));
      expect(outputs, isNotEmpty, reason: key);
      expect(
        outputs,
        everyElement(contains('min(alpha, 0.9999)')),
        reason: key,
      );
    }
  });

  // The varyings of a material arrive in the fragment stage as half floats
  // where the GPU has them, the texture coordinates of the engine in full.
  test('distances and atlas places reach the fragments in full floats', () {
    String varyings(String name) {
      final source = _materials[name]!;
      final from = source.indexOf('varyings: [');
      return source
          .substring(from, source.indexOf('\n  ],', from))
          .replaceAll(RegExp('//.*'), '');
    }

    for (final (name, gone) in [
      ('flat.fmat', 'tile_pos'),
      ('label.fmat', 'atlas_uv'),
      ('tiles3d.fmat', 'image_uv'),
    ]) {
      expect(varyings(name), isNot(contains(gone)));
      expect(_materials[name], contains('GetUV0()'));
    }
    expect(_materials['flat.fmat'], contains('highp float along_line'));
  });
}
