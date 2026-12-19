import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../camera/map_controller.dart';
import '../geo/web_mercator.dart';
import 'gpu_map.dart';

/// The logic of a compass for a map: the direction the map is turned to,
/// and a way to turn it back to north. The app draws it.
///
/// Put it in `GpuMap.children`, or anywhere below the map:
///
/// ```dart
/// MapCompass(
///   builder: (context, bearing, resetNorth) => Positioned(
///     top: 16,
///     right: 16,
///     child: GestureDetector(
///       onTap: resetNorth,
///       child: Transform.rotate(
///         angle: -bearing * math.pi / 180,
///         child: const Icon(Icons.navigation),
///       ),
///     ),
///   ),
/// )
/// ```
class MapCompass extends StatelessWidget {
  /// Creates a compass drawn by [builder].
  const MapCompass({
    super.key,
    required this.builder,
    this.hideWhenNorth = false,
  });

  /// Draws the compass. `bearing` is the direction that is up on the
  /// screen, in degrees clockwise from north; `resetNorth` turns the map
  /// back to north, keeping its tilt.
  final Widget Function(
    BuildContext context,
    double bearing,
    VoidCallback resetNorth,
  )
  builder;

  /// Whether to draw nothing while north is up.
  final bool hideWhenNorth;

  @override
  Widget build(BuildContext context) {
    final controller = GpuMap.controllerOf(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final bearing = controller.camera.bearing;
        if (hideWhenNorth && bearing.abs() < 0.01) {
          return const SizedBox.shrink();
        }
        return builder(
          context,
          bearing,
          () => controller.animateTo(bearing: 0),
        );
      },
    );
  }
}

/// The units of a [MapScaleBar].
enum MapScaleUnits {
  /// Meters and kilometers.
  metric,

  /// Feet and miles.
  imperial,

  /// Nautical miles.
  nautical,

  /// Metric and imperial, one bar of each.
  both,
}

/// One bar of a [MapScaleBar]: a round distance and how long it is on the
/// screen.
@immutable
class MapScale {
  /// Creates a bar.
  const MapScale({
    required this.width,
    required this.meters,
    required this.label,
  });

  /// The length of the bar in logical pixels.
  final double width;

  /// The distance the bar stands for, in meters.
  final double meters;

  /// The distance as text, such as `500 m`, `2 km`, `1000 ft` or `0.5 nmi`.
  final String label;

  @override
  bool operator ==(Object other) =>
      other is MapScale &&
      other.width == width &&
      other.meters == meters &&
      other.label == label;

  @override
  int get hashCode => Object.hash(width, meters, label);

  @override
  String toString() => 'MapScale($label, ${width.toStringAsFixed(1)} px)';
}

/// The logic of a scale bar for a map: a round distance and its length on
/// the screen at the middle of the view, no longer than [maxWidth]. The app
/// draws it.
///
/// ```dart
/// MapScaleBar(
///   builder: (context, scales) => Positioned(
///     left: 16,
///     bottom: 16,
///     child: Column(
///       crossAxisAlignment: CrossAxisAlignment.start,
///       children: [
///         for (final scale in scales)
///           Container(
///             width: scale.width,
///             decoration: const BoxDecoration(
///               border: Border(left: BorderSide(), right: BorderSide(),
///                   bottom: BorderSide()),
///             ),
///             child: Text(scale.label),
///           ),
///       ],
///     ),
///   ),
/// )
/// ```
///
/// In a tilted view the scale is that of the middle of the view; it is
/// larger nearer the camera and smaller toward the horizon.
class MapScaleBar extends StatelessWidget {
  /// Creates a scale bar drawn by [builder].
  const MapScaleBar({
    super.key,
    required this.builder,
    this.units = MapScaleUnits.metric,
    this.maxWidth = 100,
  });

  /// Draws the bar: one [MapScale], or two for [MapScaleUnits.both]
  /// (metric first). A [Positioned] (or [PositionedDirectional],
  /// [AnimatedPositioned], [AnimatedPositionedDirectional]) it returns
  /// places the bar in `GpuMap.children`; the label for screen readers goes
  /// inside it. Another widget that positions itself in a [Stack] has to
  /// be wrapped in one of these.
  final Widget Function(BuildContext context, List<MapScale> scales) builder;

  /// The units to measure in.
  final MapScaleUnits units;

  /// The longest the bar may be, in logical pixels.
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final controller = GpuMap.controllerOf(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final scales = scalesOf(controller, units, maxWidth);
        return _withLabel(
          builder(context, scales),
          'Scale: ${scales.map((s) => s.label).join(', ')}',
        );
      },
    );
  }

  /// The bars of the view of [controller].
  static List<MapScale> scalesOf(
    MapController controller,
    MapScaleUnits units,
    double maxWidth,
  ) {
    final camera = controller.camera;
    final metersPerPixel = WebMercator.metersPerPixel(
      camera.center.latitude,
      camera.zoom,
    );
    final reach = maxWidth * metersPerPixel;
    MapScale bar(double meters, String label) =>
        MapScale(width: meters / metersPerPixel, meters: meters, label: label);
    MapScale metric() {
      if (reach >= 1000) {
        final km = _round(reach / 1000);
        return bar(km * 1000, '${_text(km)} km');
      }
      final m = _round(reach);
      return bar(m, '${_text(m)} m');
    }

    MapScale imperial() {
      const foot = 0.3048, mile = 1609.344;
      if (reach >= mile) {
        final miles = _round(reach / mile);
        return bar(miles * mile, '${_text(miles)} mi');
      }
      final feet = _round(reach / foot);
      return bar(feet * foot, '${_text(feet)} ft');
    }

    MapScale nautical() {
      const nauticalMile = 1852.0;
      final miles = _round(reach / nauticalMile);
      return bar(miles * nauticalMile, '${_text(miles)} nmi');
    }

    return switch (units) {
      MapScaleUnits.metric => [metric()],
      MapScaleUnits.imperial => [imperial()],
      MapScaleUnits.nautical => [nautical()],
      MapScaleUnits.both => [metric(), imperial()],
    };
  }

  /// The largest of 1, 2 and 5 times a power of ten that is not above
  /// [value].
  static double _round(double value) {
    if (value <= 0 || !value.isFinite) return 0;
    final power = math
        .pow(10, (math.log(value) / math.ln10).floor())
        .toDouble();
    final first = value / power;
    final step = first >= 5
        ? 5
        : first >= 2
        ? 2
        : 1;
    return step * power;
  }

  static String _text(double value) {
    if (value >= 1) return value.round().toString();
    // 0.5, 0.2, 0.05: as many places as the power of ten needs.
    final places = (-math.log(value) / math.ln10).ceil();
    return value.toStringAsFixed(places);
  }
}

/// What [MapZoomButtons] hands its builder.
@immutable
class MapZoomActions {
  /// Creates the actions.
  const MapZoomActions({
    required this.zoomIn,
    required this.zoomOut,
    required this.canZoomIn,
    required this.canZoomOut,
    required this.zoom,
  });

  /// Zooms in by one level, around the middle of the view.
  final VoidCallback zoomIn;

  /// Zooms out by one level, around the middle of the view.
  final VoidCallback zoomOut;

  /// Whether the map can zoom in further.
  final bool canZoomIn;

  /// Whether the map can zoom out further.
  final bool canZoomOut;

  /// The zoom of the map now.
  final double zoom;
}

/// The logic of zoom buttons for a map. The app draws them.
///
/// ```dart
/// MapZoomButtons(
///   builder: (context, zoom) => Positioned(
///     right: 16,
///     bottom: 48,
///     child: Column(children: [
///       IconButton(icon: const Icon(Icons.add),
///           onPressed: zoom.canZoomIn ? zoom.zoomIn : null),
///       IconButton(icon: const Icon(Icons.remove),
///           onPressed: zoom.canZoomOut ? zoom.zoomOut : null),
///     ]),
///   ),
/// )
/// ```
class MapZoomButtons extends StatelessWidget {
  /// Creates zoom buttons drawn by [builder].
  const MapZoomButtons({super.key, required this.builder});

  /// Draws the buttons.
  final Widget Function(BuildContext context, MapZoomActions zoom) builder;

  @override
  Widget build(BuildContext context) {
    final controller = GpuMap.controllerOf(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final zoom = controller.camera.zoom;
        // Quick presses add up: each one goes a level past where the zoom
        // is going, not where it is.
        return builder(
          context,
          MapZoomActions(
            zoomIn: () => controller.zoomSmoothlyBy(1),
            zoomOut: () => controller.zoomSmoothlyBy(-1),
            canZoomIn: zoom < controller.maxZoom - 1e-6,
            canZoomOut: zoom > controller.effectiveMinZoom + 1e-6,
            zoom: zoom,
          ),
        );
      },
    );
  }
}

/// The logic of a button that makes the camera follow the location of the
/// user (see `UserLocationLayer`). The app draws it.
///
/// Each press goes from not following to following the place, from there
/// to following the heading as well, and from the heading back to the
/// place. A drag of the map ends following.
///
/// ```dart
/// MapLocateButton(
///   builder: (context, mode, onPressed) => Positioned(
///     right: 16,
///     bottom: 96,
///     child: IconButton(
///       onPressed: onPressed,
///       icon: Icon(switch (mode) {
///         MapFollowMode.none => Icons.location_searching,
///         MapFollowMode.position => Icons.my_location,
///         MapFollowMode.heading => Icons.navigation,
///       }),
///     ),
///   ),
/// )
/// ```
class MapLocateButton extends StatelessWidget {
  /// Creates a locate button drawn by [builder].
  const MapLocateButton({super.key, required this.builder});

  /// Draws the button, given how the camera follows now and what a press
  /// does.
  final Widget Function(
    BuildContext context,
    MapFollowMode mode,
    VoidCallback onPressed,
  )
  builder;

  @override
  Widget build(BuildContext context) {
    final controller = GpuMap.controllerOf(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final mode = controller.followMode;
        return builder(context, mode, () {
          controller.followMode = switch (mode) {
            MapFollowMode.none => MapFollowMode.position,
            MapFollowMode.position => MapFollowMode.heading,
            MapFollowMode.heading => MapFollowMode.position,
          };
        });
      },
    );
  }
}

/// [built] read by screen readers as [label]. A [Positioned],
/// [PositionedDirectional], [AnimatedPositioned] or
/// [AnimatedPositionedDirectional] stays the outermost widget, so that it
/// still places the control in the map's [Stack].
Widget _withLabel(Widget built, String label) {
  Widget labelled(Widget child) =>
      Semantics(container: true, label: label, child: child);
  return switch (built) {
    Positioned() => Positioned(
      key: built.key,
      left: built.left,
      top: built.top,
      right: built.right,
      bottom: built.bottom,
      width: built.width,
      height: built.height,
      child: labelled(built.child),
    ),
    PositionedDirectional() => PositionedDirectional(
      key: built.key,
      start: built.start,
      top: built.top,
      end: built.end,
      bottom: built.bottom,
      width: built.width,
      height: built.height,
      child: labelled(built.child),
    ),
    AnimatedPositioned() => AnimatedPositioned(
      key: built.key,
      left: built.left,
      top: built.top,
      right: built.right,
      bottom: built.bottom,
      width: built.width,
      height: built.height,
      curve: built.curve,
      duration: built.duration,
      onEnd: built.onEnd,
      child: labelled(built.child),
    ),
    AnimatedPositionedDirectional() => AnimatedPositionedDirectional(
      key: built.key,
      start: built.start,
      top: built.top,
      end: built.end,
      bottom: built.bottom,
      width: built.width,
      height: built.height,
      curve: built.curve,
      duration: built.duration,
      onEnd: built.onEnd,
      child: labelled(built.child),
    ),
    _ => labelled(built),
  };
}
