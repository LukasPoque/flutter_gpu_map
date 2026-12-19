import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../layers/map_floor_controller.dart';

/// Builds the look of a [MapFloorSwitcher]: [levels] are the levels in view
/// from the top floor down, [level] is the one shown, and [select] shows
/// another one.
typedef MapFloorSwitcherBuilder =
    Widget Function(
      BuildContext context,
      List<String> levels,
      String level,
      ValueChanged<String> select,
    );

/// A floor switcher for a building map: the logic of one, with a look that
/// the app builds.
///
/// [builder] runs again whenever the levels in view or the shown level of
/// [controller] change. It gets the levels from the top floor down; while
/// none are in view the list is empty, and the builder can show nothing.
///
/// ```dart
/// MapFloorSwitcher(
///   controller: floors,
///   builder: (context, levels, level, select) => Column(
///     mainAxisSize: MainAxisSize.min,
///     children: [
///       for (final each in levels)
///         TextButton(
///           onPressed: () => select(each),
///           child: Text(each, style: TextStyle(
///             fontWeight: each == level ? FontWeight.bold : null,
///           )),
///         ),
///     ],
///   ),
/// )
/// ```
///
/// Put it into `GpuMap.children`, or anywhere else in the app.
class MapFloorSwitcher extends StatefulWidget {
  /// Creates a floor switcher for [controller].
  const MapFloorSwitcher({
    super.key,
    required this.controller,
    required this.builder,
  });

  /// The levels in view and the level shown.
  final MapFloorController controller;

  /// Builds the switcher; see [MapFloorSwitcherBuilder].
  final MapFloorSwitcherBuilder builder;

  @override
  State<MapFloorSwitcher> createState() => _MapFloorSwitcherState();
}

class _MapFloorSwitcherState extends State<MapFloorSwitcher> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(MapFloorSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    // The map reports the levels in view while it draws a frame: rebuild
    // after it rather than in the middle of it.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return widget.builder(
      context,
      controller.levels,
      controller.level,
      controller.select,
    );
  }
}
