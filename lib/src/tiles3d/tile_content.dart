import 'dart:convert';
import 'dart:typed_data';

/// A glTF binary found in a 3D Tiles content file.
class TileModel {
  /// Creates a model.
  TileModel(this.glb, {this.rtcCenter});

  /// The GLB bytes.
  final Uint8List glb;

  /// A "relative to center" offset in ECEF meters to add to every position,
  /// from a batched model's feature table or the `CESIUM_RTC` extension.
  final List<double>? rtcCenter;
}

/// Extracts the glTF models from a 3D Tiles content file: `.b3dm` (batched
/// 3D model), `.cmpt` (composite) or plain `.glb`.
///
/// Instanced models (`.i3dm`) and point clouds (`.pnts`) are skipped.
List<TileModel> decodeTileContent(Uint8List bytes) {
  final models = <TileModel>[];
  _decode(bytes, models);
  return models;
}

void _decode(Uint8List bytes, List<TileModel> out) {
  if (bytes.length < 12) return;
  final data = ByteData.sublistView(bytes);
  final magic = String.fromCharCodes(bytes, 0, 4);
  switch (magic) {
    case 'glTF':
      out.add(TileModel(bytes, rtcCenter: _cesiumRtc(bytes)));
    case 'b3dm':
      if (bytes.length < 28) return;
      final featureJson = data.getUint32(12, Endian.little);
      final featureBinary = data.getUint32(16, Endian.little);
      final batchJson = data.getUint32(20, Endian.little);
      final batchBinary = data.getUint32(24, Endian.little);
      List<double>? rtc;
      if (featureJson > 0) {
        try {
          final table = jsonDecode(
            utf8.decode(bytes.sublist(28, 28 + featureJson)),
          );
          final center = (table as Map<String, Object?>)['RTC_CENTER'];
          if (center is List && center.length == 3) {
            rtc = [for (final v in center) (v as num).toDouble()];
          }
        } on FormatException {
          // A malformed feature table: carry on without it.
        }
      }
      final start = 28 + featureJson + featureBinary + batchJson + batchBinary;
      if (start >= bytes.length) return;
      // A copy, so the model owns bytes that start at offset zero.
      final glb = bytes.sublist(start);
      out.add(TileModel(glb, rtcCenter: rtc ?? _cesiumRtc(glb)));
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

/// Reads the `CESIUM_RTC` extension of a GLB, if it has one.
List<double>? _cesiumRtc(Uint8List glb) {
  if (glb.length < 20) return null;
  final data = ByteData.sublistView(glb);
  final length = data.getUint32(12, Endian.little);
  if (data.getUint32(16, Endian.little) != 0x4E4F534A) return null; // "JSON"
  if (20 + length > glb.length) return null;
  final chunk = Uint8List.sublistView(glb, 20, 20 + length);
  // Avoid parsing megabytes of JSON for the common case.
  if (!_contains(chunk, 'CESIUM_RTC')) return null;
  try {
    final json = jsonDecode(utf8.decode(chunk)) as Map<String, Object?>;
    final extensions = json['extensions'] as Map<String, Object?>?;
    final rtc = extensions?['CESIUM_RTC'] as Map<String, Object?>?;
    final center = rtc?['center'];
    if (center is List && center.length == 3) {
      return [for (final v in center) (v as num).toDouble()];
    }
  } on Object {
    return null;
  }
  return null;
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
