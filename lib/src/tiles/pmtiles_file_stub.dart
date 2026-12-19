import 'dart:typed_data';

import 'pmtiles.dart';

/// Where there are no files (the web): opening one fails.
class PMTilesFile {
  /// Fails: files cannot be read on this platform.
  static Future<PMTilesFile> open(String path) async =>
      throw const PMTilesException(
        'Files cannot be read on this platform: '
        'use PMTilesArchive.url or PMTilesArchive.bytes.',
        isUnsupported: true,
      );

  /// Never called: no file is ever open.
  Future<Uint8List> read(int offset, int length) =>
      throw UnsupportedError('No files on this platform');

  /// Nothing to close.
  Future<void> close() async {}
}
