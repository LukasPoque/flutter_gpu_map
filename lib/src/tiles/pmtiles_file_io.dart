import 'dart:io';
import 'dart:math' as math;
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
      // No more than the file has: the system refuses a read of a broken
      // length in an archive, gigabytes long, with an error of its own.
      final count = math.min(length, await _file.length() - offset);
      if (count <= 0) return Uint8List(0);
      await _file.setPosition(offset);
      return _file.read(count);
    });
    _last = read.then<void>((_) {}, onError: (Object _) {});
    return read;
  }

  /// Closes the file once the reads under way are done.
  Future<void> close() => _last.then((_) => _file.close());
}
