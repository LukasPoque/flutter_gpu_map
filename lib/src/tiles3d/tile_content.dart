import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../splats/gltf_splats.dart';
import 'draco_points.dart';
import 'ecef.dart';
import 'tile_features.dart';

/// A glTF binary found in a 3D Tiles content file.
class TileModel {
  /// Creates a model.
  TileModel(
    this.glb, {
    this.rtcCenter,
    this.gltfOffset,
    this.copyright,
    this.batchJson,
    this.batchBinary,
    this.batchLength = 0,
  });

  /// The GLB bytes.
  final Uint8List glb;

  /// A "relative to center" offset in ECEF meters to add to every position,
  /// from a batched model's feature table or the `CESIUM_RTC` extension.
  final List<double>? rtcCenter;

  /// A translation in the model's own (glTF) coordinates that was taken off
  /// its root nodes, to add back in double precision: models that state
  /// their place on the globe in a node (millions of meters) lose half a
  /// meter when that is read as 32-bit numbers.
  final List<double>? gltfOffset;

  /// The `asset.copyright` of the model: whose data it shows.
  final String? copyright;

  /// The batch table of a batched model (`.b3dm`): its JSON as it is in
  /// the file, the binary values it points into, and the number of
  /// features. Null for other models and for a batched model without one.
  final Uint8List? batchJson;

  /// See [batchJson].
  final Uint8List? batchBinary;

  /// See [batchJson].
  final int batchLength;

  /// The properties of the features of a batched model, or null when it
  /// brings none.
  TilePropertyTable? get batchTable {
    final json = batchJson;
    if (json == null || batchLength <= 0) return null;
    try {
      final decoded = jsonDecode(utf8.decode(json));
      if (decoded is! Map<String, Object?>) return null;
      return readBatchTable(decoded, batchBinary ?? Uint8List(0), batchLength);
    } on FormatException {
      return null;
    }
  }

  /// This model with the batch table of the file it came in.
  TileModel withBatch(Uint8List? json, Uint8List? binary, int length) =>
      TileModel(
        glb,
        rtcCenter: rtcCenter,
        gltfOffset: gltfOffset,
        copyright: copyright,
        batchJson: json,
        batchBinary: binary,
        batchLength: length,
      );
}

/// One model drawn many times (an `.i3dm` file): trees, street lamps.
class InstancedModel {
  /// Creates an instanced model.
  InstancedModel({this.glb, this.uri, required this.transforms});

  /// The GLB bytes, when the model is inside the file.
  final Uint8List? glb;

  /// The address of the model, relative to the content file, when it is
  /// not.
  final String? uri;

  /// One 4x4 matrix (column-major) per copy, placing the model, already
  /// turned from glTF's y-up to z-up, in the tile's coordinates.
  final List<Float64List> transforms;
}

/// The points of a `.pnts` file.
class PointCloud {
  /// Creates a point cloud.
  PointCloud({
    required this.positions,
    this.colors,
    this.constantColor = const [0.3, 0.3, 0.3, 1],
    this.rtcCenter,
  });

  /// `x, y, z` per point, in the tile's coordinates.
  final Float32List positions;

  /// `r, g, b, a` per point (0 to 255), or null when all points share
  /// [constantColor].
  final Uint8List? colors;

  /// The color of every point when [colors] is null, 0 to 1.
  final List<double> constantColor;

  /// An offset in the tile's coordinates to add to every position.
  final List<double>? rtcCenter;

  /// The number of points.
  int get length => positions.length ~/ 3;
}

/// The Gaussian splats of a glTF model.
class SplatModel {
  /// Creates the splats of a model.
  SplatModel(this.splats, {this.rtcCenter, this.gltfOffset, this.copyright});

  /// The document and the buffers that hold them.
  final GltfSplats splats;

  /// See [TileModel.rtcCenter].
  final List<double>? rtcCenter;

  /// See [TileModel.gltfOffset].
  final List<double>? gltfOffset;

  /// See [TileModel.copyright].
  final String? copyright;
}

/// Everything found in a 3D Tiles content file.
class TileContents {
  /// The batched models and plain glTF models.
  final models = <TileModel>[];

  /// The instanced models.
  final instances = <InstancedModel>[];

  /// The point clouds.
  final points = <PointCloud>[];

  /// The Gaussian splats.
  final splats = <SplatModel>[];

  /// Whether the file held nothing that can be drawn.
  bool get isEmpty =>
      models.isEmpty && instances.isEmpty && points.isEmpty && splats.isEmpty;
}

/// Reads a 3D Tiles content file: `.b3dm` (batched 3D model), `.i3dm`
/// (instanced model), `.pnts` (point cloud), `.cmpt` (several of these) or a
/// plain `.glb`.
TileContents decodeTile(Uint8List bytes) {
  final contents = TileContents();
  _decode(bytes, contents);
  return contents;
}

/// Takes the Gaussian splats out of [model]: they are drawn another way than
/// its triangles. The model is what is left without them, null when that is
/// nothing.
({TileModel? model, SplatModel? splats}) separateSplats(TileModel model) {
  final chunk = _jsonChunk(model.glb);
  if (chunk == null || !_contains(chunk, '"KHR_gaussian_splatting"')) {
    return (model: model, splats: null);
  }
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(chunk));
  } on FormatException {
    // The importer says what is wrong with the file.
    return (model: model, splats: null);
  }
  if (json is! Map<String, Object?> || !hasGltfSplats(json)) {
    return (model: model, splats: null);
  }
  final splats = GltfSplats(json, [_binaryChunk(model.glb)]);
  return (
    model: splats.hasMeshes
        ? TileModel(
            _withJson(model.glb, splats.withoutSplats),
            rtcCenter: model.rtcCenter,
            gltfOffset: model.gltfOffset,
            copyright: model.copyright,
          )
        : null,
    splats: SplatModel(
      splats,
      rtcCenter: model.rtcCenter,
      gltfOffset: model.gltfOffset,
      copyright: model.copyright,
    ),
  );
}

/// The binary chunk of a GLB; empty when it has none.
Uint8List _binaryChunk(Uint8List glb) {
  final data = ByteData.sublistView(glb);
  final start = 20 + data.getUint32(12, Endian.little);
  if (start + 8 > glb.length) return Uint8List(0);
  final end = start + 8 + data.getUint32(start, Endian.little);
  if (end > glb.length) throw const FormatException('A GLB ends too early');
  return Uint8List.sublistView(glb, start + 8, end);
}

/// The glTF models of a 3D Tiles content file; see [decodeTile] for
/// everything in it.
List<TileModel> decodeTileContent(Uint8List bytes) => decodeTile(bytes).models;

/// The feature table of a tile format: its JSON and its binary part.
class _FeatureTable {
  _FeatureTable(this.json, this.binary);

  final Map<String, Object?> json;
  final Uint8List binary;

  int? integer(String name) => (json[name] as num?)?.toInt();

  List<double>? numbers(String name, int count) {
    final value = json[name];
    if (value is! List || value.length < count) return null;
    return [for (final v in value) (v as num).toDouble()];
  }

  /// The start of the binary values of [name], or null when it is absent.
  int? offset(String name) {
    final value = json[name];
    if (value is! Map) return null;
    return (value['byteOffset'] as num?)?.toInt();
  }

  /// [count] little-endian float32 values of [name].
  Float32List? floats(String name, int count) {
    final start = offset(name);
    if (start == null || start + count * 4 > binary.length) return null;
    final data = ByteData.sublistView(binary, start, start + count * 4);
    return Float32List.fromList([
      for (var i = 0; i < count; i++) data.getFloat32(i * 4, Endian.little),
    ]);
  }

  /// [count] little-endian uint16 values of [name].
  Uint16List? shorts(String name, int count) {
    final start = offset(name);
    if (start == null || start + count * 2 > binary.length) return null;
    final data = ByteData.sublistView(binary, start, start + count * 2);
    return Uint16List.fromList([
      for (var i = 0; i < count; i++) data.getUint16(i * 2, Endian.little),
    ]);
  }

  /// [count] bytes of [name].
  Uint8List? bytes(String name, int count) {
    final start = offset(name);
    if (start == null || start + count > binary.length) return null;
    return Uint8List.sublistView(binary, start, start + count);
  }

  /// `x, y, z` per item: `POSITION`, or `POSITION_QUANTIZED` spread over
  /// its volume.
  Float32List? positions(int count) {
    final plain = floats('POSITION', count * 3);
    if (plain != null) return plain;
    final quantized = shorts('POSITION_QUANTIZED', count * 3);
    final origin = numbers('QUANTIZED_VOLUME_OFFSET', 3);
    final scale = numbers('QUANTIZED_VOLUME_SCALE', 3);
    if (quantized == null || origin == null || scale == null) return null;
    final out = Float32List(count * 3);
    for (var i = 0; i < out.length; i++) {
      out[i] = origin[i % 3] + quantized[i] / 65535 * scale[i % 3];
    }
    return out;
  }
}

/// Reads the feature table that follows a header of [headerLength] bytes
/// whose lengths start at byte 12.
_FeatureTable? _featureTable(Uint8List bytes, int headerLength) {
  final data = ByteData.sublistView(bytes);
  final jsonLength = data.getUint32(12, Endian.little);
  final binaryLength = data.getUint32(16, Endian.little);
  if (headerLength + jsonLength + binaryLength > bytes.length) return null;
  Map<String, Object?> json = const {};
  if (jsonLength > 0) {
    try {
      final Object? decoded = jsonDecode(
        utf8.decode(
          Uint8List.sublistView(bytes, headerLength, headerLength + jsonLength),
        ),
      );
      if (decoded is Map<String, Object?>) json = decoded;
    } on FormatException {
      return null;
    }
  }
  final start = headerLength + jsonLength;
  return _FeatureTable(
    json,
    Uint8List.sublistView(bytes, start, start + binaryLength),
  );
}

/// A unit vector from its 16-bit octahedral encoding.
(double, double, double) _octDecode(int x, int y) {
  var fx = x / 65535 * 2 - 1, fy = y / 65535 * 2 - 1;
  final fz = 1 - fx.abs() - fy.abs();
  if (fz < 0) {
    final ox = fx;
    fx = (1 - fy.abs()) * (ox < 0 ? -1 : 1);
    fy = (1 - ox.abs()) * (fy < 0 ? -1 : 1);
  }
  final length = math.sqrt(fx * fx + fy * fy + fz * fz);
  return (fx / length, fy / length, fz / length);
}

InstancedModel? _instanced(Uint8List bytes) {
  if (bytes.length < 32) return null;
  final data = ByteData.sublistView(bytes);
  final table = _featureTable(bytes, 32);
  final count = table?.integer('INSTANCES_LENGTH');
  if (table == null || count == null || count <= 0) return null;
  final positions = table.positions(count);
  if (positions == null) return null;
  final rtc = table.numbers('RTC_CENTER', 3);

  final up = table.floats('NORMAL_UP', count * 3);
  final right = table.floats('NORMAL_RIGHT', count * 3);
  final upOct = table.shorts('NORMAL_UP_OCT32P', count * 2);
  final rightOct = table.shorts('NORMAL_RIGHT_OCT32P', count * 2);
  final scales = table.floats('SCALE', count);
  final scales3 = table.floats('SCALE_NON_UNIFORM', count * 3);
  final eastNorthUp = table.json['EAST_NORTH_UP'] == true;

  final transforms = <Float64List>[];
  for (var i = 0; i < count; i++) {
    final x = positions[i * 3] + (rtc?[0] ?? 0);
    final y = positions[i * 3 + 1] + (rtc?[1] ?? 0);
    final z = positions[i * 3 + 2] + (rtc?[2] ?? 0);
    // The columns of the rotation: where the model's x, y and z go.
    var rx = 1.0, ry = 0.0, rz = 0.0;
    var ux = 0.0, uy = 1.0, uz = 0.0;
    var hasFrame = false;
    if (up != null && right != null) {
      rx = right[i * 3];
      ry = right[i * 3 + 1];
      rz = right[i * 3 + 2];
      ux = up[i * 3];
      uy = up[i * 3 + 1];
      uz = up[i * 3 + 2];
      hasFrame = true;
    } else if (upOct != null && rightOct != null) {
      (rx, ry, rz) = _octDecode(rightOct[i * 2], rightOct[i * 2 + 1]);
      (ux, uy, uz) = _octDecode(upOct[i * 2], upOct[i * 2 + 1]);
      hasFrame = true;
    }
    var fx = ry * uz - rz * uy;
    var fy = rz * ux - rx * uz;
    var fz = rx * uy - ry * ux;
    if (!hasFrame && eastNorthUp && x * x + y * y + z * z > 1e6) {
      // East, north and up at the instance, which is in ECEF.
      final (lat, lon, _) = Wgs84.toGeodetic(x, y, z);
      final sinLat = math.sin(lat), cosLat = math.cos(lat);
      final sinLon = math.sin(lon), cosLon = math.cos(lon);
      rx = -sinLon;
      ry = cosLon;
      rz = 0;
      ux = -sinLat * cosLon;
      uy = -sinLat * sinLon;
      uz = cosLat;
      fx = cosLat * cosLon;
      fy = cosLat * sinLon;
      fz = sinLat;
    }
    final sx = scales3?[i * 3] ?? scales?[i] ?? 1.0;
    final sy = scales3?[i * 3 + 1] ?? scales?[i] ?? 1.0;
    final sz = scales3?[i * 3 + 2] ?? scales?[i] ?? 1.0;
    transforms.add(
      Float64List(16)
        ..[0] = rx * sx
        ..[1] = ry * sx
        ..[2] = rz * sx
        ..[4] = ux * sy
        ..[5] = uy * sy
        ..[6] = uz * sy
        ..[8] = fx * sz
        ..[9] = fy * sz
        ..[10] = fz * sz
        ..[12] = x
        ..[13] = y
        ..[14] = z
        ..[15] = 1,
    );
  }

  final batchJson = data.getUint32(20, Endian.little);
  final batchBinary = data.getUint32(24, Endian.little);
  final embedded = data.getUint32(28, Endian.little) == 1;
  final start =
      32 +
      data.getUint32(12, Endian.little) +
      data.getUint32(16, Endian.little) +
      batchJson +
      batchBinary;
  if (start >= bytes.length) return null;
  final payload = bytes.sublist(start);
  if (embedded) {
    return InstancedModel(glb: modernizeGlb(payload), transforms: transforms);
  }
  final uri = utf8
      .decode(payload, allowMalformed: true)
      .replaceAll('\u0000', '')
      .trim();
  return uri.isEmpty ? null : InstancedModel(uri: uri, transforms: transforms);
}

/// The points of a feature table that keeps them Draco-compressed
/// (`3DTILES_draco_point_compression`), or null when it does not or they
/// cannot be read.
PointCloud? _dracoPoints(_FeatureTable table, int count) {
  final extensions = table.json['extensions'];
  final extension = extensions is Map
      ? extensions['3DTILES_draco_point_compression']
      : null;
  if (extension is! Map) return null;
  final properties = extension['properties'];
  final start = (extension['byteOffset'] as num?)?.toInt() ?? 0;
  final length = (extension['byteLength'] as num?)?.toInt();
  if (properties is! Map ||
      length == null ||
      start < 0 ||
      start + length > table.binary.length) {
    return null;
  }
  final DracoPointCloud cloud;
  try {
    cloud = decodeDracoPointCloud(
      Uint8List.sublistView(table.binary, start, start + length),
    );
  } on FormatException {
    return null;
  }
  DracoPointAttribute? named(String name) {
    final id = properties[name];
    return id is num ? cloud.byId(id.toInt()) : null;
  }

  if (cloud.pointCount != count) return null;
  Float32List? positions;
  final plain = named('POSITION');
  final quantized = named('POSITION_QUANTIZED');
  if (plain != null && plain.components == 3) {
    final values = plain.values;
    positions = values is Float32List
        ? values
        : Float32List.fromList([for (final v in values) v.toDouble()]);
  } else if (quantized != null && quantized.components == 3) {
    final origin = table.numbers('QUANTIZED_VOLUME_OFFSET', 3);
    final scale = table.numbers('QUANTIZED_VOLUME_SCALE', 3);
    if (origin == null || scale == null) return null;
    positions = Float32List(count * 3);
    for (var i = 0; i < positions.length; i++) {
      positions[i] = origin[i % 3] + quantized.values[i] / 65535 * scale[i % 3];
    }
  }
  if (positions == null) return null;

  Uint8List? colors;
  final color = named('RGBA') ?? named('RGB');
  if (color != null && color.components >= 3) {
    final n = color.components;
    // Colors are bytes; fractions (0 to 1) are stretched to bytes.
    final fractions = color.dataType == DracoDataType.float32;
    colors = Uint8List(count * 4);
    for (var i = 0; i < count; i++) {
      for (var c = 0; c < 4; c++) {
        final value = c < n ? color.values[i * n + c] : (fractions ? 1 : 255);
        colors[i * 4 + c] = fractions
            ? (value * 255).round().clamp(0, 255)
            : value.toInt().clamp(0, 255);
      }
    }
  }
  final constant = table.numbers('CONSTANT_RGBA', 4);
  return PointCloud(
    positions: positions,
    colors: colors,
    constantColor: constant == null
        ? const [0.3, 0.3, 0.3, 1]
        : [for (final c in constant) c / 255],
    rtcCenter: table.numbers('RTC_CENTER', 3),
  );
}

PointCloud? _pointCloud(Uint8List bytes) {
  if (bytes.length < 28) return null;
  final table = _featureTable(bytes, 28);
  final count = table?.integer('POINTS_LENGTH');
  if (table == null || count == null || count <= 0) return null;
  // Compressed points are in a Draco stream; the places the table names
  // for them hold nothing that could be read instead.
  final extensions = table.json['extensions'];
  if (extensions is Map &&
      extensions.containsKey('3DTILES_draco_point_compression')) {
    return _dracoPoints(table, count);
  }
  final positions = table.positions(count);
  if (positions == null) return null;

  Uint8List? colors;
  final rgba = table.bytes('RGBA', count * 4);
  final rgb = table.bytes('RGB', count * 3);
  final rgb565 = table.shorts('RGB565', count);
  if (rgba != null) {
    colors = Uint8List.fromList(rgba);
  } else if (rgb != null) {
    colors = Uint8List(count * 4);
    for (var i = 0; i < count; i++) {
      colors[i * 4] = rgb[i * 3];
      colors[i * 4 + 1] = rgb[i * 3 + 1];
      colors[i * 4 + 2] = rgb[i * 3 + 2];
      colors[i * 4 + 3] = 255;
    }
  } else if (rgb565 != null) {
    colors = Uint8List(count * 4);
    for (var i = 0; i < count; i++) {
      final v = rgb565[i];
      colors[i * 4] = ((v >> 11) & 0x1F) * 255 ~/ 31;
      colors[i * 4 + 1] = ((v >> 5) & 0x3F) * 255 ~/ 63;
      colors[i * 4 + 2] = (v & 0x1F) * 255 ~/ 31;
      colors[i * 4 + 3] = 255;
    }
  }
  final constant = table.numbers('CONSTANT_RGBA', 4);
  return PointCloud(
    positions: positions,
    colors: colors,
    constantColor: constant == null
        ? const [0.3, 0.3, 0.3, 1]
        : [for (final c in constant) c / 255],
    rtcCenter: table.numbers('RTC_CENTER', 3),
  );
}

void _decode(Uint8List bytes, TileContents out) {
  if (bytes.length < 12) return;
  final data = ByteData.sublistView(bytes);
  final magic = String.fromCharCodes(bytes, 0, 4);
  switch (magic) {
    case 'i3dm':
      final instanced = _instanced(bytes);
      if (instanced != null) out.instances.add(instanced);
    case 'pnts':
      final cloud = _pointCloud(bytes);
      if (cloud != null) out.points.add(cloud);
    case 'glTF':
      final (:model, :splats) = separateSplats(prepareGlb(bytes));
      if (model != null) out.models.add(model);
      if (splats != null) out.splats.add(splats);
    case 'b3dm':
      if (bytes.length < 28) return;
      final featureJson = data.getUint32(12, Endian.little);
      final featureBinary = data.getUint32(16, Endian.little);
      final batchJson = data.getUint32(20, Endian.little);
      final batchBinary = data.getUint32(24, Endian.little);
      List<double>? rtc;
      var batchLength = 0;
      if (featureJson > 0) {
        try {
          final table = jsonDecode(
            utf8.decode(bytes.sublist(28, 28 + featureJson)),
          );
          final center = (table as Map<String, Object?>)['RTC_CENTER'];
          if (center is List && center.length == 3) {
            rtc = [for (final v in center) (v as num).toDouble()];
          }
          batchLength = (table['BATCH_LENGTH'] as num?)?.toInt() ?? 0;
        } on FormatException {
          // A malformed feature table: carry on without it.
        }
      }
      final tables = 28 + featureJson + featureBinary;
      final start = tables + batchJson + batchBinary;
      if (start >= bytes.length) return;
      // A copy, so the model owns bytes that start at offset zero.
      final (:model, :splats) = separateSplats(
        prepareGlb(bytes.sublist(start), rtcCenter: rtc),
      );
      if (splats != null) out.splats.add(splats);
      if (model == null) return;
      out.models.add(
        batchJson > 0 && batchLength > 0
            ? model.withBatch(
                bytes.sublist(tables, tables + batchJson),
                bytes.sublist(tables + batchJson, start),
                batchLength,
              )
            : model,
      );
    case 'cmpt':
      if (bytes.length < 16) return;
      final count = data.getUint32(12, Endian.little);
      var offset = 16;
      for (var i = 0; i < count && offset + 12 <= bytes.length; i++) {
        final length = data.getUint32(offset + 8, Endian.little);
        if (length < 12 || offset + length > bytes.length) break;
        _decode(bytes.sublist(offset, offset + length), out);
        offset += length;
      }
  }
}

/// The JSON chunk of a GLB, or null when [glb] is not one.
Uint8List? _jsonChunk(Uint8List glb) {
  if (glb.length < 20) return null;
  final data = ByteData.sublistView(glb);
  if (data.getUint32(0, Endian.little) != 0x46546C67) return null; // "glTF"
  final jsonLength = data.getUint32(12, Endian.little);
  if (data.getUint32(16, Endian.little) != 0x4E4F534A) return null; // "JSON"
  if (20 + jsonLength > glb.length) return null;
  return Uint8List.sublistView(glb, 20, 20 + jsonLength);
}

/// [glb] with its JSON chunk replaced by [json].
Uint8List _withJson(Uint8List glb, Map<String, Object?> json) {
  final data = ByteData.sublistView(glb);
  final jsonLength = data.getUint32(12, Endian.little);
  var text = utf8.encode(jsonEncode(json));
  final padding = (4 - text.length % 4) % 4;
  if (padding > 0) {
    text = Uint8List.fromList([
      ...text,
      for (var i = 0; i < padding; i++) 0x20,
    ]);
  }
  final rest = Uint8List.sublistView(glb, 20 + jsonLength);
  final out = Uint8List(20 + text.length + rest.length);
  ByteData.sublistView(out)
    ..setUint32(0, 0x46546C67, Endian.little)
    ..setUint32(4, data.getUint32(4, Endian.little), Endian.little)
    ..setUint32(8, out.length, Endian.little)
    ..setUint32(12, text.length, Endian.little)
    ..setUint32(16, 0x4E4F534A, Endian.little);
  out
    ..setAll(20, text)
    ..setAll(20 + text.length, rest);
  return out;
}

/// Replaces the materials of the retired `KHR_techniques_webgl` extension in
/// [json] with plain ones. Returns whether anything changed.
bool _replaceTechniques(Map<String, Object?> json) {
  for (final key in ['extensionsRequired', 'extensionsUsed']) {
    final list = json[key];
    if (list is List) {
      final kept = [
        for (final name in list)
          if (name != 'KHR_techniques_webgl') name,
      ];
      if (kept.isEmpty) {
        json.remove(key);
      } else {
        json[key] = kept;
      }
    }
  }
  final extensions = json['extensions'];
  if (extensions is Map) {
    extensions.remove('KHR_techniques_webgl');
    if (extensions.isEmpty) json.remove('extensions');
  }
  for (final material in (json['materials'] as List? ?? const [])) {
    if (material is! Map) continue;
    final own = material['extensions'];
    if (own is! Map) continue;
    final technique = own.remove('KHR_techniques_webgl');
    if (own.isEmpty) material.remove('extensions');
    if (technique is! Map || material['pbrMetallicRoughness'] != null) continue;
    final values = technique['values'];
    final diffuse = values is Map ? values['u_diffuse'] : null;
    material['pbrMetallicRoughness'] = <String, Object?>{
      // A texture, or a color.
      if (diffuse is Map && diffuse['index'] is num)
        'baseColorTexture': {
          'index': diffuse['index'],
          'texCoord': ?diffuse['texCoord'],
        }
      else if (diffuse is List && diffuse.length >= 3)
        'baseColorFactor': [...diffuse.take(4), if (diffuse.length == 3) 1],
      'metallicFactor': 0,
      'roughnessFactor': 1,
    };
  }
  return true;
}

/// How far from the origin a root node must be for its translation to be
/// taken off: beyond this, 32-bit numbers are coarser than a centimeter.
const double _farTranslation = 50000;

/// Takes a large translation off the root nodes of the scene in [json] and
/// returns it, or null when the scene is near its origin.
List<double>? _liftRootTranslation(Map<String, Object?> json) {
  final scenes = json['scenes'];
  final nodes = json['nodes'];
  if (scenes is! List || nodes is! List || scenes.isEmpty) return null;
  final index = (json['scene'] as num?)?.toInt() ?? 0;
  final scene = scenes[index.clamp(0, scenes.length - 1)];
  final roots = scene is Map ? scene['nodes'] : null;
  if (roots is! List) return null;

  List<double>? offset;
  for (final root in roots) {
    final node = root is num && root >= 0 && root < nodes.length
        ? nodes[root.toInt()]
        : null;
    if (node is! Map) continue;
    final matrix = node['matrix'], translation = node['translation'];
    final t = matrix is List && matrix.length == 16
        ? [for (var i = 12; i < 15; i++) (matrix[i] as num).toDouble()]
        : translation is List && translation.length == 3
        ? [for (final v in translation) (v as num).toDouble()]
        : null;
    if (t == null) continue;
    if (t[0].abs() + t[1].abs() + t[2].abs() > _farTranslation) {
      offset = t;
      break;
    }
  }
  if (offset == null) return null;
  for (final root in roots) {
    final node = root is num && root >= 0 && root < nodes.length
        ? nodes[root.toInt()]
        : null;
    if (node is! Map) continue;
    final matrix = node['matrix'], translation = node['translation'];
    if (matrix is List && matrix.length == 16) {
      node['matrix'] = [
        for (var i = 0; i < 16; i++)
          i >= 12 && i < 15 ? (matrix[i] as num) - offset[i - 12] : matrix[i],
      ];
    } else {
      node['translation'] = [
        for (var i = 0; i < 3; i++)
          (translation is List && translation.length == 3
                  ? (translation[i] as num).toDouble()
                  : 0.0) -
              offset[i],
      ];
    }
  }
  return offset;
}

/// Makes a GLB ready for the importer and reads what the map needs from it:
///
/// * materials of the retired `KHR_techniques_webgl` extension (shaders of
///   their own, common in older tilesets) become plain ones with the same
///   texture or color,
/// * a place on the globe stated in the root nodes is taken off and returned
///   as [TileModel.gltfOffset],
/// * the `CESIUM_RTC` center and the copyright are read.
///
/// A GLB that needs none of this is returned as it is.
TileModel prepareGlb(Uint8List glb, {List<double>? rtcCenter}) {
  final chunk = _jsonChunk(glb);
  if (chunk == null) return TileModel(glb, rtcCenter: rtcCenter);
  final techniques = _contains(chunk, 'KHR_techniques_webgl');
  final hasRtc = _contains(chunk, 'CESIUM_RTC');
  // A document is only parsed when something in it asks for it.
  if (!techniques &&
      !hasRtc &&
      !_contains(chunk, '"copyright"') &&
      !_contains(chunk, '"matrix"') &&
      !_contains(chunk, '"translation"')) {
    return TileModel(glb, rtcCenter: rtcCenter);
  }
  final Map<String, Object?> json;
  try {
    json = jsonDecode(utf8.decode(chunk)) as Map<String, Object?>;
  } on Object {
    return TileModel(glb, rtcCenter: rtcCenter);
  }
  var changed = false;
  if (techniques) changed = _replaceTechniques(json);
  List<double>? offset;
  try {
    offset = _liftRootTranslation(json);
  } on Object {
    offset = null;
  }
  if (offset != null) changed = true;

  var rtc = rtcCenter;
  if (rtc == null && hasRtc) {
    final extensions = json['extensions'];
    final extension = extensions is Map ? extensions['CESIUM_RTC'] : null;
    final center = extension is Map ? extension['center'] : null;
    if (center is List && center.length == 3) {
      rtc = [for (final v in center) (v as num).toDouble()];
    }
  }
  return TileModel(
    changed ? _withJson(glb, json) : glb,
    rtcCenter: rtc,
    gltfOffset: offset,
    copyright: _copyrightOf(json),
  );
}

/// The address of the schema of the properties of [glb], relative to its file,
/// when the `EXT_structural_metadata` extension keeps it in a file of its
/// own.
String? schemaUriOf(Uint8List glb) {
  final chunk = _jsonChunk(glb);
  if (chunk == null || !_contains(chunk, '"schemaUri"')) return null;
  try {
    final json = jsonDecode(utf8.decode(chunk));
    if (json case {
      'extensions': {
        'EXT_structural_metadata': {'schemaUri': final String uri},
      },
    } when uri.isNotEmpty) {
      return uri;
    }
  } on FormatException {
    // The importer says what is wrong with the file.
  }
  return null;
}

String? _copyrightOf(Object? json) {
  final asset = json is Map ? json['asset'] : null;
  final copyright = asset is Map ? asset['copyright'] : null;
  return copyright is String && copyright.isNotEmpty ? copyright : null;
}

/// The `asset.copyright` of a `.gltf` file, if it states one.
String? gltfCopyright(Uint8List bytes) {
  try {
    return _copyrightOf(jsonDecode(utf8.decode(bytes)));
  } on Object {
    return null;
  }
}

/// Rewrites a GLB whose materials are written with the retired
/// `KHR_techniques_webgl` extension so that it can be read; see
/// [prepareGlb]. Other GLBs are returned as they are.
Uint8List modernizeGlb(Uint8List glb) {
  final chunk = _jsonChunk(glb);
  if (chunk == null || !_contains(chunk, 'KHR_techniques_webgl')) return glb;
  final Map<String, Object?> json;
  try {
    json = jsonDecode(utf8.decode(chunk)) as Map<String, Object?>;
  } on Object {
    return glb;
  }
  _replaceTechniques(json);
  return _withJson(glb, json);
}

bool _contains(Uint8List haystack, String needle) {
  final codes = needle.codeUnits;
  outer:
  for (var i = 0; i + codes.length <= haystack.length; i++) {
    for (var j = 0; j < codes.length; j++) {
      if (haystack[i + j] != codes[j]) continue outer;
    }
    return true;
  }
  return false;
}
