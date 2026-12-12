import 'dart:io' as io;
import 'dart:typed_data';

/// Decompresses gzip [bytes].
Future<Uint8List> gunzip(Uint8List bytes) async {
  final out = io.gzip.decode(bytes);
  return out is Uint8List ? out : Uint8List.fromList(out);
}
