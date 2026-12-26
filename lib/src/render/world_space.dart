import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

/// The world of flutter_scene and the scene of the map are mirror images of
/// each other. The map has `+x` east, `+y` up and `+z` north, which is a
/// left-handed space; the engine's is right-handed, so north is `-z` there.
///
/// Everything in this package is in the coordinates of the map. They become
/// those of the engine in four places: at the node that all layers are under
/// ([mapRoot]), for the camera, the sun and lines of sight ([toWorld]), for
/// the sky ([skyTurn]), and in the materials (`Mirrored`), which get the
/// corners and the eye in the engine's world.
Node mapRoot() =>
    Node(name: 'map', localTransform: Matrix4.diagonal3Values(1, 1, -1));

/// The point or direction ([x], [y], [z]) of the map in the engine's world,
/// and the other way around.
Vector3 toWorld(double x, double y, double z) => Vector3(x, y, -z);

/// What `Scene.environmentTransform` has to be for a sky to have its north at
/// `+z`, as the map has.
Matrix3 skyTurn() => Matrix3.identity()..setEntry(2, 2, -1);
