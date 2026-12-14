/// Whether [a] and [b] are equal, lists and maps included: two lists with
/// equal elements in the same order are equal, however deep they nest.
bool deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !deepEquals(a[key], b[key])) return false;
    }
    return true;
  }
  return a == b;
}

/// A hash that goes with [deepEquals].
int deepHash(Object? value) => switch (value) {
  final List list => Object.hashAll(list.map(deepHash)),
  final Map map => Object.hashAllUnordered(
    map.entries.map((e) => Object.hash(deepHash(e.key), deepHash(e.value))),
  ),
  _ => value.hashCode,
};
