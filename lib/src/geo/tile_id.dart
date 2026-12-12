import 'package:flutter/foundation.dart';

import 'lat_lng.dart';
import 'web_mercator.dart';

/// A tile address in the XYZ ("slippy map") scheme: `y` grows south.
@immutable
class TileId {
  /// Creates the tile at zoom [z], column [x] and row [y].
  const TileId(this.z, this.x, this.y);

  /// Zoom level; the world is `2^z` tiles wide.
  final int z;

  /// Column, `0` at 180°W.
  final int x;

  /// Row, `0` at the top (north).
  final int y;

  /// The tile one zoom level up that contains this one.
  TileId get parent => TileId(z - 1, x >> 1, y >> 1);

  /// The ancestor of this tile at zoom [zoom] (which must not exceed [z]).
  TileId ancestorAt(int zoom) {
    assert(zoom <= z);
    final d = z - zoom;
    return TileId(zoom, x >> d, y >> d);
  }

  /// The four tiles one zoom level down that this tile covers.
  List<TileId> get children => [
    TileId(z + 1, x * 2, y * 2),
    TileId(z + 1, x * 2 + 1, y * 2),
    TileId(z + 1, x * 2, y * 2 + 1),
    TileId(z + 1, x * 2 + 1, y * 2 + 1),
  ];

  /// Whether this tile is [other] or lies inside it.
  bool isDescendantOrSelf(TileId other) {
    if (other.z > z) return false;
    final d = z - other.z;
    return (x >> d) == other.x && (y >> d) == other.y;
  }

  /// Whether the address is inside the tile pyramid.
  bool get isValid =>
      z >= 0 && x >= 0 && y >= 0 && x < (1 << z) && y < (1 << z);

  /// The west edge in normalized Mercator.
  double get minX => x / (1 << z);

  /// The north edge in normalized Mercator.
  double get minY => y / (1 << z);

  /// The side length in normalized Mercator.
  double get span => 1.0 / (1 << z);

  /// The geographic bounds this tile covers.
  LatLngBounds get bounds {
    final s = span;
    return LatLngBounds(
      southwest: WebMercator.unproject(minX, minY + s),
      northeast: WebMercator.unproject(minX + s, minY),
    );
  }

  /// The tile at zoom [z] containing [latLng].
  static TileId fromLatLng(LatLng latLng, int z) {
    final n = 1 << z;
    final p = WebMercator.project(latLng.wrapped);
    return TileId(
      z,
      (p.x * n).floor().clamp(0, n - 1),
      (p.y * n).floor().clamp(0, n - 1),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TileId && other.z == z && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(z, x, y);

  @override
  String toString() => '$z/$x/$y';
}
