import 'package:flutter/widgets.dart';

import '../geo/lat_lng.dart';
import '../geometry/puck_mesh.dart';
import '../render/user_location_renderer.dart';
import 'map_layer.dart';

/// Where the user is, as the app learned it from the device: a place, how
/// accurate it is and where the user is heading.
@immutable
class MapUserLocation {
  /// Creates a location.
  const MapUserLocation({required this.position, this.accuracy, this.heading});

  /// The place.
  final LatLng position;

  /// How far the true place may be from [position], in meters; null when
  /// unknown.
  final double? accuracy;

  /// The direction the user faces or moves in, in degrees clockwise from
  /// north; null when unknown.
  final double? heading;

  @override
  bool operator ==(Object other) =>
      other is MapUserLocation &&
      other.position == position &&
      other.accuracy == accuracy &&
      other.heading == heading;

  @override
  int get hashCode => Object.hash(position, accuracy, heading);

  @override
  String toString() =>
      'MapUserLocation($position'
      '${accuracy == null ? '' : ', ±${accuracy!.toStringAsFixed(0)} m'}'
      '${heading == null ? '' : ', heading ${heading!.toStringAsFixed(0)}°'})';
}

/// Shows the location of the user: a dot, a circle as large as the location
/// is inaccurate, and a cone in the direction of the heading. They lie on
/// the ground, on terrain and on the globe, and are hidden behind hills and
/// buildings like everything else on the map.
///
/// The app gives the locations, from any location plugin or a recorded
/// track; the package asks for no permission:
///
/// ```dart
/// GpuMap(
///   controller: controller,
///   layers: [
///     const VectorTileLayer(),
///     UserLocationLayer(location: here), // a MapUserLocation, or null
///   ],
///   children: [
///     MapLocateButton(
///       builder: (context, mode, onPressed) => Positioned(
///         right: 16,
///         bottom: 96,
///         child: IconButton(onPressed: onPressed, icon: const Icon(Icons.my_location)),
///       ),
///     ),
///   ],
/// )
/// ```
///
/// The dot glides to a new location rather than jumping. With
/// `MapController.followMode` the camera follows it.
class UserLocationLayer extends MapLayer {
  /// Creates the layer.
  const UserLocationLayer({
    this.location,
    this.style = const UserLocationStyle(),
    this.dotBuilder,
  });

  /// Where the user is; null draws nothing.
  final MapUserLocation? location;

  /// The look of the dot, the accuracy circle and the heading cone.
  final UserLocationStyle style;

  /// Builds a widget of the app's own in place of the dot: centered on the
  /// location as it glides. The accuracy circle and the heading cone are
  /// still drawn by the layer.
  final Widget Function(BuildContext context, MapUserLocation location)?
  dotBuilder;

  @override
  MapLayerRenderer createRenderer() => UserLocationRenderer(this);
}
