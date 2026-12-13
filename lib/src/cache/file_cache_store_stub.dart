import 'map_cache_store.dart';

/// A [MapCacheStore] in a folder of the file system. Not available on the
/// web, which has no file system: use [MemoryCacheStore] or a store of your
/// own there.
class FileCacheStore implements MapCacheStore {
  /// Throws: there are no files on this platform.
  FileCacheStore(String directory, {int maxBytes = 512 << 20}) {
    throw UnsupportedError('FileCacheStore needs a file system');
  }

  /// The folder of the store.
  String get directory => throw UnsupportedError('no file system');

  /// How much room the passing entries may take, in bytes.
  int get maxBytes => throw UnsupportedError('no file system');

  @override
  Future<MapCacheEntry?> read(String key) => throw UnimplementedError();

  @override
  Future<void> write(String key, MapCacheEntry entry, {String? region}) =>
      throw UnimplementedError();

  @override
  Future<void> remove(String key) => throw UnimplementedError();

  @override
  Future<List<MapCacheRegion>> regions() => throw UnimplementedError();

  @override
  Future<void> removeRegion(String region) => throw UnimplementedError();

  @override
  Future<void> clear({bool regions = false}) => throw UnimplementedError();

  @override
  Future<int> size() => throw UnimplementedError();

  @override
  Future<void> close() => throw UnimplementedError();
}
