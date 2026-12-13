import 'package:flutter/foundation.dart';

/// One answer of a server, as a [MapCacheStore] keeps it.
@immutable
class MapCacheEntry {
  /// Creates an entry.
  const MapCacheEntry({
    required this.bytes,
    required this.storedAt,
    this.statusCode = 200,
    this.headers = const {},
  });

  /// The body of the answer.
  final Uint8List bytes;

  /// When the answer was received, or last confirmed by the server.
  final DateTime storedAt;

  /// The HTTP status: 200, or 204 and 404 for "there is nothing here", which
  /// is worth remembering for tiles over the open sea.
  final int statusCode;

  /// The headers worth keeping (`content-type`, `etag`, `cache-control`).
  final Map<String, String> headers;

  /// This entry, received or confirmed at [storedAt].
  MapCacheEntry at(DateTime storedAt) => MapCacheEntry(
    bytes: bytes,
    storedAt: storedAt,
    statusCode: statusCode,
    headers: headers,
  );
}

/// What a [MapCacheStore] holds for one download region.
@immutable
class MapCacheRegion {
  /// Creates the description of a region.
  const MapCacheRegion({
    required this.name,
    required this.entries,
    required this.bytes,
  });

  /// The name the region was downloaded under.
  final String name;

  /// How many answers it holds.
  final int entries;

  /// Their size in bytes.
  final int bytes;
}

/// Where a `MapCache` keeps what it has downloaded: tiles, styles, sprites,
/// elevation, 3D Tiles, by the address they came from.
///
/// The package brings [MemoryCacheStore] and `FileCacheStore`. Implement
/// this class to keep map data anywhere else: a database, an archive that
/// ships with the app, the browser's storage.
///
/// An entry is either *passing*, there to save a download and dropped when
/// the store is full, or it belongs to one or more named *regions*, kept
/// until the region is removed: that is what offline use is built on.
abstract class MapCacheStore {
  /// The entry stored under [key], or null.
  Future<MapCacheEntry?> read(String key);

  /// Stores [entry] under [key]. With a [region] the entry is kept until
  /// that region (and every other region it belongs to) is removed; without
  /// one it may be dropped at any time to make room.
  Future<void> write(String key, MapCacheEntry entry, {String? region});

  /// Removes the entry under [key], whatever it belongs to.
  Future<void> remove(String key);

  /// The regions in the store.
  Future<List<MapCacheRegion>> regions();

  /// Removes [region]: its entries go, except those another region holds
  /// as well.
  Future<void> removeRegion(String region);

  /// Removes the passing entries, and with [regions] everything.
  Future<void> clear({bool regions = false});

  /// The size of everything in the store, in bytes.
  Future<int> size();

  /// Releases what the store holds open.
  Future<void> close();
}

class _Held {
  _Held(this.entry, this.regions);

  MapCacheEntry entry;
  final Set<String> regions;

  int get bytes => entry.bytes.length;
}

/// A [MapCacheStore] in memory: gone when the app ends. For tests, for the
/// web, and as a second-level cache in front of a slow store.
class MemoryCacheStore implements MapCacheStore {
  /// Creates a store that drops its least recently used passing entries
  /// once they take more than [maxBytes].
  MemoryCacheStore({this.maxBytes = 64 << 20});

  /// How much room the passing entries may take, in bytes.
  final int maxBytes;

  // In order of use, least recent first.
  final _entries = <String, _Held>{};
  int _passingBytes = 0;

  /// The number of entries, for tests.
  @visibleForTesting
  int get length => _entries.length;

  @override
  Future<MapCacheEntry?> read(String key) async {
    final held = _entries.remove(key);
    if (held == null) return null;
    _entries[key] = held;
    return held.entry;
  }

  @override
  Future<void> write(String key, MapCacheEntry entry, {String? region}) async {
    final before = _entries.remove(key);
    if (before != null && before.regions.isEmpty) _passingBytes -= before.bytes;
    final held = _Held(entry, {...?before?.regions, ?region});
    _entries[key] = held;
    if (held.regions.isEmpty) {
      _passingBytes += held.bytes;
      _trim();
    }
  }

  void _trim() {
    if (_passingBytes <= maxBytes) return;
    final keys = _entries.keys.toList();
    for (final key in keys) {
      if (_passingBytes <= maxBytes) break;
      final held = _entries[key]!;
      if (held.regions.isNotEmpty) continue;
      // The newest entry stays, however large it is.
      if (identical(key, keys.last)) break;
      _entries.remove(key);
      _passingBytes -= held.bytes;
    }
  }

  @override
  Future<void> remove(String key) async {
    final held = _entries.remove(key);
    if (held != null && held.regions.isEmpty) _passingBytes -= held.bytes;
  }

  @override
  Future<List<MapCacheRegion>> regions() async {
    final count = <String, int>{}, bytes = <String, int>{};
    for (final held in _entries.values) {
      for (final region in held.regions) {
        count[region] = (count[region] ?? 0) + 1;
        bytes[region] = (bytes[region] ?? 0) + held.bytes;
      }
    }
    return [
      for (final name in count.keys.toList()..sort())
        MapCacheRegion(name: name, entries: count[name]!, bytes: bytes[name]!),
    ];
  }

  @override
  Future<void> removeRegion(String region) async {
    _entries.removeWhere((key, held) {
      if (!held.regions.remove(region)) return false;
      return held.regions.isEmpty;
    });
  }

  @override
  Future<void> clear({bool regions = false}) async {
    if (regions) {
      _entries.clear();
    } else {
      _entries.removeWhere((key, held) => held.regions.isEmpty);
    }
    _passingBytes = 0;
  }

  @override
  Future<int> size() async {
    var sum = 0;
    for (final held in _entries.values) {
      sum += held.bytes;
    }
    return sum;
  }

  @override
  Future<void> close() async {}
}
