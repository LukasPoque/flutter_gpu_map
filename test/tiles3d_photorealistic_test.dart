import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/tiles3d/ecef.dart';
import 'package:flutter_gpu_map/src/tiles3d/surface.dart';
import 'package:flutter_gpu_map/src/tiles3d/tile_content.dart';
import 'package:flutter_gpu_map/src/tiles3d/tileset.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List glbOf(Map<String, Object?> json, [List<int> binary = const []]) {
  var text = utf8.encode(jsonEncode(json));
  while (text.length % 4 != 0) {
    text = Uint8List.fromList([...text, 0x20]);
  }
  final bin = binary.isEmpty ? 0 : 8 + binary.length;
  final header = ByteData(20)
    ..setUint32(0, 0x46546C67, Endian.little)
    ..setUint32(4, 2, Endian.little)
    ..setUint32(8, 20 + text.length + bin, Endian.little)
    ..setUint32(12, text.length, Endian.little)
    ..setUint32(16, 0x4E4F534A, Endian.little);
  final chunk = ByteData(8)
    ..setUint32(0, binary.length, Endian.little)
    ..setUint32(4, 0x004E4942, Endian.little);
  return Uint8List.fromList([
    ...header.buffer.asUint8List(),
    ...text,
    if (binary.isNotEmpty) ...chunk.buffer.asUint8List(),
    ...binary,
  ]);
}

Map<String, Object?> jsonOf(Uint8List glb) {
  final data = ByteData.sublistView(glb);
  expect(data.getUint32(8, Endian.little), glb.length);
  final length = data.getUint32(12, Endian.little);
  return jsonDecode(utf8.decode(glb.sublist(20, 20 + length)))
      as Map<String, Object?>;
}

/// A flat mesh of two triangles over the rectangle, at [height].
SurfaceMesh rectangle(
  double minX,
  double minZ,
  double maxX,
  double maxZ, {
  double height = 0,
}) => SurfaceMesh(
  Float32List.fromList([minX, maxX, maxX, minX]),
  Float32List.fromList([height, height, height, height]),
  Float32List.fromList([minZ, minZ, maxZ, maxZ]),
  const [0, 1, 2, 0, 2, 3],
);

/// The tile of a tileset whose root is a box of half size [half] meters
/// around the place at [latitude] and [longitude] (degrees).
Tile3D tileAt(double latitude, double longitude, double half) {
  final transform = Mat4d.eastNorthUp(
    latitude * math.pi / 180,
    longitude * math.pi / 180,
    0,
  );
  return parseTileset({
    'asset': {'version': '1.1'},
    'root': {
      'transform': transform,
      'geometricError': half / 10,
      'boundingVolume': {
        'box': [0, 0, 0, half, 0, 0, 0, half, 0, 0, 0, half],
      },
      'children': [
        {
          'geometricError': 0,
          'boundingVolume': {
            'box': [0, 0, 0, half / 2, 0, 0, 0, half / 2, 0, 0, 0, half / 2],
          },
          'content': {'uri': 'a.glb'},
        },
      ],
    },
  }, Uri.parse('https://example.com/tileset.json'))!;
}

void main() {
  group('models placed in Earth coordinates', () {
    // What Google's tiles look like: one node that turns the model upright
    // and puts it millions of meters from the origin.
    const far = [984709.5651646141, -9723.224263003083, 6304814.895842473];

    test('a far translation in a node matrix is taken off the model', () {
      final model = prepareGlb(
        glbOf(
          {
            'asset': {'version': '2.0', 'copyright': 'Google;Airbus'},
            'scene': 0,
            'scenes': [
              {
                'nodes': [0],
              },
            ],
            'nodes': [
              {
                'mesh': 0,
                'matrix': [1, 0, 0, 0, 0, 0, -1, 0, 0, 1, 0, 0, ...far, 1],
              },
            ],
          },
          [1, 2, 3, 4],
        ),
      );
      // Half a meter would be lost reading these as 32-bit numbers.
      expect(model.gltfOffset, far);
      expect(model.copyright, 'Google;Airbus');
      final nodes = jsonOf(model.glb)['nodes'] as List;
      final matrix = (nodes.first as Map)['matrix'] as List;
      expect(matrix.sublist(12, 15), [0, 0, 0]);
      // The rotation stays.
      expect(matrix.sublist(0, 12), [1, 0, 0, 0, 0, 0, -1, 0, 0, 1, 0, 0]);
      // And so does the binary part.
      expect(model.glb.sublist(model.glb.length - 4), [1, 2, 3, 4]);
    });

    test('also in a file with a large description', () {
      final model = prepareGlb(
        glbOf({
          'asset': {'version': '2.0', 'copyright': 'Google'},
          'scenes': [
            {
              'nodes': [0],
            },
          ],
          'nodes': [
            {'mesh': 0, 'translation': far},
          ],
          'extras': 'x' * 300000,
        }),
      );
      expect(model.gltfOffset, far);
      expect(model.copyright, 'Google');
    });

    test('several roots keep their places relative to each other', () {
      final model = prepareGlb(
        glbOf({
          'asset': {'version': '2.0'},
          'scenes': [
            {
              'nodes': [0, 1, 2],
            },
          ],
          'nodes': [
            {'translation': far},
            {
              'translation': [far[0] + 10, far[1], far[2] - 2.5],
            },
            {'name': 'at the origin'},
          ],
        }),
      );
      expect(model.gltfOffset, far);
      final nodes = jsonOf(model.glb)['nodes'] as List;
      expect((nodes[0] as Map)['translation'], [0, 0, 0]);
      final second = (nodes[1] as Map)['translation'] as List;
      expect(second[0], closeTo(10, 1e-6));
      expect(second[2], closeTo(-2.5, 1e-6));
      expect((nodes[2] as Map)['translation'], [-far[0], -far[1], -far[2]]);
    });

    test('a model near its origin is left as it is', () {
      final glb = glbOf({
        'asset': {'version': '2.0'},
        'scenes': [
          {
            'nodes': [0],
          },
        ],
        'nodes': [
          {
            'translation': [120.5, 30, -4],
          },
        ],
      });
      final model = prepareGlb(glb);
      expect(model.gltfOffset, isNull);
      expect(model.copyright, isNull);
      expect(identical(model.glb, glb), isTrue);
    });

    test('the center of CESIUM_RTC is read, a given one wins', () {
      final glb = glbOf({
        'asset': {'version': '2.0'},
        'extensionsUsed': ['CESIUM_RTC'],
        'extensions': {
          'CESIUM_RTC': {
            'center': [1, 2, 3],
          },
        },
      });
      expect(prepareGlb(glb).rtcCenter, [1, 2, 3]);
      expect(prepareGlb(glb, rtcCenter: [4, 5, 6]).rtcCenter, [4, 5, 6]);
    });

    test('the model lands where it belongs, to the millimeter', () {
      // A tile at Munich whose model states its place on the globe itself.
      const d = math.pi / 180;
      final (ex, ey, ez) = Wgs84.toEcef(48.137 * d, 11.575 * d, 520);
      final tile = parseTileset({
        'asset': {'version': '1.0'},
        'root': {
          'geometricError': 10,
          'boundingVolume': {
            'sphere': [ex, ey, ez, 50],
          },
          'content': {'uri': 'a.glb'},
        },
      }, Uri.parse('https://example.com/tileset.json'))!;
      // glTF has y up: ECEF (x, y, z) is (x, z, -y) there.
      final offset = [ex, ez, -ey];
      final matrix = tile.modelToLocalScene(gltfOffset: offset);
      // The model's origin is the middle of the tile.
      var (x, y, z) = Mat4d.transformPoint(matrix, 0, 0, 0);
      expect(x.abs() + y.abs() + z.abs(), lessThan(1e-3));
      // 10 m straight up from there. ECEF (x, y, z) is (x, z, -y) in glTF,
      // and the importer mirrors z.
      const lat = 48.137 * d, lon = 11.575 * d;
      final ux = math.cos(lat) * math.cos(lon);
      final uy = math.cos(lat) * math.sin(lon), uz = math.sin(lat);
      (x, y, z) = Mat4d.transformPoint(matrix, 10 * ux, 10 * uz, 10 * uy);
      expect(x.abs() + z.abs(), lessThan(1e-3));
      expect(y, closeTo(10 * tile.unitsPerMeter, 1e-3));
      // Read as 32-bit numbers, the same place is off by decimeters: this
      // is what taking it off the model avoids.
      final rounded = Float32List.fromList(offset);
      final off = [for (var i = 0; i < 3; i++) (rounded[i] - offset[i]).abs()];
      expect(off.reduce(math.max), greaterThan(0.05));
    });

    test('a tile is stretched north and east the way the map is', () {
      // Web Mercator does not stretch the ellipsoid evenly: at 40° north a
      // meter north is 0.4 % longer on the map than a meter east. Tiles
      // drawn with one scale for both stand 12 mm apart every 3 m.
      const d = math.pi / 180;
      const lat = 40.0425 * d, lon = -75.6125 * d;
      final (cx, cy, cz) = Wgs84.toEcef(lat, lon, 0);
      final tile = parseTileset({
        'asset': {'version': '1.0'},
        'root': {
          'geometricError': 1,
          'boundingVolume': {
            'sphere': [cx, cy, cz, 50],
          },
          'content': {'uri': 'a.glb'},
        },
      }, Uri.parse('https://example.com/tileset.json'))!;
      final toLocal = tile.ecefToLocalScene;

      // 1e-6 radians north (about 6.4 m) and east (about 4.9 m).
      const step = 1e-6;
      final (nx, ny, nz) = Wgs84.toEcef(lat + step, lon, 0);
      final north = Mat4d.transformPoint(toLocal, nx, ny, nz);
      final onMapNorth =
          -(WebMercator.yFromLat((lat + step) / d) -
              WebMercator.yFromLat(lat / d)) *
          WebMercator.worldSize;
      expect(north.$3, closeTo(onMapNorth, 1e-4));
      expect(north.$1.abs(), lessThan(1e-4));

      final (ex, ey, ez) = Wgs84.toEcef(lat, lon + step, 0);
      final east = Mat4d.transformPoint(toLocal, ex, ey, ez);
      final onMapEast =
          (WebMercator.xFromLng((lon + step) / d) -
              WebMercator.xFromLng(lon / d)) *
          WebMercator.worldSize;
      expect(east.$1, closeTo(onMapEast, 1e-4));

      // Heights are stretched like on the rest of the map.
      final (ux, uy, uz) = Wgs84.toEcef(lat, lon, 10);
      final up = Mat4d.transformPoint(toLocal, ux, uy, uz);
      expect(up.$2, closeTo(10 / math.cos(lat), 1e-6));
    });

    test('what is not a model passes through', () {
      final bytes = Uint8List.fromList([1, 2, 3]);
      expect(identical(prepareGlb(bytes).glb, bytes), isTrue);
    });
  });

  group('distance to a tile volume', () {
    test('a box', () {
      const box = BoxVolume([100, 0, 0], [10, 0, 0, 0, 20, 0, 0, 0, 30]);
      expect(box.distanceTo(100, 0, 0), 0);
      expect(box.distanceTo(109, -19, 29), 0);
      expect(box.distanceTo(115, 0, 0), closeTo(5, 1e-9));
      expect(box.distanceTo(113, 24, 0), closeTo(5, 1e-9));
    });

    test('a turned box', () {
      final s = math.sqrt(0.5);
      final box = BoxVolume(
        const [0, 0, 0],
        [10 * s, 10 * s, 0, -5 * s, 5 * s, 0, 0, 0, 1],
      );
      // 4 beyond the long side, along its diagonal.
      expect(box.distanceTo(14 * s, 14 * s, 0), closeTo(4, 1e-9));
      expect(box.distanceTo(9 * s, 9 * s, 0), 0);
    });

    test('a sphere', () {
      const sphere = SphereVolume(0, 0, 0, 10);
      expect(sphere.distanceTo(3, 4, 0), 0);
      expect(sphere.distanceTo(30, 40, 0), closeTo(40, 1e-9));
    });

    test('a region', () {
      const d = math.pi / 180;
      const region = RegionVolume(10 * d, 40 * d, 12 * d, 42 * d, 0, 1000);
      var (x, y, z) = Wgs84.toEcef(41 * d, 11 * d, 500);
      expect(region.distanceTo(x, y, z), closeTo(0, 1e-6));
      // Straight above it.
      (x, y, z) = Wgs84.toEcef(41 * d, 11 * d, 3000);
      expect(region.distanceTo(x, y, z), closeTo(2000, 1e-3));
      // A degree of latitude north of it: about 111 km.
      (x, y, z) = Wgs84.toEcef(43 * d, 11 * d, 0);
      expect(region.distanceTo(x, y, z), closeTo(111000, 1000));
    });

    test('a region across the antimeridian', () {
      const d = math.pi / 180;
      const region = RegionVolume(179 * d, 0, 181 * d, 1 * d, 0, 0);
      var (x, y, z) = Wgs84.toEcef(0.5 * d, -179.5 * d, 0);
      expect(region.distanceTo(x, y, z), closeTo(0, 1e-6));
      // Half a degree of longitude west of it, coming from either side.
      (x, y, z) = Wgs84.toEcef(0.5 * d, 178.5 * d, 0);
      expect(region.distanceTo(x, y, z), closeTo(55660, 300));
      (x, y, z) = Wgs84.toEcef(0.5 * d, -178.5 * d, 0);
      expect(region.distanceTo(x, y, z), closeTo(55660, 300));
    });

    test('is at a place when some of it is above or below', () {
      const d = math.pi / 180;
      final (x, y, z) = Wgs84.toEcef(48 * d, 11 * d, 500);
      final sphere = SphereVolume(x, y, z, 1000);
      double east(double meters) =>
          11 * d + meters / Wgs84.a / math.cos(48 * d);
      expect(sphere.isAt(48 * d, 11 * d), isTrue);
      expect(sphere.isAt(48 * d, east(990)), isTrue);
      expect(sphere.isAt(48 * d, east(1010)), isFalse);
      expect(sphere.isAt(-48 * d, (11 - 180) * d), isFalse, reason: 'below');

      // On its side: thin from north to south.
      final frame = Mat4d.eastNorthUp(48 * d, 11 * d, 500);
      final box = BoxVolume(
        [x, y, z],
        [
          for (final (axis, half) in const [(0, 1000), (1, 0), (2, 300)])
            for (var i = 0; i < 3; i++) frame[axis * 4 + i] * half,
        ],
      );
      expect(box.isAt(48 * d, east(999)), isTrue);
      expect(box.isAt(48 * d, east(1010)), isFalse);

      const region = RegionVolume(179 * d, 0, 181 * d, 1 * d, 0, 0);
      expect(region.isAt(0.5 * d, 179.5 * d), isTrue);
      expect(region.isAt(0.5 * d, -179.5 * d), isTrue);
      expect(region.isAt(0.5 * d, 180 * d), isTrue);
      expect(region.isAt(0.5 * d, 178 * d), isFalse);
      expect(region.isAt(0.5 * d, -178 * d), isFalse);
      expect(region.isAt(1.5 * d, 180 * d), isFalse);
      expect(region.isAt(0, 179 * d), isTrue, reason: 'on its edge');
      const world = RegionVolume(-180 * d, -90 * d, 180 * d, 90 * d, 0, 0);
      expect(world.isAt(0, 180 * d), isTrue);
      expect(world.isAt(0, -180 * d), isTrue);
    });
  });

  group('large tiles on a flat map', () {
    test('only tiles that the map would bend are projected', () {
      expect(tileAt(48, 11, 100).isProjected, isFalse);
      expect(tileAt(48, 11, 100000).isProjected, isTrue);
    });

    test('tiles know how deep they are in the tree', () {
      final root = tileAt(48, 11, 100);
      expect(root.depth, 0);
      expect(root.children.single.depth, 1);
    });

    test('the middle of a tile stays where it is', () {
      final tile = tileAt(48, 11, 200000);
      final (x, y, z) = tile.projectLocal(0, 0, 0);
      expect(x, closeTo(0, 1e-3));
      expect(y, closeTo(0, 1e-3));
      expect(z, closeTo(0, 1e-3));
    });

    test('a far corner goes where the map has that place', () {
      // 300 km north-east of Munich, on the ground: where the map has it,
      // not where a stiff tile laid out around Munich would put it.
      final tile = tileAt(48, 11, 400000);
      const d = math.pi / 180;
      final (ex, ey, ez) = Wgs84.toEcef(50 * d, 14 * d, 0);
      // The place in the tile's local scene frame.
      final toLocal = tile.ecefToLocalScene;
      final (lx, ly, lz) = Mat4d.transformPoint(toLocal, ex, ey, ez);
      // A stiff tile leaves it thousands of meters under the map.
      expect(ly, lessThan(-5000));
      final (x, y, z) = tile.projectLocal(lx, ly, lz);
      final expectedX =
          (WebMercator.xFromLng(14) - WebMercator.xFromLng(11)) *
          WebMercator.worldSize;
      final expectedZ =
          -(WebMercator.yFromLat(50) - WebMercator.yFromLat(48)) *
          WebMercator.worldSize;
      expect(x, closeTo(expectedX, 1));
      expect(z, closeTo(expectedZ, 1));
      // On the ground there, as high as the tile's middle.
      expect(y, closeTo(0, 1));
      // The stiff tile was off by hundreds of meters sideways as well.
      expect((lz - expectedZ).abs(), greaterThan(300));
    });

    test('heights are stretched like the map at that latitude', () {
      final tile = tileAt(60, 0, 100000);
      const d = math.pi / 180;
      final (ex, ey, ez) = Wgs84.toEcef(60 * d, 0, 1000);
      final (lx, ly, lz) = Mat4d.transformPoint(
        tile.ecefToLocalScene,
        ex,
        ey,
        ez,
      );
      final (_, y, _) = tile.projectLocal(lx, ly, lz);
      // One meter is two map units at 60 degrees.
      expect(y, closeTo(2000, 1));
    });
  });

  group('heights of a tile', () {
    test('a level piece of ground', () {
      final heights = TileHeights.build([
        rectangle(-10, -10, 10, 10, height: 7),
      ])!;
      expect(heights.at(0, 0), closeTo(7, 1e-6));
      expect(heights.at(-9.9, 9.9), closeTo(7, 1e-6));
      expect(heights.at(11, 0), isNull);
      expect(heights.low, 7);
      expect(heights.high, 7);
    });

    test('a slope is followed, the higher of two surfaces wins', () {
      final slope = SurfaceMesh(
        Float32List.fromList([0, 32, 32, 0]),
        Float32List.fromList([0, 32, 32, 0]),
        Float32List.fromList([0, 0, 32, 32]),
        const [0, 1, 2, 0, 2, 3],
      );
      final heights = TileHeights.build([slope], size: 32)!;
      expect(heights.at(4.5, 10), closeTo(4.5, 0.01));
      expect(heights.at(20.5, 3), closeTo(20.5, 0.01));
      // A roof over a part of it.
      final both = TileHeights.build([
        slope,
        rectangle(0, 0, 8, 8, height: 50),
      ], size: 32)!;
      expect(both.at(4.5, 4.5), closeTo(50, 0.01));
      expect(both.at(20.5, 3), closeTo(20.5, 0.01));
    });

    test('triangles smaller than a cell still count', () {
      final tiny = SurfaceMesh(
        Float32List.fromList([0, 100, 100, 50, 50.01, 50]),
        Float32List.fromList([0, 0, 0, 9, 9, 9]),
        Float32List.fromList([0, 0, 100, 50, 50, 50.01]),
        const [3, 4, 5],
      );
      final heights = TileHeights.build([tiny], size: 8)!;
      expect(heights.at(50.005, 50.005), closeTo(9, 1e-6));
    });

    test('nothing gives nothing', () {
      expect(TileHeights.build(const []), isNull);
      expect(
        TileHeights.build([
          SurfaceMesh(Float32List(0), Float32List(0), Float32List(0), null),
        ]),
        isNull,
      );
    });

    test('corners come through their transform', () {
      // Moved 5 along x and turned so that y becomes z.
      final mesh = SurfaceMesh.from(
        Float32List.fromList([1, 2, 3]),
        null,
        [1, 0, 0, 0, 0, 0, 1, 0, 0, -1, 0, 0, 5, 0, 0, 1],
        dx: 100,
        dz: -100,
      );
      expect(mesh.xs.single, 106);
      expect(mesh.ys.single, -3);
      expect(mesh.zs.single, -98);
    });
  });

  group('the ground a tileset covers', () {
    double area(Float64List ring) {
      var sum = 0.0;
      final n = ring.length ~/ 2;
      for (var i = 0, j = n - 1; i < n; j = i++) {
        sum += ring[j * 2] * ring[i * 2 + 1] - ring[i * 2] * ring[j * 2 + 1];
      }
      return sum.abs() / 2;
    }

    bool inside(Float64List ring, double x, double z) {
      var hit = false;
      final n = ring.length ~/ 2;
      for (var i = 0, j = n - 1; i < n; j = i++) {
        final xi = ring[i * 2], zi = ring[i * 2 + 1];
        final xj = ring[j * 2], zj = ring[j * 2 + 1];
        if ((zi > z) != (zj > z) && x < (xj - xi) * (z - zi) / (zj - zi) + xi) {
          hit = !hit;
        }
      }
      return hit;
    }

    test('a square gives its outline, drawn in a little', () {
      final shapes = footprintOutlines([rectangle(0, 0, 100, 100)]);
      expect(shapes, hasLength(1));
      expect(shapes.single.holes, isEmpty);
      final ring = shapes.single.outline;
      // Four corners are enough for a square.
      expect(ring.length ~/ 2, lessThanOrEqualTo(8));
      expect(area(ring), closeTo(10000, 600));
      expect(area(ring), lessThan(10000));
      expect(inside(ring, 50, 50), isTrue);
      expect(inside(ring, -1, 50), isFalse);
    });

    test('an L keeps its notch', () {
      final shapes = footprintOutlines([
        rectangle(0, 0, 100, 40),
        rectangle(0, 40, 40, 100),
      ]);
      expect(shapes, hasLength(1));
      final ring = shapes.single.outline;
      expect(inside(ring, 20, 80), isTrue);
      expect(inside(ring, 80, 20), isTrue);
      // The notch is not part of it: nothing is cut away there.
      expect(inside(ring, 80, 80), isFalse);
      expect(area(ring), closeTo(6400, 500));
    });

    test('a hole in the survey stays a hole in the outline', () {
      // A frame around an empty middle: what is under the middle must not
      // be cut away, or the hole would show nothing at all.
      final shapes = footprintOutlines([
        rectangle(0, 0, 100, 20),
        rectangle(0, 80, 100, 100),
        rectangle(0, 20, 20, 80),
        rectangle(80, 20, 100, 80),
      ]);
      expect(shapes, hasLength(1));
      final shape = shapes.single;
      expect(area(shape.outline), closeTo(10000, 600));
      expect(shape.holes, hasLength(1));
      // The hole is let out a little, as the outline is drawn in.
      expect(area(shape.holes.single), closeTo(3600, 400));
      expect(area(shape.holes.single), greaterThan(3600));
      expect(inside(shape.holes.single, 50, 50), isTrue);
      expect(inside(shape.holes.single, 10, 50), isFalse);
    });

    test('pinholes are closed', () {
      // A 100 m square with a gap of half a meter in it.
      final shapes = footprintOutlines([
        rectangle(0, 0, 100, 49.8),
        rectangle(0, 50.3, 100, 100),
        rectangle(0, 49.8, 49.8, 50.3),
        rectangle(50.3, 49.8, 100, 50.3),
      ]);
      expect(shapes, hasLength(1));
      expect(shapes.single.holes, isEmpty);
    });

    test('pieces apart give an outline each, the largest first', () {
      final shapes = footprintOutlines([
        rectangle(0, 0, 20, 20),
        rectangle(60, 0, 100, 40),
      ]);
      expect(shapes, hasLength(2));
      expect(inside(shapes[0].outline, 80, 20), isTrue);
      expect(inside(shapes[1].outline, 10, 10), isTrue);
      expect(inside(shapes[0].outline, 40, 10), isFalse);
      expect(inside(shapes[1].outline, 40, 10), isFalse);
    });

    test('an island in a hole is a piece of its own', () {
      final shapes = footprintOutlines([
        rectangle(0, 0, 100, 20),
        rectangle(0, 80, 100, 100),
        rectangle(0, 20, 20, 80),
        rectangle(80, 20, 100, 80),
        rectangle(40, 40, 60, 60),
      ]);
      expect(shapes, hasLength(2));
      expect(shapes[0].holes, hasLength(1));
      expect(shapes[1].holes, isEmpty);
      expect(inside(shapes[1].outline, 50, 50), isTrue);
      expect(area(shapes[1].outline), closeTo(400, 150));
    });

    test('walls cover no ground', () {
      final wall = SurfaceMesh(
        Float32List.fromList([0, 100, 100, 0]),
        Float32List.fromList([0, 0, 30, 30]),
        Float32List.fromList([5, 5, 5, 5]),
        const [0, 1, 2, 0, 2, 3],
      );
      expect(footprintOutlines([wall]), isEmpty);
      expect(footprintOutlines(const []), isEmpty);
    });

    test('the outline can be drawn in or let out', () {
      final mesh = [rectangle(0, 0, 100, 100)];
      final normal = area(footprintOutlines(mesh).single.outline);
      final smaller = area(footprintOutlines(mesh, inset: 10).single.outline);
      final larger = area(footprintOutlines(mesh, inset: -10).single.outline);
      expect(smaller, closeTo(80 * 80, 400));
      expect(larger, closeTo(120 * 120, 600));
      expect(smaller, lessThan(normal));
      expect(larger, greaterThan(normal));
    });

    test('a slanted edge comes out straight, not as stairs', () {
      final triangle = SurfaceMesh(
        Float32List.fromList([0, 100, 0]),
        Float32List.fromList([0, 0, 0]),
        Float32List.fromList([0, 0, 100]),
        null,
      );
      final ring = footprintOutlines([triangle]).single.outline;
      expect(ring.length ~/ 2, lessThan(12));
      expect(area(ring), closeTo(5000, 400));
    });

    test('the floor under the models is known cell by cell', () {
      // A terrace: the west half 5 high, the east half 12 high.
      final cover = groundCover([
        rectangle(0, 0, 50, 100, height: 5),
        rectangle(50, 0, 100, 100, height: 12),
      ], floorMargin: 0.5);
      expect(cover.pieces, hasLength(1));
      final floor = cover.floor!;
      // Half a meter under the lowest model there.
      expect(floor.at(20, 50), closeTo(4.5, 1e-6));
      expect(floor.at(80, 50), closeTo(11.5, 1e-6));
      // At the step the lower side counts: nothing may stick out of it.
      expect(floor.at(50.2, 50), closeTo(4.5, 1e-6));
      // Beside the models the lowest of all has to do.
      expect(floor.at(500, 500), closeTo(4.5, 1e-6));
      expect(floor.lowest, closeTo(4.5, 1e-6));
    });

    test('under two models above each other the lower one counts', () {
      final cover = groundCover([
        rectangle(0, 0, 100, 100, height: 30),
        rectangle(0, 0, 100, 100, height: 2),
      ]);
      expect(cover.floor!.at(50, 50), closeTo(2, 1e-6));
    });

    test('corners on a straight line are left out of a ring', () {
      final ring = simplifyRing(
        Float64List.fromList([
          0, 0, 1, 0, 2, 0, 3, 0, 3, 1, 3, 2, 3, 3, 2, 3, 1, 3, 0, 3, 0, 2, //
          0, 1,
        ]),
        0.1,
      );
      expect(ring, [0, 0, 3, 0, 3, 3, 0, 3]);
    });
  });

  group('the layer of Google\'s tiles', () {
    test('asks the Map Tiles API with the key and is the ground', () {
      const layer = Tiles3DLayer.google(apiKey: 'my-key');
      final uri = Uri.parse(layer.url);
      expect(uri.host, 'tile.googleapis.com');
      expect(uri.path, '/v1/3dtiles/root.json');
      expect(uri.queryParameters, {'key': 'my-key'});
      expect(layer.isGround, isTrue);
      expect(layer.ionAssetId, isNull);
    });

    test('tiles and nested tilesets keep the key and take the session', () {
      final root = parseTileset({
        'asset': {'version': '1.0'},
        'root': {
          'geometricError': 1000,
          'boundingVolume': {
            'sphere': [0, 0, 0, 7000000],
          },
          'children': [
            {
              'geometricError': 500,
              'boundingVolume': {
                'sphere': [0, 0, 0, 7000000],
              },
              'content': {
                'uri': '/v1/3dtiles/datasets/a/files/b.json?session=s1',
              },
            },
          ],
        },
      }, Uri.parse('https://tile.googleapis.com/v1/3dtiles/root.json?key=k'))!;
      final nested = root.children.single;
      expect(nested.hasExternalTileset, isTrue);
      expect(nested.contentUris.single.queryParameters, {
        'key': 'k',
        'session': 's1',
      });
      // What the nested tileset names inherits both.
      final below = parseTileset({
        'root': {
          'geometricError': 1,
          'boundingVolume': {
            'sphere': [0, 0, 0, 10],
          },
          'content': {'uri': '/v1/3dtiles/datasets/a/files/c.glb'},
        },
      }, nested.contentUris.single)!;
      expect(
        below.contentUris.single.path,
        '/v1/3dtiles/datasets/a/files/c.glb',
      );
      expect(below.contentUris.single.queryParameters, {
        'key': 'k',
        'session': 's1',
      });
    });
  });
}
