import 'dart:typed_data';

import 'pbf_reader.dart';

/// The geometry type of a vector tile feature.
enum GeometryType {
  /// The feature has no usable geometry.
  unknown,

  /// One or more points.
  point,

  /// One or more polylines.
  lineString,

  /// One or more polygons, each an outer ring followed by its holes.
  polygon,
}

/// A decoded [Mapbox Vector Tile](https://github.com/mapbox/vector-tile-spec).
///
/// Decoding is shallow: layers and feature headers are read eagerly, feature
/// geometry and properties are decoded on demand.
class MvtTile {
  MvtTile._(this.layers);

  /// Decodes a tile from its protobuf [bytes]. The bytes must already be
  /// decompressed (see `decodeTileBytes` for gzip handling).
  factory MvtTile.decode(Uint8List bytes) {
    final reader = PbfReader(bytes);
    final layers = <String, MvtLayer>{};
    while (reader.nextField()) {
      if (reader.field == 3 && reader.wireType == 2) {
        final layer = MvtLayer._decode(reader.readMessage());
        layers[layer.name] = layer;
      } else {
        reader.skip();
      }
    }
    return MvtTile._(layers);
  }

  /// The tile's layers by name.
  final Map<String, MvtLayer> layers;
}

/// One named layer of a [MvtTile].
class MvtLayer {
  MvtLayer._(this.name, this.extent, this.keys, this.values, this.features) {
    for (var i = 0; i < keys.length; i++) {
      _keyIndex[keys[i]] = i;
    }
    for (final feature in features) {
      feature._layer = this;
    }
  }

  factory MvtLayer._decode(PbfReader reader) {
    var name = '';
    var extent = 4096;
    final keys = <String>[];
    final values = <Object?>[];
    final features = <MvtFeature>[];
    while (reader.nextField()) {
      switch (reader.field) {
        case 1:
          name = reader.readString();
        case 2:
          features.add(MvtFeature._decode(reader.readMessage()));
        case 3:
          keys.add(reader.readString());
        case 4:
          values.add(_decodeValue(reader.readMessage()));
        case 5:
          extent = reader.readVarint();
        default:
          reader.skip();
      }
    }
    return MvtLayer._(name, extent, keys, values, features);
  }

  static Object? _decodeValue(PbfReader reader) {
    Object? value;
    while (reader.nextField()) {
      switch (reader.field) {
        case 1:
          value = reader.readString();
        case 2:
          value = reader.readFloat();
        case 3:
          value = reader.readDouble();
        case 4:
        case 5:
          value = reader.readVarint();
        case 6:
          value = reader.readSVarint();
        case 7:
          value = reader.readVarint() != 0;
        default:
          reader.skip();
      }
    }
    return value;
  }

  /// The layer name, the `source-layer` a style layer refers to.
  final String name;

  /// The side length of the tile in this layer's integer coordinate space.
  final int extent;

  /// The property key table features index into.
  final List<String> keys;

  /// The property value table features index into.
  final List<Object?> values;

  /// The layer's features, in file order.
  final List<MvtFeature> features;

  final Map<String, int> _keyIndex = {};
}

/// One feature of a [MvtLayer].
class MvtFeature {
  MvtFeature._(this.id, this.type, this._tags, this._geometry);

  factory MvtFeature._decode(PbfReader reader) {
    int? id;
    var type = GeometryType.unknown;
    List<int> tags = const [];
    List<int> geometry = const [];
    while (reader.nextField()) {
      switch (reader.field) {
        case 1:
          id = reader.readVarint();
        case 2:
          tags = reader.readPackedVarint();
        case 3:
          final t = reader.readVarint();
          type = t >= 1 && t <= 3
              ? GeometryType.values[t]
              : GeometryType.unknown;
        case 4:
          geometry = reader.readPackedVarint();
        default:
          reader.skip();
      }
    }
    return MvtFeature._(id, type, tags, geometry);
  }

  late MvtLayer _layer;

  /// The feature id, if the tile carries one.
  final int? id;

  /// The feature state of the feature (`MapController.setFeatureState`)
  /// while its tile is built, for `Filter.state`; empty otherwise.
  Map<String, Object?> state = const {};

  /// The feature's geometry type.
  final GeometryType type;

  final List<int> _tags;
  final List<int> _geometry;

  /// The layer this feature belongs to.
  MvtLayer get layer => _layer;

  /// The value of property [key], or null when the feature does not have it.
  Object? operator [](String key) {
    final index = _layer._keyIndex[key];
    if (index == null) return null;
    for (var i = 0; i + 1 < _tags.length; i += 2) {
      if (_tags[i] == index) return _layer.values[_tags[i + 1]];
    }
    return null;
  }

  /// All of the feature's properties. Builds a fresh map on every call; use
  /// the index operator for single lookups.
  Map<String, Object?> get properties {
    final map = <String, Object?>{};
    for (var i = 0; i + 1 < _tags.length; i += 2) {
      map[_layer.keys[_tags[i]]] = _layer.values[_tags[i + 1]];
    }
    return map;
  }

  /// Decodes the geometry into paths of interleaved `x, y` integer
  /// coordinates in the layer's extent space (`y` grows south).
  ///
  /// * Points: one path holding every point.
  /// * Lines: one path per polyline.
  /// * Polygons: one path per ring, without a repeated closing point. Use
  ///   [classifyRings] to group rings into polygons with holes.
  List<Int32List> decodeGeometry() {
    final paths = <Int32List>[];
    final current = <int>[];
    var x = 0, y = 0;
    var i = 0;
    final g = _geometry;
    void flush() {
      if (current.isNotEmpty) {
        paths.add(Int32List.fromList(current));
        current.clear();
      }
    }

    while (i < g.length) {
      final command = g[i++];
      final id = command & 0x7;
      final count = command >> 3;
      if (id == 1) {
        // MoveTo: starts a new path, except that every point of a multipoint
        // shares one path.
        for (var k = 0; k < count && i + 1 < g.length; k++) {
          if (type != GeometryType.point) flush();
          x += PbfReader.zigZagDecode(g[i++]);
          y += PbfReader.zigZagDecode(g[i++]);
          current
            ..add(x)
            ..add(y);
        }
      } else if (id == 2) {
        for (var k = 0; k < count && i + 1 < g.length; k++) {
          x += PbfReader.zigZagDecode(g[i++]);
          y += PbfReader.zigZagDecode(g[i++]);
          current
            ..add(x)
            ..add(y);
        }
      } else if (id == 7) {
        flush();
      } else {
        break;
      }
    }
    flush();
    return paths;
  }
}

/// Twice the signed area of a ring of interleaved `x, y` coordinates.
/// Positive for a ring that is clockwise on screen (`y` down), which the
/// vector tile specification uses for exterior rings.
double signedRingArea(Int32List ring) {
  var sum = 0.0;
  final n = ring.length;
  if (n < 6) return 0;
  var px = ring[n - 2], py = ring[n - 1];
  for (var i = 0; i < n; i += 2) {
    final x = ring[i], y = ring[i + 1];
    sum += (px - x) * (y + py);
    px = x;
    py = y;
  }
  return sum;
}

/// Groups the rings of a polygon feature into polygons: each entry is an
/// exterior ring followed by its interior rings (holes).
///
/// Follows the specification's winding rule: a ring with the same winding as
/// the first ring starts a new polygon, the opposite winding is a hole of the
/// current one. Degenerate rings are dropped.
List<List<Int32List>> classifyRings(List<Int32List> rings) {
  final polygons = <List<Int32List>>[];
  List<Int32List>? current;
  bool? exteriorPositive;
  for (final ring in rings) {
    final area = signedRingArea(ring);
    if (area == 0) continue;
    exteriorPositive ??= area > 0;
    if ((area > 0) == exteriorPositive) {
      current = [ring];
      polygons.add(current);
    } else {
      current?.add(ring);
    }
  }
  return polygons;
}
