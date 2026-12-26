import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// A place in degrees, of neither package.
typedef Place = ({double lat, double lng});

/// Where the camera looks: a place and a zoom that counts 512 pixel tiles.
typedef Pose = ({double lat, double lng, double zoom});

const middle = (lat: 52.52, lng: 13.40);

/// The camera [seconds] after the start: around a circle, and in and out
/// by a zoom level.
Pose poseAt(double seconds) => (
  lat: middle.lat + 0.03 * math.sin(seconds * 1.1),
  lng: middle.lng + 0.06 * (1 - math.cos(seconds * 1.1)),
  zoom: 11 + 0.5 * math.sin(seconds * 0.9),
);

/// What a scene shows, the same for both packages.
class SceneData {
  SceneData._(this.scene, this.count, this.spread, this.tiles, this.icon);

  /// `tiles`, `markers`, `circles`, `moving`, `lines`, `track`, `polygons`,
  /// `splats`, `models`.
  final String scene;
  final int count;
  final double spread;

  /// The pictures of the base map, as PNG files.
  final List<Uint8List> tiles;

  /// The picture of a marker.
  final ui.Image icon;

  static Future<SceneData> make({
    required String scene,
    required int count,
    required double spread,
  }) async {
    final tiles = <Uint8List>[];
    for (var i = 0; i < 4; i++) {
      final picture = await _draw(256, (canvas) => _tile(canvas, i));
      final png = await picture.toByteData(format: ui.ImageByteFormat.png);
      tiles.add(Uint8List.sublistView(png!));
    }
    final icon = await _draw(48, (canvas) {
      final paint = ui.Paint()..color = const ui.Color(0xFFD32F2F);
      canvas
        ..drawCircle(const ui.Offset(24, 24), 22, paint)
        ..drawCircle(
          const ui.Offset(24, 24),
          10,
          paint..color = const ui.Color(0xFFFFFFFF),
        );
    });
    return SceneData._(scene, count, spread, tiles, icon);
  }

  /// A fresh copy of the picture of a tile: a tile of a server is never the
  /// same bytes as another one, so neither package may share a decoded one.
  Uint8List tile(int x, int y) =>
      Uint8List.fromList(tiles[(x + 2 * y) % tiles.length]);

  /// The places of [scene], moved on by [step].
  List<Place> places([int step = 0]) {
    final random = math.Random(7);
    return [
      for (var i = 0; i < count; i++)
        (
          lat:
              middle.lat +
              (random.nextDouble() - 0.5) * 0.25 * spread +
              0.002 * math.sin(step * 0.1 + i),
          lng:
              middle.lng +
              (random.nextDouble() - 0.5) * 0.42 * spread +
              0.002 * math.cos(step * 0.1 + i),
        ),
    ];
  }

  /// [count] lines of 100 points.
  late final List<List<Place>> lines = [
    for (final (i, start) in places().indexed) _walk(start, 100, i),
  ];

  /// One line of [count] points.
  late final List<Place> track = _walk(middle, count, 1, turn: 0.35);

  /// [count] areas of 24 corners.
  late final List<List<Place>> areas = [
    for (final center in places())
      [
        for (var i = 0; i < 24; i++)
          (
            lat: center.lat + 0.004 * _reach(i) * math.sin(i * math.pi / 12),
            lng: center.lng + 0.0065 * _reach(i) * math.cos(i * math.pi / 12),
          ),
      ],
  ];

  /// A hill of [count] Gaussian splats in the `.splat` format, 6 km wide,
  /// about twelve of them over each other everywhere, as in a scan.
  late final Uint8List splats = () {
    const radius = 3000.0, bytes = 32;
    final random = math.Random(7);
    final out = ByteData(count * bytes);
    final size = 1.4 * radius / math.sqrt(count);
    for (var i = 0; i < count; i++) {
      final far = radius * math.sqrt(random.nextDouble());
      final turn = random.nextDouble() * 2 * math.pi;
      final numbers = [
        far * math.cos(turn),
        // The format has its y axis down.
        -600 * math.exp(-far * far / 1e6) - 100,
        far * math.sin(turn),
        size,
        size * 0.3,
        size * (0.5 + random.nextDouble()),
      ];
      for (final (n, value) in numbers.indexed) {
        out.setFloat32(i * bytes + n * 4, value, Endian.little);
      }
      out
        ..setUint8(i * bytes + 24, random.nextInt(120))
        ..setUint8(i * bytes + 25, 90 + random.nextInt(120))
        ..setUint8(i * bytes + 26, random.nextInt(90))
        ..setUint8(i * bytes + 27, 120 + random.nextInt(135))
        ..setUint32(i * bytes + 28, 0x808080ff, Endian.little);
    }
    return Uint8List.sublistView(out);
  }();

  /// A ball with a lit material, 600 m wide, as a glTF file.
  late final Uint8List ball = () {
    const around = 32, up = 16, radius = 300.0;
    final corners = <double>[], normals = <double>[], indices = <int>[];
    for (var i = 0; i <= up; i++) {
      for (var k = 0; k <= around; k++) {
        final tilt = i * math.pi / up, turn = k * 2 * math.pi / around;
        final normal = [
          math.sin(tilt) * math.cos(turn),
          math.cos(tilt),
          math.sin(tilt) * math.sin(turn),
        ];
        normals.addAll(normal);
        corners.addAll([for (final each in normal) each * radius]);
        if (i == up || k == around) continue;
        final at = i * (around + 1) + k, below = at + around + 1;
        indices.addAll([at, at + 1, below, at + 1, below + 1, below]);
      }
    }
    final numbers = Float32List.fromList([...corners, ...normals]);
    final triangles = Uint16List.fromList(indices);
    final half = numbers.lengthInBytes ~/ 2, count = corners.length ~/ 3;
    final binary = [
      ...numbers.buffer.asUint8List(),
      ...triangles.buffer.asUint8List(),
    ];
    final json = utf8.encode(
      jsonEncode({
        'asset': {'version': '2.0'},
        'scenes': [
          {
            'nodes': [0],
          },
        ],
        'nodes': [
          {'mesh': 0},
        ],
        'meshes': [
          {
            'primitives': [
              {
                'attributes': {'POSITION': 0, 'NORMAL': 1},
                'indices': 2,
                'material': 0,
              },
            ],
          },
        ],
        'materials': [
          {
            'pbrMetallicRoughness': {
              'baseColorFactor': [0.7, 0.3, 0.2, 1],
              'metallicFactor': 0,
              'roughnessFactor': 0.6,
            },
          },
        ],
        'accessors': [
          {
            'bufferView': 0,
            'componentType': 5126,
            'count': count,
            'type': 'VEC3',
            'min': [-radius, -radius, -radius],
            'max': [radius, radius, radius],
          },
          {
            'bufferView': 1,
            'componentType': 5126,
            'count': count,
            'type': 'VEC3',
          },
          {
            'bufferView': 2,
            'componentType': 5123,
            'count': triangles.length,
            'type': 'SCALAR',
          },
        ],
        'bufferViews': [
          {'buffer': 0, 'byteOffset': 0, 'byteLength': half},
          {'buffer': 0, 'byteOffset': half, 'byteLength': half},
          {
            'buffer': 0,
            'byteOffset': half * 2,
            'byteLength': triangles.lengthInBytes,
          },
        ],
        'buffers': [
          {'byteLength': binary.length},
        ],
      }),
    );
    List<int> chunk(int type, List<int> bytes, int fill) {
      final padded = [...bytes, ...List.filled(-bytes.length % 4, fill)];
      return [
        ...Uint32List.fromList([padded.length, type]).buffer.asUint8List(),
        ...padded,
      ];
    }

    final chunks = [
      ...chunk(0x4E4F534A, json, 0x20),
      ...chunk(0x004E4942, binary, 0),
    ];
    return Uint8List.fromList([
      ...Uint32List.fromList([0x46546C67, 2, 12 + chunks.length]).buffer
          .asUint8List(),
      ...chunks,
    ]);
  }();

  static double _reach(int corner) => corner.isEven ? 1 : 0.7;

  List<Place> _walk(Place from, int points, int seed, {double turn = 0.6}) {
    final random = math.Random(seed);
    var (:lat, :lng) = from;
    var heading = random.nextDouble() * 2 * math.pi;
    return [
      for (var i = 0; i < points; i++)
        () {
          heading += (random.nextDouble() - 0.5) * turn;
          // Back toward the middle when it strays.
          if ((lat - middle.lat).abs() > 0.12 * spread ||
              (lng - middle.lng).abs() > 0.2 * spread) {
            heading = math.atan2(middle.lat - lat, middle.lng - lng);
          }
          lat += 0.0004 * math.sin(heading);
          lng += 0.00065 * math.cos(heading);
          return (lat: lat, lng: lng);
        }(),
    ];
  }

  static Future<ui.Image> _draw(int size, void Function(ui.Canvas) draw) async {
    final recorder = ui.PictureRecorder();
    draw(ui.Canvas(recorder));
    final picture = recorder.endRecording();
    final image = await picture.toImage(size, size);
    picture.dispose();
    return image;
  }

  static void _tile(ui.Canvas canvas, int kind) {
    final random = math.Random(kind);
    const colors = [0xFFEFEBE2, 0xFFE8EFE2, 0xFFE4ECF2, 0xFFF2EAE6];
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 256, 256),
      ui.Paint()..color = ui.Color(colors[kind]),
    );
    final road = ui.Paint()
      ..color = const ui.Color(0xFFFFFFFF)
      ..strokeWidth = 5;
    for (var i = 0; i < 14; i++) {
      canvas.drawLine(
        ui.Offset(random.nextDouble() * 256, 0),
        ui.Offset(random.nextDouble() * 256, 256),
        road,
      );
    }
  }
}
