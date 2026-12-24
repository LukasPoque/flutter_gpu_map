import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'surface.dart';
import 'tile_files.dart';

/// Where the middle of the city is.
const worldPlace = (lat: 52.52, lng: 13.40);

/// A server on this computer for a made-up city as 3D Tiles and twelve
/// monthly captures of a building site in it, each as a mesh, a point cloud
/// and Gaussian splats. It answers as slowly as a server far away: after
/// [latency], and with [megabits] a second for all answers together.
///
/// The files are made when they are asked for the first time, which takes
/// longer than to send them, and kept in [store] for the next time.
///
/// | Address | |
/// | --- | --- |
/// | `/city/tileset.json` | The city, 4 km wide |
/// | `/mesh/<month>/tileset.json` | A capture as a mesh |
/// | `/points/<month>-<count>/tileset.json` | A capture of that many points |
/// | `/splats/<month>-<count>/tileset.json` | A capture of that many splats |
/// | `/files/...` | The files of [folder] |
/// | `/stats` | What was sent since the last time this was asked |
class WorldServer {
  WorldServer({
    required this.latency,
    required this.megabits,
    this.folder,
    this.store,
  });

  final Duration latency;
  final double megabits;
  final Directory? folder;
  final Directory? store;

  late final HttpServer _server;
  final _clock = Stopwatch()..start();
  final _made = <String, Future<Uint8List>>{};
  // When the line is free again, in microseconds.
  double _free = 0;
  int _requests = 0, _bytes = 0;

  /// How many files had to be made since the server was started.
  int made = 0;

  int get port => _server.port;

  Future<void> start([int port = 0]) async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server.listen((request) async {
      try {
        await _answer(request);
      } on Object {
        // The app went away.
      }
    });
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    final arrived = _clock.elapsedMicroseconds;
    final path = request.uri.pathSegments;
    final response = request.response;
    if (path.length == 1 && path.first == 'stats') {
      response.write(jsonEncode({'requests': _requests, 'bytes': _bytes}));
      _requests = _bytes = 0;
      return response.close();
    }
    final body = await _bodyOf(path);
    if (body == null) {
      response.statusCode = 404;
      return response.close();
    }
    final sending = megabits <= 0 ? 0 : body.length * 8 / megabits;
    final ready = arrived + latency.inMicroseconds;
    _free = math.max(ready.toDouble(), _free) + sending;
    final wait = _free - _clock.elapsedMicroseconds;
    if (wait > 0) {
      await Future<void>.delayed(Duration(microseconds: wait.round()));
    }
    _requests++;
    _bytes += body.length;
    response
      ..contentLength = body.length
      ..add(body);
    return response.close();
  }

  Future<Uint8List?> _bodyOf(List<String> path) async {
    if (path.length < 2 || path.any((name) => name.startsWith('.'))) {
      return null;
    }
    if (path.first == 'files') {
      final file = File([folder?.path, ...path.skip(1)].join('/'));
      return folder != null && file.existsSync() ? file.readAsBytes() : null;
    }
    return _made[path.join('/')] ??= _stored(path);
  }

  Future<Uint8List> _stored(List<String> path) async {
    final kept = store == null ? null : File([store!.path, ...path].join('/'));
    if (kept != null && kept.existsSync()) return kept.readAsBytes();
    made++;
    final bytes = await Isolate.run(() => _make(path));
    if (kept != null) {
      kept.parent.createSync(recursive: true);
      // In one step: a file that is half written would be sent the next time.
      File('${kept.path}.$pid.part')
        ..writeAsBytesSync(bytes)
        ..renameSync(kept.path);
    }
    return bytes;
  }

  static Uint8List _make(List<String> path) {
    final kind = path.first;
    if (kind == 'city') {
      if (path.last == 'tileset.json') return _json(_city(0, 0, 0, root: true));
      final (z, x, y) = _tile(path.skip(1).toList());
      return path.last.endsWith('.json')
          ? _json(_city(z, x, y))
          : meshTile(_square(worldSize, z, x, y), citySurface, x * 31 + y);
    }
    final [month, ...count] = path[1].split('-').map(int.parse).toList();
    final total = count.isEmpty ? 0 : count.first;
    if (path.last == 'tileset.json') return _json(_site(kind, total));
    final (z, x, y) = _tile(path.skip(2).toList());
    final at = _square(siteSize, z, x, y);
    Surface surface(double x, double y) => siteSurface(x, y, month);
    final seed = ((month * 5 + z) * 97 + x) * 97 + y;
    return switch (kind) {
      'mesh' => meshTile(at, surface, seed),
      // Every level adds points to those above it.
      'points' => pointsTile(at, surface, total ~/ _nodes, seed),
      // Every level has all of the site, in a quarter of the splats of the
      // next one.
      _ => splatsTile(at, surface, total ~/ (1 << (2 * _depth)), seed),
    };
  }

  static (int, int, int) _tile(List<String> path) => (
    int.parse(path[0]),
    int.parse(path[1]),
    int.parse(path[2].split('.').first),
  );

  static Square _square(double all, int z, int x, int y) {
    final size = all / (1 << z);
    return (x: -all / 2 + x * size, y: -all / 2 + y * size, size: size);
  }

  static Uint8List _json(Map<String, Object?> json) =>
      utf8.encode(jsonEncode(json));

  static Map<String, Object?> _box(Square at, double low, double high) => {
    'box': [
      at.x + at.size / 2, at.y + at.size / 2, (low + high) / 2, //
      at.size / 2, 0, 0, 0, at.size / 2, 0, 0, 0, (high - low) / 2,
    ],
  };

  /// The city is a quadtree of eight levels, three in a file, as Google has
  /// its tree in many files.
  static Map<String, Object?> _city(int z, int x, int y, {bool root = false}) {
    const deepest = 7;
    Map<String, Object?> tile(int tz, int tx, int ty) {
      final at = _square(worldSize, tz, tx, ty);
      final far = tz > z && tz % 3 == 0;
      return {
        'boundingVolume': _box(at, -6, 46),
        'geometricError': tz == deepest ? 0 : at.size / 32,
        'content': {
          // From the file the tile is named in.
          'uri': far ? '/city/$tz/$tx/$ty.json' : '/city/$tz/$tx/$ty.glb',
        },
        if (!far && tz < deepest)
          'children': [
            for (final (dx, dy) in const [(0, 0), (1, 0), (0, 1), (1, 1)])
              tile(tz + 1, tx * 2 + dx, ty * 2 + dy),
          ],
      };
    }

    return {
      'asset': {'version': '1.0'},
      'geometricError': worldSize / 32,
      'root': {
        'refine': 'REPLACE',
        if (root) 'transform': eastNorthUp(worldPlace.lat, worldPlace.lng),
        ...tile(z, x, y),
      },
    };
  }

  static const _depth = 3;
  static const _nodes = 1 + 4 + 16 + 64;

  static Map<String, Object?> _site(String kind, int total) {
    // A mesh is as fine as the city around it. Of points and splats all are
    // asked for in a view that shows the whole site.
    final detail = kind == 'mesh' ? 32 : 8;
    Map<String, Object?> tile(int z, int x, int y) {
      final at = _square(siteSize, z, x, y);
      return {
        'boundingVolume': _box(at, -10, 50),
        'geometricError': z == _depth ? 0 : at.size / detail,
        'content': {'uri': '$z/$x/$y.${kind == 'points' ? 'pnts' : 'glb'}'},
        if (z < _depth)
          'children': [
            for (final (dx, dy) in const [(0, 0), (1, 0), (0, 1), (1, 1)])
              tile(z + 1, x * 2 + dx, y * 2 + dy),
          ],
      };
    }

    return {
      'asset': {'version': '1.1'},
      'geometricError': siteSize / detail,
      'root': {
        'refine': kind == 'points' ? 'ADD' : 'REPLACE',
        'transform': eastNorthUp(worldPlace.lat, worldPlace.lng),
        ...tile(0, 0, 0),
      },
    };
  }
}

/// Runs the server alone, to look at the city in the example app:
///
///     dart tool/world/server.dart port=8123 [latency=40] [mbit=50] [files=folder]
Future<void> main(List<String> args) async {
  final options = {
    for (final arg in args)
      if (arg.indexOf('=') case final at when at > 0)
        arg.substring(0, at): arg.substring(at + 1),
  };
  final files = options['files'];
  final server = WorldServer(
    latency: Duration(milliseconds: int.parse(options['latency'] ?? '40')),
    megabits: double.parse(options['mbit'] ?? '50'),
    folder: files == null ? null : Directory(files),
    store: Directory('build/world'),
  );
  await server.start(int.parse(options['port'] ?? '8123'));
  stdout.writeln('http://127.0.0.1:${server.port}/city/tileset.json');
}
