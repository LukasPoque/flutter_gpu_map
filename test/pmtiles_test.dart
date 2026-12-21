import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/tiles/pmtiles.dart';
import 'package:flutter_gpu_map/src/tiles/tile_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// ------------------------------------------------ an archive writer, from
// the spec (https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md)

/// Writes [value] as a varint.
void writeVarint(BytesBuilder out, int value) {
  while (value >= 0x80) {
    out.addByte((value & 0x7f) | 0x80);
    value >>= 7;
  }
  out.addByte(value);
}

/// A directory as appendix A.1 of the spec writes it, from entries of
/// `[tileId, offset, length, runLength]`.
Uint8List encodeDirectory(List<List<int>> entries) {
  final out = BytesBuilder();
  writeVarint(out, entries.length);
  var lastId = 0;
  for (final entry in entries) {
    writeVarint(out, entry[0] - lastId);
    lastId = entry[0];
  }
  for (final entry in entries) {
    writeVarint(out, entry[3]);
  }
  for (final entry in entries) {
    writeVarint(out, entry[2]);
  }
  var next = 0;
  for (var i = 0; i < entries.length; i++) {
    final entry = entries[i];
    writeVarint(out, i > 0 && entry[1] == next ? 0 : entry[1] + 1);
    next = entry[1] + entry[2];
  }
  return out.toBytes();
}

/// The inverse of the Hilbert curve, written here to check the package's
/// tile ids against: the column and row of the [d]-th tile of a zoom level
/// [n] tiles wide.
(int, int) hilbertTile(int n, int d) {
  var x = 0, y = 0, t = d;
  for (var s = 1; s < n; s *= 2) {
    final rx = 1 & (t ~/ 2);
    final ry = 1 & (t ^ rx);
    if (ry == 0) {
      if (rx == 1) {
        x = s - 1 - x;
        y = s - 1 - y;
      }
      final swap = x;
      x = y;
      y = swap;
    }
    x += s * rx;
    y += s * ry;
    t ~/= 4;
  }
  return (x, y);
}

Uint8List _pack(List<int> bytes, int compression) => switch (compression) {
  2 => Uint8List.fromList(gzip.encode(bytes)),
  // brotli and zstd are not written here: the reader must refuse them
  // before it looks at the bytes.
  _ => Uint8List.fromList(bytes),
};

/// A PMTiles archive of [tiles]. Equal tiles are stored once, and a run of
/// equal tiles is one entry. With [leafSize] the entries go into leaf
/// directories of that many, as many levels deep as it takes to fit the
/// root.
Uint8List writeArchive(
  Map<TileId, List<int>> tiles, {
  int internalCompression = 2,
  int tileCompression = 2,
  int? declaredTileCompression,
  int tileType = 1,
  Object? metadata = const {
    'attribution':
        '<a href="https://www.openstreetmap.org/copyright">'
        '&copy; OpenStreetMap contributors</a>',
  },
  int? leafSize,
  int? minZoom,
  int? maxZoom,
  List<double> bounds = const [-180, -85, 180, 85],
  (int, double, double) center = (0, 0, 0),
  int version = 3,
}) {
  final byId = {
    for (final MapEntry(:key, :value) in tiles.entries)
      pmtilesTileId(key.z, key.x, key.y): value,
  };
  final data = BytesBuilder();
  final stored = <String, (int, int)>{};
  final entries = <List<int>>[];
  for (final id in byId.keys.toList()..sort()) {
    final content = byId[id]!;
    final key = base64.encode(content);
    final known = stored[key];
    final last = entries.isEmpty ? null : entries.last;
    if (last != null &&
        known != null &&
        last[0] + last[3] == id &&
        (last[1], last[2]) == known) {
      last[3]++;
      continue;
    }
    final (offset, length) = stored[key] ??= () {
      final packed = _pack(content, tileCompression);
      final at = data.length;
      data.add(packed);
      return (at, packed.length);
    }();
    entries.add([id, offset, length, 1]);
  }

  final leaves = BytesBuilder();
  var level = entries;
  while (leafSize != null && level.length > leafSize) {
    final next = <List<int>>[];
    for (var i = 0; i < level.length; i += leafSize) {
      final chunk = level.sublist(i, math.min(i + leafSize, level.length));
      final packed = _pack(encodeDirectory(chunk), internalCompression);
      next.add([chunk.first[0], leaves.length, packed.length, 0]);
      leaves.add(packed);
    }
    level = next;
  }
  final root = _pack(encodeDirectory(level), internalCompression);
  final meta = _pack(utf8.encode(jsonEncode(metadata)), internalCompression);

  final rootOffset = 127;
  final metaOffset = rootOffset + root.length;
  final leafOffset = metaOffset + meta.length;
  final dataOffset = leafOffset + leaves.length;
  final zooms = [for (final tile in tiles.keys) tile.z];
  final header = ByteData(127);
  final magic = utf8.encode('PMTiles');
  for (var i = 0; i < magic.length; i++) {
    header.setUint8(i, magic[i]);
  }
  header.setUint8(7, version);
  for (final (index, value) in [
    rootOffset,
    root.length,
    metaOffset,
    meta.length,
    leafOffset,
    leaves.length,
    dataOffset,
    data.length,
    tiles.length,
    entries.length,
    stored.length,
  ].indexed) {
    header.setUint64(8 + index * 8, value, Endian.little);
  }
  header
    ..setUint8(96, 1)
    ..setUint8(97, internalCompression)
    ..setUint8(98, declaredTileCompression ?? tileCompression)
    ..setUint8(99, tileType)
    ..setUint8(100, minZoom ?? zooms.reduce(math.min))
    ..setUint8(101, maxZoom ?? zooms.reduce(math.max));
  int e7(double degrees) => (degrees * 1e7).round();
  header
    ..setInt32(102, e7(bounds[0]), Endian.little)
    ..setInt32(106, e7(bounds[1]), Endian.little)
    ..setInt32(110, e7(bounds[2]), Endian.little)
    ..setInt32(114, e7(bounds[3]), Endian.little)
    ..setUint8(118, center.$1)
    ..setInt32(119, e7(center.$2), Endian.little)
    ..setInt32(123, e7(center.$3), Endian.little);
  return (BytesBuilder()
        ..add(header.buffer.asUint8List())
        ..add(root)
        ..add(meta)
        ..add(leaves.toBytes())
        ..add(data.toBytes()))
      .toBytes();
}

/// An archive of 30000 bytes, without compression, whose root directory
/// has the [entries] of `[tileId, offset, length, runLength]`. Its
/// metadata, leaf directories and tiles all start at byte 20000; the
/// header says the metadata takes [metadata] bytes.
Uint8List archiveOfRoot(List<List<int>> entries, {int metadata = 0}) {
  final root = encodeDirectory(entries);
  final header = ByteData(127);
  final magic = utf8.encode('PMTiles');
  for (var i = 0; i < magic.length; i++) {
    header.setUint8(i, magic[i]);
  }
  header
    ..setUint8(7, 3)
    ..setUint64(8, 127, Endian.little)
    ..setUint64(16, root.length, Endian.little)
    ..setUint64(24, 20000, Endian.little)
    ..setUint64(32, metadata, Endian.little)
    ..setUint64(40, 20000, Endian.little)
    ..setUint64(48, 10000, Endian.little)
    ..setUint64(56, 20000, Endian.little)
    ..setUint64(64, 10000, Endian.little)
    ..setUint8(97, 1)
    ..setUint8(98, 1)
    ..setUint8(99, 1)
    ..setUint8(101, 3);
  return Uint8List(30000)
    ..setAll(0, header.buffer.asUint8List())
    ..setAll(127, root);
}

/// Zoom 0 to 3, every tile named by its address, except the western half
/// of zoom 3: a sea of equal tiles, one run in the archive.
final Map<TileId, List<int>> world = {
  for (var z = 0; z <= 3; z++)
    for (var x = 0; x < 1 << z; x++)
      for (var y = 0; y < 1 << z; y++)
        TileId(z, x, y): z == 3 && x < 4
            ? utf8.encode('sea')
            : utf8.encode('tile $z/$x/$y'),
};

/// A server that answers range requests from [file] and counts them.
class RangeServer {
  RangeServer(this.file, {this.etag});

  Uint8List file;
  String? etag;
  bool ignoresRanges = false;
  int? status;

  /// Whether every answer has a tag of its own, as if the file changed
  /// between any two requests.
  bool etagOfEachAnswer = false;
  final requests = <http.BaseRequest>[];

  List<String?> get ranges => [for (final r in requests) r.headers['range']];

  late final client = MockClient((request) async {
    requests.add(request);
    // Requests made at the same time overlap.
    await Future<void>.delayed(Duration.zero);
    final headers = {
      'etag': ?(etagOfEachAnswer ? '"${requests.length}"' : etag),
    };
    if (status case final status?) return http.Response('', status);
    final range = request.headers['range'];
    if (range == null || ignoresRanges) {
      return http.Response.bytes(file, 200, headers: headers);
    }
    final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
    final start = int.parse(match[1]!);
    final end = math.min(int.parse(match[2]!), file.length - 1);
    return http.Response.bytes(
      file.sublist(start, end + 1),
      206,
      headers: {
        ...headers,
        'content-range': 'bytes $start-$end/${file.length}',
      },
    );
  });
}

const url = 'https://tiles.example.com/world.pmtiles';

/// Keeps what is printed with debugPrint during a test.
List<String> printed() {
  final lines = <String>[];
  final before = debugPrint;
  debugPrint = (message, {wrapWidth}) => lines.add(message ?? '');
  addTearDown(() => debugPrint = before);
  return lines;
}

class _Bundle extends CachingAssetBundle {
  _Bundle(this.assets);

  final Map<String, Uint8List> assets;
  int loads = 0;

  @override
  Future<ByteData> load(String key) async {
    loads++;
    final bytes = assets[key];
    if (bytes == null) throw FlutterError('No asset $key');
    return ByteData.sublistView(bytes);
  }
}

void main() {
  group('tile ids', () {
    test('follow the Hilbert curves of the spec', () {
      expect(pmtilesTileId(0, 0, 0), 0);
      expect(pmtilesTileId(1, 0, 0), 1);
      expect(pmtilesTileId(1, 0, 1), 2);
      expect(pmtilesTileId(1, 1, 1), 3);
      expect(pmtilesTileId(1, 1, 0), 4);
      expect(pmtilesTileId(2, 0, 0), 5);
      expect(pmtilesTileId(12, 3423, 1763), 19078479);
    });

    test('count every tile of the levels above, up to zoom 26', () {
      final random = math.Random(7);
      var first = 0;
      for (var z = 0; z <= 26; z++) {
        final n = 1 << z;
        expect(pmtilesTileId(z, 0, 0), first, reason: 'zoom $z starts');
        for (var i = 0; i < 20; i++) {
          final x = random.nextInt(n), y = random.nextInt(n);
          final id = pmtilesTileId(z, x, y);
          expect(id, inInclusiveRange(first, first + n * n - 1));
          expect(hilbertTile(n, id - first), (x, y), reason: '$z/$x/$y');
        }
        first += n * n;
      }
      expect(() => pmtilesTileId(27, 0, 0), throwsArgumentError);
    });
  });

  group('the parts of an archive', () {
    test('the header is read field by field', () {
      final file = writeArchive(
        world,
        bounds: const [-10.5, -20.25, 30.125, 40.0625],
        center: (2, 5.5, 6.25),
      );
      final header = PMTilesHeader.parse(Uint8List.sublistView(file, 0, 127));
      expect(header.rootDirectoryOffset, 127);
      expect(header.rootDirectoryLength, greaterThan(0));
      expect(
        header.metadataOffset,
        header.rootDirectoryOffset + header.rootDirectoryLength,
      );
      expect(header.leafDirectoriesLength, 0);
      expect(
        header.tileDataOffset + header.tileDataLength,
        file.length,
        reason: 'the tile data ends the file',
      );
      expect(header.addressedTiles, world.length);
      expect(header.clustered, isTrue);
      expect(header.internalCompression, PMTilesCompression.gzip);
      expect(header.tileCompression, PMTilesCompression.gzip);
      expect(header.tileType, PMTilesTileType.mvt);
      expect((header.minZoom, header.maxZoom), (0, 3));
      expect(header.bounds.west, -10.5);
      expect(header.bounds.south, -20.25);
      expect(header.bounds.east, 30.125);
      expect(header.bounds.north, 40.0625);
      expect(header.center, const LatLng(6.25, 5.5));
      expect(header.centerZoom, 2);

      // Offsets past 4 GiB.
      final far = Uint8List.fromList(file.sublist(0, 127));
      ByteData.sublistView(far).setUint64(56, (5 << 32) + 3, Endian.little);
      expect(PMTilesHeader.parse(far).tileDataOffset, (5 << 32) + 3);
    });

    test('what is not an archive of version 3 is refused', () {
      final file = writeArchive(world);
      expect(
        () => PMTilesHeader.parse(Uint8List.fromList(utf8.encode('<html>'))),
        throwsA(
          isA<PMTilesException>().having(
            (e) => e.isUnsupported,
            'unsupported',
            isFalse,
          ),
        ),
      );
      final second = writeArchive(world, version: 2);
      expect(
        () => PMTilesHeader.parse(second),
        throwsA(
          isA<PMTilesException>()
              .having((e) => e.isUnsupported, 'unsupported', isTrue)
              .having((e) => e.message, 'message', contains('version 2')),
        ),
      );
      expect(PMTilesHeader.parse(file).tileType, PMTilesTileType.mvt);
    });

    test('directories: deltas, run lengths, contiguous offsets, large '
        'numbers', () {
      final far = (5 << 32) + 7;
      final deep = pmtilesTileId(20, 1000, 2000);
      final directory = PMTilesDirectory.decode(
        encodeDirectory([
          [1, 0, 10, 1],
          [2, 10, 20, 1], // right after the one before: written as 0
          [5, 0, 10, 3], // the same bytes as tile 1
          [deep, far, 300, 1],
          [deep + 1, far + 300, 5, 0], // a leaf directory
        ]),
      );
      expect(directory.tileIds, [1, 2, 5, deep, deep + 1]);
      expect(directory.runLengths, [1, 1, 3, 1, 0]);
      expect(directory.lengths, [10, 20, 10, 300, 5]);
      expect(directory.offsets, [0, 10, 0, far, far + 300]);

      expect(directory.find(0), -1);
      expect(directory.find(1), 0);
      expect(directory.find(2), 1);
      expect(directory.find(3), -1, reason: 'after the run of tile 2');
      expect(directory.find(5), 2);
      expect(directory.find(7), 2, reason: 'in the run of tile 5');
      expect(directory.find(8), -1);
      expect(directory.find(deep), 3);
      // A leaf directory holds everything after its first tile.
      expect(directory.find(deep + 1), 4);
      expect(directory.find(deep + 99999), 4);
    });

    test('a directory that ends early is an error', () {
      final bytes = encodeDirectory([
        [1, 0, 10, 1],
        [2, 10, 20, 1],
      ]);
      expect(
        () => PMTilesDirectory.decode(Uint8List.sublistView(bytes, 0, 4)),
        throwsA(isA<PMTilesException>()),
      );
    });
  });

  group('reading tiles', () {
    test('from bytes in memory: tiles, runs, and tiles not there', () async {
      final reader = await PMTilesReader.open(
        PMTilesArchive.bytes(writeArchive(world)),
      );
      expect(reader.header.tileType, PMTilesTileType.mvt);
      expect(reader.metadata['attribution'], contains('OpenStreetMap'));
      for (final MapEntry(:key, :value) in world.entries) {
        expect(await reader.tile(key), value, reason: '$key');
      }
      // Past the deepest level, and past what tile ids can count.
      expect(await reader.tile(const TileId(4, 0, 0)), isNull);
      expect(await reader.tile(const TileId(30, 0, 0)), isNull);
    });

    test('a tile that is not in the archive is null', () async {
      final some = {
        const TileId(2, 1, 1): utf8.encode('a'),
        const TileId(2, 3, 3): utf8.encode('b'),
      };
      final reader = await PMTilesReader.open(
        PMTilesArchive.bytes(writeArchive(some)),
      );
      expect(await reader.tile(const TileId(2, 1, 1)), utf8.encode('a'));
      expect(await reader.tile(const TileId(2, 0, 0)), isNull);
      expect(await reader.tile(const TileId(2, 2, 2)), isNull);
      expect(await reader.tile(const TileId(2, 3, 3)), utf8.encode('b'));
    });

    test('with leaf directories one, two and three levels deep', () async {
      for (final leafSize in [16, 6, 3]) {
        final reader = await PMTilesReader.open(
          PMTilesArchive.bytes(writeArchive(world, leafSize: leafSize)),
        );
        expect(reader.header.leafDirectoriesLength, greaterThan(0));
        for (final MapEntry(:key, :value) in world.entries) {
          expect(await reader.tile(key), value, reason: '$key, $leafSize');
        }
      }
    });

    test('without compression, and gzip found by its first bytes when the '
        'archive does not say', () async {
      for (final file in [
        writeArchive(world, internalCompression: 1, tileCompression: 1),
        writeArchive(world, declaredTileCompression: 0),
      ]) {
        final reader = await PMTilesReader.open(PMTilesArchive.bytes(file));
        expect(
          await reader.tile(const TileId(1, 1, 0)),
          world[TileId(1, 1, 0)],
        );
        expect(await reader.tile(const TileId(3, 1, 1)), utf8.encode('sea'));
      }
    });

    test('from a file', () async {
      final folder = Directory.systemTemp.createTempSync('pmtiles');
      addTearDown(() => folder.deleteSync(recursive: true));
      final file = File('${folder.path}/world.pmtiles')
        ..writeAsBytesSync(writeArchive(world, leafSize: 6));
      final reader = await PMTilesReader.open(PMTilesArchive.file(file.path));
      // Reads of one file at the same time.
      final tiles = await Future.wait([
        for (final tile in world.keys) reader.tile(tile),
      ]);
      expect(tiles, world.values.toList());
      await reader.close();

      // A tile that is said to be larger than the file.
      final broken = File('${folder.path}/broken.pmtiles')
        ..writeAsBytesSync(
          archiveOfRoot([
            [0, 0, 1 << 40, 1],
          ]),
        );
      final other = await PMTilesReader.open(PMTilesArchive.file(broken.path));
      await expectLater(
        other.tile(const TileId(0, 0, 0)),
        throwsA(isA<PMTilesException>()),
      );
      await other.close();
    });

    test('from an asset, read once', () async {
      final bundle = _Bundle({'maps/world.pmtiles': writeArchive(world)});
      final reader = await PMTilesReader.open(
        PMTilesArchive.asset('maps/world.pmtiles', bundle: bundle),
      );
      expect(await reader.tile(const TileId(2, 3, 1)), world[TileId(2, 3, 1)]);
      expect(await reader.tile(const TileId(0, 0, 0)), world[TileId(0, 0, 0)]);
      expect(bundle.loads, 1);
    });
  });

  group('reading over HTTP', () {
    test('the header, root directory and metadata come with one request, '
        'then single ranges', () async {
      final server = RangeServer(writeArchive(world, leafSize: 16));
      final reader = await openPMTiles(
        const PMTilesArchive.url('$url?key=SECRET', headers: {'x-a': '1'}),
        client: server.client,
        headers: {'x-b': '2'},
      );
      expect(server.ranges, ['bytes=0-16383']);
      expect(await reader.tile(const TileId(2, 1, 2)), world[TileId(2, 1, 2)]);
      expect(server.ranges.skip(1), [
        // The leaf directory, then the tile.
        matches(RegExp(r'^bytes=\d+-\d+$')),
        matches(RegExp(r'^bytes=\d+-\d+$')),
      ]);
      for (final request in server.requests) {
        expect(request.url.queryParameters['key'], 'SECRET');
        expect(request.headers['x-a'], '1');
        expect(request.headers['x-b'], '2');
        // A part of a file compressed on the way cannot be unpacked alone:
        // some servers (GitHub Pages) send such parts unless asked not to.
        expect(request.headers['accept-encoding'], 'identity');
      }
    });

    test('metadata after the first 16 KiB is asked for on its own', () async {
      final file = writeArchive(
        world,
        internalCompression: 1,
        metadata: {'description': 'x' * 20000},
      );
      final server = RangeServer(file);
      final reader = await openPMTiles(
        const PMTilesArchive.url(url),
        client: server.client,
      );
      final header = reader.header;
      expect(server.ranges, [
        'bytes=0-16383',
        'bytes=${header.metadataOffset}-'
            '${header.metadataOffset + header.metadataLength - 1}',
      ]);
      expect(reader.metadata['description'], hasLength(20000));
    });

    test(
      'a directory or tile wanted twice at once is asked for once',
      () async {
        final server = RangeServer(writeArchive(world, leafSize: 16));
        final reader = await openPMTiles(
          const PMTilesArchive.url(url),
          client: server.client,
        );
        final opened = server.requests.length;
        // Two tiles of one run: one leaf directory, one range of bytes.
        final tiles = await Future.wait([
          reader.tile(const TileId(3, 0, 0)),
          reader.tile(const TileId(3, 0, 1)),
          reader.tile(const TileId(3, 0, 0)),
        ]);
        expect(tiles, everyElement(utf8.encode('sea')));
        expect(server.requests.length - opened, 2);
        // The directory is kept; the tile is asked for again.
        expect(await reader.tile(const TileId(3, 0, 1)), utf8.encode('sea'));
        expect(server.requests.length - opened, 3);
        expect(server.ranges.last, server.ranges[opened + 1]);
      },
    );

    test('keeps a limited number of leaf directories', () async {
      // Four leaf directories.
      final file = writeArchive(world, leafSize: 16);
      Future<int> requestsFor(int maxDirectories) async {
        final server = RangeServer(file);
        final reader = await openPMTiles(
          const PMTilesArchive.url(url),
          client: server.client,
          maxDirectories: maxDirectories,
        );
        // In the first, second and last leaf, and the first one again.
        for (final tile in const [
          TileId(0, 0, 0),
          TileId(3, 0, 0),
          TileId(3, 7, 0),
          TileId(0, 0, 0),
        ]) {
          await reader.tile(tile);
        }
        return server.requests.length;
      }

      final all = await requestsFor(64);
      expect(await requestsFor(2), all + 1);
    });

    test('a server that ignores ranges sends the whole archive once', () async {
      final server = RangeServer(writeArchive(world, leafSize: 6))
        ..ignoresRanges = true;
      final reader = await openPMTiles(
        const PMTilesArchive.url(url),
        client: server.client,
      );
      for (final MapEntry(:key, :value) in world.entries) {
        expect(await reader.tile(key), value);
      }
      expect(server.requests, hasLength(1));
    });

    test('an archive replaced while it is read is read again', () async {
      final before = {
        for (final MapEntry(:key, :value) in world.entries)
          key: [...value, ...utf8.encode(' before')],
      };
      final server = RangeServer(
        writeArchive(before, leafSize: 3),
        etag: '"before"',
      );
      final reader = await openPMTiles(
        const PMTilesArchive.url(url),
        client: server.client,
      );
      expect(await reader.tile(const TileId(1, 0, 0)), before[TileId(1, 0, 0)]);
      server
        ..file = writeArchive(world, leafSize: 4)
        ..etag = '"after"';
      // The directories in memory belong to the old file; the answer says
      // so, and the new file is read from its start.
      expect(await reader.tile(const TileId(3, 7, 7)), world[TileId(3, 7, 7)]);
      expect(await reader.tile(const TileId(1, 0, 0)), world[TileId(1, 0, 0)]);
      expect(server.ranges.where((r) => r == 'bytes=0-16383'), hasLength(2));
      // Weak tags (of compressed answers) say nothing.
      server.etag = 'W/"other"';
      expect(await reader.tile(const TileId(2, 0, 0)), world[TileId(2, 0, 0)]);
    });

    test('errors say what failed, without the query', () async {
      final server = RangeServer(Uint8List(0))..status = 403;
      await expectLater(
        openPMTiles(
          const PMTilesArchive.url('$url?key=SECRET'),
          client: server.client,
        ),
        throwsA(
          predicate(
            (Object e) =>
                '$e'.contains('HTTP 403') &&
                '$e'.contains(url) &&
                !'$e'.contains('SECRET'),
          ),
        ),
      );
      expect(
        '${const PMTilesArchive.url('$url?key=SECRET')}',
        isNot(contains('SECRET')),
      );
    });

    test('tiles outside the bounds of the archive are not looked up', () async {
      final server = RangeServer(
        writeArchive(world, leafSize: 3, bounds: const [0, 0, 45, 40]),
      );
      final reader = await openPMTiles(
        const PMTilesArchive.url(url),
        client: server.client,
      );
      final opened = server.requests.length;
      expect(await reader.tile(const TileId(3, 0, 7)), isNull);
      expect(await reader.tile(const TileId(3, 7, 0)), isNull);
      expect(server.requests.length, opened);
      // The tile that holds the bounds is there.
      expect(await reader.tile(const TileId(3, 4, 3)), world[TileId(3, 4, 3)]);
    });
  });

  group('what cannot be read', () {
    test('directories compressed with brotli: a clear error', () async {
      await expectLater(
        PMTilesReader.open(
          PMTilesArchive.bytes(writeArchive(world, internalCompression: 3)),
        ),
        throwsA(
          isA<PMTilesException>()
              .having((e) => e.isUnsupported, 'unsupported', isTrue)
              .having((e) => e.message, 'message', contains('brotli')),
        ),
      );
    });

    test(
      'tiles compressed with zstd: said once, the layer stays empty',
      () async {
        final lines = printed();
        final file = writeArchive(world, tileCompression: 4);
        final reader = await PMTilesReader.open(PMTilesArchive.bytes(file));
        await expectLater(
          reader.tile(const TileId(0, 0, 0)),
          throwsA(isA<PMTilesException>()),
        );

        final server = RangeServer(file);
        const source = VectorTileSource.pmtiles(
          PMTilesArchive.url('https://tiles.example.com/zstd.pmtiles'),
        );
        for (var i = 0; i < 3; i++) {
          final fetcher = TileFetcher(client: server.client);
          final resolved = await fetcher.resolve(source);
          expect(resolved.maxZoom, 3);
          expect(await fetcher.fetch(resolved, const TileId(1, 0, 0)), isNull);
        }
        expect(lines, hasLength(1));
        expect(lines.single, contains('zstd'));
        expect(lines.single, contains('zstd.pmtiles'));
      },
    );

    test('numbers of 2^53 and more in the header are refused', () {
      final file = writeArchive(world);
      for (final (at, high) in [
        (8, 0x80000000), // past what an int holds
        (16, 0xFFFFFFFF),
        (56, 0x00200000), // 2^53: past what the web counts exactly
      ]) {
        final header = Uint8List.fromList(file.sublist(0, 127));
        ByteData.sublistView(header).setUint32(at + 4, high, Endian.little);
        expect(
          () => PMTilesHeader.parse(header),
          throwsA(isA<PMTilesException>()),
          reason: 'byte $at',
        );
      }
      final header = Uint8List.fromList(file.sublist(0, 127));
      ByteData.sublistView(header).setUint32(60, 0x001FFFFF, Endian.little);
      expect(PMTilesHeader.parse(header).tileDataOffset, greaterThan(1 << 52));
    });

    test('a broken archive is a PMTilesException, also when it points '
        'past its end', () async {
      final file = writeArchive(world, leafSize: 4);
      final far = Uint8List.fromList(file);
      ByteData.sublistView(far).setUint32(12, 0xFFFFFFFF, Endian.little);
      await expectLater(
        PMTilesReader.open(PMTilesArchive.bytes(far)),
        throwsA(isA<PMTilesException>()),
      );
      // Offsets and lengths in a directory, likewise.
      expect(
        () => PMTilesDirectory.decode(
          encodeDirectory([
            [1, 1 << 60, 10, 1],
          ]),
        ),
        throwsA(isA<PMTilesException>()),
      );
      expect(
        () => PMTilesDirectory.decode(
          encodeDirectory([
            [1, 0, 1 << 53, 1],
          ]),
        ),
        throwsA(isA<PMTilesException>()),
      );
    });

    test('archives with broken bytes throw a PMTilesException or '
        'nothing', () async {
      final random = math.Random(11);
      final files = [
        writeArchive(
          world,
          internalCompression: 1,
          tileCompression: 1,
          leafSize: 4,
        ),
        writeArchive(world, leafSize: 4),
      ];
      for (var round = 0; round < 1000; round++) {
        final bytes = Uint8List.fromList(files[round % 2]);
        for (var k = 0; k <= random.nextInt(3); k++) {
          bytes[8 + random.nextInt(bytes.length - 8)] = random.nextInt(256);
        }
        try {
          final reader = await PMTilesReader.open(PMTilesArchive.bytes(bytes));
          for (final tile in world.keys) {
            await reader.tile(tile);
          }
        } on PMTilesException {
          // What the reader may throw.
        }
      }
    });

    test('a directory or metadata of more than 16 MiB is not read', () async {
      final server = RangeServer(
        archiveOfRoot([
          [0, 0, 10, 0],
        ], metadata: 64 << 20),
      );
      await expectLater(
        openPMTiles(const PMTilesArchive.url(url), client: server.client),
        throwsA(
          isA<PMTilesException>().having(
            (e) => e.message,
            'message',
            contains('metadata'),
          ),
        ),
      );
      expect(server.ranges, ['bytes=0-16383']);

      server.file = archiveOfRoot([
        [0, 0, 64 << 20, 0],
      ]);
      final reader = await openPMTiles(
        const PMTilesArchive.url(url),
        client: server.client,
      );
      await expectLater(
        reader.tile(const TileId(1, 0, 0)),
        throwsA(
          isA<PMTilesException>().having(
            (e) => e.message,
            'message',
            contains('director'),
          ),
        ),
      );
      expect(server.ranges, ['bytes=0-16383', 'bytes=0-16383']);
    });

    test('an archive that changes with every request is an error that '
        'says so', () async {
      final server = RangeServer(
        writeArchive(world, leafSize: 4),
        etag: '"first"',
      );
      final reader = await openPMTiles(
        const PMTilesArchive.url(url),
        client: server.client,
      );
      server.etagOfEachAnswer = true;
      await expectLater(
        reader.tile(const TileId(3, 7, 7)),
        throwsA(
          isA<PMTilesException>().having(
            (e) => e.message,
            'message',
            allOf(contains('changed'), contains(url)),
          ),
        ),
      );
    });

    test('an archive of the wrong kind for its source', () async {
      final lines = printed();
      final images = writeArchive(world, tileType: 2);
      final vectors = writeArchive(world);
      final fetcher = TileFetcher(
        client: MockClient((_) async => fail('no request expected')),
      );
      final asVectors = await fetcher.resolve(
        VectorTileSource.pmtiles(PMTilesArchive.bytes(images)),
      );
      expect(await fetcher.fetch(asVectors, const TileId(0, 0, 0)), isNull);
      final asImages = await fetcher.resolve(
        RasterTileSource.pmtiles(PMTilesArchive.bytes(vectors)),
      );
      expect(await fetcher.fetch(asImages, const TileId(0, 0, 0)), isNull);
      expect(lines, [
        allOf(contains('png'), contains('RasterTileSource.pmtiles')),
        allOf(contains('vector'), contains('VectorTileSource.pmtiles')),
      ]);
      // An image archive is right for images.
      final right = await fetcher.resolve(
        RasterTileSource.pmtiles(PMTilesArchive.bytes(images)),
      );
      expect(
        await fetcher.fetch(right, const TileId(1, 0, 1)),
        world[TileId(1, 0, 1)],
      );
    });
  });

  group('sources', () {
    test('take zooms and credit from the archive', () async {
      final server = RangeServer(
        writeArchive(world, minZoom: 0, maxZoom: 3, leafSize: 6),
      );
      final fetcher = TileFetcher(client: server.client);
      const archive = PMTilesArchive.url('$url?key=SECRET');
      final source = await fetcher.resolve(
        const VectorTileSource.pmtiles(archive, headers: {'x-source': '1'}),
      );
      expect((source.minZoom, source.maxZoom), (0, 3));
      expect(source.attribution, '© OpenStreetMap contributors');
      expect(
        await fetcher.fetch(source, const TileId(2, 3, 0)),
        world[TileId(2, 3, 0)],
      );
      for (final request in server.requests) {
        expect(request.headers['x-source'], '1');
        expect(request.headers['user-agent'], TileFetcher.defaultUserAgent);
      }
      // A credit of the app's own comes first; the archive is opened once.
      final opened = server.requests.length;
      final own = await fetcher.resolve(
        const VectorTileSource.pmtiles(archive, attribution: '© Mine'),
      );
      expect(own.attribution, '© Mine');
      expect(server.requests.length, opened);
    });

    test('image tiles of an archive', () async {
      final fetcher = TileFetcher(
        client: MockClient((_) async => fail('no request expected')),
      );
      final source = await fetcher.resolve(
        RasterTileSource.pmtiles(
          PMTilesArchive.bytes(
            writeArchive(world, tileType: 4, metadata: const {}),
          ),
          tileSize: 512,
        ),
      );
      expect(source.attribution, isNull);
      expect(
        await fetcher.fetch(source, const TileId(3, 5, 2)),
        world[TileId(3, 5, 2)],
      );
    });

    test('are equal when their archives are', () {
      final bytes = Uint8List(4);
      const a = PMTilesArchive.url(url);
      expect(a, const PMTilesArchive.url(url));
      expect(a.hashCode, const PMTilesArchive.url(url).hashCode);
      expect(a, isNot(const PMTilesArchive.url('$url?v=2')));
      expect(
        const PMTilesArchive.url(url, headers: {'x': '1'}),
        const PMTilesArchive.url(url, headers: {'x': '1'}),
      );
      expect(a, isNot(const PMTilesArchive.url(url, headers: {'x': '1'})));
      expect(PMTilesArchive.bytes(bytes), PMTilesArchive.bytes(bytes));
      expect(
        PMTilesArchive.bytes(bytes),
        isNot(PMTilesArchive.bytes(Uint8List(4))),
      );
      expect(
        const PMTilesArchive.file('/maps/a.pmtiles'),
        const PMTilesArchive.file('/maps/a.pmtiles'),
      );
      expect(
        const PMTilesArchive.asset('a.pmtiles'),
        isNot(const PMTilesArchive.file('a.pmtiles')),
      );
      expect(
        const VectorTileSource.pmtiles(a),
        const VectorTileSource.pmtiles(PMTilesArchive.url(url)),
      );
      expect(
        const VectorTileSource.pmtiles(a).hashCode,
        const VectorTileSource.pmtiles(PMTilesArchive.url(url)).hashCode,
      );
      expect(
        const VectorTileSource.pmtiles(a),
        isNot(const VectorTileSource.pmtiles(PMTilesArchive.url('$url?v=2'))),
      );
      expect(
        const RasterTileSource.pmtiles(a),
        isNot(const RasterTileSource.pmtiles(a, tileSize: 512)),
      );
      expect(const RasterTileSource.pmtiles(a).copyWith(maxZoom: 3).archive, a);
    });

    test('style documents name archives with pmtiles://', () {
      final style = MapStyleJson.parse({
        'version': 8,
        'sources': {
          'base': {
            'type': 'vector',
            'url': 'pmtiles://https://example.com/base.pmtiles',
            'attribution': 'Base',
          },
        },
        'layers': [
          {
            'id': 'water',
            'type': 'fill',
            'source': 'base',
            'source-layer': 'water',
          },
        ],
      });
      expect(
        style.source,
        const VectorTileSource.pmtiles(
          PMTilesArchive.url('https://example.com/base.pmtiles'),
          attribution: 'Base',
        ),
      );
      final warnings = <String>[];
      final document = MapStyleJson.parseDocument(
        {
          'version': 8,
          'sources': {
            'photo': {
              'type': 'raster',
              'url': 'pmtiles://photo.pmtiles',
              'tileSize': 256,
            },
            'dem': {'type': 'raster-dem', 'url': 'pmtiles://dem.pmtiles'},
          },
          'layers': [
            {'id': 'photo', 'type': 'raster', 'source': 'photo'},
            {'id': 'relief', 'type': 'hillshade', 'source': 'dem'},
          ],
        },
        baseUri: Uri.parse('https://example.com/styles/style.json'),
        onWarning: warnings.add,
      );
      expect(
        (document.layers.single as RasterTileLayer).source,
        const RasterTileSource.pmtiles(
          PMTilesArchive.url('https://example.com/styles/photo.pmtiles'),
        ),
      );
      expect(warnings.single, contains('PMTiles'));
    });
  });

  group('the cache and offline regions', () {
    test('the map cache keeps the parts, so the archive is there '
        'offline', () async {
      final server = RangeServer(writeArchive(world, leafSize: 6));
      final cache = MapCache(httpClient: server.client);
      final first = await openPMTiles(
        const PMTilesArchive.url(url),
        client: cache.client,
      );
      expect(await first.tile(const TileId(3, 6, 6)), world[TileId(3, 6, 6)]);
      expect(await first.tile(const TileId(1, 1, 0)), world[TileId(1, 1, 0)]);

      cache.policy = MapCachePolicy.cacheOnly;
      final online = server.requests.length;
      final second = await openPMTiles(
        const PMTilesArchive.url(url),
        client: cache.client,
      );
      expect(await second.tile(const TileId(3, 6, 6)), world[TileId(3, 6, 6)]);
      expect(await second.tile(const TileId(1, 1, 0)), world[TileId(1, 1, 0)]);
      expect(server.requests.length, online);
      // What was never read is not there.
      await expectLater(
        second.tile(const TileId(2, 0, 3)),
        throwsA(isA<TileFetchException>()),
      );
    });

    test('a region download fetches the parts the region needs', () async {
      final server = RangeServer(writeArchive(world, leafSize: 3));
      final cache = MapCache(httpClient: server.client);
      const source = VectorTileSource.pmtiles(PMTilesArchive.url(url));
      // About Cairo; tiles of zoom 0 to 3.
      const region = MapRegion(
        bounds: LatLngBounds(
          southwest: LatLng(29.9, 31.1),
          northeast: LatLng(30.2, 31.4),
        ),
        maxZoom: 4,
      );
      final download = cache.download(
        'cairo',
        region,
        layers: const [
          VectorTileLayer(
            style: MapStyle(source: source, layers: []),
          ),
        ],
      );
      final result = await download.done;
      expect(download.errors, isEmpty);
      expect(result.failed, 0);
      // The archive, then one tile per zoom level.
      expect(result.total, 1 + 4);
      expect(result.bytes, greaterThan(0));
      expect((await cache.regions()).single.name, 'cairo');

      cache.policy = MapCachePolicy.cacheOnly;
      final online = server.requests.length;
      final fetcher = TileFetcher(client: cache.client);
      final resolved = await fetcher.resolve(source);
      for (var z = 0; z <= 3; z++) {
        for (final tile in region.tiles(z)) {
          expect(await fetcher.fetch(resolved, tile), world[tile]);
        }
      }
      expect(server.requests.length, online);
      await expectLater(
        fetcher.fetch(resolved, const TileId(3, 0, 7)),
        throwsA(isA<TileFetchException>()),
      );
    });

    test('an archive on the device needs no download', () async {
      final cache = MapCache(
        httpClient: MockClient((_) async => fail('no request expected')),
      );
      final result = await cache
          .download(
            'here',
            const MapRegion(
              bounds: LatLngBounds(
                southwest: LatLng(0, 0),
                northeast: LatLng(1, 1),
              ),
              maxZoom: 4,
            ),
            sources: [
              RasterTileSource.pmtiles(PMTilesArchive.bytes(Uint8List(0))),
              const VectorTileSource.pmtiles(PMTilesArchive.file('/a.pmtiles')),
            ],
          )
          .done;
      expect((result.total, result.failed), (0, 0));
    });
  });

  group('addresses with secrets and archives that change', () {
    test('a connection that fails does not show the signature', () async {
      const secret =
          'https://me:pw@example.com/a.pmtiles?X-Amz-Signature=SECRET';
      final client = MockClient(
        (request) async => throw http.ClientException(
          'cannot reach ${request.url}',
          request.url,
        ),
      );
      Object? error;
      try {
        await PMTilesReader.open(
          const PMTilesArchive.url(secret),
          client: client,
        );
      } catch (e) {
        error = e;
      }
      expect(error, isA<TileFetchException>());
      expect('$error', contains('example.com/a.pmtiles'));
      expect('$error', isNot(contains('SECRET')));
      expect('$error', isNot(contains('pw')));
    });

    test('a read of the old version is not taken for the new one', () async {
      // Two versions whose first tiles differ in length: the same places
      // hold other bytes.
      Uint8List version(List<String> names) => writeArchive(
        {
          for (var i = 0; i < 4; i++)
            TileId(1, i % 2, i ~/ 2): utf8.encode(names[i]),
        },
        internalCompression: 1,
        tileCompression: 1,
        metadata: {'long': 'x' * 20000},
      );
      final before = version(['aaaa', 'bbbb', 'cccc', 'dddd']);
      final after = version(['eeeeee', 'cccc', 'bbbb', 'aaaa']);
      final server = RangeServer(before, etag: '"1"');
      // The rest of the new version, its metadata, is on its way for a while.
      Completer<void>? hold;
      final client = MockClient((request) async {
        final answer = await server.client.get(
          request.url,
          headers: request.headers,
        );
        final [from, to] = [
          for (final n in request.headers['range']!.substring(6).split('-'))
            int.parse(n),
        ];
        if (from > 0 && to - from > 1000) await hold?.future;
        return answer;
      });
      final reader = await PMTilesReader.open(
        const PMTilesArchive.url(url),
        client: client,
      );
      server
        ..file = after
        ..etag = '"2"';
      hold = Completer();
      final first = reader.tile(const TileId(1, 0, 0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final second = reader.tile(const TileId(1, 1, 0));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      hold.complete();
      expect(utf8.decode((await first)!), 'eeeeee');
      expect(utf8.decode((await second)!), 'cccc');
    });

    test('a region much larger than the archive is done quickly, and can '
        'be stopped', () async {
      MapDownload download(List<double> bounds) {
        final archive = writeArchive(
          {
            for (var i = 0; i < 2; i++)
              TileId(13, 4096 + i, 4095): utf8.encode('tile $i'),
          },
          bounds: bounds,
          minZoom: 13,
          maxZoom: 13,
        );
        return MapCache(
          store: MemoryCacheStore(),
          httpClient: RangeServer(archive).client,
        ).download(
          'r',
          const MapRegion(
            bounds: LatLngBounds(
              southwest: LatLng(-85, -180),
              northeast: LatLng(85, 179.9),
            ),
            minZoom: 13,
            maxZoom: 13,
          ),
          sources: const [VectorTileSource.pmtiles(PMTilesArchive.url(url))],
        );
      }

      // Two tiles of 67 million.
      final watch = Stopwatch()..start();
      final done = await download([0.001, 0.001, 0.08, 0.04]).done;
      expect(done.failed, 0);
      expect(done.total, 3);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));

      // A strip around the world: the download lets go of the thread.
      final strip = download([-179, 0.001, 179, 0.04]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      strip.cancel();
      expect(
        (await strip.done.timeout(const Duration(seconds: 2))).isCancelled,
        isTrue,
      );
    });
  });
}
