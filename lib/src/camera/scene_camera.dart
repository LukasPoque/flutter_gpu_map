import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import 'map_viewport.dart';

/// The flutter_scene camera that draws [viewport]: the eye, the point it
/// looks at and the edges of the picture, with clip planes at [near] and
/// [far] scene units.
///
/// With padding the camera center is not drawn in the middle of the
/// widget, so the picture is that of a lens whose axis lies off center.
Camera sceneCameraOf(
  MapViewport viewport, {
  required double near,
  required double far,
}) {
  final position = Vector3(viewport.eyeX, viewport.eyeY, viewport.eyeZ);
  final target = Vector3(0, viewport.centerElevation, 0);
  final up = Vector3(viewport.upX, viewport.upY, viewport.upZ);
  final edges = viewport.frustum;
  if (edges.left == -edges.right && edges.down == -edges.up) {
    return PerspectiveCamera(
      fovRadiansY: MapViewport.fieldOfView,
      position: position,
      target: target,
      up: up,
      fovNear: near,
      fovFar: far,
    );
  }
  return _OffCenterCamera(
    OffAxisProjection(
      tanLeft: edges.left,
      tanRight: edges.right,
      tanDown: edges.down,
      tanUp: edges.up,
      near: near,
      far: far,
    ),
    position: position,
    target: target,
    up: up,
    near: near,
    far: far,
  );
}

class _OffCenterCamera extends PerspectiveCamera {
  _OffCenterCamera(
    this._projection, {
    required super.position,
    required super.target,
    required super.up,
    required double near,
    required double far,
  }) : super(fovRadiansY: MapViewport.fieldOfView, fovNear: near, fovFar: far);

  final OffAxisProjection _projection;

  @override
  CameraProjection get projection => _projection;
}
