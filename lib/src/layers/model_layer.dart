import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show AssetBundle, MouseCursor, SystemMouseCursors;
import 'package:http/http.dart' as http;

import '../camera/map_controller.dart';
import '../geo/lat_lng.dart';
import '../render/model_renderer.dart';
import 'map_hit.dart';
import 'map_layer.dart';

/// Where a [ModelLayer] gets the file of a 3D model: a glTF model, as a
/// `.glb` file or a `.gltf` file, or a scan as Gaussian splats, as an `.spz`,
/// `.ply` or `.splat` file (or a glTF file with `KHR_gaussian_splatting`).
///
/// The bytes of a file tell its kind, but for `.splat` files, which have no
/// mark: their address or name has to end in `.splat`. Splats are shown in
/// the units of their file, which often are no meters (`MapModel.scale`), and
/// all of a file is loaded: a large scan is better streamed as 3D Tiles, with
/// a `Tiles3DLayer`.
///
/// Every source is loaded once by a layer, however many [MapModel]s show
/// it. Sources compare by value; [ModelSource.bytes] by identity.
@immutable
class ModelSource {
  /// The model at [url]. It is downloaded through the map's cache
  /// (`GpuMap.cache`), so it is there offline too. [headers] are sent with
  /// the request, and with the requests for the files a `.gltf` file names.
  const ModelSource.url(String this.url, {this.headers = const {}})
    : asset = null,
      bundle = null,
      bytes = null;

  /// The model among the app's assets, named [asset] as in its
  /// `pubspec.yaml`. [bundle] is `rootBundle` unless given.
  const ModelSource.asset(String this.asset, {this.bundle})
    : url = null,
      headers = const {},
      bytes = null;

  /// A model in memory: the bytes of a `.glb`, `.spz` or `.ply` file.
  /// Compared by identity.
  const ModelSource.bytes(Uint8List this.bytes)
    : url = null,
      headers = const {},
      asset = null,
      bundle = null;

  /// The address of a model on a server.
  final String? url;

  /// HTTP headers for a model on a server.
  final Map<String, String> headers;

  /// The name of a model among the app's assets.
  final String? asset;

  /// Where [asset] is looked for; null for `rootBundle`.
  final AssetBundle? bundle;

  /// The model itself, when it is in memory.
  final Uint8List? bytes;

  @override
  bool operator ==(Object other) =>
      other is ModelSource &&
      other.url == url &&
      mapEquals(other.headers, headers) &&
      other.asset == asset &&
      identical(other.bundle, bundle) &&
      identical(other.bytes, bytes);

  @override
  int get hashCode =>
      Object.hash(url, asset, bytes == null ? null : identityHashCode(bytes));

  @override
  String toString() {
    if (url case final url?) {
      // Never the query, which may hold a key.
      final at = url.indexOf('?');
      return 'ModelSource.url(${at < 0 ? url : url.substring(0, at)})';
    }
    if (asset case final asset?) return 'ModelSource.asset($asset)';
    return 'ModelSource.bytes(${bytes!.length} bytes)';
  }
}

/// What the altitude of a [MapModel] is measured from.
enum AltitudeMode {
  /// From the ground: 0 stands on the terrain, on a 3D Tiles layer that is
  /// the ground of the map (`Tiles3DLayer.isGround`), or on the flat map.
  ground,

  /// From sea level: for a drone or a plane whose height is known. On a 3D
  /// Tiles ground, whose heights are above the ellipsoid, it is the height
  /// above the ellipsoid.
  sea,
}

/// A 3D model on the map: one copy of the model of [source], standing at
/// [position].
///
/// A model has its real size: one unit of a glTF file is a meter. Its
/// front, which glTF puts at `+z`, faces north at [heading] 0.
@immutable
class MapModel {
  /// Creates a model of [source] at [position].
  const MapModel({
    required this.source,
    required this.position,
    this.altitude = 0,
    this.altitudeMode = AltitudeMode.ground,
    this.heading = 0,
    this.pitch = 0,
    this.roll = 0,
    this.scale = 1,
    this.minPixelSize,
    this.draggable = false,
    this.data,
  }) : assert(scale > 0),
       assert(minPixelSize == null || minPixelSize >= 0);

  /// The file of the model.
  final ModelSource source;

  /// Where the model stands: the origin of the model goes here.
  final LatLng position;

  /// How high the origin of the model is, in meters: above the ground or
  /// above sea level, as [altitudeMode] says. On a map with
  /// `MapTerrain.exaggeration` it is exaggerated as the terrain is; the
  /// model keeps its shape.
  final double altitude;

  /// What [altitude] is measured from.
  final AltitudeMode altitudeMode;

  /// The direction the front of the model faces, in degrees clockwise from
  /// north.
  final double heading;

  /// How far the front of the model is raised, in degrees: positive noses
  /// up, negative noses down.
  final double pitch;

  /// How far the model leans to its right side, in degrees, as a plane
  /// banks into a right turn; negative leans to the left.
  final double roll;

  /// How many times larger than its real size the model is drawn.
  final double scale;

  /// The smallest size of the model on the screen, in logical pixels: the
  /// longest side of its box. Zoomed out, a model that would be smaller is
  /// drawn larger, as maps show vehicles. Null (the default) draws it at
  /// its size at every zoom.
  final double? minPixelSize;

  /// Whether the user can drag the model to another place. See
  /// [ModelLayer.onModelDragEnd].
  final bool draggable;

  /// Anything of your own that goes with the model: you get the model back
  /// when it is tapped.
  final Object? data;

  /// A copy of this model with the given fields replaced.
  ///
  /// A field cannot be set back to null here ([minPixelSize], [data]):
  /// make a new [MapModel] for that.
  MapModel copyWith({
    ModelSource? source,
    LatLng? position,
    double? altitude,
    AltitudeMode? altitudeMode,
    double? heading,
    double? pitch,
    double? roll,
    double? scale,
    double? minPixelSize,
    bool? draggable,
    Object? data,
  }) => MapModel(
    source: source ?? this.source,
    position: position ?? this.position,
    altitude: altitude ?? this.altitude,
    altitudeMode: altitudeMode ?? this.altitudeMode,
    heading: heading ?? this.heading,
    pitch: pitch ?? this.pitch,
    roll: roll ?? this.roll,
    scale: scale ?? this.scale,
    minPixelSize: minPixelSize ?? this.minPixelSize,
    draggable: draggable ?? this.draggable,
    data: data ?? this.data,
  );

  @override
  bool operator ==(Object other) =>
      other is MapModel &&
      other.source == source &&
      other.position == position &&
      other.altitude == altitude &&
      other.altitudeMode == altitudeMode &&
      other.heading == heading &&
      other.pitch == pitch &&
      other.roll == roll &&
      other.scale == scale &&
      other.minPixelSize == minPixelSize &&
      other.draggable == draggable &&
      other.data == data;

  @override
  int get hashCode => Object.hash(
    source,
    position,
    altitude,
    altitudeMode,
    heading,
    pitch,
    roll,
    scale,
    minPixelSize,
    draggable,
    data,
  );

  @override
  String toString() =>
      'MapModel($source, ${position.latitude.toStringAsFixed(6)}, '
      '${position.longitude.toStringAsFixed(6)}'
      '${data == null ? '' : ', $data'})';
}

/// Draws 3D models on the map: glTF files of vehicles, drones, statues,
/// furniture, anything made in meters.
///
/// ```dart
/// const truck = ModelSource.url('https://example.com/truck.glb');
///
/// ModelLayer(
///   models: [
///     MapModel(source: truck, position: LatLng(52.5163, 13.3777), heading: 90),
///     MapModel(source: truck, position: LatLng(52.5165, 13.3790)),
///   ],
///   onModelTap: (model) => print(model.data),
/// )
/// ```
///
/// Each [ModelSource] is loaded once, and all copies of it are drawn
/// together, one draw for all copies of each of its meshes. The models
/// stand on the ground (terrain, a 3D Tiles ground, or the flat map),
/// are lit by the map's light, hide behind buildings and hills, and are
/// drawn on the globe too.
class ModelLayer extends MapLayer {
  /// Creates a layer of [models].
  const ModelLayer({
    required this.models,
    this.onModelTap,
    this.onTap,
    this.onHover,
    this.cursor,
    this.onModelDragStart,
    this.onModelDrag,
    this.onModelDragEnd,
    this.attribution,
    this.httpClient,
  });

  /// The models.
  ///
  /// Give the layer a new list when the models change. A list changed in
  /// place is noticed as well: the layer keeps a copy and compares the two
  /// in every frame.
  final List<MapModel> models;

  /// Called when the user taps a model.
  final void Function(MapModel model)? onModelTap;

  /// Called when the user taps a model, with where it was hit. The
  /// nearest thing under the finger gets the tap, whichever layer it is
  /// in. `GpuMap.onTap` is called as well, as for every tap.
  final void Function(ModelHit hit)? onTap;

  /// Called while the mouse moves over a model (on the web and on
  /// desktops), with what it is over, and once with null when it leaves.
  final void Function(ModelHit? hit)? onHover;

  /// The mouse cursor over the models. Left out, it is a hand
  /// ([SystemMouseCursors.click]) for a layer that takes taps.
  final MouseCursor? cursor;

  /// Called when the user starts to drag a model that is
  /// [MapModel.draggable]. The map does not pan while a model is dragged.
  final void Function(MapModel model)? onModelDragStart;

  /// Called as a dragged model moves, with the place under its origin.
  ///
  /// The model is the one in [models]: when the app moves it along while
  /// the finger moves, the moved one.
  final void Function(MapModel model, LatLng position)? onModelDrag;

  /// Called when the user drops a dragged model, with its new place.
  ///
  /// While the finger moves, the model follows it. When the finger lifts,
  /// give the layer the model at its new place; otherwise it goes back to
  /// where it was.
  ///
  /// ```dart
  /// onModelDragEnd: (model, position) => setState(() {
  ///   models = [
  ///     for (final each in models)
  ///       each == model ? each.copyWith(position: position) : each,
  ///   ];
  /// }),
  /// ```
  ///
  /// The dragged model is held by its value, not by its place in
  /// [models]: models before it can come and go while the finger moves. A
  /// dragged model that leaves [models] is let go.
  final void Function(MapModel model, LatLng position)? onModelDragEnd;

  /// The credit line to show for the models. Left out, the copyright the
  /// model files state (their `asset.copyright`) is shown.
  final String? attribution;

  /// The HTTP client for models on a server. Left out, the client of the
  /// map's cache is used. The layer does not close a client it was given.
  final http.Client? httpClient;

  @override
  bool get handlesTaps => onTap != null || onModelTap != null;

  @override
  void handleTap(MapHit hit, MapController controller) {
    if (hit is! ModelHit) return;
    onTap?.call(hit);
    onModelTap?.call(hit.model);
  }

  @override
  bool get handlesHover => onHover != null || cursor != null || handlesTaps;

  @override
  void handleHover(MapHit? hit, MapController controller) {
    if (hit == null || hit is ModelHit) onHover?.call(hit as ModelHit?);
  }

  @override
  MouseCursor get hoverCursor =>
      cursor ?? (handlesTaps ? SystemMouseCursors.click : MouseCursor.defer);

  @override
  bool get handlesDrags =>
      onModelDragStart != null || onModelDrag != null || onModelDragEnd != null;

  @override
  MapLayerDrag? dragFor(MapHit hit, MapController controller, Offset point) {
    if (hit is! ModelHit || !hit.model.draggable) return null;
    return ModelRenderer.dragFor(hit, controller, point);
  }

  @override
  MapLayerRenderer createRenderer() => ModelRenderer(this);
}

/// A hit on a model of a [ModelLayer].
///
/// Its [altitude] is that of the point hit, in meters: the height of the
/// model's origin (its ground and [MapModel.altitude]) and the height of the
/// point above the origin as the model is drawn ([MapModel.scale],
/// [MapModel.minPixelSize]). On a terrain drawn with an exaggeration, the
/// map draws the first one exaggerated and the second one not; the
/// altitude is without the exaggeration.
class ModelHit extends MapHit {
  /// Creates a hit.
  const ModelHit({
    required ModelLayer super.layer,
    required super.position,
    required super.altitude,
    required super.distance,
    required this.model,
    required this.index,
  });

  @override
  ModelLayer get layer => super.layer as ModelLayer;

  /// The model that was hit.
  final MapModel model;

  /// The place of [model] in [ModelLayer.models].
  final int index;

  @override
  String toString() =>
      'ModelHit($index, ${position.latitude.toStringAsFixed(6)}, '
      '${position.longitude.toStringAsFixed(6)}, '
      '${altitude.toStringAsFixed(1)} m, $model)';
}
