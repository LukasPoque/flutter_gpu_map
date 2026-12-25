import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;
import 'package:vector_math/vector_math.dart' show Vector3;

import '../camera/map_camera.dart';
import '../camera/map_controller.dart';
import '../camera/map_viewport.dart';
import '../layers/map_event.dart';
import '../layers/map_hit.dart';
import '../layers/map_layer.dart';
import '../layers/tiles3d_layer.dart';
import '../layers/tiles3d_timeline_layer.dart';
import '../render/background.dart';
import '../splats/splat_set.dart';
import '../terrain/map_terrain.dart';
import 'cutout.dart';
import 'mesh_work.dart';
import 'point_geometry.dart';
import 'tiles3d_renderer.dart';
import 'timeline_plan.dart';

/// Draws a [Tiles3DTimelineLayer]: every capture that is loaded has a
/// [Tiles3DRenderer] of its own with all its models in the scene, and only
/// the nodes of one of them are visible. So another one is shown between two
/// frames.
class Tiles3DTimelineRenderer extends MapLayerRenderer<Tiles3DTimelineLayer> {
  /// Creates the renderer of [layer]. [createCapture] makes the renderer of
  /// one capture, [background] does the heavy work.
  Tiles3DTimelineRenderer(
    super.layer, {
    Tiles3DRenderer Function(Tiles3DLayer capture) createCapture =
        Tiles3DRenderer.new,
    Background? background,
  }) : _create = createCapture,
       _background = background ?? Background.shared {
    node.name = '3d tiles timeline';
    _captures = [for (final capture in layer.captures) _Capture(this, capture)];
  }

  // How long a capture that is there only coarsely waits for the rest, before
  // it is shown as it is.
  static const double _patience = 0.25;

  // How many captures that are not shown get to look at a view in one frame,
  // and how many files are on their way for all of them.
  static const int _hiddenAtOnce = 2;
  static const int _hiddenLoads = 6;

  // How much of what was loaded ahead the graphics card takes in during one
  // frame, in bytes.
  static const int _warmUpBytes = 6 << 20;

  final Tiles3DRenderer Function(Tiles3DLayer capture) _create;
  final Background _background;

  late List<_Capture> _captures;

  // The capture that is asked for, the one that is on screen, and the one the
  // app was told of.
  _Capture? _wanted, _shown, _told;

  // For how long [_wanted] has been asked for, in seconds, and which way the
  // timeline moved the last time.
  double _waited = 0;

  // Whether another capture was asked for in the last frame.
  bool _turned = false;
  int _direction = 1;
  int _lastIndex = 0;

  // Counts the views, to tell which captures have not seen the last one.
  int _view = 0;
  (MapCamera, Size)? _viewOf;

  // What is drawn in this frame only for the graphics card to take it in.
  Node? _warmUp;
  final _warmingSplats = <OrderedSplats>[];

  double _time = 0;
  bool _loading = true;

  // Whether the camera was moved to the first capture that was asked for and
  // loaded, if that wants it to.
  bool _isPlaced = false;

  // The capture that was told that the mouse is over it.
  _Capture? _hovered;

  // What the layers below leave out, and the areas of the captures it was made
  // of.
  List<MapCutout> _ground = const [];
  Set<List<MapCutout>> _groundOf = Set.identity();
  bool _groundBusy = false;

  /// The place in the timeline of the capture on screen, or null.
  @visibleForTesting
  int? get debugShown =>
      _shown == null ? null : _nullIfNone(_captures.indexOf(_shown!));

  /// The places in the timeline of the captures that are loaded or loading.
  @visibleForTesting
  List<int> get debugKept => [
    for (final (i, capture) in _captures.indexed)
      if (capture.renderer != null) i,
  ];

  /// The number of tiles drawn in the last frame.
  @visibleForTesting
  int get debugVisibleTiles =>
      // ignore: invalid_use_of_visible_for_testing_member
      _shown?.renderer?.debugVisibleTiles ?? 0;

  /// About how much memory all captures take on the GPU.
  @visibleForTesting
  int get debugGpuBytes => _gpuBytes;

  int get _gpuBytes => _captures.fold(
    0,
    (sum, capture) => sum + (capture.renderer?.gpuBytes ?? 0),
  );

  static int? _nullIfNone(int index) => index < 0 ? null : index;

  @override
  void attach(MapLayerHost host) {
    super.attach(host);
    host.requestFrame();
  }

  @override
  void didUpdateLayer(Tiles3DTimelineLayer oldLayer) {
    if (!identical(oldLayer.captures, layer.captures)) _followCaptures();
    if (oldLayer.sharedGround != layer.sharedGround) _groundOf = Set.identity();
    host.requestFrame();
  }

  /// Matches the captures there are to those of the layer: one with the same
  /// tiles goes on as it is, wherever it is in the new list.
  void _followCaptures() {
    final before = _captures.toList();
    _Capture? take(bool Function(_Capture capture) test) {
      final at = before.indexWhere(test);
      return at < 0 ? null : before.removeAt(at);
    }

    final wanted = layer.captures;
    final after = <_Capture?>[
      for (final each in wanted) take((c) => identical(c.layer, each)),
    ];
    for (final (i, each) in wanted.indexed) {
      after[i] ??= take((c) => Tiles3DRenderer.showsSameTiles(c.layer, each))
        ?..update(each);
    }
    before.forEach(_drop);
    // Captures of another place.
    if (after.every((capture) => capture == null)) _isPlaced = false;
    _captures = [
      for (final (i, each) in wanted.indexed) after[i] ?? _Capture(this, each),
    ];
    if (before.contains(_told)) _told = null;
  }

  /// Lets go of what is loaded of [capture].
  void _drop(_Capture capture) {
    final renderer = capture.renderer;
    if (renderer == null) return;
    capture
      ..noteSize()
      ..renderer = null
      ..needsFrame = true;
    node.remove(renderer.node);
    renderer.dispose();
    if (capture == _shown) _shown = null;
  }

  Tiles3DRenderer _rendererOf(_Capture capture) {
    final existing = capture.renderer;
    if (existing != null) return existing;
    final renderer = capture.renderer = _create(capture.layer)
      ..order = order
      ..onInfo = capture.takeInfo;
    renderer.node.visible = false;
    node.add(renderer.node);
    return renderer..attach(capture);
  }

  @override
  void frame(MapFrame frame) {
    _time += frame.deltaSeconds;
    final viewport = frame.viewport;
    // What the layers below have seen in this frame.
    final cutoutsBefore = cutouts;
    final view = (viewport.camera, viewport.size);
    if (view != _viewOf) {
      _viewOf = view;
      _view++;
    }
    final index = layer.index;
    final wanted = index != null && index >= 0 && index < _captures.length
        ? _captures[index]
        : null;
    if (index != null && index != _lastIndex) {
      _direction = index - _lastIndex;
      _lastIndex = index;
    }
    _turned = !identical(wanted, _wanted) && _wanted != null;
    if (!identical(wanted, _wanted)) {
      _wanted = wanted;
      _waited = 0;
    } else {
      _waited += frame.deltaSeconds;
    }
    final before = _shown;
    if (wanted == null) {
      _show(null);
      _loading = false;
    } else {
      final renderer = _draw(wanted, frame, loads: Tiles3DRenderer.usualLoads);
      final waits = !identical(wanted, _shown) && _shown != null;
      if (wanted.info case final info? when !_isPlaced) {
        _isPlaced = true;
        if (wanted.layer.moveCameraOnLoad) {
          Tiles3DRenderer.lookAt(info, host.controller);
        }
      }
      if (!waits ||
          renderer.isComplete ||
          renderer.coversView && (wanted.wasComplete || _waited >= _patience)) {
        _show(wanted);
      } else {
        // The one on screen goes on following the view.
        _draw(_shown!, frame, loads: 0);
        // Time only goes on with the frames.
        if (renderer.coversView) host.requestFrame();
      }
      _loading = renderer.isLoading;
    }
    final budget = layer.maxBytes ?? Tiles3DTimelineLayer.defaultMaxBytes;
    final (:order, :fixed) = _order();
    final planned = _planned(order, fixed, budget);
    _loadAhead(frame, wanted, planned);
    _warm(viewport);
    _keepWithin(budget, order.skip(fixed).toList());
    _makeGround(planned);
    if (!listEquals(cutouts, cutoutsBefore)) {
      // The layers below come to know in the next frame.
      _loading = true;
      host.requestFrame();
    }

    final shown = _shown;
    if (!identical(before, shown) &&
        before?.renderer?.attribution != shown?.renderer?.attribution) {
      host.layerMetadataChanged();
    }
    if (shown != null &&
        !identical(shown, _told) &&
        shown.renderer!.coversView) {
      _told = shown;
      layer.onShown?.call(_captures.indexOf(shown));
    }
  }

  void _show(_Capture? capture) {
    if (capture == null) _told = null;
    if (!identical(capture, _hovered)) _hover(null, null);
    if (identical(capture, _shown)) return;
    _shown?.renderer?.node.visible = false;
    capture?.renderer?.node.visible = true;
    _shown = capture;
  }

  /// Tells [capture] that the mouse is over it at [hit], and the one it was
  /// over before that it has left.
  void _hover(_Capture? capture, MapHit? hit) {
    final before = _hovered;
    _hovered = capture;
    if (before != null && !identical(before, capture)) {
      before.layer.handleHover(null, host.controller);
    }
    capture?.layer.handleHover(hit, host.controller);
  }

  @override
  void reportHover(MapHit? hit) => _hover(hit == null ? null : _shown, hit);

  /// Lets [capture] look at the view of [frame] and ask for what it needs,
  /// with up to [loads] files on their way.
  Tiles3DRenderer _draw(
    _Capture capture,
    MapFrame frame, {
    required int loads,
    bool isHidden = false,
  }) {
    final renderer = _rendererOf(capture);
    capture
      ..needsFrame = false
      ..seen = _view;
    renderer
      ..isHidden = isHidden
      ..maxLoads = loads
      ..frame(
        MapFrame(
          viewport: frame.viewport,
          // All the time since it was drawn the last time.
          deltaSeconds: _time - capture.drawnAt,
          pixelRatio: frame.pixelRatio,
          haze: frame.haze,
        ),
      );
    capture.drawnAt = _time;
    if (renderer.isComplete) {
      capture
        ..wasComplete = true
        ..noteSize();
    }
    if (renderer.knowsCutouts) capture.takeCutouts(renderer.cutouts);
    return renderer;
  }

  /// All captures, the most wanted first. The first [fixed] of them are kept
  /// whatever they take: the one that is asked for and the one on screen.
  ({List<_Capture> order, int fixed}) _order() {
    final fixed = {?_wanted, ?_shown};
    if (_captures.isEmpty) return (order: const [], fixed: 0);
    final all = {
      ...fixed,
      for (final place in captureOrder(
        _captures.length,
        _lastIndex.clamp(0, _captures.length - 1),
        direction: _direction,
      ))
        _captures[place],
    };
    return (order: all.toList(), fixed: fixed.length);
  }

  /// The captures worth having now: those of [order], of which the first
  /// [fixed] are there anyway, that fit into [budget].
  List<_Capture> _planned(List<_Capture> order, int fixed, int budget) {
    final fit = capturesThatFit(
      [for (final capture in order) capture.sizeOnGpu],
      budget,
      always: fixed,
    );
    return order.sublist(0, math.min(fit, fixed + (layer.preload ?? fit)));
  }

  /// Loads the captures of [planned] around the one that is [wanted], once that
  /// is there or has failed.
  void _loadAhead(MapFrame frame, _Capture? wanted, List<_Capture> planned) {
    final first = wanted?.renderer;
    if (first != null && first.isLoading && !first.isComplete) return;
    final hidden = [
      for (final capture in planned)
        if (!identical(capture, wanted)) capture,
    ];
    // Something of every one of them comes before all of any.
    final order = [
      for (final capture in hidden)
        if (!(capture.renderer?.coversView ?? false)) capture,
      for (final capture in hidden)
        if (capture.renderer?.coversView ?? false) capture,
    ];
    var free = _hiddenLoads;
    for (final capture in _captures) {
      if (!identical(capture, wanted)) {
        free -= capture.renderer?.activeLoads ?? 0;
      }
    }
    var turns = _hiddenAtOnce;
    var isMore = false;
    for (final capture in order) {
      final renderer = capture.renderer;
      final active = renderer?.activeLoads ?? 0;
      final wants = renderer == null
          ? free > 0
          : capture.needsFrame ||
                capture.seen != _view ||
                (free > 0 && renderer.hasMoreToLoad);
      if (!wants) continue;
      if (turns == 0) {
        isMore = true;
        break;
      }
      turns--;
      final drawn = _draw(
        capture,
        frame,
        loads: active + math.max(free, 0),
        isHidden: true,
      );
      free -= drawn.activeLoads - active;
    }
    if (isMore) host.requestFrame();
  }

  /// Draws something of what was loaded ahead behind the camera, once.
  ///
  /// The driver keeps a texture that it is given in main memory until it is
  /// drawn with for the first time. For a capture with a million splats that
  /// takes some 50 milliseconds, which would be in the frame that shows it.
  void _warm(MapViewport viewport) {
    if (_warmUp case final last?) node.remove(last);
    _warmUp = null;
    for (final splats in _warmingSplats) {
      splats.isWarmingUp = false;
    }
    _warmingSplats.clear();
    final capture = _captures
        .where((capture) => capture.renderer?.hasUnseen ?? false)
        .firstOrNull;
    if (capture == null || identical(capture, _shown)) return;
    final warmUp = Node(name: 'warm up')
      ..position = Vector3(
        viewport.eyeX - viewport.viewX * viewport.distance,
        viewport.eyeY - viewport.viewY * viewport.distance,
        viewport.eyeZ - viewport.viewZ * viewport.distance,
      );
    void add(Node from) {
      final mesh = from.mesh;
      // Points have no texture.
      if (mesh != null && mesh.primitives.first.geometry is! PointGeometry) {
        for (final MeshPrimitive(:geometry) in mesh.primitives) {
          if (geometry is! OrderedSplats) continue;
          geometry.isWarmingUp = true;
          _warmingSplats.add(geometry);
        }
        // Without the place and the size it has in its tile, so it is made a
        // speck, which cannot reach into the view.
        warmUp.add(
          Node()
            ..scale = Vector3.all(1e-6)
            ..frustumCulled = false
            ..mesh = mesh,
        );
      }
      from.children.forEach(add);
    }

    capture.renderer!.takeUnseen(_warmUpBytes).forEach(add);
    node.add(_warmUp = warmUp);
    host.requestFrame();
  }

  /// Lets the last of [others] go until all captures fit into [budget].
  ///
  /// The order is that of [_planned], which counts at least what every one of
  /// them takes now: so none is dropped here to be loaded again there.
  void _keepWithin(int budget, List<_Capture> others) {
    var sum = _gpuBytes;
    for (final capture in others.reversed) {
      if (sum <= budget) return;
      final renderer = capture.renderer;
      if (renderer == null) continue;
      sum -= renderer.gpuBytes;
      _drop(capture);
    }
  }

  /// Joins the areas that the captures clear in the layers below. That changes
  /// the layers below each time, so it is done when the capture on screen needs
  /// it, and once more when all of them are known.
  void _makeGround(List<_Capture> planned) {
    if (!layer.sharedGround || _groundBusy) return;
    final areas = Set<List<MapCutout>>.identity()
      ..addAll([
        for (final _Capture(:cutouts) in _captures)
          if (cutouts != null && cutouts.isNotEmpty) cutouts,
      ]);
    final shown = _shown?.cutouts;
    final isMissing =
        shown != null && shown.isNotEmpty && !_groundOf.contains(shown);
    if (!isMissing) {
      final isAllKnown = planned.every(
        (capture) =>
            capture.cutouts != null ||
            // Or has failed.
            !(capture.renderer?.isLoading ?? true),
      );
      if (!isAllKnown) return;
      if (areas.length == _groundOf.length && _groundOf.containsAll(areas)) {
        return;
      }
    }
    _join(areas);
  }

  Future<void> _join(Set<List<MapCutout>> areas) async {
    final all = [for (final area in areas) ...area];
    if (areas.length <= 1) {
      _ground = all;
      _groundOf = areas;
      return;
    }
    _groundBusy = true;
    try {
      _ground = await _background.run(joinCutouts, all, first: true);
    } on Object catch (error) {
      debugPrint(
        'flutter_gpu_map: could not join the outlines of the captures: '
        '${withoutSecrets('$error')}',
      );
      _ground = all;
    }
    _groundOf = areas;
    _groundBusy = false;
    if (isAttached) host.requestFrame();
  }

  @override
  bool get isLoading => _loading || _groundBusy;

  @override
  bool get isPlaying => _turned;

  @override
  bool get hasHardEdges => _shown?.renderer?.hasHardEdges ?? false;

  @override
  String? get attribution => _shown?.renderer?.attribution;

  @override
  MapGroundSurface? get surface => _shown?.renderer?.surface;

  @override
  bool get honorsCutouts => true;

  @override
  List<MapCutout> get cutouts {
    final shown = _shown;
    if (shown == null) return const [];
    return layer.sharedGround ? _ground : shown.cutouts ?? const [];
  }

  @override
  MapHit? hitTest(MapViewport viewport, Offset point) =>
      _shown?.renderer?.hitTest(viewport, point);

  @override
  void dispose() {
    _captures.forEach(_drop);
    super.dispose();
  }
}

/// One capture of a timeline, and the map as its renderer sees it.
class _Capture implements MapLayerHost {
  _Capture(this._timeline, this.layer);

  final Tiles3DTimelineRenderer _timeline;
  Tiles3DLayer layer;

  /// What draws it; null while nothing of it is loaded.
  Tiles3DRenderer? renderer;

  /// Whether something came for it since it was drawn the last time.
  bool needsFrame = true;

  /// The view it was drawn for the last time, and when.
  int seen = -1;
  double drawnAt = 0;

  /// Whether all of a view was there once: it then waits for nothing when it
  /// is asked for.
  bool wasComplete = false;

  // The size it had when all of a view was there, or else the last time.
  CaptureSize _size = (bytes: 0, isAll: false);

  /// Where it is, once its tileset was loaded.
  Tileset3DInfo? info;

  /// The areas it clears in the layers below, once they are known. They stay
  /// known when it is dropped.
  List<MapCutout>? cutouts;

  // The areas as its renderer has them.
  List<MapCutout>? _found;

  /// About how much memory it takes on the GPU, or will take.
  CaptureSize get sizeOnGpu {
    final renderer = this.renderer;
    if (renderer == null) return _size;
    final bytes = renderer.gpuBytes;
    if (renderer.isComplete) return (bytes: bytes, isAll: true);
    return (
      bytes: math.max(_size.bytes, bytes),
      // One that failed takes no more than it does.
      isAll: _size.isAll || !renderer.isLoading && !renderer.coversView,
    );
  }

  /// Remembers how much it takes, for when it is dropped.
  void noteSize() => _size = sizeOnGpu;

  /// Takes the areas that its renderer worked out. A capture that is loaded
  /// again clears what it did before: the layers below then stay as they are.
  void takeCutouts(List<MapCutout> found) {
    if (identical(found, _found)) return;
    _found = found;
    final known = cutouts;
    if (known == null || !sameCutouts(known, found)) cutouts = found;
  }

  /// Tells the app that the tileset is loaded, the first time.
  void takeInfo(Tileset3DInfo info) {
    final isNew = this.info == null;
    this.info = info;
    if (isNew) layer.onLoaded?.call(info);
  }

  void update(Tiles3DLayer newLayer) {
    final before = layer;
    layer = newLayer;
    if (renderer == null && !Tiles3DRenderer.clearsSame(before, newLayer)) {
      cutouts = null;
    }
    renderer?.updateLayer(newLayer);
    needsFrame = true;
  }

  MapLayerHost get _host => _timeline.host;

  @override
  Scene get scene => _host.scene;

  @override
  MapController get controller => _host.controller;

  @override
  MapTerrainSurface? get terrain => _host.terrain;

  @override
  http.Client? get httpClient => _host.httpClient;

  @override
  List<MapCutout> cutoutsAbove(MapLayerRenderer renderer) =>
      _host.cutoutsAbove(_timeline);

  @override
  bool hasCuttableBelow(MapLayerRenderer renderer) =>
      _host.hasCuttableBelow(_timeline);

  @override
  void requestFrame() {
    needsFrame = true;
    _host.requestFrame();
  }

  @override
  void layerMetadataChanged() {
    if (identical(_timeline._shown, this)) _host.layerMetadataChanged();
  }

  @override
  void report(MapEvent event) => _host.report(event);
}
