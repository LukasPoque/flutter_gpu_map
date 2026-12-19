import 'package:flutter/foundation.dart';

import '../geo/lat_lng.dart';
import '../data/map_feature.dart';
import '../mvt/vector_tile.dart' show GeometryType;
import '../style/style_layer.dart';
import 'map_layer.dart';
import 'vector_tile_layer.dart';

/// What lies under a point of the screen on a layer of the map: the answer
/// of `MapController.hitTest`.
@immutable
class MapHit {
  /// Creates a hit.
  const MapHit({
    required this.layer,
    required this.position,
    required this.altitude,
    required this.distance,
    this.overlay = false,
  });

  /// The layer that was hit.
  final MapLayer layer;

  /// The place that was hit.
  final LatLng position;

  /// The height of the hit above the map's zero level, in meters: for a
  /// model of a 3D Tiles layer, its height above the ellipsoid.
  final double altitude;

  /// How far the hit is from the camera, in meters.
  final double distance;

  /// Whether what was hit is drawn over everything else, as labels and
  /// markers are: such a hit comes before any other.
  final bool overlay;

  @override
  String toString() =>
      'MapHit(${position.latitude.toStringAsFixed(6)}, '
      '${position.longitude.toStringAsFixed(6)}, '
      '${altitude.toStringAsFixed(1)} m)';
}

/// A hit on a feature of a vector map or of data of your own: a road, a
/// building, a place name, a marker, a line you drew.
class MapFeatureHit extends MapHit {
  /// Creates a hit.
  const MapFeatureHit({
    required VectorTileLayer super.layer,
    required super.position,
    required super.altitude,
    required super.distance,
    super.overlay,
    required this.styleLayer,
    required this.geometryType,
    this.properties = const {},
    this.id,
    this.feature,
  });

  @override
  VectorTileLayer get layer => super.layer as VectorTileLayer;

  /// The style layer that draws the feature where it was hit; its `id`
  /// tells a road from a building, its `sourceLayer` names the layer of
  /// the tiles the feature is in.
  final StyleLayer styleLayer;

  /// Whether the feature is a point, a line or an area.
  final GeometryType geometryType;

  /// The properties of the feature, as its tile has them: for a map of
  /// OpenStreetMap data its `name`, `class` and so on.
  final Map<String, Object?> properties;

  /// The id of the feature in its tile, if it has one.
  final int? id;

  /// The id to keep a feature state of this feature under
  /// (`MapController.setFeatureState`): [id], or else the place of the
  /// feature in the data of the app. Null when there is neither.
  int? get stateId =>
      id ??
      switch (properties[r'$index']) {
        final int index => index,
        _ => null,
      };

  /// For data of your own (`DataLayer`, `PolylineLayer`, `PolygonLayer`,
  /// `MarkerLayer`): the feature that was hit, as you gave it. Null for a
  /// feature of a tile server, and for a cluster.
  final MapFeature? feature;

  /// Whether a cluster of points was hit (see `MapClustering`).
  bool get isCluster => properties['cluster'] == true;

  /// For a cluster: its id, for `MapData.clusterExpansionZoom`.
  int? get clusterId => switch (properties['cluster_id']) {
    final int id when isCluster => id,
    _ => null,
  };

  /// How many points the hit stands for: 1, or the count of a cluster.
  int get pointCount => switch (properties['point_count']) {
    final int count when isCluster => count,
    _ => 1,
  };

  @override
  String toString() =>
      'MapFeatureHit(${styleLayer.id}, ${geometryType.name}, '
      '${position.latitude.toStringAsFixed(6)}, '
      '${position.longitude.toStringAsFixed(6)}, $properties)';
}
