import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../style/levels.dart' as written;

/// The floors of a building map: which levels the map has in view, and which
/// one it shows.
///
/// Give it to an `IndoorLayer`, or to any `VectorTileLayer` or `DataLayer`
/// with features on levels, and build a floor switcher from it with
/// `MapFloorSwitcher`:
///
/// ```dart
/// final floors = MapFloorController();
///
/// GpuMap(
///   layers: [
///     const VectorTileLayer(),
///     IndoorLayer(apiKey: '...', floors: floors),
///   ],
///   children: [
///     MapFloorSwitcher(
///       controller: floors,
///       builder: (context, levels, level, select) => Column(
///         children: [
///           for (final each in levels)
///             TextButton(onPressed: () => select(each), child: Text(each)),
///         ],
///       ),
///     ),
///   ],
/// )
/// ```
///
/// Levels are written as OpenStreetMap writes them: `'0'` is the ground
/// floor, `'1'` the one above, `'-1'` the one below, `'0.5'` a mezzanine.
/// The layers tell the controller the levels of the features in their
/// tiles in view ([levels]); a new level changes what an `IndoorLayer`
/// draws without downloading its tiles again.
///
/// When the levels in view change and the shown level is not among them,
/// the controller shows the ground floor, or the level nearest to it.
/// While nothing is in view (the map is zoomed out), it keeps its level.
class MapFloorController extends ChangeNotifier {
  /// Creates a controller that shows [level] first. [key] is the feature
  /// property that holds the level of a feature.
  MapFloorController({String level = '0', this.key = 'level'})
    : _level = written.canonicalLevel(level);

  /// The feature property that holds the level of a feature, the one the
  /// layers read for [levels]: `level`, as in OpenStreetMap.
  final String key;

  String _level;

  /// The level shown, as `'0'` or `'-1'`. Setting it is [select].
  String get level => _level;
  set level(String value) => select(value);

  /// The levels of the features in the tiles in view, from the top floor
  /// down. Empty while no layer has a feature on a level in view.
  List<String> get levels => _levels;
  List<String> _levels = const [];

  // The levels each layer has in view.
  final _reported = <Object, Set<String>>{};

  /// Shows [level]. A level is written as the data writes it; numbers are
  /// compared by value, so `'1.0'` is level `'1'`.
  void select(String level) {
    final canonical = written.canonicalLevel(level);
    if (canonical == _level) return;
    _level = canonical;
    notifyListeners();
  }

  /// The levels a `level` value of the data names: `'0;1'` is levels 0 and
  /// 1, `'-1-2'` is the levels -1 to 2, a number is one level. Text that is
  /// not a level names none.
  static List<String> levelsOf(Object? value) => written.levelsOf(value);

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _report(Object reporter, Set<String>? levels) {
    // A map that outlives the controller has nobody left to tell.
    if (_disposed) return;
    final before = _reported[reporter];
    if (levels == null) {
      if (_reported.remove(reporter) == null) return;
    } else {
      if (before != null && setEquals(before, levels)) return;
      _reported[reporter] = Set.unmodifiable(levels);
    }
    final merged = written.sortLevels(_reported.values.expand((each) => each));
    if (listEquals(merged, _levels)) return;
    _levels = List.unmodifiable(merged);
    if (merged.isNotEmpty && !merged.contains(_level)) {
      _level = _nearestToGround(merged);
    }
    _notify();
  }

  bool _notifyPending = false;

  // A layer that leaves the map reports while the widget tree is being
  // built or taken down, when listeners may not rebuild: they hear of it
  // after the frame.
  void _notify() {
    SchedulerBinding? binding;
    try {
      binding = SchedulerBinding.instance;
    } on FlutterError {
      binding = null; // A test without a binding.
    }
    if (binding == null ||
        binding.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      notifyListeners();
      return;
    }
    if (_notifyPending) return;
    _notifyPending = true;
    binding.addPostFrameCallback((_) {
      _notifyPending = false;
      if (!_disposed) notifyListeners();
    });
  }

  /// The ground floor if it is in [levels], else the level nearest to it,
  /// the upper one of two as near.
  static String _nearestToGround(List<String> levels) {
    var best = levels.first;
    var distance = double.infinity;
    // From the top floor down, so the upper one wins a tie.
    for (final level in levels) {
      final number = double.tryParse(level)?.abs();
      if (number != null && number < distance) {
        distance = number;
        best = level;
      }
    }
    return best;
  }
}

/// Tells [controller] the levels that [reporter], a layer, has in view.
/// Changes [MapFloorController.levels] when they differ from before.
void reportFloorLevels(
  MapFloorController controller,
  Object reporter,
  Set<String> levels,
) => controller._report(reporter, levels);

/// Takes the levels of [reporter] out of [controller]: the layer left the
/// map, or follows another controller.
void forgetFloorLevels(MapFloorController controller, Object reporter) =>
    controller._report(reporter, null);
