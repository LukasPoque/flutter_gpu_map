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

/// What a capture takes in memory as far as it is known: [bytes] in all when
/// [isAll], and else at least.
typedef CaptureSize = ({int bytes, bool isAll});

/// How many captures, from the first on, fit into [budget] together. [sizes]
/// holds what each of them takes; one that is not known in all is taken to be
/// like the others. While none is known, one after the other is loaded. The
/// first [always] of them count whatever they take.
int capturesThatFit(List<CaptureSize> sizes, int budget, {int always = 0}) {
  final known = [
    for (final (:bytes, :isAll) in sizes)
      if (isAll) bytes,
  ];
  final usual = known.isEmpty
      ? null
      : known.reduce((sum, size) => sum + size) ~/ known.length;
  var sum = 0;
  for (final (i, (:bytes, :isAll)) in sizes.indexed) {
    sum += isAll ? bytes : math.max(bytes, usual ?? 0);
    if (i < always) continue;
    if (sum > budget) return i;
    if (!isAll && usual == null) return i + 1;
  }
  return sizes.length;
}
