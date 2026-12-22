import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/widgets/hover_tracker.dart';
import 'package:flutter_gpu_map/src/tiles/tile_fetcher.dart';
import 'package:flutter_gpu_map/src/widgets/map_gestures.dart';
import 'package:flutter_test/flutter_test.dart';

const _source = VectorTileSource.xyz('https://example.com/{z}/{x}/{y}');
const berlin = LatLng(52.52, 13.405);

/// Cases found by a review of the camera, the controller and the widgets.
void main() {
  test('a layer rebuilt by the app while hovered still hears the leave', () {
    // The map keys the tracker by renderer: an app that calls setState in
    // onHover builds a new layer object every time, the renderer stays.
    final leaves = <String>[];
    VectorTileLayer layer() => VectorTileLayer(
      onHover: (hit) {
        if (hit == null) leaves.add('left');
      },
    );
    final renderer = Object();
    var current = layer();
    final tracker = HoverTracker<Object>();
    void report(Object key, MapHit? hit) =>
        current.handleHover(hit, MapController());
    tracker.update({
      renderer: MapHit(
        layer: current,
        position: const LatLng(1, 1),
        altitude: 0,
        distance: 1,
      ),
    }, report);
    current = layer(); // the same layer, built again by setState
    // Next mouse move: the pointer left the feature.
    tracker.update({renderer: null}, report);
    expect(leaves, ['left']);
  });

  test('a long burst of state changes means "all changed", not "none"', () {
    final controller = MapController();
    addTearDown(controller.dispose);
    const layer = VectorTileLayer(
      style: MapStyle(source: _source, layers: []),
    );
    final before = controller.featureStateVersion(_source);
    controller.setFeatureState(layer, 1, {'selected': true});
    final seen = controller.featureStateVersion(_source);
    // A box selection of 5000 features in one go.
    for (var id = 2; id <= 5001; id++) {
      controller.setFeatureState(layer, id, {'selected': true});
    }
    expect(before, lessThan(seen));
    final changed = controller.featureStatesChangedSince(_source, seen);
    // Either null (rebuild all) or a set that holds the changed ids.
    expect(
      changed == null || changed.contains(2),
      isTrue,
      reason: 'got a set of ${changed?.length} ids without feature 2',
    );
  });

  test('removeFeatureState with a key but no id removes every state', () {
    final controller = MapController();
    addTearDown(controller.dispose);
    const layer = VectorTileLayer(
      style: MapStyle(source: _source, layers: []),
    );
    controller.setFeatureState(layer, 1, {'hover': true, 'selected': true});
    controller.removeFeatureState(layer, key: 'hover');
    expect(controller.featureState(layer, 1), {'selected': true});
  });

  for (final leftFirst in [true, false]) {
    testWidgets('two fingers side by side moving up tilt the map, the '
        '${leftFirst ? 'left' : 'right'} one down first', (tester) async {
      final controller = MapController(
        camera: const MapCamera(center: LatLng(52, 13), zoom: 14),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GpuMap(controller: controller),
        ),
      );
      final middle = tester.getCenter(find.byType(GpuMap));
      final side = Offset(leftFirst ? -40 : 40, 0);
      final first = await tester.startGesture(middle + side, pointer: 7);
      final second = await tester.startGesture(middle - side, pointer: 8);
      for (var i = 0; i < 20; i++) {
        await first.moveBy(const Offset(0, -6));
        await second.moveBy(const Offset(0, -6));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await first.up();
      await second.up();
      await tester.pumpAndSettle();
      expect(controller.camera.pitch, greaterThan(10));
      expect(controller.camera.bearing, 0);
      expect(controller.camera.zoom, closeTo(14, 0.02));
    });

    testWidgets('a twist turns the map by its angle, the '
        '${leftFirst ? 'left' : 'right'} finger down first', (tester) async {
      final controller = MapController(
        camera: const MapCamera(center: LatLng(52, 13), zoom: 14),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GpuMap(controller: controller),
        ),
      );
      final middle = tester.getCenter(find.byType(GpuMap));
      Offset at(double degrees) =>
          Offset.fromDirection(degrees * math.pi / 180, leftFirst ? -80 : 80);
      final first = await tester.startGesture(middle + at(0), pointer: 7);
      final second = await tester.startGesture(middle - at(0), pointer: 8);
      for (var a = 2.0; a <= 60; a += 2) {
        await first.moveTo(middle + at(a));
        await second.moveTo(middle - at(a));
        await tester.pump(const Duration(milliseconds: 16));
      }
      // The first degrees are the slop of the gesture.
      expect(controller.camera.bearing, inInclusiveRange(-60, -25));
      expect(controller.camera.pitch, 0);
      await first.up();
      await second.up();
      await tester.pumpAndSettle();
    });
  }

  testWidgets('lifting one finger of a pinch does not grab what lies under the '
      'other finger\'s old place', (tester) async {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14),
    );
    addTearDown(controller.dispose);
    final asked = <Offset>[];
    final updates = <Offset>[];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 400,
            height: 400,
            child: MapGestures(
              controller: controller,
              enabled: true,
              dragAt: (point) {
                asked.add(point);
                // Something to drag in the top left quarter.
                return point.dx < 100 && point.dy < 100
                    ? MapLayerDrag(update: updates.add, end: (_) {})
                    : null;
              },
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    controller.attach(
      const Size(400, 400),
      minZoom: 0,
      maxZoom: 22,
      maxPitch: 60,
    );
    final origin = tester.getTopLeft(find.byType(MapGestures));
    // Finger A on empty map, finger B on the draggable thing.
    final a = await tester.startGesture(
      origin + const Offset(300, 300),
      pointer: 11,
    );
    await tester.pump();
    final b = await tester.startGesture(
      origin + const Offset(50, 50),
      pointer: 12,
    );
    await tester.pump();
    // Pinch apart a little.
    await a.moveBy(const Offset(30, 30));
    await b.moveBy(const Offset(-20, -20));
    await tester.pump();
    asked.clear();
    // B lifts; A keeps moving: that is still the map's gesture.
    await b.up();
    await tester.pump();
    await a.moveBy(const Offset(20, 0));
    await tester.pump();
    await a.moveBy(const Offset(20, 0));
    await tester.pump();
    await a.up();
    await tester.pump(const Duration(seconds: 1));
    expect(asked, isEmpty, reason: 'dragAt was asked at $asked');
    expect(updates, isEmpty, reason: 'the item moved to $updates');
  });

  for (final (name, build) in <(String, Widget Function())>[
    (
      'AnimatedPositioned',
      () => const AnimatedPositioned(
        duration: Duration(milliseconds: 200),
        left: 12,
        bottom: 12,
        child: SizedBox(width: 80, height: 4),
      ),
    ),
    (
      'PositionedDirectional',
      () => const PositionedDirectional(
        start: 12,
        bottom: 12,
        child: SizedBox(width: 80, height: 4),
      ),
    ),
  ]) {
    testWidgets('a scale bar may stand in the map as a $name', (tester) async {
      final controller = MapController(
        camera: const MapCamera(center: berlin, zoom: 14),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 800,
            height: 600,
            child: GpuMap(
              controller: controller,
              layers: const [],
              children: [MapScaleBar(builder: (context, scales) => build())],
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a pinch while following keeps following', (tester) async {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 400,
            height: 400,
            child: MapGestures(
              controller: controller,
              enabled: true,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    controller.attach(
      const Size(400, 400),
      minZoom: 0,
      maxZoom: 22,
      maxPitch: 60,
    );
    controller.followMode = MapFollowMode.position;
    final origin = tester.getTopLeft(find.byType(MapGestures));
    final a = await tester.startGesture(
      origin + const Offset(150, 200),
      pointer: 11,
    );
    final b = await tester.startGesture(
      origin + const Offset(250, 200),
      pointer: 12,
    );
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await a.moveBy(const Offset(-8, 0));
      await b.moveBy(const Offset(8, 0));
      await tester.pump();
    }
    expect(controller.camera.zoom, greaterThan(14));
    expect(controller.followMode, MapFollowMode.position);
    // The fingers lift one after the other; the last one twitches.
    await b.up();
    await a.moveBy(const Offset(1, 0));
    await a.up();
    await tester.pump(const Duration(seconds: 1));
    expect(controller.followMode, MapFollowMode.position);
  });

  testWidgets('panning the map with a finger keeps the text field focused', (
    tester,
  ) async {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14),
    );
    addTearDown(controller.dispose);
    final text = TextEditingController();
    addTearDown(text.dispose);
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: [
            SizedBox(
              width: 300,
              height: 40,
              child: EditableText(
                controller: text,
                focusNode: focus,
                style: const TextStyle(),
                cursorColor: const Color(0xFF000000),
                backgroundCursorColor: const Color(0xFF000000),
              ),
            ),
            SizedBox(
              width: 800,
              height: 500,
              child: GpuMap(controller: controller, layers: const []),
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.byType(EditableText));
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    // The user pans the map with a finger while typing (Android).
    await tester.drag(find.byType(GpuMap), const Offset(40, 0));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
  });

  testWidgets('a popup keeps the state of its content off screen', (
    tester,
  ) async {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14),
    );
    addTearDown(controller.dispose);
    var created = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 800,
          height: 600,
          child: GpuMap(
            controller: controller,
            layers: const [],
            children: [
              MapPopup(position: berlin, child: _Counted(() => created++)),
            ],
          ),
        ),
      ),
    );
    expect(created, 1);
    // The place leaves the view for a moment (a pan, or the keyboard that
    // makes the map shorter) and comes back.
    controller.moveTo(center: const LatLng(52.52, 13.5));
    await tester.pump();
    controller.moveTo(center: berlin);
    await tester.pump();
    expect(created, 1, reason: 'the content was built anew');
  });

  test('flyTo from code while following goes where it was asked', () {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14),
    )..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60);
    addTearDown(controller.dispose);
    controller.followMode = MapFollowMode.position;
    const paris = LatLng(48.8566, 2.3522);
    controller.flyTo(center: paris, zoom: 12);
    // What GpuMap does every frame: tick, then the location layer's
    // frame() calls follow() with the user's place.
    for (var i = 0; i < 600; i++) {
      controller.tick(1 / 60);
      controller.follow(berlin);
    }
    expect(controller.camera.center.distanceTo(paris), lessThan(10));
  });

  testWidgets('quick presses of zoom in add up', (tester) async {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14),
    );
    addTearDown(controller.dispose);
    late MapZoomActions actions;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 800,
          height: 600,
          child: GpuMap(
            controller: controller,
            layers: const [],
            children: [
              MapZoomButtons(
                builder: (context, zoom) {
                  actions = zoom;
                  return const SizedBox();
                },
              ),
            ],
          ),
        ),
      ),
    );
    actions.zoomIn();
    await tester.pump(const Duration(milliseconds: 50));
    actions.zoomIn();
    await tester.pumpAndSettle();
    expect(controller.camera.zoom, closeTo(16, 0.01));
  });

  test('a load error takes its status from "HTTP", and shows no secret', () {
    final error = MapLoadError.of(
      TileFetchException(
        Uri.parse('https://user:pw@tiles-500.example.com/a.png?key=SECRET'),
        'refused by https://user:pw@tiles-500.example.com/a.png?key=SECRET',
      ),
    );
    expect(error.statusCode, isNull);
    expect(error.message, isNot(contains('SECRET')));
    expect(error.message, isNot(contains('pw')));
    expect(error.message, contains('https://tiles-500.example.com/a.png'));
    final notFound = MapLoadError.of(
      TileFetchException(Uri.parse('https://t.example.com/1/2/3'), 'HTTP 404'),
    );
    expect(notFound.statusCode, 404);
  });

  test('an interrupted padding animation ends at its padding', () {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14),
    )..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60);
    addTearDown(controller.dispose);
    const sheet = EdgeInsets.only(bottom: 300);
    controller.animateTo(padding: sheet);
    controller.tick(0.1);
    expect(controller.padding, isNot(sheet));
    controller.stop(); // a finger on the map
    expect(controller.padding, sheet);
  });

  test('turning the map from code ends turning with the heading', () {
    final controller = MapController(
      camera: const MapCamera(center: berlin, zoom: 14, bearing: 40),
    )..attach(const Size(800, 600), minZoom: 0, maxZoom: 22, maxPitch: 60);
    addTearDown(controller.dispose);
    controller.followMode = MapFollowMode.heading;
    controller.animateTo(bearing: 0); // the compass's reset to north
    expect(controller.followMode, MapFollowMode.position);
    controller.animateTo(zoom: 15); // zooming keeps following
    expect(controller.followMode, MapFollowMode.position);
    controller.jumpTo(controller.camera.copyWith(center: const LatLng(1, 1)));
    expect(controller.followMode, MapFollowMode.none);
  });
}

class _Counted extends StatefulWidget {
  const _Counted(this.onCreate);
  final VoidCallback onCreate;
  @override
  State<_Counted> createState() => _CountedState();
}

class _CountedState extends State<_Counted> {
  @override
  void initState() {
    super.initState();
    widget.onCreate();
  }

  @override
  Widget build(BuildContext context) => const SizedBox(width: 100, height: 50);
}
