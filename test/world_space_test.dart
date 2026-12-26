import 'package:flutter/painting.dart' show EdgeInsets, Offset, Size;

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/camera/scene_camera.dart';
import 'package:flutter_gpu_map/src/render/world_space.dart';
import 'package:flutter_scene/scene.dart' show Node, Size2D;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  const berlin = LatLng(52.52, 13.405);
  const size = Size(800, 600);

  group('between the map and the engine', () {
    test('north changes its sign, there and back', () {
      expect(toWorld(1, 2, 3), Vector3(1, 2, -3));
      final Vector3(:x, :y, :z) = toWorld(1, 2, 3);
      expect(toWorld(x, y, z), Vector3(1, 2, 3));
      // Skies are made with north at +z.
      expect(skyTurn().transformed(toWorld(0, 0, 1)), Vector3(0, 0, 1));
    });

    test('the root of the map mirrors what is under it', () {
      final node = Node()..position = Vector3(1, 2, 3);
      final root = mapRoot()..add(node);
      expect(node.globalTransform.getTranslation(), toWorld(1, 2, 3));
      expect(root.globalTransform.determinant(), -1);
    });

    test('content that is right-handed stays so', () {
      final viewport = MapViewport(
        const MapCamera(center: berlin, zoom: 16),
        size,
      );
      // A model of flutter_scene or glTF would show as in a mirror otherwise.
      for (final heading in [0.0, 70.0]) {
        final node = Node(
          localTransform: viewport.transformAt(berlin, heading: heading),
        );
        mapRoot().add(node);
        expect(node.globalTransform.determinant(), greaterThan(0));
      }
    });

    test('a node is drawn where the map says its place is', () {
      for (final (pitch, bearing, padding) in [
        (0.0, 0.0, 0.0),
        (0.0, 90.0, 0.0),
        (60.0, 20.0, 0.0),
        (50.0, -130.0, 200.0),
      ]) {
        final viewport = MapViewport(
          MapCamera(center: berlin, zoom: 15, pitch: pitch, bearing: bearing),
          size,
          padding: EdgeInsets.only(left: padding),
        );
        final camera = sceneCameraOf(viewport, near: 1, far: 1e6);
        for (final place in const [
          berlin,
          LatLng(52.523, 13.405), // north
          LatLng(52.52, 13.41), // east
        ]) {
          final node = Node(localTransform: viewport.transformAt(place));
          mapRoot().add(node);
          final drawn = camera.worldToScreen(
            node.globalTransform.getTranslation(),
            Size2D(size.width, size.height),
          )!;
          final Offset(:dx, :dy) = viewport.latLngToScreen(place)!;
          expect(drawn.x, closeTo(dx, 0.01));
          expect(drawn.y, closeTo(dy, 0.01));
        }
      }
    });
  });
}
