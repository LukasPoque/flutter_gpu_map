import 'dart:typed_data';

// The engine sorts each of its splat sets in an isolate of its own. A map
// with a tileset of splats has hundreds of them, so they are sorted here,
// with the engine's own sort.
// ignore: implementation_imports
import 'package:flutter_scene/src/splats/splat_sorter.dart'
    show sortSplatsBackToFront;

import 'splat_sorter_stub.dart'
    if (dart.library.io) 'splat_sorter_io.dart'
    as platform;

/// Puts splats in the order in which they are drawn: from back to front.
///
/// It keeps the places of many sets of splats, so that a sort sends no more
/// than a direction one way and the order the other way.
abstract interface class SplatSorter {
  /// Sorts on the calling thread.
  factory SplatSorter.inline() = _InlineSorter;

  /// The sorter of the app: off the UI thread where there are isolates.
  static final SplatSorter shared = platform.createSplatSorter();

  /// Takes a set of splats, given their places (x, y and z of each), and
  /// returns its number.
  int add(Float32List positions);

  /// Forgets the set with the number [set].
  void remove(int set);

  /// The splats of [set] from the farthest to the nearest along a direction,
  /// by their number, as floats for the GPU. Null when the set was removed.
  Future<Float32List?> sort(int set, double x, double y, double z);
}

/// The numbers of the splats at [positions] from the farthest to the nearest.
Float32List sortedSplats(Float32List positions, double x, double y, double z) =>
    sortSplatsBackToFront(positions, positions.length ~/ 3, x, y, z);

class _InlineSorter implements SplatSorter {
  final _sets = <int, Float32List>{};
  int _next = 0;

  @override
  int add(Float32List positions) {
    _sets[_next] = positions;
    return _next++;
  }

  @override
  void remove(int set) => _sets.remove(set);

  @override
  Future<Float32List?> sort(int set, double x, double y, double z) async {
    final positions = _sets[set];
    return positions == null ? null : sortedSplats(positions, x, y, z);
  }
}
