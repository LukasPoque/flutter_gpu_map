import 'dart:math' as math;

/// The places in a timeline of [count] captures in the order in which they
/// are worth having while the one at [wanted] is asked for: that one, then the
/// nearest first. Of two that are equally near, the one that the timeline
/// moves toward comes first: later ones for a positive [direction], earlier
/// ones for a negative one.
List<int> captureOrder(int count, int wanted, {int direction = 1}) {
  final step = direction < 0 ? -1 : 1;
  final farthest = math.max(wanted, count - 1 - wanted);
  return [
    wanted,
    for (var away = 1; away <= farthest; away++)
      for (final place in [wanted + away * step, wanted - away * step])
        if (place >= 0 && place < count) place,
  ];
}

/// How many captures, from the first on, fit into [budget] together. [sizes]
/// holds what each of them takes, null for one that is not known yet: it is
/// taken to be like the others. The first one always counts.
int capturesThatFit(List<int?> sizes, int budget) {
  final known = [for (final size in sizes) ?size];
  final usual = known.isEmpty
      ? 0
      : known.reduce((sum, size) => sum + size) ~/ known.length;
  var sum = 0;
  for (final (i, size) in sizes.indexed) {
    sum += size ?? usual;
    if (i > 0 && sum > budget) return i;
  }
  return sizes.length;
}
