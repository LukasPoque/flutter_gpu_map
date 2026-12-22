import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show SplatData;

import '../tiles/gunzip.dart';

/// The most splats a file may claim to hold. More do not fit into the
/// textures they are drawn from.
const int maxSplatsPerFile = 4096 * 4096 ~/ 4;

/// The highest degree of spherical harmonics that is drawn.
const int maxDrawnShDegree = 2;

const double _colorScale = 0.15;
const double _sh0 = 0.28209479177387814;

/// Reads Gaussian splats in the [SPZ](https://github.com/nianticlabs/spz)
/// format, versions 1 to 3 (compressed with gzip): the format of
/// `KHR_gaussian_splatting_compression_spz_2`.
///
/// Positions, turns and spherical harmonics are given as they are in the
/// file, in its own axes. View-dependent color is read up to
/// [maxShDegree]. Splats too faint to be seen are left out.
///
/// Throws a [FormatException] for anything else, also for version 4, which
/// is compressed with zstd.
Future<SplatData> decodeSpz(
  Uint8List bytes, {
  int maxShDegree = maxDrawnShDegree,
}) async {
  if (bytes.length >= 4 && _magicAt(bytes)) {
    throw const FormatException(
      'SPZ version 4 (compressed with zstd) is not supported; '
      'save the splats as version 3',
    );
  }
  if (bytes.length < 2 || bytes[0] != 0x1f || bytes[1] != 0x8b) {
    throw const FormatException('Not an SPZ file');
  }
  final Uint8List data;
  try {
    data = await gunzip(bytes);
  } on Object {
    throw const FormatException('The SPZ data cannot be unpacked');
  }
  return parseSpz(data, maxShDegree: maxShDegree);
}

bool _magicAt(Uint8List bytes) =>
    bytes[0] == 0x4e &&
    bytes[1] == 0x47 &&
    bytes[2] == 0x53 &&
    bytes[3] == 0x50;

/// Reads the unpacked bytes of an SPZ file; see [decodeSpz].
SplatData parseSpz(Uint8List data, {int maxShDegree = maxDrawnShDegree}) {
  if (data.length < 16 || !_magicAt(data)) {
    throw const FormatException('Not an SPZ file');
  }
  final header = ByteData.sublistView(data, 0, 16);
  final version = header.getUint32(4, Endian.little);
  if (version < 1 || version > 3) {
    throw FormatException('SPZ version $version is not supported');
  }
  final total = header.getUint32(8, Endian.little);
  final fileDegree = header.getUint8(12);
  final fractionalBits = header.getUint8(13);
  if (fileDegree > 3) {
    throw FormatException(
      'SPZ with spherical harmonics of $fileDegree degrees',
    );
  }
  if (total > maxSplatsPerFile) {
    throw FormatException('Too many splats in one file: $total');
  }
  if (fractionalBits > 24) {
    throw const FormatException('SPZ with a broken header');
  }

  final positionSize = version == 1 ? 6 : 9;
  final rotationSize = version >= 3 ? 4 : 3;
  final fileCoefficients = SplatData.shRestCoeffCount(fileDegree);
  final alphas = 16 + total * positionSize;
  final colors = alphas + total;
  final scales = colors + total * 3;
  final rotations = scales + total * 3;
  final harmonics = rotations + total * rotationSize;
  if (harmonics + total * fileCoefficients * 3 > data.length) {
    throw const FormatException('The SPZ data ends too early');
  }

  // An opacity of 0 is all that is below the least that can be seen.
  var kept = 0;
  for (var i = 0; i < total; i++) {
    if (data[alphas + i] > 0) kept++;
  }
  final degree = math.min(math.min(fileDegree, maxShDegree), maxDrawnShDegree);
  final out = SplatData.zeroed(kept, shDegree: degree);
  final view = ByteData.sublistView(data);
  final sh = out.sh;
  final coefficients = SplatData.shRestCoeffCount(degree) * 3;
  final unit = 1 / (1 << fractionalBits);
  final scaleOf = Float32List(256);
  final colorOf = Float32List(256);
  for (var i = 0; i < 256; i++) {
    scaleOf[i] = math.exp(i / 16 - 10);
    colorOf[i] = (i / 255 - 0.5) / _colorScale * _sh0 + 0.5;
  }

  var to = 0;
  for (var i = 0; i < total; i++) {
    final alpha = data[alphas + i];
    if (alpha == 0) continue;
    final to3 = to * 3, to4 = to * 4, from3 = i * 3;
    out.opacities[to] = alpha / 255;
    for (var c = 0; c < 3; c++) {
      if (version == 1) {
        out.positions[to3 + c] = _half(
          view.getUint16(16 + (from3 + c) * 2, Endian.little),
        );
      } else {
        final at = 16 + (from3 + c) * 3;
        var fixed = data[at] | data[at + 1] << 8 | data[at + 2] << 16;
        if (fixed >= 0x800000) fixed -= 0x1000000;
        out.positions[to3 + c] = fixed * unit;
      }
      out.colors[to3 + c] = colorOf[data[colors + from3 + c]];
      out.scales[to3 + c] = scaleOf[data[scales + from3 + c]];
    }
    final at = rotations + i * rotationSize;
    if (version >= 3) {
      _smallestThree(view.getUint32(at, Endian.little), out.rotations, to4);
    } else {
      _firstThree(data, at, out.rotations, to4);
    }
    if (sh != null) {
      final from = harmonics + i * fileCoefficients * 3;
      for (var c = 0; c < coefficients; c++) {
        sh[to * coefficients + c] = (data[from + c] - 128) / 128;
      }
    }
    to++;
  }
  return out;
}

/// A turn from its three smallest parts: two bits name the largest one,
/// then ten bits for each of the others, a sign and a size.
void _smallestThree(int packed, Float32List out, int at) {
  // Not a shift: 32 bits do not fit a number the browser can shift.
  final largest = packed ~/ 0x40000000;
  var rest = packed % 0x40000000;
  var sum = 0.0;
  for (var i = 3; i >= 0; i--) {
    if (i == largest) continue;
    final size = (rest & 0x1ff) / 0x1ff * math.sqrt1_2;
    final value = (rest & 0x200) != 0 ? -size : size;
    rest >>= 10;
    out[at + i] = value;
    sum += value * value;
  }
  out[at + largest] = math.sqrt(math.max(0, 1 - sum));
}

/// A turn from its x, y and z, a byte each; w is not negative.
void _firstThree(Uint8List data, int from, Float32List out, int at) {
  var x = data[from] / 127.5 - 1;
  var y = data[from + 1] / 127.5 - 1;
  var z = data[from + 2] / 127.5 - 1;
  final sum = x * x + y * y + z * z;
  if (sum > 1) {
    // Rounding: a turn is of length 1.
    final f = 1 / math.sqrt(sum);
    x *= f;
    y *= f;
    z *= f;
  }
  out[at] = x;
  out[at + 1] = y;
  out[at + 2] = z;
  out[at + 3] = math.sqrt(math.max(0, 1 - sum));
}

double _half(int bits) {
  final sign = (bits & 0x8000) != 0 ? -1.0 : 1.0;
  final exponent = (bits >> 10) & 0x1f;
  final mantissa = bits & 0x3ff;
  if (exponent == 0) return sign * mantissa / 1024 / 16384;
  if (exponent == 31) return 0; // Infinity and NaN are no places.
  return sign * (1 + mantissa / 1024) * math.pow(2, exponent - 15);
}
