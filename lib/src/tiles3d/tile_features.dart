import 'dart:convert';
import 'dart:typed_data';

import 'draco_mesh_ids.dart';

/// The properties of the features of a tile: one row per feature, such as a
/// building of a city model or an element of a BIM model.
abstract class TilePropertyTable {
  /// The number of features.
  int get count;

  /// The class of the features in the tileset's schema, when it has one.
  String? get className;

  /// The properties of feature [id], by name. Empty when there is no such
  /// feature.
  Map<String, Object?> row(int id);
}

/// Which feature each corner of one mesh of a model belongs to.
class PrimitiveFeatures {
  /// Creates the feature ids of a mesh.
  PrimitiveFeatures(this.ids, {this.table, this.nullId});

  /// The feature id of every corner.
  final Int32List ids;

  /// The index of the table with the properties of these features in
  /// [TileFeatures.tables], or null when they have none.
  final int? table;

  /// The id that stands for "no feature", if there is one.
  final int? nullId;
}

/// What is known about the features of a tile's model.
class TileFeatures {
  /// Creates the description.
  TileFeatures({
    required this.primitives,
    required this.vertexCounts,
    required this.tables,
  });

  /// Per mesh of the model, in the order its file lists them (the meshes of
  /// each node of the scene, then those of its children): the features of
  /// its corners, or null when it tells none apart.
  final List<PrimitiveFeatures?> primitives;

  /// The number of corners of each of those meshes, to tell whether a mesh
  /// on screen is still the one from the file.
  final List<int> vertexCounts;

  /// The property tables of the model.
  final List<TilePropertyTable> tables;

  /// Whether no mesh tells features apart.
  bool get isEmpty => primitives.every((p) => p == null);
}

/// The batch table of a batched model (`.b3dm`): [json] with the values of
/// each property, either listed or as a place in [binary].
TilePropertyTable readBatchTable(
  Map<String, Object?> json,
  Uint8List binary,
  int batchLength,
) => _BatchTable(json, binary, batchLength);

class _BatchTable implements TilePropertyTable {
  _BatchTable(this._json, this._binary, this.count);

  final Map<String, Object?> _json;
  final Uint8List _binary;

  @override
  final int count;

  @override
  String? get className => null;

  static const _components = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4};

  @override
  Map<String, Object?> row(int id) {
    if (id < 0 || id >= count) return const {};
    final out = <String, Object?>{};
    for (final entry in _json.entries) {
      final value = entry.value;
      if (entry.key == 'extensions' || entry.key == 'extras') continue;
      if (value is List) {
        if (id < value.length) out[entry.key] = value[id];
      } else if (value is Map) {
        final type = _numberTypes[value['componentType']];
        final components = _components[value['type']];
        final offset = (value['byteOffset'] as num?)?.toInt();
        if (type == null || components == null || offset == null) continue;
        final at = offset + id * components * type.size;
        if (at < 0 || at + components * type.size > _binary.length) continue;
        final data = ByteData.sublistView(_binary);
        out[entry.key] = components == 1
            ? type.read(data, at)
            : [
                for (var c = 0; c < components; c++)
                  type.read(data, at + c * type.size),
              ];
      }
    }
    return out;
  }
}

/// A kind of number in a binary table.
class _NumberType {
  const _NumberType(this.size, this.read, {this.max});

  /// Its size in bytes.
  final int size;

  final num Function(ByteData data, int offset) read;

  /// The largest value of a whole number, for normalized values.
  final double? max;
}

num _i8(ByteData d, int o) => d.getInt8(o);
num _u8(ByteData d, int o) => d.getUint8(o);
num _i16(ByteData d, int o) => d.getInt16(o, Endian.little);
num _u16(ByteData d, int o) => d.getUint16(o, Endian.little);
num _i32(ByteData d, int o) => d.getInt32(o, Endian.little);
num _u32(ByteData d, int o) => d.getUint32(o, Endian.little);
num _i64(ByteData d, int o) => d.getInt64(o, Endian.little);
num _u64(ByteData d, int o) => d.getUint64(o, Endian.little);
num _f32(ByteData d, int o) => d.getFloat32(o, Endian.little);
num _f64(ByteData d, int o) => d.getFloat64(o, Endian.little);

/// By the names of both the batch table and structural metadata.
const _numberTypes = <Object?, _NumberType>{
  'BYTE': _NumberType(1, _i8, max: 127),
  'UNSIGNED_BYTE': _NumberType(1, _u8, max: 255),
  'SHORT': _NumberType(2, _i16, max: 32767),
  'UNSIGNED_SHORT': _NumberType(2, _u16, max: 65535),
  'INT': _NumberType(4, _i32, max: 2147483647),
  'UNSIGNED_INT': _NumberType(4, _u32, max: 4294967295),
  'FLOAT': _NumberType(4, _f32),
  'DOUBLE': _NumberType(8, _f64),
  'INT8': _NumberType(1, _i8, max: 127),
  'UINT8': _NumberType(1, _u8, max: 255),
  'INT16': _NumberType(2, _i16, max: 32767),
  'UINT16': _NumberType(2, _u16, max: 65535),
  'INT32': _NumberType(4, _i32, max: 2147483647),
  'UINT32': _NumberType(4, _u32, max: 4294967295),
  'INT64': _NumberType(8, _i64, max: 9223372036854775808.0),
  'UINT64': _NumberType(8, _u64, max: 18446744073709551616.0),
  'FLOAT32': _NumberType(4, _f32),
  'FLOAT64': _NumberType(8, _f64),
};

/// By the component type numbers of glTF accessors.
const _accessorTypes = <int, _NumberType>{
  5120: _NumberType(1, _i8),
  5121: _NumberType(1, _u8),
  5122: _NumberType(2, _i16),
  5123: _NumberType(2, _u16),
  5125: _NumberType(4, _u32),
  5126: _NumberType(4, _f32),
};

/// A property table of the `EXT_structural_metadata` glTF extension.
class _PropertyTable implements TilePropertyTable {
  _PropertyTable(this.className, this.count, this._columns);

  @override
  final String? className;

  @override
  final int count;

  final Map<String, _Column> _columns;

  @override
  Map<String, Object?> row(int id) {
    if (id < 0 || id >= count) return const {};
    final out = <String, Object?>{};
    for (final entry in _columns.entries) {
      try {
        final value = entry.value.at(id);
        if (value != null) out[entry.key] = value;
      } on Object {
        // A column that does not hold what it says: leave it out.
      }
    }
    return out;
  }
}

/// One property of a [_PropertyTable].
class _Column {
  _Column({
    required this.values,
    required this.type,
    this.number,
    this.components = 1,
    this.isArray = false,
    this.fixedCount,
    this.arrayOffsets,
    this.arrayOffsetType,
    this.stringOffsets,
    this.stringOffsetType,
    this.enumNames,
    this.normalized = false,
    this.offset,
    this.scale,
    this.noData,
    this.fallback,
  });

  /// Null for a property the class has and the table leaves out.
  final Uint8List? values;

  /// `STRING`, `BOOLEAN`, `ENUM` or a number (`SCALAR`, `VEC2`, ...).
  final String type;
  final _NumberType? number;

  /// Numbers per element: 3 for a `VEC3`.
  final int components;
  final bool isArray;
  final int? fixedCount;
  final Uint8List? arrayOffsets;
  final _NumberType? arrayOffsetType;
  final Uint8List? stringOffsets;
  final _NumberType? stringOffsetType;
  final Map<int, String>? enumNames;
  final bool normalized;
  final Object? offset, scale;

  /// The stored value that stands for "no value here", and the value a
  /// feature has then.
  final Object? noData, fallback;

  static int _offset(Uint8List bytes, _NumberType type, int index) =>
      type.read(ByteData.sublistView(bytes), index * type.size).toInt();

  /// The value of [row]; null when it has none.
  Object? at(int row) {
    if (values == null) return fallback;
    // Compared as stored: before offset, scale and normalization.
    if (noData != null && _same(_read(row, stored: true), noData)) {
      return fallback;
    }
    return _read(row);
  }

  static bool _same(Object? a, Object? b) {
    if (a is! List || b is! List) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_same(a[i], b[i])) return false;
    }
    return true;
  }

  Object? _read(int row, {bool stored = false}) {
    if (!isArray) return _element(row, stored);
    final int first, count;
    final fixed = fixedCount;
    if (fixed != null) {
      first = row * fixed;
      count = fixed;
    } else {
      final offsets = arrayOffsets!;
      final kind = arrayOffsetType!;
      first = _offset(offsets, kind, row);
      count = _offset(offsets, kind, row + 1) - first;
    }
    return [for (var i = 0; i < count; i++) _element(first + i, stored)];
  }

  Object? _element(int index, bool stored) {
    final values = this.values!;
    switch (type) {
      case 'STRING':
        final offsets = stringOffsets!;
        final kind = stringOffsetType!;
        final from = _offset(offsets, kind, index);
        final to = _offset(offsets, kind, index + 1);
        return utf8.decode(
          Uint8List.sublistView(values, from, to),
          allowMalformed: true,
        );
      case 'BOOLEAN':
        return values[index >> 3] & (1 << (index & 7)) != 0;
    }
    final number = this.number!;
    final data = ByteData.sublistView(values);
    num component(int c) {
      num value = number.read(data, (index * components + c) * number.size);
      if (stored) return value;
      final max = number.max;
      if (normalized && max != null) value = value / max;
      final scale = _part(this.scale, c);
      final offset = _part(this.offset, c);
      if (scale != null) value = value * scale;
      if (offset != null) value = value + offset;
      return value;
    }

    if (type == 'ENUM') {
      final value = component(0).toInt();
      return enumNames?[value] ?? value;
    }
    return components == 1
        ? component(0)
        : [for (var c = 0; c < components; c++) component(c)];
  }

  static num? _part(Object? value, int component) => switch (value) {
    final num number => number,
    final List list when component < list.length && list[component] is num =>
      list[component] as num,
    _ => null,
  };
}

const _typeComponents = {
  'SCALAR': 1,
  'VEC2': 2,
  'VEC3': 3,
  'VEC4': 4,
  'MAT2': 4,
  'MAT3': 9,
  'MAT4': 16,
};

Map<String, Object?> _object(Object? value) =>
    value is Map<String, Object?> ? value : const {};

/// The chunks of a GLB: its document and its binary buffer.
({Map<String, Object?> json, Uint8List binary})? _chunks(Uint8List glb) {
  if (glb.length < 20) return null;
  final data = ByteData.sublistView(glb);
  if (data.getUint32(0, Endian.little) != 0x46546C67) return null;
  Map<String, Object?>? json;
  var binary = Uint8List(0);
  var at = 12;
  while (at + 8 <= glb.length) {
    final length = data.getUint32(at, Endian.little);
    final type = data.getUint32(at + 4, Endian.little);
    final start = at + 8;
    if (start + length > glb.length) break;
    if (type == 0x4E4F534A) {
      final decoded = jsonDecode(
        utf8.decode(Uint8List.sublistView(glb, start, start + length)),
      );
      if (decoded is Map<String, Object?>) json = decoded;
    } else if (type == 0x004E4942) {
      binary = Uint8List.sublistView(glb, start, start + length);
    }
    at = start + length + ((4 - length % 4) % 4);
  }
  return json == null ? null : (json: json, binary: binary);
}

/// The bytes of buffer view [index] of a GLB, or null when it lies outside
/// the GLB's own buffer or is compressed.
Uint8List? _view(Map<String, Object?> json, Uint8List binary, Object? index) {
  final views = json['bufferViews'];
  if (index is! int || views is! List || index < 0 || index >= views.length) {
    return null;
  }
  final view = _object(views[index]);
  if ((view['buffer'] ?? 0) != 0) return null;
  // The bytes of such a view are not in the file as they are.
  if (_object(view['extensions']).isNotEmpty) return null;
  final offset = (view['byteOffset'] as num?)?.toInt() ?? 0;
  final length = (view['byteLength'] as num?)?.toInt() ?? 0;
  if (offset < 0 || offset + length > binary.length) return null;
  return Uint8List.sublistView(binary, offset, offset + length);
}

/// The property tables of the `EXT_structural_metadata` extension of the
/// glTF document [json], whose binary buffer is [binary]. [schema] is the
/// schema when it is in a file of its own (`schemaUri`).
List<TilePropertyTable> structuralMetadata(
  Map<String, Object?> json,
  Uint8List binary, {
  Map<String, Object?>? schema,
}) {
  final metadata = _object(
    _object(json['extensions'])['EXT_structural_metadata'],
  );
  final definitions = schema ?? _object(metadata['schema']);
  final classes = _object(definitions['classes']);
  final enums = _object(definitions['enums']);
  final tables = metadata['propertyTables'];
  if (tables is! List) return const [];
  return [
    for (final raw in tables)
      () {
        final table = _object(raw);
        final className = table['class'];
        final description = _object(_object(classes[className])['properties']);
        final columns = <String, _Column>{};
        for (final entry in _object(table['properties']).entries) {
          final column = _column(
            json,
            binary,
            _object(entry.value),
            _object(description[entry.key]),
            enums,
          );
          if (column != null) columns[entry.key] = column;
        }
        for (final entry in description.entries) {
          final fallback = _object(entry.value)['default'];
          if (fallback == null ||
              _object(table['properties'])[entry.key] != null) {
            continue;
          }
          columns[entry.key] = _Column(
            values: null,
            type: '',
            fallback: fallback,
          );
        }
        return _PropertyTable(
          className is String ? className : null,
          (table['count'] as num?)?.toInt() ?? 0,
          columns,
        );
      }(),
  ];
}

_Column? _column(
  Map<String, Object?> json,
  Uint8List binary,
  Map<String, Object?> property,
  Map<String, Object?> description,
  Map<String, Object?> enums,
) {
  final type = description['type'];
  final values = _view(json, binary, property['values']);
  if (type is! String || values == null) return null;
  final isArray = description['array'] == true;
  final fixedCount = (description['count'] as num?)?.toInt();
  final arrayOffsets = isArray && fixedCount == null
      ? _view(json, binary, property['arrayOffsets'])
      : null;
  if (isArray && fixedCount == null && arrayOffsets == null) return null;
  final stringOffsets = type == 'STRING'
      ? _view(json, binary, property['stringOffsets'])
      : null;
  if (type == 'STRING' && stringOffsets == null) return null;

  _NumberType? number;
  Map<int, String>? names;
  var components = 1;
  if (type == 'ENUM') {
    final definition = _object(enums[description['enumType']]);
    number = _numberTypes[definition['valueType'] ?? 'UINT16'];
    names = {
      for (final value in definition['values'] as List? ?? const [])
        if (_object(value) case {
          'name': final String name,
          'value': final num number,
        })
          number.toInt(): name,
    };
    if (number == null) return null;
  } else if (type != 'STRING' && type != 'BOOLEAN') {
    number = _numberTypes[description['componentType']];
    final count = _typeComponents[type];
    if (number == null || count == null) return null;
    components = count;
  }
  return _Column(
    values: values,
    type: type,
    number: number,
    components: components,
    isArray: isArray,
    fixedCount: fixedCount,
    arrayOffsets: arrayOffsets,
    arrayOffsetType: _numberTypes[property['arrayOffsetType'] ?? 'UINT32'],
    stringOffsets: stringOffsets,
    stringOffsetType: _numberTypes[property['stringOffsetType'] ?? 'UINT32'],
    enumNames: names,
    normalized: description['normalized'] == true,
    offset: property['offset'] ?? description['offset'],
    scale: property['scale'] ?? description['scale'],
    noData: description['noData'],
    fallback: description['default'],
  );
}

/// The whole numbers of accessor [index], one per element; null when they
/// are not in the file as plain numbers.
Int32List? _accessorIds(
  Map<String, Object?> json,
  Uint8List binary,
  Object? index,
) {
  final accessors = json['accessors'];
  if (index is! int ||
      accessors is! List ||
      index < 0 ||
      index >= accessors.length) {
    return null;
  }
  final accessor = _object(accessors[index]);
  final type = _accessorTypes[accessor['componentType']];
  final count = (accessor['count'] as num?)?.toInt() ?? 0;
  if (type == null || accessor['type'] != 'SCALAR') return null;
  if (accessor['sparse'] != null) return null;
  final viewIndex = accessor['bufferView'];
  final bytes = _view(json, binary, viewIndex);
  if (bytes == null) return null;
  final views = json['bufferViews'] as List;
  final stride =
      (_object(views[viewIndex as int])['byteStride'] as num?)?.toInt() ??
      type.size;
  final start = (accessor['byteOffset'] as num?)?.toInt() ?? 0;
  if (count == 0 || start + (count - 1) * stride + type.size > bytes.length) {
    return null;
  }
  final data = ByteData.sublistView(bytes);
  final ids = Int32List(count);
  for (var i = 0; i < count; i++) {
    ids[i] = type.read(data, start + i * stride).round();
  }
  return ids;
}

/// The number of elements of accessor [index], or 0.
int _accessorCount(Map<String, Object?> json, Object? index) {
  final accessors = json['accessors'];
  if (index is! int ||
      accessors is! List ||
      index < 0 ||
      index >= accessors.length) {
    return 0;
  }
  return (_object(accessors[index])['count'] as num?)?.toInt() ?? 0;
}

PrimitiveFeatures? _primitiveFeatures(
  Map<String, Object?> json,
  Uint8List binary,
  Map<String, Object?> primitive,
  bool batched,
) {
  final attributes = _object(primitive['attributes']);
  String? name;
  int? table, nullId;
  var implicit = false;
  if (batched) {
    // Every feature of a batched model has a row in its one batch table.
    name = attributes.containsKey('_BATCHID')
        ? '_BATCHID'
        : attributes.containsKey('BATCHID')
        ? 'BATCHID'
        : null;
    table = 0;
  }
  if (name == null) {
    final sets = _object(
      _object(primitive['extensions'])['EXT_mesh_features'],
    )['featureIds'];
    if (sets is List) {
      // The first set of ids that the corners carry; one with properties
      // before one without.
      Map<String, Object?>? chosen;
      for (final raw in sets) {
        final set = _object(raw);
        if (set['texture'] != null) continue;
        if (chosen == null ||
            (chosen['propertyTable'] == null && set['propertyTable'] != null)) {
          chosen = set;
        }
      }
      if (chosen != null) {
        final attribute = chosen['attribute'];
        table = (chosen['propertyTable'] as num?)?.toInt();
        nullId = (chosen['nullFeatureId'] as num?)?.toInt();
        if (attribute is num) {
          name = '_FEATURE_ID_${attribute.toInt()}';
        } else {
          // Without an attribute every corner is a feature of its own.
          implicit = true;
        }
      }
    }
  }
  if (implicit) {
    final count = _accessorCount(json, attributes['POSITION']);
    return PrimitiveFeatures(
      Int32List.fromList([for (var i = 0; i < count; i++) i]),
      table: table,
      nullId: nullId,
    );
  }
  if (name == null) return null;

  Int32List? ids;
  final draco = _object(
    _object(primitive['extensions'])['KHR_draco_mesh_compression'],
  );
  final compressed = _object(draco['attributes'])[name];
  if (compressed is num) {
    final payload = _view(json, binary, draco['bufferView']);
    if (payload != null) ids = dracoMeshIds(payload, compressed.toInt());
  } else {
    ids = _accessorIds(json, binary, attributes[name]);
  }
  return ids == null
      ? null
      : PrimitiveFeatures(ids, table: table, nullId: nullId);
}

/// Reads which feature every corner of the meshes of [glb] belongs to, and
/// the properties of the features.
///
/// A batched model (`.b3dm`) brings its [batch] table; a plain glTF keeps
/// its tables in the `EXT_structural_metadata` extension, described by
/// [schema] when that is in a file of its own. Returns null when
/// the model tells no features apart.
TileFeatures? readTileFeatures(
  Uint8List glb, {
  TilePropertyTable? batch,
  Map<String, Object?>? schema,
}) {
  final chunks = _chunks(glb);
  if (chunks == null) return null;
  final json = chunks.json, binary = chunks.binary;
  final tables = batch != null
      ? [batch]
      : structuralMetadata(json, binary, schema: schema);

  final nodes = json['nodes'] as List? ?? const [];
  final meshes = json['meshes'] as List? ?? const [];
  final scenes = json['scenes'] as List? ?? const [];
  final scene = (json['scene'] as num?)?.toInt() ?? 0;
  final roots = scene < scenes.length
      ? _object(scenes[scene])['nodes'] as List? ?? const []
      : const [];

  final primitives = <PrimitiveFeatures?>[];
  final counts = <int>[];
  final seen = <int>{};
  void visit(Object? index) {
    // A node that is its own descendant would never end.
    if (index is! int || index < 0 || index >= nodes.length) return;
    if (!seen.add(index)) return;
    final node = _object(nodes[index]);
    final mesh = node['mesh'];
    if (mesh is int && mesh >= 0 && mesh < meshes.length) {
      for (final raw in _object(meshes[mesh])['primitives'] as List? ?? []) {
        final primitive = _object(raw);
        counts.add(
          _accessorCount(json, _object(primitive['attributes'])['POSITION']),
        );
        PrimitiveFeatures? features;
        try {
          features = _primitiveFeatures(json, binary, primitive, batch != null);
        } on Object {
          features = null;
        }
        // Ids for other corners than the mesh has are not its ids.
        if (features != null && features.ids.length != counts.last) {
          features = null;
        }
        primitives.add(features);
      }
    }
    for (final child in node['children'] as List? ?? const []) {
      visit(child);
    }
    seen.remove(index);
  }

  roots.forEach(visit);
  final features = TileFeatures(
    primitives: primitives,
    vertexCounts: counts,
    tables: tables,
  );
  return features.isEmpty ? null : features;
}
