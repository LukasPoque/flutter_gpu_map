import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'map_cache_store.dart';

class _File {
  _File(this.path, this.bytes, this.regions, this.used);

  final String path;
  int bytes;
  Set<String> regions;

  /// A counter that grows with every use: the lowest is dropped first.
  int used;
}

/// A [MapCacheStore] in a folder of the file system: one file per entry.
///
/// ```dart
/// final store = FileCacheStore('${directory.path}/map');
/// ```
///
/// Entries of download regions are kept until their region is removed. The
/// others are dropped, least recently used first, once they take more than
/// [maxBytes]. The folder must be used by one store at a time.
class FileCacheStore implements MapCacheStore {
  /// Creates a store in [directory], which is made when it is missing.
  FileCacheStore(this.directory, {this.maxBytes = 512 << 20});

  /// The folder of the store.
  final String directory;

  /// How much room the passing entries may take, in bytes.
  final int maxBytes;

  // "FGMC" and a version.
  static const List<int> _magic = [0x46, 0x47, 0x4D, 0x43, 1];

  Future<Map<String, _File>>? _loading;
  int _passingBytes = 0;
  int _clock = 0;

  // Writes wait for each other, so that the index and the files agree.
  Future<void> _queue = Future.value();

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  // The file operations on one entry, by its name, still under way.
  final Map<String, Future<void>> _entryQueues = {};

  /// Runs [action] on the file of entry [name] when the earlier ones on it
  /// are done. Windows neither replaces nor deletes a file that is open, as
  /// POSIX systems do, so a read must not overlap a write of the same entry.
  Future<T> _onEntry<T>(String name, Future<T> Function() action) {
    final result = (_entryQueues[name] ?? Future<void>.value()).then(
      (_) => action(),
    );
    final done = result.then<void>((_) {}, onError: (_) {});
    _entryQueues[name] = done;
    done.then((_) {
      if (identical(_entryQueues[name], done)) _entryQueues.remove(name);
    });
    return result;
  }

  /// A name for [key] that is safe as a file name: 128 bits of hash.
  static String _nameOf(String key) {
    var a = 0xcbf29ce484222325, b = 0x84222325cbf29ce4;
    for (final unit in utf8.encode(key)) {
      a = (a ^ unit) * 0x100000001b3;
      b = (b ^ unit) * 0x1000000000163;
      b ^= b >>> 29;
    }
    // In halves: a whole 64-bit number prints with a sign.
    String half(int v) => v.toRadixString(16).padLeft(8, '0');
    String hex(int v) => half(v >>> 32) + half(v & 0xFFFFFFFF);
    return hex(a) + hex(b);
  }

  String _pathOf(String name) =>
      '$directory${Platform.pathSeparator}${name.substring(0, 2)}'
      '${Platform.pathSeparator}$name';

  /// Reads the header of an entry file: its key, time, status, headers and
  /// regions, and where the body starts.
  static (Map<String, Object?>, int)? _header(Uint8List bytes) {
    if (bytes.length < 9) return null;
    for (var i = 0; i < _magic.length; i++) {
      if (bytes[i] != _magic[i]) return null;
    }
    final length = ByteData.sublistView(bytes).getUint32(5, Endian.little);
    if (9 + length > bytes.length) return null;
    try {
      final Object? json = jsonDecode(
        utf8.decode(Uint8List.sublistView(bytes, 9, 9 + length)),
      );
      if (json is! Map<String, Object?>) return null;
      return (json, 9 + length);
    } on FormatException {
      return null;
    }
  }

  Future<Map<String, _File>> _open() {
    final known = _loading;
    if (known != null) return known;
    final loading = _loading = _index();
    // What failed (a folder that cannot be made yet) is tried again.
    loading.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_loading, loading)) _loading = null;
      },
    );
    return loading;
  }

  Future<Map<String, _File>> _index() async {
    final index = <String, _File>{};
    final root = Directory(directory);
    await root.create(recursive: true);
    final found = <(_File, DateTime)>[];
    await for (final item in root.list(recursive: true, followLinks: false)) {
      if (item is! File) continue;
      final name = item.uri.pathSegments.last;
      if (name.length != 32) {
        // What a write left behind when the app was stopped.
        if (name.endsWith('.part')) await item.delete().catchError((_) => item);
        continue;
      }
      try {
        // The header is at the start; the regions are in it.
        final handle = await item.open();
        final Uint8List head;
        try {
          final first = await handle.read(9);
          if (first.length < 9) continue;
          final length = ByteData.sublistView(
            first,
          ).getUint32(5, Endian.little);
          head = Uint8List.fromList([...first, ...await handle.read(length)]);
        } finally {
          await handle.close();
        }
        final header = _header(head);
        if (header == null) continue;
        final stat = await item.stat();
        final regions = {
          for (final r in (header.$1['regions'] as List? ?? const [])) '$r',
        };
        found.add((_File(item.path, stat.size, regions, 0), stat.modified));
        index[name] = found.last.$1;
      } on FileSystemException {
        continue;
      }
    }
    // Oldest first, as the order to drop them in.
    found.sort((x, y) => x.$2.compareTo(y.$2));
    for (final (file, _) in found) {
      file.used = ++_clock;
      if (file.regions.isEmpty) _passingBytes += file.bytes;
    }
    return index;
  }

  @override
  Future<MapCacheEntry?> read(String key) async {
    final index = await _open();
    final name = _nameOf(key);
    final file = index[name];
    if (file == null) return null;
    final Uint8List bytes;
    try {
      bytes = await _onEntry(name, () => File(file.path).readAsBytes());
    } on FileSystemException {
      return null;
    }
    final header = _header(bytes);
    // Another address with the same hash: as good as never.
    if (header == null || header.$1['key'] != key) return null;
    file.used = ++_clock;
    final (json, start) = header;
    return MapCacheEntry(
      bytes: Uint8List.sublistView(bytes, start),
      storedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['storedAt'] as num?)?.toInt() ?? 0,
      ),
      statusCode: (json['status'] as num?)?.toInt() ?? 200,
      headers: {
        for (final e in (json['headers'] as Map? ?? const {}).entries)
          '${e.key}': '${e.value}',
      },
    );
  }

  /// Writes the file of an entry; returns its size.
  Future<int> _put(
    String name,
    String key,
    MapCacheEntry entry,
    Set<String> regions,
  ) async {
    final header = utf8.encode(
      jsonEncode({
        'key': key,
        'storedAt': entry.storedAt.millisecondsSinceEpoch,
        'status': entry.statusCode,
        'headers': entry.headers,
        'regions': regions.toList()..sort(),
      }),
    );
    final length = ByteData(4)..setUint32(0, header.length, Endian.little);
    final path = _pathOf(name);
    await Directory(File(path).parent.path).create(recursive: true);
    // Written beside it and moved in place, so that a file is whole or
    // not there.
    final part = File('$path.part');
    final body = BytesBuilder(copy: false)
      ..add(_magic)
      ..add(length.buffer.asUint8List())
      ..add(header)
      ..add(entry.bytes);
    await part.writeAsBytes(body.takeBytes(), flush: false);
    await _onEntry(name, () => part.rename(path));
    return 9 + header.length + entry.bytes.length;
  }

  @override
  Future<void> write(String key, MapCacheEntry entry, {String? region}) =>
      _serial(() async {
        final index = await _open();
        final name = _nameOf(key);
        final before = index[name];
        final regions = {...?before?.regions, ?region};
        final size = await _put(name, key, entry, regions);
        if (before != null && before.regions.isEmpty) {
          _passingBytes -= before.bytes;
        }
        index[name] = _File(_pathOf(name), size, regions, ++_clock);
        if (regions.isEmpty) {
          _passingBytes += size;
          await _trim(index, keep: name);
        }
      });

  Future<void> _trim(Map<String, _File> index, {String? keep}) async {
    if (_passingBytes <= maxBytes) return;
    final passing = [
      for (final e in index.entries)
        if (e.value.regions.isEmpty && e.key != keep) e,
    ]..sort((x, y) => x.value.used.compareTo(y.value.used));
    for (final e in passing) {
      // Down to nine tenths, so that not every write has to drop one.
      if (_passingBytes <= maxBytes * 0.9) break;
      index.remove(e.key);
      _passingBytes -= e.value.bytes;
      await _delete(e.key, e.value.path);
    }
  }

  Future<void> _delete(String name, String path) async {
    try {
      await _onEntry(name, () => File(path).delete());
    } on FileSystemException {
      // Gone already.
    }
  }

  @override
  Future<void> remove(String key) => _serial(() async {
    final index = await _open();
    final name = _nameOf(key);
    final file = index.remove(name);
    if (file == null) return;
    if (file.regions.isEmpty) _passingBytes -= file.bytes;
    await _delete(name, file.path);
  });

  @override
  Future<List<MapCacheRegion>> regions() async {
    final index = await _open();
    final count = <String, int>{}, bytes = <String, int>{};
    for (final file in index.values) {
      for (final region in file.regions) {
        count[region] = (count[region] ?? 0) + 1;
        bytes[region] = (bytes[region] ?? 0) + file.bytes;
      }
    }
    return [
      for (final name in count.keys.toList()..sort())
        MapCacheRegion(name: name, entries: count[name]!, bytes: bytes[name]!),
    ];
  }

  @override
  Future<void> removeRegion(String region) => _serial(() async {
    final index = await _open();
    final names = [
      for (final e in index.entries)
        if (e.value.regions.contains(region)) e.key,
    ];
    for (final name in names) {
      final file = index[name]!;
      if (file.regions.length == 1) {
        index.remove(name);
        await _delete(name, file.path);
        continue;
      }
      // Still part of another region: only the list of regions changes.
      try {
        final bytes = await File(file.path).readAsBytes();
        final header = _header(bytes);
        if (header == null) continue;
        final (json, start) = header;
        file.regions = {...file.regions}..remove(region);
        await _put(
          name,
          '${json['key']}',
          MapCacheEntry(
            bytes: Uint8List.sublistView(bytes, start),
            storedAt: DateTime.fromMillisecondsSinceEpoch(
              (json['storedAt'] as num?)?.toInt() ?? 0,
            ),
            statusCode: (json['status'] as num?)?.toInt() ?? 200,
            headers: {
              for (final e in (json['headers'] as Map? ?? const {}).entries)
                '${e.key}': '${e.value}',
            },
          ),
          file.regions,
        );
      } on FileSystemException {
        continue;
      }
    }
  });

  @override
  Future<void> clear({bool regions = false}) => _serial(() async {
    final index = await _open();
    final names = [
      for (final e in index.entries)
        if (regions || e.value.regions.isEmpty) e.key,
    ];
    for (final name in names) {
      await _delete(name, index.remove(name)!.path);
    }
    _passingBytes = 0;
  });

  @override
  Future<int> size() async {
    final index = await _open();
    var sum = 0;
    for (final file in index.values) {
      sum += file.bytes;
    }
    return sum;
  }

  @override
  Future<void> close() => _queue;
}
