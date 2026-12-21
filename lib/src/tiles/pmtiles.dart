import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../geo/lat_lng.dart';
import '../geo/tile_id.dart';
import 'gunzip.dart';
import 'pmtiles_file.dart';
import 'tile_fetcher.dart';
import 'url_privacy.dart';

// PMTiles version 3, read as its specification describes it:
// https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md
//
// Numbers in an archive are up to 64 bits wide. On the web an int is a
// double, exact up to 2^53, and its bit operations work on 32 bits; so
// large numbers are put together with + and *, never with << or |.
// Offsets, lengths and counts of 2^53 and more belong to no real archive
// and are refused: on native platforms they would also overflow.

/// 2^53: offsets, lengths and counts of an archive are less.
const _tooLarge = 0x20000000000000;

/// The most bytes a directory or the metadata of an archive may take: a
/// broken length must not pull a huge range into memory.
const _maxSection = 16 << 20;

/// What the tiles of a PMTiles archive are.
enum PMTilesTileType {
  /// Not said by the archive, or a kind of its own.
  unknown,

  /// Mapbox Vector Tiles: for `VectorTileSource.pmtiles`.
  mvt,

  /// PNG images: for `RasterTileSource.pmtiles`.
  png,

  /// JPEG images.
  jpeg,

  /// WebP images.
  webp,

  /// AVIF images. Whether they can be shown depends on the platform.
  avif,

  /// MapLibre Vector Tiles (MLT), which this package does not read.
  mlt;

  /// Whether the tiles are pictures.
  bool get isImage =>
      this == png || this == jpeg || this == webp || this == avif;
}

/// How the parts of a PMTiles archive are compressed.
enum PMTilesCompression {
  /// Not said by the archive. Gzip is recognized by its first bytes.
  unknown,

  /// Not compressed.
  none,

  /// Gzip.
  gzip,

  /// Brotli, which this package does not read.
  brotli,

  /// Zstandard, which this package does not read.
  zstd;

  bool get _isSupported => this != brotli && this != zstd;
}

/// A PMTiles archive that cannot be read.
class PMTilesException implements Exception {
  /// Creates an exception with [message].
  const PMTilesException(this.message, {this.isUnsupported = false});

  /// What is wrong.
  final String message;

  /// Whether the archive is valid but uses what this package does not read
  /// (brotli or zstd compression, an older version): trying again does not
  /// help.
  final bool isUnsupported;

  @override
  String toString() => 'PMTilesException: $message';
}

/// The fixed part at the start of a PMTiles archive: where its sections
/// are, and what its tiles are.
@immutable
class PMTilesHeader {
  /// Creates a header.
  const PMTilesHeader({
    required this.rootDirectoryOffset,
    required this.rootDirectoryLength,
    required this.metadataOffset,
    required this.metadataLength,
    required this.leafDirectoriesOffset,
    required this.leafDirectoriesLength,
    required this.tileDataOffset,
    required this.tileDataLength,
    required this.addressedTiles,
    required this.tileEntries,
    required this.tileContents,
    required this.clustered,
    required this.internalCompression,
    required this.tileCompression,
    required this.tileType,
    required this.minZoom,
    required this.maxZoom,
    required this.bounds,
    required this.centerZoom,
    required this.center,
  });

  /// The length of a header in bytes.
  static const int length = 127;

  /// Reads the header at the start of [bytes], the first 127 bytes of an
  /// archive. Throws a [PMTilesException] when they are not the start of a
  /// PMTiles archive of version 3, or are broken: an offset, a length or a
  /// count of 2^53 or more.
  factory PMTilesHeader.parse(Uint8List bytes) {
    // Versions 1 and 2 start with "PM" and a 16-bit version.
    if (bytes.length >= 4 && !_hasMagic(bytes) && _startsWith(bytes, 'PM')) {
      final old = bytes[2] + bytes[3] * 256;
      if (old == 1 || old == 2) throw _versionError(old);
    }
    if (bytes.length < length || !_hasMagic(bytes)) {
      throw const PMTilesException('Not a PMTiles archive.');
    }
    if (bytes[7] != 3) throw _versionError(bytes[7]);
    final data = ByteData.sublistView(bytes, 0, length);
    int u64(int at) {
      final high = data.getUint32(at + 4, Endian.little);
      if (high >= _tooLarge ~/ 0x100000000) {
        throw const PMTilesException('The header of the archive is broken.');
      }
      return data.getUint32(at, Endian.little) + high * 0x100000000;
    }

    double degrees(int at) => data.getInt32(at, Endian.little) / 1e7;
    T pick<T>(List<T> values, int at, T fallback) {
      final index = bytes[at];
      return index < values.length ? values[index] : fallback;
    }

    return PMTilesHeader(
      rootDirectoryOffset: u64(8),
      rootDirectoryLength: u64(16),
      metadataOffset: u64(24),
      metadataLength: u64(32),
      leafDirectoriesOffset: u64(40),
      leafDirectoriesLength: u64(48),
      tileDataOffset: u64(56),
      tileDataLength: u64(64),
      addressedTiles: u64(72),
      tileEntries: u64(80),
      tileContents: u64(88),
      clustered: bytes[96] == 1,
      internalCompression: pick(
        PMTilesCompression.values,
        97,
        PMTilesCompression.unknown,
      ),
      tileCompression: pick(
        PMTilesCompression.values,
        98,
        PMTilesCompression.unknown,
      ),
      tileType: pick(PMTilesTileType.values, 99, PMTilesTileType.unknown),
      minZoom: bytes[100],
      maxZoom: bytes[101],
      bounds: LatLngBounds(
        southwest: LatLng(degrees(106), degrees(102)),
        northeast: LatLng(degrees(114), degrees(110)),
      ),
      centerZoom: bytes[118],
      center: LatLng(degrees(123), degrees(119)),
    );
  }

  static bool _startsWith(Uint8List bytes, String text) {
    if (bytes.length < text.length) return false;
    for (var i = 0; i < text.length; i++) {
      if (bytes[i] != text.codeUnitAt(i)) return false;
    }
    return true;
  }

  static bool _hasMagic(Uint8List bytes) => _startsWith(bytes, 'PMTiles');

  static PMTilesException _versionError(int version) => PMTilesException(
    'The archive is of PMTiles version $version; only version 3 is read. '
    'Convert it with `pmtiles convert`.',
    isUnsupported: true,
  );

  /// Where the root directory starts, in bytes from the start of the
  /// archive.
  final int rootDirectoryOffset;

  /// The size of the root directory in bytes, compressed.
  final int rootDirectoryLength;

  /// Where the JSON metadata starts.
  final int metadataOffset;

  /// The size of the metadata in bytes, compressed.
  final int metadataLength;

  /// Where the leaf directories start.
  final int leafDirectoriesOffset;

  /// The size of all leaf directories together; 0 when there are none.
  final int leafDirectoriesLength;

  /// Where the tiles start.
  final int tileDataOffset;

  /// The size of all tiles together.
  final int tileDataLength;

  /// How many tiles the archive has, counting every tile of a run; 0 when
  /// not known.
  final int addressedTiles;

  /// How many directory entries point to tiles; 0 when not known.
  final int tileEntries;

  /// How many different tiles are stored; 0 when not known.
  final int tileContents;

  /// Whether the tiles are stored in the order of their ids.
  final bool clustered;

  /// How the directories and the metadata are compressed.
  final PMTilesCompression internalCompression;

  /// How the tiles are compressed.
  final PMTilesCompression tileCompression;

  /// What the tiles are.
  final PMTilesTileType tileType;

  /// The lowest zoom level with tiles.
  final int minZoom;

  /// The highest zoom level with tiles.
  final int maxZoom;

  /// The area the tiles cover.
  final LatLngBounds bounds;

  /// The zoom level to show the archive at first.
  final int centerZoom;

  /// The place to show the archive at first.
  final LatLng center;
}

/// The id of a tile in a PMTiles archive: its place on the Hilbert curve
/// of its zoom level, after all tiles of the levels above. Zoom levels go
/// up to 26, where the ids still fit the 53 bits of a number on the web.
int pmtilesTileId(int z, int x, int y) {
  if (z < 0 || z > 26) {
    throw ArgumentError.value(z, 'z', 'must be from 0 to 26');
  }
  final n = 1 << z;
  if (x < 0 || y < 0 || x >= n || y >= n) {
    throw ArgumentError('Tile $z/$x/$y is outside its zoom level');
  }
  var first = 0;
  var levelSize = 1;
  for (var i = 0; i < z; i++) {
    first += levelSize;
    levelSize *= 4;
  }
  var d = 0;
  for (var s = n >> 1; s > 0; s >>= 1) {
    final rx = (x & s) > 0 ? 1 : 0;
    final ry = (y & s) > 0 ? 1 : 0;
    d += s * s * ((3 * rx) ^ ry);
    if (ry == 0) {
      if (rx == 1) {
        x = n - 1 - x;
        y = n - 1 - y;
      }
      final swap = x;
      x = y;
      y = swap;
    }
  }
  return first + d;
}

/// A decoded directory of a PMTiles archive: entries sorted by tile id,
/// each pointing to a tile (or a run of equal tiles) or, with a run length
/// of 0, to a leaf directory.
class PMTilesDirectory {
  PMTilesDirectory._(this.tileIds, this.runLengths, this.lengths, this.offsets);

  /// An empty directory.
  PMTilesDirectory.empty() : this._(const [], const [], const [], const []);

  /// Decodes the uncompressed directory [bytes].
  factory PMTilesDirectory.decode(Uint8List bytes) {
    final reader = _Varints(bytes);
    final count = reader.next();
    // Each entry takes four bytes at least. (count * 4 could overflow.)
    if (count > bytes.length ~/ 4) {
      throw const PMTilesException('A directory of the archive ends early.');
    }
    const broken = PMTilesException('A directory of the archive is broken.');
    final ids = List<int>.filled(count, 0);
    final runs = List<int>.filled(count, 0);
    final lengths = List<int>.filled(count, 0);
    final offsets = List<int>.filled(count, 0);
    var last = 0;
    for (var i = 0; i < count; i++) {
      last += reader.next();
      ids[i] = last;
    }
    for (var i = 0; i < count; i++) {
      runs[i] = reader.next();
    }
    for (var i = 0; i < count; i++) {
      lengths[i] = reader.next();
      if (lengths[i] >= _tooLarge) throw broken;
    }
    for (var i = 0; i < count; i++) {
      final value = reader.next();
      if (value == 0 && i > 0) {
        // Right after the entry before.
        offsets[i] = offsets[i - 1] + lengths[i - 1];
      } else if (value == 0) {
        throw broken;
      } else {
        offsets[i] = value - 1;
      }
      if (offsets[i] >= _tooLarge) throw broken;
    }
    return PMTilesDirectory._(ids, runs, lengths, offsets);
  }

  /// The id of each entry's (first) tile.
  final List<int> tileIds;

  /// How many tiles each entry stands for; 0 for a leaf directory.
  final List<int> runLengths;

  /// The size of each entry's tile or directory in bytes.
  final List<int> lengths;

  /// Where each entry's tile or directory starts, within the tile data or
  /// the leaf directories.
  final List<int> offsets;

  /// The number of entries.
  int get length => tileIds.length;

  /// The index of the entry that has the tile [tileId], or of the leaf
  /// directory to look in next; -1 when there is none.
  int find(int tileId) {
    var low = 0;
    var high = tileIds.length - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      final id = tileIds[middle];
      if (tileId > id) {
        low = middle + 1;
      } else if (tileId < id) {
        high = middle - 1;
      } else {
        return middle;
      }
    }
    // The last entry before the tile.
    if (high >= 0) {
      if (runLengths[high] == 0) return high;
      if (tileId - tileIds[high] < runLengths[high]) return high;
    }
    return -1;
  }
}

class _Varints {
  _Varints(this.bytes);

  final Uint8List bytes;
  int _at = 0;

  int next() {
    var value = 0;
    var factor = 1;
    // Nine bytes hold 63 bits, as much as an int holds.
    for (var i = 0; i < 9; i++) {
      if (_at >= bytes.length) {
        throw const PMTilesException('A directory of the archive ends early.');
      }
      final byte = bytes[_at++];
      value += (byte & 0x7f) * factor;
      if (byte < 0x80) return value;
      factor *= 128;
    }
    throw const PMTilesException('A directory of the archive is broken.');
  }
}

/// Where a PMTiles archive is: on a server, in memory, among the app's
/// assets, or in a file. Give it to `VectorTileSource.pmtiles` or
/// `RasterTileSource.pmtiles`.
///
/// [PMTiles](https://docs.protomaps.com/pmtiles/) is one file that holds a
/// whole tile set. A map reads only the parts of it that it shows: from a
/// server with HTTP range requests, so a plain file host or a cloud bucket
/// is enough.
@immutable
class PMTilesArchive {
  /// The archive at [url], read in parts with HTTP range requests. The
  /// server must answer them (most file hosts and cloud buckets do) and, for
  /// the web, allow other origins (CORS). [headers] are sent with every
  /// request.
  const PMTilesArchive.url(String this.url, {this.headers = const {}})
    : bytes = null,
      asset = null,
      bundle = null,
      path = null;

  /// An archive that is in memory as a whole. Compared by identity.
  const PMTilesArchive.bytes(Uint8List this.bytes)
    : url = null,
      headers = const {},
      asset = null,
      bundle = null,
      path = null;

  /// An archive among the app's assets, named [asset] as in its
  /// `pubspec.yaml`. It is read into memory as a whole: for a large archive
  /// copy the asset to a file and use [PMTilesArchive.file]. [bundle] is
  /// `rootBundle` unless given.
  const PMTilesArchive.asset(String this.asset, {this.bundle})
    : url = null,
      headers = const {},
      bytes = null,
      path = null;

  /// An archive in the file at [path], read in parts. Not on the web.
  const PMTilesArchive.file(String this.path)
    : url = null,
      headers = const {},
      bytes = null,
      asset = null,
      bundle = null;

  /// The address of an archive on a server.
  final String? url;

  /// HTTP headers sent with every request for an archive on a server.
  final Map<String, String> headers;

  /// The archive itself, when it is in memory.
  final Uint8List? bytes;

  /// The name of an archive among the app's assets.
  final String? asset;

  /// Where [asset] is looked for; null for `rootBundle`.
  final AssetBundle? bundle;

  /// The path of an archive in a file.
  final String? path;

  /// Whether the archive is on a server: whether it has to be downloaded
  /// for offline use.
  bool get isRemote => url != null;

  /// Reads the header, the root directory and the metadata of the archive.
  /// See [PMTilesReader.open].
  Future<PMTilesReader> open({http.Client? client}) =>
      PMTilesReader.open(this, client: client);

  /// What to call the archive in a message: never with the query of its
  /// address, which may hold a key.
  String get _name {
    if (url case final url?) return _shown(url);
    if (bytes case final bytes?) return 'in memory (${bytes.length} bytes)';
    if (asset case final asset?) return 'asset $asset';
    return path!;
  }

  @override
  bool operator ==(Object other) =>
      other is PMTilesArchive &&
      other.url == url &&
      mapEquals(other.headers, headers) &&
      identical(other.bytes, bytes) &&
      other.asset == asset &&
      identical(other.bundle, bundle) &&
      other.path == path;

  @override
  int get hashCode => Object.hash(
    url,
    bytes == null ? null : identityHashCode(bytes),
    asset,
    path,
  );

  @override
  String toString() => 'PMTilesArchive($_name)';
}

/// [url] for a message, also when it is not an address.
String _shown(String url) {
  final uri = Uri.tryParse(url);
  return uri == null ? withoutSecrets(url) : '${shownUri(uri)}';
}

/// An open PMTiles archive: its header, its metadata, and its tiles.
///
/// The map opens the archives of its sources by itself. Open one yourself
/// to learn what it holds before you show it:
///
/// ```dart
/// final reader = await PMTilesReader.open(archive);
/// print(reader.header.tileType);   // mvt, png, ...
/// print(reader.metadata['vector_layers']);
/// controller.fitBounds(reader.header.bounds);
/// await reader.close();
/// ```
class PMTilesReader {
  PMTilesReader._(
    this.archive,
    this._ranges,
    this._contents,
    this._maxDirectories,
  );

  /// Opens [archive]: reads its header, root directory and metadata, with
  /// one request for an archive on a server when they lie in its first
  /// 16 KiB, as they should. [client] makes the requests; give the map's
  /// (`MapCache.client`) to have them cached.
  ///
  /// Throws a [PMTilesException] when the archive cannot be read (also when
  /// it is broken, or a directory or its metadata is larger than 16 MiB),
  /// and a `TileFetchException` when the server does not answer.
  static Future<PMTilesReader> open(
    PMTilesArchive archive, {
    http.Client? client,
  }) => openPMTiles(
    archive,
    client: client,
    headers: TileFetcher.withUserAgent(const {}),
  );

  /// Where the archive is.
  final PMTilesArchive archive;

  final _Ranges _ranges;
  final int _maxDirectories;
  _Contents _contents;
  Future<void>? _reopening;

  /// The header of the archive.
  PMTilesHeader get header => _contents.header;

  /// The JSON metadata of the archive: `name`, `attribution`,
  /// `vector_layers` and what else its maker put in. Empty when it has
  /// none.
  Map<String, Object?> get metadata => _contents.metadata;

  /// The bytes of [tile], uncompressed, or null when the archive has no
  /// such tile. Throws a [PMTilesException] when the archive is broken, or
  /// changed on the server and changed again while it was read anew.
  Future<Uint8List?> tile(TileId tile) async {
    final compression = header.tileCompression;
    if (!compression._isSupported) {
      throw _unsupported(archive, 'tiles', compression);
    }
    final bytes = await _stored(tile);
    if (bytes == null) return null;
    return _decompress(bytes, header.tileCompression, archive, 'tiles');
  }

  /// Releases the file or the HTTP client the reader opened.
  Future<void> close() => _ranges.close();

  /// The bytes of [tile] as the archive keeps them.
  Future<Uint8List?> _stored(TileId tile) async {
    final before = _contents;
    try {
      return await _find(tile, before);
    } on _ArchiveChanged {
      // The directories in memory belong to the old file.
    }
    try {
      // Read the new one from its start, unless that is under way or done
      // already.
      if (identical(_contents, before)) await _reopen();
      return await _find(tile, _contents);
    } on _ArchiveChanged {
      throw _changedAgain(archive);
    }
  }

  Future<void> _reopen() => _reopening ??= () async {
    try {
      _contents = await _readContents(_ranges, archive);
    } finally {
      _reopening = null;
    }
  }();

  Future<Uint8List?> _find(TileId tile, _Contents contents) async {
    final header = contents.header;
    if (tile.z < header.minZoom || tile.z > header.maxZoom || tile.z > 26) {
      return null;
    }
    if (!tile.isValid || !_mayHold(header, tile)) return null;
    final id = pmtilesTileId(tile.z, tile.x, tile.y);
    var directory = contents.root;
    // The root and up to three levels of leaves.
    for (var depth = 0; depth < 4; depth++) {
      final i = directory.find(id);
      if (i < 0) return null;
      final offset = directory.offsets[i];
      final length = directory.lengths[i];
      if (directory.runLengths[i] > 0) {
        return _read(contents, header.tileDataOffset + offset, length);
      }
      if (length > _maxSection) {
        throw _tooLong(archive, 'a leaf directory', length);
      }
      directory = await _leaf(
        contents,
        header.leafDirectoriesOffset + offset,
        length,
      );
    }
    throw PMTilesException(
      'The directories of the archive ${archive._name} are nested too deep.',
    );
  }

  Future<Uint8List> _read(_Contents contents, int offset, int length) {
    final key = (offset, length);
    final reading = contents.reading;
    // The callback returns nothing: whenComplete would wait for a future
    // it returned, and the one removed here is this one.
    return reading[key] ??= _ranges
        .read(offset, length, contents.version)
        .whenComplete(() {
          reading.remove(key);
        });
  }

  Future<PMTilesDirectory> _leaf(_Contents contents, int offset, int length) {
    final key = (offset, length);
    final leaves = contents.leaves;
    final known = leaves.remove(key);
    if (known != null) return leaves[key] = known;
    final loading = () async {
      final bytes = await _ranges.read(offset, length, contents.version);
      return PMTilesDirectory.decode(
        await _decompress(
          bytes,
          contents.header.internalCompression,
          archive,
          'leaf directories',
        ),
      );
    }();
    leaves[key] = loading;
    // What failed is read again the next time.
    loading.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(leaves[key], loading)) leaves.remove(key);
      },
    );
    while (leaves.length > _maxDirectories) {
      leaves.remove(leaves.keys.first);
    }
    return loading;
  }
}

/// Opens [archive] as [PMTilesReader.open] does, with [headers] for the
/// requests to a server and a limit of [maxDirectories] leaf directories
/// kept in memory.
Future<PMTilesReader> openPMTiles(
  PMTilesArchive archive, {
  http.Client? client,
  Map<String, String> headers = const {},
  int maxDirectories = 64,
}) async {
  final _Ranges ranges;
  if (archive.url case final url?) {
    ranges = _HttpRanges(client ?? http.Client(), Uri.parse(url), {
      ...headers,
      ...archive.headers,
    }, ownsClient: client == null);
  } else if (archive.bytes case final bytes?) {
    ranges = _MemoryRanges(bytes);
  } else if (archive.asset case final asset?) {
    final data = await (archive.bundle ?? rootBundle).load(asset);
    ranges = _MemoryRanges(Uint8List.sublistView(data));
  } else {
    ranges = _FileRanges(await PMTilesFile.open(archive.path!));
  }
  try {
    _Contents contents;
    try {
      contents = await _readContents(ranges, archive);
    } on _ArchiveChanged {
      // Replaced between the first request and the next.
      try {
        contents = await _readContents(ranges, archive);
      } on _ArchiveChanged {
        throw _changedAgain(archive);
      }
    }
    return PMTilesReader._(archive, ranges, contents, maxDirectories);
  } catch (_) {
    await ranges.close();
    rethrow;
  }
}

/// The bytes of [tile] as [reader]'s archive keeps them, read as the map
/// reads them, for an offline download: how many bytes, 0 when the
/// archive has no such tile.
Future<int> fetchPMTile(PMTilesReader reader, TileId tile) async =>
    (await reader._stored(tile))?.length ?? 0;

/// Whether [reader]'s archive may have [tile]: whether it is in its zoom
/// levels and bounds.
bool pmtilesMayHold(PMTilesReader reader, TileId tile) {
  final header = reader.header;
  return tile.z >= header.minZoom &&
      tile.z <= header.maxZoom &&
      _mayHold(header, tile);
}

/// Why the tiles of [header] cannot be shown by a source of vector tiles
/// ([vector]) or of images, or null when they can.
String? pmtilesProblem(
  PMTilesHeader header,
  PMTilesArchive archive, {
  required bool vector,
}) {
  final name = archive._name;
  final compression = header.tileCompression;
  if (!compression._isSupported) {
    return _unsupported(archive, 'tiles', compression).message;
  }
  final type = header.tileType;
  if (type == PMTilesTileType.mlt) {
    return 'The PMTiles archive $name holds MapLibre Vector Tiles (MLT), '
        'which flutter_gpu_map cannot read.';
  }
  if (vector && type.isImage) {
    return 'The PMTiles archive $name holds ${type.name} images, not vector '
        'tiles: show it with RasterTileSource.pmtiles.';
  }
  if (!vector && type == PMTilesTileType.mvt) {
    return 'The PMTiles archive $name holds vector tiles, not images: show '
        'it with VectorTileSource.pmtiles.';
  }
  return null;
}

/// Whether [tile] touches the bounds of [header]. Bounds that say nothing
/// (empty, or across the antimeridian) let every tile through.
bool _mayHold(PMTilesHeader header, TileId tile) {
  final bounds = header.bounds;
  if (!(bounds.west < bounds.east && bounds.south < bounds.north)) {
    return true;
  }
  // The bounds are stored to 1e-7 degrees; tiles on their edge count.
  const margin = 1e-6;
  final area = tile.bounds;
  return area.west <= bounds.east + margin &&
      area.east >= bounds.west - margin &&
      area.south <= bounds.north + margin &&
      area.north >= bounds.south - margin;
}

/// The error for an archive that changed on its server while it was read,
/// and again while it was read anew.
PMTilesException _changedAgain(PMTilesArchive archive) => PMTilesException(
  'The PMTiles archive ${archive._name} changed on the server while it was '
  'read, and again when it was read anew. If a cache holds parts of an '
  'older version, clear it or set MapCache.maxAge; a new version is best '
  'given a new address.',
);

/// The error for a directory or metadata of [length] bytes: more than the
/// reader takes.
PMTilesException _tooLong(PMTilesArchive archive, String what, int length) =>
    PMTilesException(
      'The PMTiles archive ${archive._name} is broken: $what of $length '
      'bytes is more than the ${_maxSection >> 20} MiB that are read.',
    );

PMTilesException _unsupported(
  PMTilesArchive archive,
  String what,
  PMTilesCompression compression,
) => PMTilesException(
  'The PMTiles archive ${archive._name} compresses its $what with '
  '${compression.name}, which flutter_gpu_map cannot read. Convert it '
  'to gzip, for example with `pmtiles convert`.',
  isUnsupported: true,
);

Future<Uint8List> _decompress(
  Uint8List bytes,
  PMTilesCompression compression,
  PMTilesArchive archive,
  String what,
) async {
  switch (compression) {
    case PMTilesCompression.none:
      return bytes;
    case PMTilesCompression.brotli || PMTilesCompression.zstd:
      throw _unsupported(archive, what, compression);
    case PMTilesCompression.unknown
        when !(bytes.length > 2 && bytes[0] == 0x1f && bytes[1] == 0x8b):
      return bytes;
    case PMTilesCompression.gzip || PMTilesCompression.unknown:
      try {
        return await gunzip(bytes);
      } catch (_) {
        // dart:io throws a FormatException, the browser an error of its own.
        throw PMTilesException(
          'The PMTiles archive ${archive._name} is broken: its $what cannot '
          'be unpacked.',
        );
      }
  }
}

/// The parts of an archive read when it is opened, and what was read of the
/// same version of it since: another version has other bytes in the same
/// places.
class _Contents {
  _Contents(this.header, this.root, this.metadata, this.version);

  /// The version of the archive, as its server tags it, or null.
  final String? version;

  /// Leaf directories by their place, least recently used first (a map
  /// literal keeps the order of insertion); a read under way is shared.
  final leaves = <(int, int), Future<PMTilesDirectory>>{};

  /// Tiles being read, by their place: tiles of one run, or asked for
  /// twice, are read once.
  final reading = <(int, int), Future<Uint8List>>{};

  final PMTilesHeader header;
  final PMTilesDirectory root;
  final Map<String, Object?> metadata;
}

/// Reads the header, the root directory and the metadata: from the first
/// 16 KiB, where the specification puts the root directory and where the
/// metadata of most archives is too.
Future<_Contents> _readContents(_Ranges ranges, PMTilesArchive archive) async {
  final (start, version) = await ranges.readStart(16384);
  final header = PMTilesHeader.parse(start);
  final compression = header.internalCompression;
  if (!compression._isSupported) {
    throw _unsupported(archive, 'directories', compression);
  }
  Future<Uint8List> section(int offset, int length, String what) async {
    // The header refuses numbers of 2^53 and more: the sum cannot overflow.
    if (offset < 0 || length < 0) {
      throw const PMTilesException('The header of the archive is broken.');
    }
    if (length > _maxSection) throw _tooLong(archive, 'its $what', length);
    final bytes = offset + length <= start.length
        ? Uint8List.sublistView(start, offset, offset + length)
        : await ranges.read(offset, length, version);
    return _decompress(bytes, compression, archive, what);
  }

  final root = header.rootDirectoryLength == 0
      ? PMTilesDirectory.empty()
      : PMTilesDirectory.decode(
          await section(
            header.rootDirectoryOffset,
            header.rootDirectoryLength,
            'root directory',
          ),
        );
  var metadata = const <String, Object?>{};
  if (header.metadataLength > 0) {
    final text = await section(
      header.metadataOffset,
      header.metadataLength,
      'metadata',
    );
    try {
      final json = jsonDecode(utf8.decode(text));
      if (json is Map<String, Object?>) metadata = Map.unmodifiable(json);
    } on FormatException {
      // The specification asks for JSON. Without it the tiles can still be
      // read.
    }
  }
  return _Contents(header, root, metadata, version);
}

/// Thrown when the archive on the server changed while it was being read.
class _ArchiveChanged implements Exception {
  const _ArchiveChanged();
}

/// Reads parts of an archive.
abstract class _Ranges {
  /// [length] bytes from [offset] of the [version] of the archive that
  /// [readStart] gave. Throws [_ArchiveChanged] when there is another one
  /// now.
  Future<Uint8List> read(int offset, int length, String? version);

  /// Up to [length] bytes from the start, fewer when the archive is
  /// shorter, and the version they are of, or null when that is not known.
  Future<(Uint8List, String?)> readStart(int length);

  Future<void> close() async {}
}

Uint8List _slice(Uint8List bytes, int offset, int length, {bool upTo = false}) {
  final end = offset + length;
  if (offset < 0 || offset > bytes.length || (!upTo && end > bytes.length)) {
    throw PMTilesException('The archive ends before byte $end.');
  }
  return Uint8List.sublistView(bytes, offset, math.min(end, bytes.length));
}

class _MemoryRanges extends _Ranges {
  _MemoryRanges(this.bytes);

  final Uint8List bytes;

  @override
  Future<Uint8List> read(int offset, int length, String? version) async =>
      _slice(bytes, offset, length);

  @override
  Future<(Uint8List, String?)> readStart(int length) async =>
      (_slice(bytes, 0, length, upTo: true), null);
}

class _FileRanges extends _Ranges {
  _FileRanges(this.file);

  final PMTilesFile file;

  @override
  Future<Uint8List> read(int offset, int length, String? version) async {
    final bytes = await file.read(offset, length);
    if (bytes.length < length) {
      throw PMTilesException(
        'The archive ends before byte ${offset + length}.',
      );
    }
    return bytes;
  }

  @override
  Future<(Uint8List, String?)> readStart(int length) async =>
      (await file.read(0, length), null);

  @override
  Future<void> close() => file.close();
}

class _HttpRanges extends _Ranges {
  _HttpRanges(this.client, this.uri, this.headers, {required this.ownsClient});

  final http.Client client;
  final Uri uri;
  final Map<String, String> headers;
  final bool ownsClient;

  /// The address for messages.
  Uri get shown => shownUri(uri);

  /// The whole archive with its version, when the server sent it instead of
  /// a part.
  (Uint8List, String?)? _whole;

  @override
  Future<(Uint8List, String?)> readStart(int length) =>
      _get(0, length, start: true);

  @override
  Future<Uint8List> read(int offset, int length, String? version) async =>
      (await _get(offset, length, version: version)).$1;

  // The tag of an answer against the version that is being read: without
  // one of them there is nothing to tell a change by.
  static void _check(String? tag, String? version) {
    if (tag != null && version != null && tag != version) {
      throw const _ArchiveChanged();
    }
  }

  Future<(Uint8List, String?)> _get(
    int offset,
    int length, {
    bool start = false,
    String? version,
  }) async {
    if (_whole case (final whole, final tag)) {
      _check(tag, version);
      return (_slice(whole, offset, length, upTo: start), tag);
    }
    final http.Response response;
    try {
      response = await client.get(uri, headers: _headersFor(offset, length));
    } on http.ClientException catch (error) {
      // Its text has the whole address, keys and signatures included.
      throw TileFetchException(shown, withoutSecrets(error.message));
    }

    final status = response.statusCode;
    if (status != 200 && status != 206) {
      throw TileFetchException(shown, 'HTTP $status');
    }
    // A weak tag (of a compressed answer) says nothing about the bytes.
    final etag = response.headers['etag'];
    final tag = etag == null || etag.startsWith('W/') ? null : etag;
    _check(tag, version);
    final body = response.bodyBytes;
    if (status == 200) {
      // The server does not send parts: it sent all of it.
      _whole = (body, tag);
      return (_slice(body, offset, length, upTo: start), tag);
    }
    final range = response.headers['content-range'];
    final from = range == null
        ? null
        : int.tryParse(RegExp(r'bytes (\d+)-').firstMatch(range)?[1] ?? '');
    if ((from != null && from != offset) || (!start && body.length < length)) {
      throw TileFetchException(
        shown,
        'HTTP 206 with other bytes than asked for',
      );
    }
    return (
      body.length > length ? Uint8List.sublistView(body, 0, length) : body,
      tag,
    );
  }

  Map<String, String> _headersFor(int offset, int length) => {
    ...headers,
    'range': 'bytes=$offset-${offset + length - 1}',
    // A part of a file compressed on the way cannot be unpacked alone, and
    // some servers (GitHub Pages) send such parts to clients that accept
    // gzip. Browsers ask for parts as they are by themselves and do not let
    // a page set this header.
    if (!kIsWeb) 'accept-encoding': 'identity',
  };

  @override
  Future<void> close() async {
    if (ownsClient) client.close();
  }
}
