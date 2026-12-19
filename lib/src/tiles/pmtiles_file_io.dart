import 'dart:io';
import 'dart:typed_data';

/// A PMTiles archive in a file on the device, read in parts.
class PMTilesFile {
  PMTilesFile._(this._file);

  final RandomAccessFile _file;

  // A file has one position: one read at a time.
  Future<void> _last = Future<void>.value();

  /// Opens the file at [path].
  static Future<PMTilesFile> open(String path) async =>
      PMTilesFile._(await File(path).open());

  /// [length] bytes from [offset]; fewer where the file ends.
  Future<Uint8List> read(int offset, int length) {
    final read = _last.then((_) async {
      await _file.setPosition(offset);
      return _file.read(length);
    });
    _last = read.then<void>((_) {}, onError: (Object _) {});
    return read;
  }

  /// Closes the file once the reads under way are done.
  Future<void> close() => _last.then((_) => _file.close());
}
