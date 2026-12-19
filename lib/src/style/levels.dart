import '../mvt/vector_tile.dart';

// The levels of the floors of a building, as OpenStreetMap writes them in
// the `level` key: a number (`0`, `-1`, `1.5`), a list of them (`0;1`), or
// a range of whole floors (`-1-2`, that is -1, 0, 1 and 2), and lists of
// ranges (`1-3;5`). Text that is none of these names no level.

final _single = RegExp(r'^[+-]?(\d+(\.\d*)?|\.\d+)$');
final _range = RegExp(r'^(-?\d+)\s*-\s*(-?\d+)$');

/// A range this long is a mistake in the data rather than a building.
const _maxRange = 256;

// What the levels of a value are, for the values seen last: a tile repeats
// the same few values many times, and every style layer asks again.
final _known = <Object, List<String>>{};

/// The levels [value] names, each written the way [canonicalLevel] writes
/// it, in the order they appear and each once. A number is one level; text
/// is read as OpenStreetMap writes levels. Anything else names none.
List<String> levelsOf(Object? value) {
  if (value == null || value is bool) return const [];
  if (value is num) {
    return value.isFinite ? [_canonical(value.toDouble())] : const [];
  }
  if (value is! String) return const [];
  final known = _known[value];
  if (known != null) return known;
  final levels = List<String>.unmodifiable(_parse(value));
  if (_known.length >= 512) _known.remove(_known.keys.first);
  _known[value] = levels;
  return levels;
}

List<String> _parse(String text) {
  final levels = <String>{};
  for (final raw in text.split(';')) {
    final part = raw.trim();
    if (_single.hasMatch(part)) {
      levels.add(_canonical(double.parse(part)));
      continue;
    }
    final range = _range.firstMatch(part);
    if (range == null) continue;
    final a = int.tryParse(range.group(1)!), b = int.tryParse(range.group(2)!);
    // A number too large to be a level.
    if (a == null || b == null) continue;
    final low = a < b ? a : b, high = a < b ? b : a;
    if (high - low >= _maxRange) continue;
    for (var level = low; level <= high; level++) {
      levels.add('$level');
    }
  }
  return levels.toList();
}

String _canonical(double value) {
  if (value == value.roundToDouble() && value.abs() < 1e15) {
    // Also turns -0 into 0.
    return '${value.toInt()}';
  }
  return '$value';
}

/// [level] written as levels of the data are compared: `1.0` and `01` as
/// `1`. Text that is not a number stays as it is.
String canonicalLevel(String level) {
  final known = _canonicalLevels[level];
  if (known != null) return known;
  final trimmed = level.trim();
  final canonical = _single.hasMatch(trimmed)
      ? _canonical(double.parse(trimmed))
      : level;
  if (_canonicalLevels.length >= 64) _canonicalLevels.clear();
  return _canonicalLevels[level] = canonical;
}

// Filters ask for the same few levels for every feature of a tile.
final _canonicalLevels = <String, String>{};

/// [levels] from the top floor down: by their numbers, highest first.
List<String> sortLevels(Iterable<String> levels) {
  double number(String level) => double.tryParse(level) ?? double.nan;
  return levels.toSet().toList()..sort((a, b) {
    final x = number(a), y = number(b);
    if (x.isNaN || y.isNaN) {
      if (x.isNaN && y.isNaN) return a.compareTo(b);
      // Names that are not numbers go last.
      return x.isNaN ? 1 : -1;
    }
    return y.compareTo(x);
  });
}

/// Every level that a feature of [tile] is on, read from the property
/// [key] of the features of all its layers.
Set<String> levelsIn(MvtTile tile, String key) {
  final levels = <String>{};
  for (final layer in tile.layers.values) {
    // A layer that never names the key has no feature on a level.
    if (!layer.keys.contains(key)) continue;
    for (final feature in layer.features) {
      levels.addAll(levelsOf(feature[key]));
    }
  }
  return levels;
}
