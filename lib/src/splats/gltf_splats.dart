import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show SplatColorSpace, SplatData;

import '../tiles3d/ecef.dart';
import 'packed_splats.dart';
import 'spz.dart';
import 'splat_placement.dart';

const _extension = 'KHR_gaussian_splatting';

/// The extensions that hold the splats as a file in the SPZ format.
const _spzExtensions = [
  'KHR_gaussian_splatting_compression_spz_2',
  'KHR_gaussian_splatting_compression_spz',
];

/// Splats of a glTF file (`KHR_gaussian_splatting`): its document and its
/// buffers. Plain data, for an isolate.
class GltfSplats {
  /// Creates the description of the splats in [json] and [buffers].
  GltfSplats(this.json, this.buffers);

  /// The glTF document.
  final Map<String, Object?> json;

  /// The bytes of its buffers.
  final List<Uint8List> buffers;

  /// Whether the file draws triangles too.
  bool get hasMeshes => _primitives(json).any((p) => !_isSplats(p));

  /// The document without its splats, for the importer of the engine,
  /// which refuses extensions that it does not know.
  Map<String, Object?> get withoutSplats {
    final copy = jsonDecode(jsonEncode(json)) as Map<String, Object?>;
    for (final key in const ['extensionsUsed', 'extensionsRequired']) {
      if (copy[key] case final List<Object?> names) {
        names.removeWhere((name) => '$name'.startsWith(_extension));
        if (names.isEmpty) copy.remove(key);
      }
    }
    final empty = <int>{};
    final meshes = copy['meshes'] as List? ?? const [];
    for (var i = 0; i < meshes.length; i++) {
      if (meshes[i] case {'primitives': final List<Object?> primitives}) {
        primitives.removeWhere(_isSplats);
        if (primitives.isEmpty) empty.add(i);
      }
    }
    for (final node in copy['nodes'] as List? ?? const []) {
      if (node is Map && empty.contains(node['mesh'])) node.remove('mesh');
    }
    return copy;
  }

  static Iterable<Object?> _primitives(Map<String, Object?> json) sync* {
    for (final mesh in json['meshes'] as List? ?? const []) {
      if (mesh case {'primitives': final List<Object?> primitives}) {
        yield* primitives;
      }
    }
  }
}

bool _isSplats(Object? primitive) => switch (primitive) {
  {'extensions': {_extension: Map<Object?, Object?> _}} => true,
  _ => false,
};

/// Whether the glTF document [json] draws splats.
bool hasGltfSplats(Map<String, Object?> json) =>
    GltfSplats._primitives(json).any(_isSplats);

/// The splats of the `.gltf` file [bytes], with the buffers it names read by
/// [read]; null when it has none.
Future<GltfSplats?> gltfFileSplats(
  Uint8List bytes,
  Future<Uint8List> Function(String name) read,
) async {
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    return null; // The importer says what is wrong with it.
  }
  if (json is! Map<String, Object?> || !hasGltfSplats(json)) return null;
  Future<Uint8List> buffer(Object? buffer) async {
    final name = buffer is Map ? buffer['uri'] : null;
    if (name is! String) return Uint8List(0);
    if (name.startsWith('data:')) return UriData.parse(name).contentAsBytes();
    return read(Uri.decodeFull(name));
  }

  return GltfSplats(json, [
    for (final each in json['buffers'] as List? ?? const []) await buffer(each),
  ]);
}

/// The splats of [splats] where [matrix] puts the model, all in one set,
/// with the space their colors are in. Null when there are none to see.
///
/// Splats of different color spaces in one file are drawn in that of the
/// first.
Future<(SplatData, SplatColorSpace)?> readGltfSplats(
  GltfSplats splats,
  Float64List matrix, {
  int maxShDegree = maxDrawnShDegree,
  (double, double, double) Function(double x, double y, double z)? project,
}) async {
  final json = splats.json;
  final parts = <SplatData>[];
  SplatColorSpace? space;
  final reader = _Reader(json, splats.buffers);
  final nodes = json['nodes'] as List? ?? const [];
  final meshes = json['meshes'] as List? ?? const [];

  Future<void> visit(int index, Float64List parent, int depth) async {
    if (index < 0 || index >= nodes.length || depth > 64) return;
    final node = nodes[index] as Map<String, Object?>;
    final transform = Mat4d.multiply(parent, _nodeMatrix(node));
    final mesh = node['mesh'];
    if (mesh is int && mesh >= 0 && mesh < meshes.length) {
      for (final primitive in (meshes[mesh] as Map)['primitives'] as List) {
        if (!_isSplats(primitive)) continue;
        final extension =
            ((primitive as Map)['extensions'] as Map)[_extension]
                as Map<String, Object?>;
        final data = await reader.read(primitive, extension, maxShDegree);
        if (data.count == 0) continue;
        placeSplats(data, transform, project: project);
        parts.add(data);
        space ??= extension['colorSpace'] == 'lin_rec709_display'
            ? SplatColorSpace.linear
            : SplatColorSpace.displayReferred;
      }
    }
    for (final child in node['children'] as List? ?? const []) {
      await visit((child as num).toInt(), transform, depth + 1);
    }
  }

  try {
    final scenes = json['scenes'] as List? ?? const [];
    final scene = (json['scene'] as num?)?.toInt() ?? 0;
    final roots = scene >= 0 && scene < scenes.length
        ? (scenes[scene] as Map)['nodes'] as List? ?? const []
        : const <Object?>[];
    for (final root in roots) {
      await visit((root as num).toInt(), matrix, 0);
    }
  } on FormatException {
    rethrow;
  } on Object catch (error) {
    throw FormatException('Broken splats in a glTF file: $error');
  }
  if (parts.isEmpty) return null;
  return (joinSplats(parts), space!);
}

/// All of [parts] in one set, with the least view-dependent color of them
/// that fits.
SplatData joinSplats(List<SplatData> parts) {
  final count = parts.fold(0, (sum, part) => sum + part.count);
  if (count > maxSplatsPerFile) {
    throw FormatException('Too many splats in one file: $count');
  }
  final degree = fittingShDegree(
    count,
    parts.map((part) => part.shDegree).reduce(math.min),
  );
  if (parts.length == 1 && parts.first.shDegree == degree) return parts.first;
  final out = SplatData.zeroed(count, shDegree: degree);
  final sh = out.sh;
  final kept = SplatData.shRestCoeffCount(degree) * 3;
  var at = 0;
  for (final part in parts) {
    out.positions.setAll(at * 3, part.positions);
    out.scales.setAll(at * 3, part.scales);
    out.rotations.setAll(at * 4, part.rotations);
    out.colors.setAll(at * 3, part.colors);
    out.opacities.setAll(at, part.opacities);
    if (sh != null) {
      final from = part.sh!;
      final stride = SplatData.shRestCoeffCount(part.shDegree) * 3;
      for (var i = 0; i < part.count; i++) {
        sh.setRange((at + i) * kept, (at + i + 1) * kept, from, i * stride);
      }
    }
    at += part.count;
  }
  return out;
}

Float64List _nodeMatrix(Map<String, Object?> node) {
  List<double>? numbers(String key, int length) => switch (node[key]) {
    final List<Object?> list when list.length == length => [
      for (final v in list) (v as num).toDouble(),
    ],
    _ => null,
  };
  final matrix = numbers('matrix', 16);
  if (matrix != null) return Float64List.fromList(matrix);
  final t = numbers('translation', 3) ?? const [0, 0, 0];
  final r = numbers('rotation', 4) ?? const [0, 0, 0, 1];
  final s = numbers('scale', 3) ?? const [1, 1, 1];
  final x = r[0], y = r[1], z = r[2], w = r[3];
  return Float64List.fromList([
    (1 - 2 * (y * y + z * z)) * s[0],
    2 * (x * y + w * z) * s[0],
    2 * (x * z - w * y) * s[0],
    0,
    2 * (x * y - w * z) * s[1],
    (1 - 2 * (x * x + z * z)) * s[1],
    2 * (y * z + w * x) * s[1],
    0,
    2 * (x * z + w * y) * s[2],
    2 * (y * z - w * x) * s[2],
    (1 - 2 * (x * x + y * y)) * s[2],
    0,
    t[0], t[1], t[2], 1, //
  ]);
}

class _Reader {
  _Reader(this.json, this.buffers);

  final Map<String, Object?> json;
  final List<Uint8List> buffers;

  Uint8List _view(int index) {
    final view = (json['bufferViews'] as List)[index] as Map<String, Object?>;
    final extensions = view['extensions'];
    if (extensions is Map && extensions.isNotEmpty) {
      throw FormatException(
        'Splats compressed with ${extensions.keys.first} are not supported',
      );
    }
    final buffer = buffers[(view['buffer'] as num).toInt()];
    final start = (view['byteOffset'] as num?)?.toInt() ?? 0;
    final length = (view['byteLength'] as num).toInt();
    if (start < 0 || length < 0 || start + length > buffer.length) {
      throw const FormatException('A glTF buffer ends too early');
    }
    return Uint8List.sublistView(buffer, start, start + length);
  }

  Future<SplatData> read(
    Map<Object?, Object?> primitive,
    Map<String, Object?> extension,
    int maxShDegree,
  ) async {
    final compressions = extension['extensions'];
    if (compressions is Map) {
      for (final name in _spzExtensions) {
        if (compressions[name] case {'bufferView': final num view}) {
          return decodeSpz(_view(view.toInt()), maxShDegree: maxShDegree);
        }
      }
    }
    final attributes = primitive['attributes'] as Map<String, Object?>;
    final accessors = json['accessors'] as List;
    // Splats in a compression that is not known name accessors that hold
    // nothing.
    String unread() => compressions is Map && compressions.isNotEmpty
        ? 'Splats compressed with ${compressions.keys.first} are not supported'
        : 'Splats without their data';
    Float32List values(String name, int components, int count) {
      final index = attributes[name];
      if (index is! num) throw FormatException('${unread()}: no $name');
      final accessor = accessors[index.toInt()] as Map<String, Object?>;
      if (accessor['bufferView'] == null) throw FormatException(unread());
      if (accessor['sparse'] != null) {
        throw const FormatException('Sparse splats are not supported');
      }
      return _floats(accessor, components, count);
    }

    final position = attributes['POSITION'];
    if (position is! num) {
      throw const FormatException('Splats without a POSITION');
    }
    final count = ((accessors[position.toInt()] as Map)['count'] as num)
        .toInt();
    if (count < 0 || count > maxSplatsPerFile) {
      throw FormatException('Too many splats in one file: $count');
    }
    final positions = values('POSITION', 3, count);
    final rotations = values('$_extension:ROTATION', 4, count);
    final scales = values('$_extension:SCALE', 3, count);
    final opacities = values('$_extension:OPACITY', 1, count);
    final colors = values('$_extension:SH_DEGREE_0_COEF_0', 3, count);
    var degree = 0;
    final harmonics = <Float32List>[];
    while (degree < math.min(maxShDegree, maxDrawnShDegree)) {
      final names = [
        for (var c = 0; c < degree * 2 + 3; c++)
          '$_extension:SH_DEGREE_${degree + 1}_COEF_$c',
      ];
      if (!names.every(attributes.containsKey)) break;
      harmonics.addAll([for (final name in names) values(name, 3, count)]);
      degree++;
    }

    const visible = 1 / 255;
    var kept = 0;
    for (final opacity in opacities) {
      if (opacity >= visible) kept++;
    }
    final out = SplatData.zeroed(kept, shDegree: degree);
    final sh = out.sh;
    var to = 0;
    for (var i = 0; i < count; i++) {
      if (!(opacities[i] >= visible)) continue;
      out.opacities[to] = math.min(opacities[i], 1);
      var square = 0.0;
      for (var c = 0; c < 4; c++) {
        square += rotations[i * 4 + c] * rotations[i * 4 + c];
      }
      final f = square > 0 ? 1 / math.sqrt(square) : 0.0;
      for (var c = 0; c < 4; c++) {
        out.rotations[to * 4 + c] = square > 0
            ? rotations[i * 4 + c] * f
            : (c == 3 ? 1 : 0);
      }
      for (var c = 0; c < 3; c++) {
        out.positions[to * 3 + c] = positions[i * 3 + c];
        out.scales[to * 3 + c] = scales[i * 3 + c];
        out.colors[to * 3 + c] = colors[i * 3 + c] * 0.2820947917738781 + 0.5;
        if (sh != null) {
          for (var h = 0; h < harmonics.length; h++) {
            sh[(to * harmonics.length + h) * 3 + c] = harmonics[h][i * 3 + c];
          }
        }
      }
      to++;
    }
    return out;
  }

  Float32List _floats(
    Map<String, Object?> accessor,
    int components,
    int count,
  ) {
    const types = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4};
    if (types[accessor['type']] != components || accessor['count'] != count) {
      throw const FormatException('Splats whose values do not fit together');
    }
    final type = (accessor['componentType'] as num).toInt();
    final size = switch (type) {
      5120 || 5121 => 1,
      5122 || 5123 => 2,
      5126 => 4,
      _ => throw FormatException('Splats with values of the kind $type'),
    };
    final view = _view((accessor['bufferView'] as num).toInt());
    final views = json['bufferViews'] as List;
    final stride =
        ((views[(accessor['bufferView'] as num).toInt()] as Map)['byteStride']
                as num?)
            ?.toInt() ??
        size * components;
    final start = (accessor['byteOffset'] as num?)?.toInt() ?? 0;
    if (count > 0 &&
        (start < 0 ||
            stride < size * components ||
            start + stride * (count - 1) + size * components > view.length)) {
      throw const FormatException('A glTF buffer ends too early');
    }
    final data = ByteData.sublistView(view);
    final normalized = accessor['normalized'] == true;
    final out = Float32List(count * components);
    for (var i = 0; i < count; i++) {
      for (var c = 0; c < components; c++) {
        final at = start + i * stride + c * size;
        out[i * components + c] = switch (type) {
          5120 =>
            normalized
                ? math.max(data.getInt8(at) / 127, -1)
                : data.getInt8(at).toDouble(),
          5121 => normalized ? data.getUint8(at) / 255 : data.getUint8(at) / 1,
          5122 =>
            normalized
                ? math.max(data.getInt16(at, Endian.little) / 32767, -1)
                : data.getInt16(at, Endian.little).toDouble(),
          5123 =>
            normalized
                ? data.getUint16(at, Endian.little) / 65535
                : data.getUint16(at, Endian.little) / 1,
          _ => data.getFloat32(at, Endian.little),
        };
      }
    }
    return out;
  }
}
