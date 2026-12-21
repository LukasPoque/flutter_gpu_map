import '../data/map_data.dart';
import '../style/map_style.dart';

/// The data and the style made of a list of shapes and the look of their
/// layer: an entry of a [ShapeMemo].
class MadeOfShapes<T> {
  /// Creates an entry with a copy of [shapes], so that a list the app
  /// changes in place is another one.
  MadeOfShapes(List<T> shapes, this.look, this.data, this.style)
    : shapes = List.unmodifiable(shapes);

  /// The shapes.
  final List<T> shapes;

  /// What else the style was made of.
  final Object? look;

  /// The shapes as map data.
  final MapData data;

  /// How to draw [data].
  final MapStyle style;
}

/// What was made of the shapes of layers, found again when a layer is built
/// again with equal shapes: a map tells styles apart by identity, and a new
/// one draws every tile anew.
///
/// The last few entries used are kept in any case. The others are kept for
/// as long as something they are [add]ed for is in use (the layer, or the
/// style that is on the map), so a map with many layers does not make their
/// styles over and over, and shapes that no map shows any more take no
/// memory.
class ShapeMemo<E extends Object> {
  /// Creates a memory that holds on to the last [recent] entries.
  ShapeMemo({required this.recent});

  /// How many entries are kept whether they are in use or not.
  final int recent;

  // More than a map has layers of one kind; a limit, since a list that
  // changes in every frame leaves an entry behind each time.
  static const _limit = 64;

  // The least recently used first.
  final _kept = <E>[];
  final _known = <WeakReference<E>>[];
  final _of = Expando<E>('made of shapes');

  /// The entry that [matches], or null: the one [layer] had last, or else
  /// the most recently used.
  E? find(Object layer, bool Function(E entry) matches) {
    final last = _of[layer];
    if (last != null && matches(last)) {
      _use(last);
      return last;
    }
    for (var i = _known.length - 1; i >= 0; i--) {
      final entry = _known[i].target;
      if (entry == null || !matches(entry)) continue;
      _use(entry);
      _of[layer] = entry;
      return entry;
    }
    return null;
  }

  /// Adds [entry], made for [layer], and keeps it while [layer] or [style]
  /// is in use.
  void add(E entry, {required Object layer, required Object style}) {
    _of[layer] = entry;
    _of[style] = entry;
    _use(entry);
  }

  /// Forgets [entry] when another one takes its place.
  void remove(E entry) {
    _kept.removeWhere((e) => identical(e, entry));
    _known.removeWhere((e) => identical(e.target, entry));
  }

  void _use(E entry) {
    if (_known.isNotEmpty && identical(_known.last.target, entry)) return;
    remove(entry);
    _known
      ..removeWhere((e) => e.target == null)
      ..add(WeakReference(entry));
    if (_known.length > _limit) _known.removeAt(0);
    _kept.add(entry);
    if (_kept.length > recent) _kept.removeAt(0);
  }
}
