import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' hide Matrix4;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Aabb3, Matrix4, Vector3;

import '../camera/map_controller.dart';
import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../geometry/puck_mesh.dart';
import '../layers/map_layer.dart';
import '../layers/user_location_layer.dart';
import '../widgets/gpu_map.dart';
import 'fmat_template.dart';
import 'globe_parameters.dart';

/// Draws a [UserLocationLayer]: the dot, the accuracy circle and the
/// heading cone, built again each frame around the place of the user and
/// draped on the ground. Moves the camera while it follows the location.
class UserLocationRenderer extends MapLayerRenderer<UserLocationLayer> {
  /// Creates the renderer of [layer].
  UserLocationRenderer(super.layer) {
    node.add(_node);
    _loadMaterial();
  }

  final Node _node = Node();
  PreprocessedMaterial? _material;
  bool _materialFailed = false;

  // Where the dot is drawn: it glides toward the location it was given.
  LatLng? _shown;
  double? _heading;

  /// The location as it is drawn this frame, for a dot of the app's own.
  final ValueNotifier<MapUserLocation?> shown = ValueNotifier(null);

  Future<void> _loadMaterial() async {
    try {
      final template = await FmatTemplate.load('puck');
      if (!isAttached) return;
      _material = template.create();
      host.requestFrame();
    } catch (error, stack) {
      _materialFailed = true;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_gpu_map',
          context: ErrorDescription('while loading the location material'),
        ),
      );
    }
  }

  @override
  bool get isLoading => _material == null && !_materialFailed;

  @override
  void didUpdateLayer(UserLocationLayer oldLayer) => host.requestFrame();

  @override
  Widget? get overlay {
    final builder = layer.dotBuilder;
    return builder == null ? null : _AppDot(shown, builder);
  }

  @override
  void frame(MapFrame frame) {
    final location = layer.location;
    if (location == null) {
      _node.visible = false;
      _shown = null;
      _heading = null;
      shown.value = null;
      return;
    }
    // Glide toward the new location; jump when it is far away.
    final target = location.position;
    final dt = frame.deltaSeconds.clamp(0.0, 0.1);
    final previous = _shown;
    var moving = false;
    if (previous == null || previous.distanceTo(target) > 2000) {
      _shown = target;
    } else {
      final k = 1 - math.exp(-dt * 8);
      var dLng = target.longitude - previous.longitude;
      if (dLng > 180) dLng -= 360;
      if (dLng < -180) dLng += 360;
      final next = LatLng(
        previous.latitude + (target.latitude - previous.latitude) * k,
        previous.longitude + dLng * k,
      );
      moving = next.distanceTo(target) > 0.01;
      _shown = moving ? next : target;
    }
    final heading = location.heading;
    if (heading == null || _heading == null) {
      _heading = heading;
    } else {
      final turn = ((heading - _heading! + 540) % 360) - 180;
      final k = 1 - math.exp(-dt * 8);
      _heading = (_heading! + turn * k) % 360;
      if ((turn * (1 - k)).abs() > 0.05) {
        moving = true;
      } else {
        _heading = heading;
      }
    }
    final place = _shown!;
    if (layer.dotBuilder != null) {
      shown.value = MapUserLocation(
        position: place,
        accuracy: location.accuracy,
        heading: _heading,
      );
    }

    final controller = host.controller;
    if (controller.followMode != MapFollowMode.none) {
      controller.follow(place, heading: _heading);
    }
    if (moving) host.requestFrame();

    final material = _material;
    if (material == null) return;
    final viewport = frame.viewport;
    final s = viewport.latLngToScene(place);
    final unitsPerPixel = viewport.unitsPerPixel;
    // A little above the ground, so that it is not lost in it.
    final lift = unitsPerPixel * 0.5;
    final mesh = buildPuckMesh(
      accuracy: location.accuracy,
      heading: _heading,
      unitsPerMeter: 1 / WebMercator.metersPerUnit(place.latitude),
      unitsPerPixel: unitsPerPixel,
      style: layer.style,
      showDot: layer.dotBuilder == null,
      heightAt: (x, z) => viewport.sceneHeightAt(s.x + x, s.z + z) + lift,
    );
    if (mesh.indices.isEmpty) {
      _node.visible = false;
      return;
    }
    var reach = 0.0, low = double.infinity, high = double.negativeInfinity;
    for (var i = 0; i < mesh.positions.length; i += 3) {
      reach = math.max(
        reach,
        math.max(mesh.positions[i].abs(), mesh.positions[i + 2].abs()),
      );
      low = math.min(low, mesh.positions[i + 1]);
      high = math.max(high, mesh.positions[i + 1]);
    }
    setGlobe(material, viewport.globe);
    final onTerrain = viewport.terrain != null;
    material
      ..depthLayer = onTerrain ? 2 : 0
      ..depthBias = onTerrain ? unitsPerPixel * 2 : 0;
    _node
      ..visible = true
      ..renderOrder = overlayRenderOrder
      // Bent onto the globe it is not where its box says it is.
      ..frustumCulled = viewport.globe.isFlat
      ..localTransform = Matrix4.translationValues(s.x, 0, s.z)
      ..mesh = Mesh(
        MeshGeometry.fromArrays(
          positions: mesh.positions,
          colors: mesh.colors,
          indices: mesh.indices,
          bounds: Aabb3.minMax(
            Vector3(-reach, low - 1, -reach),
            Vector3(reach, high + 1, reach),
          ),
          retainCpuData: false,
        ),
        material,
      );
  }

  @override
  void dispose() {
    shown.dispose();
    super.dispose();
  }
}

/// A dot of the app's own, centered on the location as it is drawn.
class _AppDot extends StatelessWidget {
  const _AppDot(this.location, this.builder);

  final ValueListenable<MapUserLocation?> location;
  final Widget Function(BuildContext context, MapUserLocation location) builder;

  @override
  Widget build(BuildContext context) {
    final controller = GpuMap.controllerOf(context);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, location]),
      builder: (context, _) {
        final here = location.value;
        final point = here == null
            ? null
            : controller.latLngToScreen(here.position);
        if (here == null || point == null) {
          return const Positioned(left: 0, top: 0, child: SizedBox.shrink());
        }
        return Positioned(
          left: point.dx,
          top: point.dy,
          child: FractionalTranslation(
            translation: const Offset(-0.5, -0.5),
            child: builder(context, here),
          ),
        );
      },
    );
  }
}
