import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/src/splats/splat_ground.dart';
import 'package:flutter_gpu_map/src/tiles3d/surface.dart';
import 'package:flutter_scene/scene.dart' show SplatData;
import 'package:flutter_test/flutter_test.dart';

typedef _Point = (double, double, double);

SplatData _splats(
  List<_Point> points, {
  double size = 0.15,
  double opacity = 0.9,
}) => SplatData(
  count: points.length,
  positions: Float32List.fromList([
    for (final (x, y, z) in points) ...[x, y, z],
  ]),
  scales: Float32List(points.length * 3)..fillRange(0, points.length * 3, size),
  rotations: Float32List.fromList([
    for (final _ in points) ...[0.0, 0.0, 0.0, 1.0],
  ]),
  colors: Float32List(points.length * 3),
  opacities: Float32List(points.length)..fillRange(0, points.length, opacity),
);

PlacedSplats _at(SplatData splats, {double dx = 0, double dy = 0}) =>
    (splats: splats, dx: dx, dy: dy, dz: 0);

/// A scan of 20 by 20 m around the origin with the ground at [height]; null
/// where there is none.
List<_Point> _field(double? Function(double x, double z) height) => [
  for (var i = 0; i <= 100; i++)
    for (var j = 0; j <= 100; j++)
      if (height(i / 5 - 10, j / 5 - 10) case final y?)
        (i / 5 - 10, y, j / 5 - 10),
];

/// The walls and the top of a block 4 m wide and [height] m high.
List<_Point> _block(double height) => [
  for (var a = -2.0; a <= 2; a += 0.1) ...[
    for (var b = 0.0; b <= height; b += 0.1) ...[
      (a, b, -2),
      (a, b, 2),
      (-2, b, a),
      (2, b, a),
    ],
    for (var b = -2.0; b <= 2; b += 0.1) (a, height, b),
  ],
];

GroundCover _coverOf(List<PlacedSplats> sets) =>
    groundCover([splatGround(sets)!]);

double _floor(GroundCover cover, double x, double z) => cover.floor!.at(x, z);

void main() {
  bool isBlock(double x, double z) => x.abs() < 2 && z.abs() < 2;

  test('level ground is found with its outline', () {
    final cover = _coverOf([_at(_splats(_field((_, _) => 3)))]);
    expect(cover.pieces, hasLength(1));
    expect(cover.pieces.single.holes, isEmpty);
    final xs = [
      for (var i = 0; i < cover.pieces.single.outline.length; i += 2)
        cover.pieces.single.outline[i],
    ];
    expect(xs.reduce(math.min), closeTo(-10, 0.5));
    expect(xs.reduce(math.max), closeTo(10, 0.5));
    for (final (x, z) in [(0.0, 0.0), (9.0, -9.0), (-7.0, 3.0)]) {
      expect(_floor(cover, x, z), closeTo(3, 0.05));
    }
  });

  test('a thing on the ground does not hold up what lies in it', () {
    final cover = _coverOf([
      _at(
        _splats([..._field((x, z) => isBlock(x, z) ? null : 0), ..._block(3)]),
      ),
    ]);
    expect(cover.pieces.single.holes, isEmpty);
    expect(_floor(cover, 0, 0), closeTo(0, 0.1));
    expect(_floor(cover, 1.9, 1.9), closeTo(0, 0.1));
  });

  test('a pit is as deep as it was dug', () {
    final cover = _coverOf([
      _at(_splats(_field((x, z) => x.abs() < 4 && z.abs() < 4 ? -6 : 0))),
    ]);
    expect(_floor(cover, 0, 0), closeTo(-6, 0.05));
    expect(_floor(cover, 3, -3), closeTo(-6, 0.05));
  });

  test('the ground lies under a steep wall all along it', () {
    // Five meters down over two.
    double wall(double x) => (-(x + 1) * 2.5).clamp(-5.0, 0.0);
    final cover = _coverOf([
      _at(
        _splats([
          for (var x = -10.0; x <= 10; x += 0.05)
            for (var z = -10.0; z <= 10; z += 0.1) (x, wall(x), z),
        ], size: 0.04),
      ),
    ]);
    for (var x = -2.0; x <= 2; x += 0.01) {
      expect(_floor(cover, x, 0.03), lessThan(wall(x) + 0.01), reason: '$x');
    }
  });

  test('a slope stays a slope, up to its rim', () {
    final cover = _coverOf([_at(_splats(_field((x, _) => x / 2)))]);
    for (final x in [-9.0, 0.0, 9.0]) {
      expect(_floor(cover, x, 0), closeTo(x / 2, 0.3));
    }
  });

  test('stray splats lower nothing and make nothing larger', () {
    final random = math.Random(1);
    double any(double reach) => (random.nextDouble() * 2 - 1) * reach;
    final cover = _coverOf([
      _at(_splats(_field((_, _) => 0))),
      _at(
        _splats([for (var i = 0; i < 40; i++) (any(10), -5 + any(4), any(10))]),
      ),
      _at(_splats([(500, 0, 0), (0, -900, 40)])),
      // The haze of the sky.
      _at(_splats([(0, 5, 0), (0, -5, 0)], size: 300)),
      // Broken, and as good as not there.
      _at(_splats([(double.nan, 0, 0)])),
      _at(_splats(_field((_, _) => -3), opacity: 0.02)),
    ]);
    expect(cover.floor!.lowest, greaterThan(-0.1));
    expect(cover.floor!.columns * cover.floor!.cell, lessThan(24));
  });

  test('where nothing was scanned there is a hole', () {
    final cover = _coverOf([
      _at(_splats(_field((x, z) => x > 1 && x < 7 && z.abs() < 3 ? null : 0))),
    ]);
    expect(cover.pieces.single.holes, hasLength(1));
  });

  test('the tiles of a scan are taken together', () {
    // Each alone is too thin.
    final half = _splats(_field((_, _) => 1), size: 0.1, opacity: 0.35);
    expect(splatGround([_at(half)]), isNull);
    final cover = _coverOf([for (var i = 0; i < 4; i++) _at(half, dy: 2)]);
    expect(_floor(cover, 0, 0), closeTo(3, 0.05));
    final beside = _coverOf([
      _at(_splats(_field((_, _) => 0))),
      _at(_splats(_field((_, _) => 0)), dx: 20),
    ]);
    expect(beside.pieces, hasLength(1));
    expect(beside.floor!.columns * beside.floor!.cell, greaterThan(39));
  });

  test('of a large scan a part is enough', () {
    final points = _field((x, z) => isBlock(x, z) ? -2 : 0);
    final many = _splats([for (var i = 0; i < 6; i++) ...points]);
    final ground = splatGround([_at(many)], maxSplats: 25000)!;
    final cover = groundCover([ground]);
    expect(_floor(cover, 6, 6), closeTo(0, 0.05));
    expect(_floor(cover, 0, 0), closeTo(-2, 0.05));
  });

  test('nothing gives nothing', () {
    expect(splatGround([]), isNull);
    expect(splatGround([_at(_splats([]))]), isNull);
    expect(
      splatGround([
        _at(_splats([(1, 1, 1)])),
      ]),
      isNull,
    );
    expect(
      splatGround([
        _at(_splats([(double.nan, 1, 1)])),
      ]),
      isNull,
    );
  });
}
