import 'dart:convert';
import 'dart:typed_data';

/// The `implicitTiling` of a 3D Tiles 1.1 tile: instead of listing every
/// tile, the tileset says how the root is subdivided and stores which tiles
/// exist as bits in subtree files.
class ImplicitTiling {
  /// Creates an implicit tiling description.
  const ImplicitTiling({
    required this.isOctree,
    required this.subtreeLevels,
    required this.availableLevels,
    required this.subtreeUriTemplate,
  });

  /// Reads the `implicitTiling` object of a tile. Returns null when it is
  /// not usable.
  static ImplicitTiling? fromJson(Object? json) {
    if (json is! Map<String, Object?>) return null;
    final scheme = '${json['subdivisionScheme']}'.toUpperCase();
    final subtreeLevels = json['subtreeLevels'];
    // `maximumLevel` is the name from the draft of the extension.
    final availableLevels =
        json['availableLevels'] ??
        (json['maximumLevel'] is num
            ? (json['maximumLevel']! as num) + 1
            : null);
    final subtrees = json['subtrees'];
    final uri = subtrees is Map<String, Object?> ? subtrees['uri'] : null;
    if (scheme != 'QUADTREE' && scheme != 'OCTREE') return null;
    if (subtreeLevels is! num || subtreeLevels < 1) return null;
    if (availableLevels is! num || uri is! String) return null;
    return ImplicitTiling(
      isOctree: scheme == 'OCTREE',
      subtreeLevels: subtreeLevels.toInt(),
      availableLevels: availableLevels.toInt(),
      subtreeUriTemplate: uri,
    );
  }

  /// Whether every tile has eight children (else four).
  final bool isOctree;

  /// How many levels of tiles one subtree file describes.
  final int subtreeLevels;

  /// How many levels of the tree hold tiles at all.
  final int availableLevels;

  /// The address of a subtree file, with `{level}`, `{x}`, `{y}` and `{z}`
  /// for the tile at its root.
  final String subtreeUriTemplate;

  /// Children per tile.
  int get branching => isOctree ? 8 : 4;
}

/// Fills the `{level}`, `{x}`, `{y}` and `{z}` of a template URI.
String fillTileTemplate(String template, int level, int x, int y, int z) =>
    template
        .replaceAll('{level}', '$level')
        .replaceAll('{x}', '$x')
        .replaceAll('{y}', '$y')
        .replaceAll('{z}', '$z');

/// The position of tile ([x], [y], [z]) among the tiles of its level, in the
/// order availability bits are stored: the bits of the coordinates
/// interleaved, `x` lowest.
int mortonIndex(int x, int y, [int z = 0, bool octree = false]) {
  var index = 0;
  final step = octree ? 3 : 2;
  for (var bit = 0; bit < 21; bit++) {
    index |= ((x >> bit) & 1) << (bit * step);
    index |= ((y >> bit) & 1) << (bit * step + 1);
    if (octree) index |= ((z >> bit) & 1) << (bit * step + 2);
  }
  return index;
}

/// Which of a row of things exist: one bit each, or the same answer for
/// all.
class Availability {
  /// Everything exists, or nothing does.
  const Availability.constant(bool available)
    : _constant = available,
      _bits = null;

  /// One bit per thing, lowest bit of the first byte first.
  const Availability.bits(Uint8List bits) : _bits = bits, _constant = false;

  final bool _constant;
  final Uint8List? _bits;

  /// Whether the thing at [index] exists.
  bool operator [](int index) {
    final bits = _bits;
    if (bits == null) return _constant;
    final byte = index >> 3;
    if (index < 0 || byte >= bits.length) return false;
    return (bits[byte] >> (index & 7)) & 1 == 1;
  }
}

/// One subtree file of an implicit tileset: which tiles of a few levels
/// exist, which of them have content, and which subtrees follow below.
class Subtree {
  /// Creates a subtree from its availabilities.
  Subtree({
    required this.branching,
    required this.tiles,
    required this.contents,
    required this.childSubtrees,
  });

  /// Children per tile: 4 or 8.
  final int branching;

  /// Which tiles exist, level after level, each level in Morton order.
  final Availability tiles;

  /// For each content of the tileset's tiles: which tiles have it.
  final List<Availability> contents;

  /// Which tiles one level below the subtree's last level start a subtree
  /// of their own, in Morton order.
  final Availability childSubtrees;

  /// The number of tiles above level [level] of a subtree: where the bits
  /// of that level start.
  static int levelOffset(int level, int branching) {
    var offset = 0, count = 1;
    for (var l = 0; l < level; l++) {
      offset += count;
      count *= branching;
    }
    return offset;
  }

  /// Whether the tile at [level] of the subtree and position [morton] of
  /// that level exists.
  bool tileAvailable(int level, int morton) =>
      tiles[levelOffset(level, branching) + morton];

  /// Whether that tile has the content number [content].
  bool contentAvailable(int content, int level, int morton) =>
      content < contents.length &&
      contents[content][levelOffset(level, branching) + morton];

  /// Whether the tile at position [morton] below the last level starts a
  /// subtree.
  bool childSubtreeAvailable(int morton) => childSubtrees[morton];

  /// The URIs of the buffers a subtree file keeps outside itself; they must
  /// be downloaded before [parse].
  static List<String> externalBuffers(Uint8List bytes) {
    final (json, _) = _split(bytes);
    return [
      for (final buffer in (json['buffers'] as List? ?? const []))
        if (buffer is Map && buffer['uri'] is String) buffer['uri'] as String,
    ];
  }

  /// Reads a subtree file: the binary `.subtree` format or its JSON form.
  /// [external] holds the buffers of [externalBuffers] by URI.
  ///
  /// Throws a [FormatException] when the file cannot be read.
  static Subtree parse(
    Uint8List bytes, {
    required bool octree,
    Map<String, Uint8List> external = const {},
  }) {
    final (json, binary) = _split(bytes);
    final buffers = [
      for (final buffer in (json['buffers'] as List? ?? const []))
        buffer is Map && buffer['uri'] is String
            ? external[buffer['uri']]
            : binary,
    ];
    final views = json['bufferViews'] as List? ?? const [];

    Availability read(Object? value) {
      if (value is! Map) return const Availability.constant(false);
      final constant = value['constant'];
      if (constant is num) return Availability.constant(constant != 0);
      // `bufferView` is the name from the draft of the extension.
      final view = value['bitstream'] ?? value['bufferView'];
      if (view is! num || view < 0 || view >= views.length) {
        throw const FormatException('A subtree availability has no bits.');
      }
      final description = views[view.toInt()] as Map;
      final buffer = buffers[(description['buffer'] as num).toInt()];
      if (buffer == null) {
        throw const FormatException('A subtree buffer is missing.');
      }
      final offset = (description['byteOffset'] as num?)?.toInt() ?? 0;
      final length = (description['byteLength'] as num).toInt();
      if (offset + length > buffer.length) {
        throw const FormatException('A subtree buffer view is out of range.');
      }
      return Availability.bits(
        Uint8List.sublistView(buffer, offset, offset + length),
      );
    }

    final content = json['contentAvailability'];
    return Subtree(
      branching: octree ? 8 : 4,
      tiles: read(json['tileAvailability']),
      contents: [
        if (content is List)
          for (final c in content) read(c)
        else if (content != null)
          read(content),
      ],
      childSubtrees: read(json['childSubtreeAvailability']),
    );
  }

  /// The JSON and the binary chunk of a subtree file.
  static (Map<String, Object?>, Uint8List?) _split(Uint8List bytes) {
    Map<String, Object?> decode(Uint8List text) {
      final Object? json = jsonDecode(utf8.decode(text));
      if (json is! Map<String, Object?>) {
        throw const FormatException('A subtree is not a JSON object.');
      }
      return json;
    }

    // "subt"
    if (bytes.length >= 24 &&
        bytes[0] == 0x73 &&
        bytes[1] == 0x75 &&
        bytes[2] == 0x62 &&
        bytes[3] == 0x74) {
      final data = ByteData.sublistView(bytes);
      // 64-bit lengths; files beyond 4 GB are not a concern.
      final jsonLength = data.getUint32(8, Endian.little);
      final binaryLength = data.getUint32(16, Endian.little);
      if (24 + jsonLength + binaryLength > bytes.length) {
        throw const FormatException('A subtree file is cut short.');
      }
      return (
        decode(Uint8List.sublistView(bytes, 24, 24 + jsonLength)),
        Uint8List.sublistView(
          bytes,
          24 + jsonLength,
          24 + jsonLength + binaryLength,
        ),
      );
    }
    return (decode(bytes), null);
  }
}
