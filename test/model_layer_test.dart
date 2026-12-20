import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/model_placement.dart';
import 'package:flutter_gpu_map/src/geometry/model_shape.dart';
import 'package:flutter_gpu_map/src/render/model_renderer.dart';
import 'package:flutter_gpu_map/src/terrain/terrain_provider.dart';
import 'package:flutter_gpu_map/src/tiles3d/tiles3d_renderer.dart'
    show TileRequestException;
import 'package:flutter_scene/scene.dart'
    show Node, Scene, UnlitMaterial, UnskinnedGeometry;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vector_math/vector_math_64.dart' as v64;

const berlin = LatLng(52.5163, 13.3777);
const truck = ModelSource.url(
  'https://models.example.com/truck.glb?key=SECRET',
);
const van = ModelSource.url('https://models.example.com/van.glb');

/// A box from ([x0], [y0], [z0]) to ([x1], [y1], [z1]) in its own
/// coordinates: twelve triangles.
ModelShapePart box(
  double x0,
  double y0,
  double z0,
  double x1,
  double y1,
  double z1, {
  v64.Matrix4? transform,
}) => ModelShapePart(
  transform: transform ?? v64.Matrix4.identity(),
  positions: Float32List.fromList([
    x0, y0, z0, x1, y0, z0, x1, y1, z0, x0, y1, z0, //
    x0, y0, z1, x1, y0, z1, x1, y1, z1, x0, y1, z1, //
  ]),
  indices: Uint32List.fromList([
    0, 1, 2, 0, 2, 3, 4, 6, 5, 4, 7, 6, 0, 4, 5, 0, 5, 1, //
    3, 2, 6, 3, 6, 7, 0, 3, 7, 0, 7, 4, 1, 5, 6, 1, 6, 2, //
  ]),
);

/// A model 2 m wide, 2 m high and 6 m long, standing on its origin.
final vehicle = ModelShape([box(-1, 0, -3, 1, 2, 3)]);

/// Where the axes of a model point once placed: [x], [y], [z] in the
/// model's coordinates, as a unit vector in the scene.
v64.Vector3 axis(ModelPlacement placement, double x, double y, double z) =>
    placement.matrix.getRotation().transformed(v64.Vector3(x, y, z))
      ..normalize();

void expectVector(
  v64.Vector3 actual,
  List<double> expected, [
  double e = 1e-9,
]) {
  expect(actual.x, closeTo(expected[0], e), reason: 'x of $actual');
  expect(actual.y, closeTo(expected[1], e), reason: 'y of $actual');
  expect(actual.z, closeTo(expected[2], e), reason: 'z of $actual');
}

/// The ground at a height of [height] scene units everywhere.
class Plateau implements ViewportTerrain {
  Plateau(this.height);

  final double height;

  @override
  double get centerElevation => height;

  @override
  double get minHeight => 0;

  @override
  double get maxHeight => height;

  @override
  double sceneHeightAt(double mercatorX, double mercatorY) => height;
}

/// A map for a renderer of its own, without a scene.
class FakeHost implements MapLayerHost {
  FakeHost(this.controller, {this.httpClient, this.terrain});

  @override
  final MapController controller;

  @override
  final http.Client? httpClient;

  final events = <MapEvent>[];
  int frames = 0, metadata = 0;

  @override
  Scene get scene => throw UnsupportedError('no scene in tests');

  @override
  final MapTerrainSurface? terrain;

  @override
  List<MapCutout> cutoutsAbove(MapLayerRenderer renderer) => const [];

  @override
  bool hasCuttableBelow(MapLayerRenderer renderer) => false;

  @override
  void requestFrame() => frames++;

  @override
  void layerMetadataChanged() => metadata++;

  @override
  void report(MapEvent event) => events.add(event);
}

MapController controllerAt(
  LatLng center, {
  double zoom = 18,
  double pitch = 0,
  double bearing = 0,
}) {
  final controller = MapController(
    camera: MapCamera(
      center: center,
      zoom: zoom,
      pitch: pitch,
      bearing: bearing,
    ),
  )..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 80);
  addTearDown(controller.dispose);
  return controller;
}

/// Loads every model as [shape], counting the loads; [gate] holds them
/// back until it completes.
class FakeLoader {
  FakeLoader({ModelShape? shape, this.copyright, this.parts, this.root})
    : shape = shape ?? vehicle;

  final ModelShape shape;
  final String? copyright;
  final List<ModelPart> Function()? parts;
  final Node? root;
  final loads = <ModelSource>[];
  Completer<void>? gate;
  Object? error;

  Future<LoadedModel> call(ModelSource source, http.Client client) async {
    loads.add(source);
    await gate?.future;
    if (error case final error?) throw error;
    return LoadedModel(
      shape: shape,
      copyright: copyright,
      parts: parts?.call() ?? const [],
      root: root,
    );
  }
}

/// A renderer of [layer] on a fake map looking at [controller].
({ModelRenderer renderer, FakeHost host}) attached(
  ModelLayer layer,
  MapController controller, {
  FakeLoader? loader,
  double Function()? clock,
  MapTerrainSurface? terrain,
}) {
  final host = FakeHost(
    controller,
    httpClient: MockClient((_) async => http.Response('', 404)),
    terrain: terrain,
  );
  final renderer = ModelRenderer(
    layer,
    loader: (loader ?? FakeLoader()).call,
    clock: clock,
  )..attach(host);
  addTearDown(renderer.dispose);
  return (renderer: renderer, host: host);
}

void drawFrame(ModelRenderer renderer, MapController controller) =>
    renderer.frame(
      MapFrame(
        viewport: controller.viewport!,
        deltaSeconds: 1 / 60,
        pixelRatio: 1,
      ),
    );

void main() {
  group('placing a model', () {
    final viewport = MapViewport(
      const MapCamera(center: berlin, zoom: 17),
      const Size(800, 600),
    );

    test('stands its origin on the place, on the flat map', () {
      const there = LatLng(52.517, 13.379);
      final placement = placeModel(viewport, position: there)!;
      final s = viewport.latLngToScene(there);
      final t = placement.matrix.getTranslation();
      expect(t.x, closeTo(s.x, 1e-6));
      expect(t.y, 0);
      expect(t.z, closeTo(s.z, 1e-6));
      expect((placement.x, placement.y, placement.z), (s.x, 0.0, s.z));
    });

    test('faces its front (glTF +z) north at heading 0, clockwise after', () {
      // The importer hands the front over at -z and glTF's left at +x.
      final north = placeModel(viewport, position: berlin)!;
      expectVector(axis(north, 0, 0, -1), [0, 0, 1]);
      expectVector(axis(north, -1, 0, 0), [1, 0, 0], 1e-9); // right: east
      expectVector(axis(north, 0, 1, 0), [0, 1, 0]);
      final east = placeModel(viewport, position: berlin, heading: 90)!;
      expectVector(axis(east, 0, 0, -1), [1, 0, 0]);
      final south = placeModel(viewport, position: berlin, heading: 180)!;
      expectVector(axis(south, 0, 0, -1), [0, 0, -1]);
      final west = placeModel(viewport, position: berlin, heading: -90)!;
      expectVector(axis(west, 0, 0, -1), [-1, 0, 0]);
      // A turn and a size: the importer's mirror into the engine's space
      // stays in its root node.
      expect(north.matrix.getRotation().determinant(), greaterThan(0));
    });

    test('raises its nose with pitch and leans right with roll', () {
      final up = placeModel(viewport, position: berlin, pitch: 30)!;
      expectVector(axis(up, 0, 0, -1), [0, 0.5, math.sqrt(3) / 2]);
      final down = placeModel(viewport, position: berlin, pitch: -30)!;
      expectVector(axis(down, 0, 0, -1), [0, -0.5, math.sqrt(3) / 2]);
      final banked = placeModel(viewport, position: berlin, roll: 20)!;
      final r = 20 * math.pi / 180;
      expectVector(axis(banked, -1, 0, 0), [math.cos(r), -math.sin(r), 0]);
      // The front stays where it is.
      expectVector(axis(banked, 0, 0, -1), [0, 0, 1]);
      // Pitch and roll turn with the model: nose up toward the east.
      final climbing = placeModel(
        viewport,
        position: berlin,
        heading: 90,
        pitch: 30,
      )!;
      expectVector(axis(climbing, 0, 0, -1), [math.sqrt(3) / 2, 0.5, 0]);
      final both = placeModel(
        viewport,
        position: berlin,
        heading: 90,
        pitch: 30,
        roll: 20,
      )!;
      // The right side of a plane heading east, nose up: south and down,
      // as far down as the bank about its raised length takes it.
      final right = axis(both, -1, 0, 0);
      expect(right.z, lessThan(0));
      expect(right.y, closeTo(-math.sin(r) * math.sqrt(3) / 2, 1e-9));
      expect(right.dot(axis(both, 0, 0, -1)), closeTo(0, 1e-9));
    });

    test('has its size in meters, stretched as the map is there', () {
      // At 60° north a meter is two Mercator meters.
      const north = LatLng(60, 10);
      final there = MapViewport(
        const MapCamera(center: north, zoom: 17),
        const Size(800, 600),
      );
      final placement = placeModel(there, position: north, scale: 3)!;
      final columns = placement.matrix.getRotation();
      for (var i = 0; i < 3; i++) {
        expect(columns.getColumn(i).length, closeTo(6, 1e-9));
      }
      expect(placement.unitsPerMeter, closeTo(6, 1e-9));
    });

    test('is not stretched beyond the edge of the map at the poles', () {
      final edge = MapViewport(
        const MapCamera(center: LatLng(85.05, 0), zoom: 14),
        const Size(800, 600),
      );
      // A little north of where the map ends.
      final placement = placeModel(edge, position: const LatLng(85.0512, 0))!;
      final most = 1 / WebMercator.metersPerUnit(WebMercator.maxLatitude);
      expect(placement.unitsPerMeter, closeTo(most, 1e-9));
    });

    test('measures its altitude from the ground, or from the sea', () {
      final hills = MapViewport(
        const MapCamera(center: berlin, zoom: 17),
        const Size(800, 600),
        terrain: Plateau(300),
      );
      final units = 1 / WebMercator.metersPerUnit(berlin.latitude);
      expect(placeModel(hills, position: berlin)!.y, 300);
      expect(
        placeModel(hills, position: berlin, altitude: 50)!.y,
        closeTo(300 + 50 * units, 1e-9),
      );
      expect(
        placeModel(hills, position: berlin, altitude: 500, aboveSea: true)!.y,
        closeTo(500 * units, 1e-9),
      );
      // Exaggerated as the terrain is; the model keeps its size.
      final tall = placeModel(
        hills,
        position: berlin,
        altitude: 50,
        exaggeration: 2,
      )!;
      expect(tall.y, closeTo(300 + 100 * units, 1e-9));
      expect(tall.unitsPerMeter, closeTo(units, 1e-9));
      // Without terrain the ground is the flat map.
      expect(
        placeModel(viewport, position: berlin, altitude: 20)!.y,
        closeTo(20 * units, 1e-9),
      );
    });

    test('keeps a model of minPixelSize on the screen when zoomed out', () {
      // Ten meters along the model's right side, on the screen.
      double pixels(MapViewport view, ModelPlacement placement) {
        final a = placement.matrix.transform3(v64.Vector3.zero());
        final b = placement.matrix.transform3(v64.Vector3(-10, 0, 0));
        return (view.sceneToScreen(a.x, a.y, a.z)! -
                view.sceneToScreen(b.x, b.y, b.z)!)
            .distance;
      }

      final far = MapViewport(
        const MapCamera(center: berlin, zoom: 10),
        const Size(800, 600),
      );
      final small = placeModel(far, position: berlin, size: 10)!;
      expect(pixels(far, small), lessThan(1));
      final kept = placeModel(
        far,
        position: berlin,
        size: 10,
        minPixelSize: 40,
      )!;
      expect(pixels(far, kept), closeTo(40, 0.01));

      // Close up it has its own size, which is more.
      final near = MapViewport(
        const MapCamera(center: berlin, zoom: 20),
        const Size(800, 600),
      );
      final own = placeModel(near, position: berlin, size: 10)!;
      final large = placeModel(
        near,
        position: berlin,
        size: 10,
        minPixelSize: 40,
      )!;
      expect(pixels(near, large), pixels(near, own));
      expect(pixels(near, own), greaterThan(40));
    });

    test('keeps a model further away as large in a tilted view', () {
      final tilted = MapViewport(
        const MapCamera(center: berlin, zoom: 12, pitch: 60),
        const Size(800, 600),
      );
      final ahead = tilted.screenToLatLng(const Offset(400, 150))!;
      double pixels(LatLng at) {
        final p = placeModel(tilted, position: at, size: 10, minPixelSize: 30)!;
        final a = p.matrix.transform3(v64.Vector3.zero());
        final b = p.matrix.transform3(v64.Vector3(-10, 0, 0));
        return (tilted.sceneToScreen(a.x, a.y, a.z)! -
                tilted.sceneToScreen(b.x, b.y, b.z)!)
            .distance;
      }

      expect(pixels(berlin), closeTo(30, 0.5));
      expect(pixels(ahead), closeTo(30, 1));
    });

    test('is left out beyond the end of a view that reaches the horizon', () {
      final tilted = MapViewport(
        const MapCamera(center: berlin, zoom: 16, pitch: 75),
        const Size(800, 600),
      );
      expect(placeModel(tilted, position: berlin), isNotNull);
      expect(placeModel(tilted, position: const LatLng(53, 13.3777)), isNull);
    });

    test('stands upright on the globe, and not on its far side', () {
      final globe = MapViewport(
        const MapCamera(center: LatLng(40, 0), zoom: 3),
        const Size(800, 600),
      );
      expect(globe.globe.mix, 1);
      const madrid = LatLng(40.4, -3.7);
      final placement = placeModel(globe, position: madrid)!;
      final s = globe.latLngToScene(madrid);
      final (bx, by, bz) = globe.globe.bend(s.x, 0, s.z);
      final t = placement.matrix.getTranslation();
      expect(t.x, closeTo(bx, 1e-3));
      expect(t.y, closeTo(by, 1e-3));
      expect(t.z, closeTo(bz, 1e-3));
      // Its up is the up of the globe there.
      final (east, up, north) = globe.globe.direction(s.x, s.z);
      expectVector(axis(placement, 0, 1, 0), [east, up, north], 1e-6);
      // Its front points along the ground to the north.
      expect(
        axis(placement, 0, 0, -1).dot(v64.Vector3(east, up, north)),
        closeTo(0, 1e-6),
      );
      // What is drawn there stands for the place on the flat map.
      final (fx, fy, fz) = placement.flatOf(bx, by, bz);
      expect(fx, closeTo(s.x, 1e-3));
      expect(fy, closeTo(0, 1e-3));
      expect(fz, closeTo(s.z, 1e-3));
      // On the other side of the Earth it is not drawn.
      expect(placeModel(globe, position: const LatLng(-40, 180)), isNull);
    });

    test('is as large on the globe as it is in meters', () {
      final globe = MapViewport(
        const MapCamera(center: LatLng(40, 0), zoom: 3),
        const Size(800, 600),
      );
      final placement = placeModel(
        globe,
        position: const LatLng(40, 0),
        scale: 1000,
      )!;
      // A kilometer of the model is a kilometer of the globe, whose radius
      // is the Earth's.
      final scale = placement.matrix.getRotation().getColumn(1).length;
      expect(scale, closeTo(1000, 1));
    });
  });

  group('the shape of a model', () {
    test('is hit where the line of sight meets its triangles', () {
      final placement = v64.Matrix4.translationValues(10, 0, 20);
      // Straight down onto the roof, 2 m up.
      expect(vehicle.hit(placement, 10, 100, 20, 0, -1, 0), closeTo(98, 1e-9));
      // The length of the direction does not matter.
      expect(vehicle.hit(placement, 10, 100, 20, 0, -7, 0), closeTo(98, 1e-9));
      // From the side, onto its back.
      expect(vehicle.hit(placement, 10, 1, -30, 0, 0, 1), closeTo(47, 1e-9));
      // Beside it.
      expect(vehicle.hit(placement, 12, 100, 20, 0, -1, 0), isNull);
      // Pointing away from it.
      expect(vehicle.hit(placement, 10, 100, 20, 0, 1, 0), isNull);
      // From inside, onto its far side: both faces count.
      expect(vehicle.hit(placement, 10, 1, 20, 0, 0, 1), closeTo(3, 1e-9));
    });

    test('follows the placement: turned and scaled', () {
      final placement = v64.Matrix4.translationValues(0, 0, 0)
        ..rotateY(math.pi / 2)
        ..scaleByDouble(2, 2, 2, 1);
      // Turned a quarter, the 6 m length lies along x, scaled to 12 m.
      expect(vehicle.hit(placement, 5, 100, 0, 0, -1, 0), closeTo(96, 1e-9));
      expect(vehicle.hit(placement, 0, 100, 5, 0, -1, 0), isNull);
    });

    test('is made of its parts, each where the model has it', () {
      final shape = ModelShape([
        box(0, 0, 0, 1, 1, 1),
        box(
          0,
          0,
          0,
          1,
          1,
          1,
          transform: v64.Matrix4.translationValues(5, 3, 0),
        ),
      ]);
      expect(shape.size, 6);
      expect(shape.min, v64.Vector3.zero());
      expect(shape.max, v64.Vector3(6, 4, 1));
      final placement = v64.Matrix4.identity();
      expect(shape.hit(placement, 0.5, 10, 0.5, 0, -1, 0), closeTo(9, 1e-9));
      expect(shape.hit(placement, 5.5, 10, 0.5, 0, -1, 0), closeTo(6, 1e-9));
      expect(shape.hit(placement, 3, 10, 0.5, 0, -1, 0), isNull);
      // The nearer of two parts along the line.
      expect(shape.hit(placement, -10, 3.5, 0.5, 1, 0, 0), closeTo(15, 1e-9));
    });

    test('without triangles is never hit', () {
      expect(ModelShape.empty.isEmpty, isTrue);
      expect(ModelShape.empty.size, 0);
      expect(
        ModelShape.empty.hit(v64.Matrix4.identity(), 0, 1, 0, 0, -1, 0),
        isNull,
      );
      // Corners without an index list make triangles three by three.
      final loose = ModelShape([
        ModelShapePart(
          transform: v64.Matrix4.identity(),
          positions: Float32List.fromList([0, 0, 0, 1, 0, 0, 0, 0, 1]),
        ),
      ]);
      expect(
        loose.hit(v64.Matrix4.identity(), 0.2, 1, 0.2, 0, -1, 0),
        closeTo(1, 1e-9),
      );
    });
  });

  group('sources and models', () {
    test('compare by value, bytes by identity', () {
      expect(
        const ModelSource.url('a.glb', headers: {'k': 'v'}),
        const ModelSource.url('a.glb', headers: {'k': 'v'}),
      );
      expect(
        const ModelSource.url('a.glb'),
        isNot(const ModelSource.url('a.glb', headers: {'k': 'v'})),
      );
      expect(
        const ModelSource.asset('a.glb'),
        isNot(const ModelSource.url('a.glb')),
      );
      final bytes = Uint8List(4);
      expect(ModelSource.bytes(bytes), ModelSource.bytes(bytes));
      expect(ModelSource.bytes(bytes), isNot(ModelSource.bytes(Uint8List(4))));
      final sources = <ModelSource>{}
        ..add(ModelSource.bytes(bytes))
        ..add(ModelSource.bytes(bytes))
        ..add(truck)
        ..add(
          const ModelSource.url(
            'https://models.example.com/truck.glb?key=SECRET',
          ),
        );
      expect(sources, hasLength(2));
      // A key in the address is not printed.
      expect('$truck', isNot(contains('SECRET')));
      expect('$truck', contains('truck.glb'));

      const a = MapModel(source: truck, position: berlin, heading: 10);
      expect(a, const MapModel(source: truck, position: berlin, heading: 10));
      expect(
        a.hashCode,
        const MapModel(source: truck, position: berlin, heading: 10).hashCode,
      );
      expect(a, isNot(a.copyWith(heading: 11)));
      expect(a, isNot(a.copyWith(draggable: true)));
      expect(a, isNot(a.copyWith(altitudeMode: AltitudeMode.sea)));
      final moved = a.copyWith(position: const LatLng(1, 2));
      expect(moved.position, const LatLng(1, 2));
      expect(moved.heading, 10);
      expect(moved.source, truck);
    });

    test('a layer takes taps, hover and drags as its callbacks say', () {
      const plain = ModelLayer(models: []);
      expect(plain.handlesTaps, isFalse);
      expect(plain.handlesHover, isFalse);
      expect(plain.handlesDrags, isFalse);
      expect(plain.hoverCursor, MouseCursor.defer);

      final taps = <Object>[];
      final layer = ModelLayer(
        models: const [MapModel(source: truck, position: berlin, data: 'a')],
        onTap: taps.add,
        onModelTap: taps.add,
        onModelDragEnd: (_, _) {},
      );
      expect(layer.handlesTaps, isTrue);
      expect(layer.handlesHover, isTrue);
      expect(layer.handlesDrags, isTrue);
      expect(layer.hoverCursor, SystemMouseCursors.click);
      final hit = ModelHit(
        layer: layer,
        position: berlin,
        altitude: 1,
        distance: 100,
        model: layer.models.single,
        index: 0,
      );
      final controller = controllerAt(berlin);
      layer.handleTap(hit, controller);
      expect(taps, [hit, layer.models.single]);
      expect('$hit', contains('ModelHit(0'));

      ModelHit? hovered = hit;
      ModelLayer(
        models: const [],
        onHover: (h) => hovered = h,
      ).handleHover(null, controller);
      expect(hovered, isNull);
    });
  });

  group('reading model files', () {
    test('downloads with the headers, never shows the key', () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('missing.glb')) {
          return http.Response('', 404);
        }
        if (request.url.path.endsWith('empty.glb')) {
          return http.Response('', 200);
        }
        return http.Response.bytes([1, 2, 3], 200);
      });
      final bytes = await readModelFile(
        const ModelSource.url(
          'https://models.example.com/a.glb?key=SECRET',
          headers: {'Authorization': 'Bearer x'},
        ),
        client,
      );
      expect(bytes, [1, 2, 3]);
      expect(requests.single.headers['Authorization'], 'Bearer x');
      expect(requests.single.headers['User-Agent'], isNotNull);
      expect(requests.single.url.queryParameters['key'], 'SECRET');

      await expectLater(
        readModelFile(
          const ModelSource.url(
            'https://models.example.com/missing.glb?key=SECRET',
          ),
          client,
        ),
        throwsA(
          isA<TileRequestException>()
              .having((e) => e.statusCode, 'statusCode', 404)
              .having((e) => '${e.uri}', 'uri', isNot(contains('SECRET'))),
        ),
      );
      await expectLater(
        readModelFile(
          const ModelSource.url('https://models.example.com/empty.glb'),
          client,
        ),
        throwsA(isA<http.ClientException>()),
      );
    });

    test('reads assets and bytes', () async {
      final bundle = _Bundle({
        'assets/truck.glb': Uint8List.fromList([7, 8]),
      });
      expect(
        await readModelFile(
          ModelSource.asset('assets/truck.glb', bundle: bundle),
          MockClient((_) async => http.Response('', 500)),
        ),
        [7, 8],
      );
      final bytes = Uint8List.fromList([9]);
      expect(
        identical(
          await readModelFile(
            ModelSource.bytes(bytes),
            MockClient((_) async => http.Response('', 500)),
          ),
          bytes,
        ),
        isTrue,
      );
    });

    test('finds the files a .gltf file names, next to it', () async {
      final asked = <Uri>[];
      final client = MockClient((request) async {
        asked.add(request.url);
        return http.Response.bytes([1], 200);
      });
      await readModelResource(
        const ModelSource.url(
          'https://models.example.com/cars/truck.gltf?key=SECRET',
        ),
        'parts/truck0.bin',
        client,
      );
      expect(
        asked.single,
        Uri.parse('https://models.example.com/cars/parts/truck0.bin'),
      );
      await readModelResource(
        const ModelSource.url('https://models.example.com/cars/truck.gltf'),
        'my picture.png',
        client,
      );
      expect(asked.last.path, '/cars/my%20picture.png');

      final bundle = _Bundle({
        'assets/models/tex/a.png': Uint8List(1),
        'assets/models/my picture.png': Uint8List(2),
      });
      expect(
        await readModelResource(
          ModelSource.asset('assets/models/a.gltf', bundle: bundle),
          'tex/a.png',
          client,
        ),
        hasLength(1),
      );
      expect(
        await readModelResource(
          ModelSource.asset('assets/models/a.gltf', bundle: bundle),
          'my picture.png',
          client,
        ),
        hasLength(2),
      );
      expect(
        () =>
            readModelResource(ModelSource.bytes(Uint8List(1)), 'a.bin', client),
        throwsFormatException,
      );
    });

    test('reads a file a .gltf file names at an address of its own', () async {
      final asked = <http.Request>[];
      final client = MockClient((request) async {
        asked.add(request);
        return http.Response.bytes([1], 200);
      });
      const source = ModelSource.url(
        'https://models.example.com/cars/truck.gltf?key=SECRET',
        headers: {'Authorization': 'Bearer x'},
      );
      // glTF allows an absolute URI, and one without a scheme of its own.
      await readModelResource(
        source,
        'https://cdn.example.com/textures/my paint.png',
        client,
      );
      expect(
        asked.last.url,
        Uri.parse('https://cdn.example.com/textures/my%20paint.png'),
      );
      // The model's headers go to the model's server only.
      expect(asked.last.headers['Authorization'], isNull);
      expect(asked.last.headers['User-Agent'], isNotNull);
      await readModelResource(source, '//cdn.example.com/a.bin', client);
      expect(asked.last.url, Uri.parse('https://cdn.example.com/a.bin'));
      await readModelResource(
        source,
        'https://models.example.com/shared/a.bin',
        client,
      );
      expect(asked.last.headers['Authorization'], 'Bearer x');
      // An asset may name a file on a server too.
      await readModelResource(
        ModelSource.asset('assets/a.gltf', bundle: _Bundle(const {})),
        'https://cdn.example.com/b.bin',
        client,
      );
      expect(asked.last.url, Uri.parse('https://cdn.example.com/b.bin'));
    });

    test('a file of a .gltf file that cannot be read fails the model, also '
        'a picture the importer would do without', () async {
      final resources = GltfResources(
        const ModelSource.url(
          'https://models.example.com/cars/truck.gltf?key=SECRET',
        ),
        MockClient(
          (request) async => request.url.path.endsWith('.png')
              ? http.Response('', 503)
              : http.Response.bytes([1], 200),
        ),
      );
      expect(await resources.read('truck0.bin'), [1]);
      resources.check();
      // The importer catches what a picture throws and draws a
      // placeholder instead.
      await expectLater(
        resources.read('paint.png'),
        throwsA(isA<TileRequestException>()),
      );
      expect(
        resources.check,
        throwsA(
          isA<TileRequestException>()
              .having((e) => e.statusCode, 'statusCode', 503)
              .having((e) => '${e.uri}', 'uri', isNot(contains('SECRET'))),
        ),
      );
    });

    test('lists the buffers and pictures of a .gltf file', () {
      final gltf = utf8.encode(
        jsonEncode({
          'asset': {'version': '2.0'},
          'buffers': [
            {'uri': 'truck0.bin'},
            {'uri': 'data:application/octet-stream;base64,AAAA'},
          ],
          'images': [
            {'uri': 'my%20picture.png'},
            {'bufferView': 1},
            {'uri': 'truck0.bin'},
          ],
        }),
      );
      expect(gltfResources(Uint8List.fromList(gltf)), [
        'truck0.bin',
        'my picture.png',
      ]);
      final glb = Uint8List.fromList([
        0x67,
        0x6C,
        0x54,
        0x46,
        ...List.filled(16, 0),
      ]);
      expect(isGlb(glb), isTrue);
      expect(gltfResources(glb), isEmpty);
      expect(gltfResources(Uint8List.fromList([1, 2, 3])), isEmpty);
      expect(isGlb(Uint8List.fromList(gltf)), isFalse);
    });
  });

  group('the renderer', () {
    test('loads each file once, however many models show it', () async {
      final loader = FakeLoader()..gate = Completer();
      final controller = controllerAt(berlin);
      final layer = ModelLayer(
        models: [
          for (var i = 0; i < 20; i++)
            MapModel(
              source: i.isEven
                  ? const ModelSource.url(
                      'https://models.example.com/truck.glb?key=SECRET',
                    )
                  : van,
              position: LatLng(berlin.latitude, berlin.longitude + i * 1e-4),
            ),
        ],
      );
      final (:renderer, :host) = attached(layer, controller, loader: loader);
      drawFrame(renderer, controller);
      drawFrame(renderer, controller);
      expect(loader.loads, [truck, van]);
      expect(renderer.isLoading, isTrue);
      expect(host.events, isEmpty);

      loader.gate!.complete();
      await pumpEventQueue();
      expect(renderer.isLoading, isFalse);
      expect(renderer.modelOf(truck), isNotNull);
      drawFrame(renderer, controller);
      expect(host.events.whereType<MapLayerReady>(), hasLength(1));
      drawFrame(renderer, controller);
      expect(host.events, hasLength(1));
      expect(loader.loads, hasLength(2));

      // The same models again, and one more of a file it has: nothing new
      // to load, nothing new to report.
      renderer.updateLayer(
        ModelLayer(
          models: [
            ...layer.models,
            const MapModel(source: van, position: berlin),
          ],
        ),
      );
      drawFrame(renderer, controller);
      expect(loader.loads, hasLength(2));
      expect(host.events, hasLength(1));

      // Another file: loaded, then ready again.
      const bus = ModelSource.url('https://models.example.com/bus.glb');
      renderer.updateLayer(
        const ModelLayer(
          models: [MapModel(source: bus, position: berlin)],
        ),
      );
      drawFrame(renderer, controller);
      expect(loader.loads.last, bus);
      await pumpEventQueue();
      drawFrame(renderer, controller);
      expect(host.events.whereType<MapLayerReady>(), hasLength(2));
    });

    test(
      'reports a file that fails once, and tries the network again',
      () async {
        var now = 0.0;
        final loader = FakeLoader()
          ..error = TileRequestException(
            503,
            Uri.parse('https://models.example.com/truck.glb'),
          );
        final controller = controllerAt(berlin);
        final (:renderer, :host) = attached(
          const ModelLayer(
            models: [MapModel(source: truck, position: berlin)],
          ),
          controller,
          loader: loader,
          clock: () => now,
        );
        drawFrame(renderer, controller);
        await pumpEventQueue();
        expect(
          renderer.isLoading,
          isFalse,
          reason: 'failures are not waited for',
        );
        final error = host.events.single as MapLoadError;
        expect(error.statusCode, 503);
        expect(error.layer, renderer.layer);
        expect('${error.uri}', isNot(contains('SECRET')));

        // Not before its time.
        now = 0.5;
        drawFrame(renderer, controller);
        expect(loader.loads, hasLength(1));
        now = 1.1;
        drawFrame(renderer, controller);
        expect(loader.loads, hasLength(2));
        await pumpEventQueue();
        expect(host.events, hasLength(1), reason: 'reported once');

        // When it loads at last, the layer is ready.
        loader.error = null;
        now = 10;
        drawFrame(renderer, controller);
        await pumpEventQueue();
        drawFrame(renderer, controller);
        expect(host.events.last, isA<MapLayerReady>());
      },
    );

    test('does not load a broken file again', () async {
      var now = 0.0;
      final loader = FakeLoader()..error = const FormatException('not glTF');
      final controller = controllerAt(berlin);
      final (:renderer, :host) = attached(
        const ModelLayer(
          models: [MapModel(source: truck, position: berlin)],
        ),
        controller,
        loader: loader,
        clock: () => now,
      );
      drawFrame(renderer, controller);
      await pumpEventQueue();
      now = 100;
      drawFrame(renderer, controller);
      expect(loader.loads, hasLength(1));
      expect(
        (host.events.single as MapLoadError).message,
        contains('not glTF'),
      );
    });

    test(
      'names the copyright of the files, unless the layer has a credit',
      () async {
        final controller = controllerAt(berlin);
        final (:renderer, :host) = attached(
          const ModelLayer(
            models: [MapModel(source: truck, position: berlin)],
          ),
          controller,
          loader: FakeLoader(copyright: 'Cesium'),
        );
        expect(renderer.attribution, isNull);
        drawFrame(renderer, controller);
        await pumpEventQueue();
        expect(renderer.attribution, 'Cesium');
        expect(host.metadata, 1);
        renderer.updateLayer(
          const ModelLayer(
            models: [MapModel(source: truck, position: berlin)],
            attribution: 'Truck: CC BY 4.0',
          ),
        );
        expect(renderer.attribution, 'Truck: CC BY 4.0');
      },
    );

    test('finds the model a line of sight meets first', () async {
      final controller = controllerAt(berlin);
      const there = LatLng(52.5164, 13.3779);
      final layer = ModelLayer(
        models: const [
          MapModel(source: truck, position: berlin, data: 'low'),
          MapModel(source: truck, position: berlin, altitude: 10, data: 'high'),
          MapModel(source: van, position: there, data: 'van'),
        ],
      );
      final (:renderer, host: _) = attached(layer, controller);
      // Nothing to hit before the files are there.
      expect(
        renderer.hitTest(controller.viewport!, const Offset(400, 300)),
        isNull,
      );
      drawFrame(renderer, controller);
      await pumpEventQueue();

      final viewport = controller.viewport!;
      final hit =
          renderer.hitTest(viewport, const Offset(400, 300))! as ModelHit;
      expect(hit.model.data, 'high');
      expect(hit.index, 1);
      expect(hit.layer, layer);
      expect(hit.position.latitude, closeTo(berlin.latitude, 1e-6));
      expect(hit.position.longitude, closeTo(berlin.longitude, 1e-6));
      // On its roof, 2 m above its origin.
      expect(hit.altitude, closeTo(12, 1e-3));
      final eye = viewport.eyeY * WebMercator.metersPerUnit(berlin.latitude);
      expect(hit.distance, closeTo(eye - 12, 1e-3));

      final vanHit =
          renderer.hitTest(viewport, viewport.latLngToScreen(there)!)!
              as ModelHit;
      expect(vanHit.model.data, 'van');
      expect(renderer.hitTest(viewport, const Offset(10, 10)), isNull);

      // What stands in an area of the screen.
      final all = renderer.featuresIn(
        viewport,
        Offset.zero & const Size(800, 600),
      );
      expect(all.map((h) => (h as ModelHit).index), [0, 1, 2]);
      final few = renderer.featuresIn(
        viewport,
        Rect.fromCenter(center: const Offset(400, 300), width: 10, height: 10),
      );
      expect(few.map((h) => (h as ModelHit).model.data), ['low', 'high']);
      expect((few.last as ModelHit).altitude, closeTo(10, 1e-6));
    });

    test('finds a model as large as minPixelSize draws it', () async {
      final controller = controllerAt(berlin, zoom: 12);
      final (:renderer, host: _) = attached(
        const ModelLayer(
          models: [MapModel(source: truck, position: berlin, minPixelSize: 40)],
        ),
        controller,
      );
      drawFrame(renderer, controller);
      await pumpEventQueue();
      final viewport = controller.viewport!;
      // The 6 m truck is 40 px long, north to south: 20 px each way.
      expect(renderer.hitTest(viewport, const Offset(400, 285)), isNotNull);
      expect(renderer.hitTest(viewport, const Offset(400, 315)), isNotNull);
      expect(renderer.hitTest(viewport, const Offset(400, 325)), isNull);
    });

    test('finds models on the globe, where they are drawn', () async {
      final controller = controllerAt(const LatLng(40, 0), zoom: 3);
      final (:renderer, host: _) = attached(
        const ModelLayer(
          models: [
            MapModel(source: truck, position: LatLng(43, 8), minPixelSize: 60),
          ],
        ),
        controller,
      );
      drawFrame(renderer, controller);
      await pumpEventQueue();
      final viewport = controller.viewport!;
      final at = viewport.latLngToScreen(const LatLng(43, 8))!;
      final hit = renderer.hitTest(viewport, at - const Offset(0, 5));
      // A truck 60 px long is a few hundred kilometers on the globe: the
      // place hit on it is near its origin.
      expect(hit, isA<ModelHit>());
      expect(hit!.position.latitude, closeTo(43, 1));
      expect(hit.position.longitude, closeTo(8, 1));
      expect(renderer.hitTest(viewport, at + const Offset(200, 0)), isNull);
    });

    test('lets the finger drag a draggable model; the model follows', () async {
      final controller = controllerAt(berlin);
      final started = <MapModel>[];
      final moves = <(MapModel, LatLng)>[];
      (MapModel, LatLng)? ended;
      const model = MapModel(source: truck, position: berlin, draggable: true);
      ModelLayer layerWith(List<MapModel> models) => ModelLayer(
        models: models,
        onModelDragStart: started.add,
        onModelDrag: (m, at) => moves.add((m, at)),
        onModelDragEnd: (m, at) => ended = (m, at),
      );
      final (:renderer, :host) = attached(layerWith(const [model]), controller);
      drawFrame(renderer, controller);
      await pumpEventQueue();
      final viewport = controller.viewport!;

      // The finger takes the truck 3 px right of and 10 px above its
      // origin (it is 11 px wide and 33 px long).
      const grip = Offset(3, -10);
      final origin = viewport.latLngToScreen(berlin)!;
      final hit = renderer.hitTest(viewport, origin + grip)! as ModelHit;
      final drag = renderer.layer.dragFor(hit, controller, origin + grip)!;
      expect(started, [model]);
      expect(drag.preview, isNull, reason: 'the model itself follows');

      drag.update(origin + grip + const Offset(100, 50));
      final there = controller.screenToLatLng(origin + const Offset(100, 50))!;
      expect(moves.single.$1, model);
      expect(moves.single.$2.latitude, closeTo(there.latitude, 1e-9));
      expect(moves.single.$2.longitude, closeTo(there.longitude, 1e-9));
      // It is drawn, and hit, where the finger has it.
      drawFrame(renderer, controller);
      expect(renderer.hitTest(viewport, origin), isNull);
      expect(
        renderer.hitTest(viewport, origin + const Offset(100, 50)),
        isA<ModelHit>(),
      );

      drag.end(origin + grip + const Offset(100, 50));
      expect(ended!.$1, model);
      expect(ended!.$2.latitude, closeTo(there.latitude, 1e-9));
      // The app takes the new place.
      renderer.updateLayer(layerWith([model.copyWith(position: ended!.$2)]));
      for (var i = 0; i < 5; i++) {
        drawFrame(renderer, controller);
      }
      expect(
        renderer.hitTest(viewport, origin + const Offset(100, 50)),
        isA<ModelHit>(),
      );
      expect(host.frames, greaterThan(0));
    });

    test('puts a dropped model back when the app does not move it', () async {
      final controller = controllerAt(berlin);
      const model = MapModel(source: truck, position: berlin, draggable: true);
      final layer = ModelLayer(
        models: const [model],
        onModelDragEnd: (_, _) {},
      );
      final (:renderer, host: _) = attached(layer, controller);
      drawFrame(renderer, controller);
      await pumpEventQueue();
      final viewport = controller.viewport!;
      final origin = viewport.latLngToScreen(berlin)!;
      final hit = renderer.hitTest(viewport, origin)! as ModelHit;
      final drag = layer.dragFor(hit, controller, origin)!;
      drag.update(origin + const Offset(0, 100));
      drag.end(origin + const Offset(0, 100));
      drawFrame(renderer, controller);
      // Held a moment for the app to answer.
      expect(renderer.hitTest(viewport, origin), isNull);
      for (var i = 0; i < 4; i++) {
        drawFrame(renderer, controller);
      }
      expect(renderer.hitTest(viewport, origin), isA<ModelHit>());
    });

    test('moves a model in the air at its height', () async {
      final controller = controllerAt(berlin, pitch: 50);
      const model = MapModel(
        source: truck,
        position: berlin,
        altitude: 40,
        draggable: true,
      );
      LatLng? ended;
      final layer = ModelLayer(
        models: const [model],
        onModelDragEnd: (_, at) => ended = at,
      );
      final (:renderer, host: _) = attached(layer, controller);
      drawFrame(renderer, controller);
      await pumpEventQueue();
      final viewport = controller.viewport!;
      final origin = viewport.latLngToScreen(berlin, altitude: 40)!;
      final hit =
          renderer.hitTest(viewport, origin - const Offset(0, 3))! as ModelHit;
      final drag = layer.dragFor(hit, controller, origin)!;
      // Not moved: the place stays, though the ground under the finger is
      // elsewhere.
      drag.end(origin);
      expect(ended!.latitude, closeTo(berlin.latitude, 1e-9));
      expect(ended!.longitude, closeTo(berlin.longitude, 1e-9));
    });

    test('drags only what is draggable', () async {
      final controller = controllerAt(berlin);
      final layer = ModelLayer(
        models: const [MapModel(source: truck, position: berlin)],
        onModelDragEnd: (_, _) {},
      );
      final (:renderer, host: _) = attached(layer, controller);
      drawFrame(renderer, controller);
      await pumpEventQueue();
      final hit = renderer.hitTest(
        controller.viewport!,
        const Offset(400, 300),
      )!;
      expect(layer.dragFor(hit, controller, const Offset(400, 300)), isNull);
      // A hit the renderer did not make cannot be dragged either.
      final made = ModelHit(
        layer: layer,
        position: berlin,
        altitude: 0,
        distance: 1,
        model: layer.models.single.copyWith(draggable: true),
        index: 0,
      );
      expect(layer.dragFor(made, controller, const Offset(400, 300)), isNull);
    });
  });

  group('a list of models', () {
    test('changed in place loses a model without breaking the frame', () async {
      // One list, changed in place: the layer notices.
      final models = [
        const MapModel(source: truck, position: berlin, data: 'a'),
        const MapModel(source: truck, position: berlin, data: 'b'),
      ];
      final controller = controllerAt(berlin);
      final (:renderer, host: _) = attached(
        ModelLayer(models: models),
        controller,
      );
      drawFrame(renderer, controller);
      await pumpEventQueue();
      drawFrame(renderer, controller);
      models.removeLast();
      renderer.updateLayer(ModelLayer(models: models));
      expect(() => drawFrame(renderer, controller), returnsNormally);
      // Even without a new layer.
      models.removeLast();
      expect(() => drawFrame(renderer, controller), returnsNormally);
    });

    test('changed in place can change the file of a model', () async {
      final models = [const MapModel(source: truck, position: berlin)];
      final loader = FakeLoader();
      final controller = controllerAt(berlin);
      final (:renderer, :host) = attached(
        ModelLayer(models: models),
        controller,
        loader: loader,
      );
      drawFrame(renderer, controller);
      await pumpEventQueue();
      drawFrame(renderer, controller);
      expect(host.events.whereType<MapLayerReady>(), hasLength(1));
      models[0] = models[0].copyWith(source: van);
      renderer.updateLayer(ModelLayer(models: models));
      drawFrame(renderer, controller);
      expect(loader.loads, [truck, van]);
      await pumpEventQueue();
      drawFrame(renderer, controller);
      expect(host.events.whereType<MapLayerReady>(), hasLength(2));
    });
  });

  group('a dragged model', () {
    const a = MapModel(
      source: truck,
      position: LatLng(52.5160, 13.3770),
      data: 'a',
    );
    const b = MapModel(source: truck, position: berlin, draggable: true);
    const c = MapModel(
      source: truck,
      position: LatLng(52.5166, 13.3784),
      data: 'c',
    );

    Future<
      ({
        ModelRenderer renderer,
        MapController controller,
        MapLayerDrag drag,
        Offset origin,
        List<(MapModel, LatLng)> moves,
      })
    >
    dragB() async {
      final moves = <(MapModel, LatLng)>[];
      final controller = controllerAt(berlin);
      final (:renderer, host: _) = attached(
        ModelLayer(
          models: const [a, b, c],
          onModelDrag: (model, at) => moves.add((model, at)),
          onModelDragEnd: (_, _) {},
        ),
        controller,
      );
      drawFrame(renderer, controller);
      await pumpEventQueue();
      final viewport = controller.viewport!;
      final origin = viewport.latLngToScreen(berlin)!;
      final hit = renderer.hitTest(viewport, origin)! as ModelHit;
      expect(hit.model, b);
      final drag = renderer.layer.dragFor(hit, controller, origin)!;
      return (
        renderer: renderer,
        controller: controller,
        drag: drag,
        origin: origin,
        moves: moves,
      );
    }

    ModelLayer layerWith(
      List<MapModel> models,
      List<(MapModel, LatLng)> moves,
    ) => ModelLayer(
      models: models,
      onModelDrag: (model, at) => moves.add((model, at)),
      onModelDragEnd: (_, _) {},
    );

    test('stays the one the finger holds when one before it goes', () async {
      final (:renderer, :controller, :drag, :origin, :moves) = await dragB();
      final finger = origin + const Offset(0, 120);
      drag.update(finger);
      // A model before it leaves the list (a vehicle that went offline).
      renderer.updateLayer(layerWith(const [b, c], moves));
      drawFrame(renderer, controller);
      drag.update(finger);
      drawFrame(renderer, controller);
      final viewport = controller.viewport!;
      expect((renderer.hitTest(viewport, finger)! as ModelHit).model, b);
      final there = viewport.latLngToScreen(c.position)!;
      expect((renderer.hitTest(viewport, there)! as ModelHit).model, c);
    });

    test('stays held when the app moves it while the finger moves', () async {
      final (:renderer, :controller, :drag, :origin, :moves) = await dragB();
      final finger = origin + const Offset(0, 120);
      drag.update(finger);
      // The app follows the finger with the model of its own.
      final moved = b.copyWith(position: moves.last.$2);
      renderer.updateLayer(layerWith([a, moved, c], moves));
      drawFrame(renderer, controller);
      drag.update(finger + const Offset(30, 0));
      expect(moves.last.$1, moved, reason: 'the model as the app has it');
      drawFrame(renderer, controller);
      final viewport = controller.viewport!;
      expect(
        (renderer.hitTest(viewport, finger + const Offset(30, 0))! as ModelHit)
            .model,
        moved,
      );
    });

    test('is let go when it leaves the list', () async {
      final (:renderer, :controller, :drag, :origin, :moves) = await dragB();
      drag.update(origin + const Offset(0, 120));
      renderer.updateLayer(layerWith(const [a, c], moves));
      drawFrame(renderer, controller);
      final count = moves.length;
      drag.update(origin + const Offset(0, 140));
      expect(moves, hasLength(count));
    });
  });

  group('drawing models', () {
    test('above the ground of every layer and under the overlays', () async {
      final controller = controllerAt(berlin);
      final skinned = FakeLoader(
        root: Node(name: 'model')..add(Node(name: 'wheel')),
      );
      final instanced = FakeLoader(
        parts: () => [
          ModelPart(
            UnskinnedGeometry(),
            UnlitMaterial(),
            Float64List.fromList(v64.Matrix4.identity().storage),
          ),
        ],
      );
      for (final loader in [skinned, instanced]) {
        final (:renderer, host: _) = attached(
          const ModelLayer(
            models: [
              MapModel(source: truck, position: berlin),
              MapModel(source: truck, position: LatLng(52.517, 13.378)),
            ],
          ),
          controller,
          loader: loader,
        );
        drawFrame(renderer, controller);
        await pumpEventQueue();
        drawFrame(renderer, controller);
        final nodes = <Node>[];
        void walk(Node node) {
          for (final child in node.children) {
            nodes.add(child);
            walk(child);
          }
        }

        walk(renderer.node);
        expect(nodes, isNotEmpty);
        // The ground of a layer far up the list, and the overlays of the
        // first one.
        final ground = (ModelRenderer(
          renderer.layer,
        )..order = 9000).groundRenderOrder;
        for (final node in nodes) {
          expect(node.renderOrder, greaterThan(ground + 9), reason: node.name);
          expect(
            node.renderOrder,
            lessThan(renderer.overlayRenderOrder - renderer.order * 10),
            reason: node.name,
          );
        }
      }
    });

    test(
      'tells the altitude of the point hit with an exaggerated terrain',
      () async {
        final controller = controllerAt(berlin);
        final terrain = TerrainProvider(
          const MapTerrain(exaggeration: 2),
          onChanged: () {},
          httpClient: MockClient((_) async => http.Response('', 404)),
        );
        addTearDown(terrain.dispose);
        final (:renderer, host: _) = attached(
          const ModelLayer(
            models: [MapModel(source: truck, position: berlin, altitude: 10)],
          ),
          controller,
          terrain: terrain,
        );
        drawFrame(renderer, controller);
        await pumpEventQueue();
        final hit =
            renderer.hitTest(controller.viewport!, const Offset(400, 300))!
                as ModelHit;
        // On its roof: 10 m up, exaggerated as the terrain is, and the 2 m
        // of the truck, which is not.
        expect(hit.altitude, closeTo(12, 1e-3));
      },
    );
  });

  group('a region download', () {
    test('takes the files of the models from addresses, each once', () async {
      final asked = <Uri>[];
      final client = MockClient((request) async {
        asked.add(request.url);
        if (request.url.path.endsWith('cdn/car.gltf')) {
          return http.Response(
            jsonEncode({
              'asset': {'version': '2.0'},
              'images': [
                {'uri': 'https://cdn.example.com/textures/paint.png'},
              ],
            }),
            200,
          );
        }
        if (request.url.path.endsWith('.gltf')) {
          return http.Response(
            jsonEncode({
              'asset': {'version': '2.0'},
              'buffers': [
                {'uri': 'car.bin'},
              ],
              'images': [
                {'uri': 'paint.png'},
              ],
            }),
            200,
          );
        }
        return http.Response.bytes([1, 2, 3], 200);
      });
      final cache = MapCache(httpClient: client);
      final download = cache.download(
        'models',
        const MapRegion(
          bounds: LatLngBounds(
            southwest: LatLng(52.5, 13.3),
            northeast: LatLng(52.51, 13.31),
          ),
          minZoom: 10,
          maxZoom: 10,
        ),
        layers: [
          ModelLayer(
            models: [
              const MapModel(source: truck, position: berlin),
              const MapModel(source: truck, position: LatLng(48, 11)),
              const MapModel(
                source: ModelSource.url('https://models.example.com/car.gltf'),
                position: berlin,
              ),
              MapModel(
                source: ModelSource.bytes(Uint8List(3)),
                position: berlin,
              ),
              const MapModel(
                source: ModelSource.asset('a.glb'),
                position: berlin,
              ),
            ],
          ),
        ],
      );
      final result = await download.done;
      expect(result.failed, 0);
      expect(
        asked.map((u) => u.toString()),
        unorderedEquals([
          'https://models.example.com/truck.glb?key=SECRET',
          'https://models.example.com/car.gltf',
          'https://models.example.com/car.bin',
          'https://models.example.com/paint.png',
        ]),
      );
      // Offline the map finds them.
      await cache
          .download(
            'cdn',
            const MapRegion(
              bounds: LatLngBounds(
                southwest: LatLng(52.5, 13.3),
                northeast: LatLng(52.51, 13.31),
              ),
              minZoom: 10,
              maxZoom: 10,
            ),
            layers: const [
              ModelLayer(
                models: [
                  MapModel(
                    source: ModelSource.url(
                      'https://models.example.com/cdn/car.gltf',
                    ),
                    position: berlin,
                  ),
                ],
              ),
            ],
          )
          .done;
      expect(
        asked.map((u) => u.toString()),
        contains('https://cdn.example.com/textures/paint.png'),
      );
      cache.policy = MapCachePolicy.cacheOnly;
      final offline = await cache.client.get(Uri.parse(truck.url!));
      expect(offline.statusCode, 200);
    });
  });
}

class _Bundle extends CachingAssetBundle {
  _Bundle(this.files);

  final Map<String, Uint8List> files;

  @override
  Future<ByteData> load(String key) async {
    final bytes = files[key];
    if (bytes == null) throw StateError('no asset $key');
    return ByteData.sublistView(bytes);
  }
}
