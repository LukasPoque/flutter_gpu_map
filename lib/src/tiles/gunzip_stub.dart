import 'dart:typed_data';

/// Decompresses gzip [bytes].
Future<Uint8List> gunzip(Uint8List bytes) =>
    throw UnsupportedError('gzip is not available on this platform');
