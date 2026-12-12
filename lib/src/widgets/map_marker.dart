import 'package:flutter/widgets.dart';

import '../camera/map_controller.dart';
import '../geo/lat_lng.dart';
import 'scene_map.dart';

/// A widget pinned to a place on the map: a pin, a label, an avatar,
/// anything.
///
/// Put markers in [SceneMap.children]:
///
/// ```dart
/// SceneMap(
///   children: const [
///     MapMarker(
///       position: LatLng(52.5163, 13.3777),
///       alignment: Alignment.bottomCenter,
///       child: Icon(Icons.location_on, color: Colors.red, size: 40),
///     ),
///   ],
/// )
/// ```
///
/// Markers are ordinary Flutter widgets laid over the map, so they take
/// gestures and animate like any other widget; they are not hidden by 3D
/// buildings in front of them.
class MapMarker extends StatelessWidget {
  /// Creates a marker at [position].
  const MapMarker({
    super.key,
    required this.position,
    required this.child,
    this.alignment = Alignment.center,
    this.altitude = 0,
  });

  /// Where the marker is.
  final LatLng position;

  /// The point of [child] that sits on [position]: [Alignment.center] for a
  /// dot, [Alignment.bottomCenter] for a pin.
  final Alignment alignment;

  /// The height of the marker above the ground, in meters.
  final double altitude;

  /// The marker's content.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final controller = SceneMap.controllerOf(context);
    return ListenableBuilder(
      listenable: controller,
      child: child,
      builder: (context, child) => _place(controller, child!),
    );
  }

  Widget _place(MapController controller, Widget child) {
    final point = controller.latLngToScreen(position, altitude: altitude);
    final size = controller.size;
    // Behind the camera, or far outside the view.
    if (point == null ||
        size == null ||
        point.dx < -size.width ||
        point.dy < -size.height ||
        point.dx > size.width * 2 ||
        point.dy > size.height * 2) {
      return const Positioned(left: 0, top: 0, child: SizedBox.shrink());
    }
    return Positioned(
      left: point.dx,
      top: point.dy,
      child: FractionalTranslation(
        translation: Offset(-(alignment.x + 1) / 2, -(alignment.y + 1) / 2),
        child: child,
      ),
    );
  }
}
