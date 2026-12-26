import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;
import 'package:vector_math/vector_math.dart';

import '../cache/cache_control.dart';
import '../camera/map_camera.dart';
import '../camera/map_controller.dart';
import '../camera/map_viewport.dart';
import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../layers/map_event.dart';
import '../layers/map_hit.dart';
import '../layers/map_layer.dart';
import '../layers/tiles3d_layer.dart';
import '../render/background.dart';
import '../render/fmat_template.dart';
import '../render/globe_parameters.dart';
import '../render/model_renderer.dart' show ModelRenderer;
import '../render/retry.dart';
import '../render/world_space.dart';
import '../splats/gltf_splats.dart';
import '../splats/splat_ground.dart' show PlacedSplats;
import '../splats/splat_hit.dart';
import '../splats/splat_set.dart';
import '../splats/splat_sorter.dart';
import '../tiles/url_privacy.dart';
import 'cesium_ion.dart';
import 'cutout.dart';
import 'ecef.dart';
import 'implicit_tiling.dart';
import 'mesh_work.dart';
import 'point_geometry.dart';
import 'surface.dart' show TileHeights;
import 'tile_content.dart';
import 'tile_features.dart';
import 'tile_meshes.dart';
import 'tile_reading.dart';
import 'tile_selection.dart';
import 'tile_uri.dart';
import 'tileset.dart';

/// A request that the server refused.
class TileRequestException extends http.ClientException {
  /// Creates the exception of an answer with [statusCode]. [uri] must not
  /// hold a key or token: it is printed.
  TileRequestException(this.statusCode, Uri uri)
    : super('HTTP $statusCode', uri);

  /// The HTTP status of the answer.
  final int statusCode;
}

/// Reads the features of a model, given the schema of its properties when
/// that is in a file of its own; a function of its own to run off the UI
/// thread.
TileFeatures? _readFeatures((TileModel, Map<String, Object?>?) job) =>
    readTileFeatures(job.$1.glb, batch: job.$1.batchTable, schema: job.$2);

/// The name of the nodes that draw splats.
const _splatsName = 'splats';

/// Whether [node] draws what is no surface: points, that only the shader
/// spreads, and splats. They are not trimmed, tell no height of the ground
/// and are hit in a way of their own.
bool _isCloud(Node node) => node.name == 'points' || node.name == _splatsName;

/// A mesh of a loaded tile, its geometry as it was loaded, and its way to the
/// frame of the tile.
typedef _TileMesh = ({
  MeshPrimitive primitive,
  Geometry geometry,
  Matrix4 toHolder,
  bool isGround,
});

/// What a tile shows, before it is put into the scene.
class _TileContent {
  _TileContent(this.holder);

  final Node holder;
  final copyrights = <String>{};
  final splatSets = <(Uri, OrderedSplats)>[];
  final clouds = <(Node, FmatMaterial)>[];
  var bentMaterials = const <FmatMaterial>[];
  var untrimmed = const <(MeshPrimitive, Geometry)>[];
  int cutVersion = -1;
  TileHeights? heights;

  void credit(String? copyright) {
    for (final name in (copyright ?? '').split(';')) {
      if (name.trim().isNotEmpty) copyrights.add(name.trim());
    }
  }
}

/// What is known once the root of a tileset is loaded.
typedef _Root = ({
  Tile3D tile,
  Tileset3DInfo info,
  _Access access,
  String? copyright,
});

/// The headers for the files of a tileset, and the server they are meant
/// for.
typedef _Access = ({Uri server, Map<String, String> headers});

/// The ground a [Tiles3DLayer] with `isGround` gives the map: the heights of
/// the tiles in view.
class _TilesSurface implements MapGroundSurface, ChangingGround {
  _TilesSurface(this._renderer);

  // One count for all of them: the ground of the map may become another
  // layer, or another capture of a timeline, from one frame to the next.
  static int _changes = 0;

  @override
  int groundChange = ++_changes;

  // The tiles the heights were last read from.
  int _tiles = 0;

  /// Notes the tiles the ground is made of in this frame.
  void made(List<Tile3D> tiles) {
    var signature = tiles.length;
    for (final tile in tiles) {
      signature = 0x3fffffff & (signature + identityHashCode(tile));
    }
    if (signature != _tiles) {
      _tiles = signature;
      groundChange = ++_changes;
    }
  }

  final Tiles3DRenderer _renderer;

  double _center = 0;
  bool _known = false;

  /// How far around the middle of the view to look for the ground, in
  /// normalized Mercator.
  double reach = 0;

  @override
  double get centerElevation => _center;

  @override
  double minHeight = 0;

  @override
  double maxHeight = 0;

  @override
  double sceneHeightAt(double mercatorX, double mercatorY) =>
      _renderer._heightAt(mercatorX, mercatorY) ?? _center;

  @override
  bool advance(double deltaSeconds, double centerX, double centerY) {
    // The lowest of the ground around the middle: the street rather than
    // the roofs beside it, so the camera does not jump over every house.
    double? target;
    for (var i = 0; i < 9; i++) {
      final angle = i * math.pi / 4;
      final r = i == 8 ? 0.0 : reach;
      final h = _renderer._heightAt(
        centerX + math.cos(angle) * r,
        centerY + math.sin(angle) * r,
      );
      if (h != null && (target == null || h < target)) target = h;
    }
    if (target == null) return false;
    if (!_known) {
      _known = true;
      _center = target;
      return true;
    }
    final difference = target - _center;
    if (difference.abs() < 0.01) {
      _center = target;
      return false;
    }
    _center += difference * (1 - math.exp(-deltaSeconds.clamp(0.0, 0.1) * 6));
    return true;
  }
}

/// Draws a [Tiles3DLayer]: walks the tile tree every frame, picks the tiles
/// whose detail matches the view, and streams their models into the scene.
class Tiles3DRenderer extends MapLayerRenderer<Tiles3DLayer> {
  /// Creates the renderer of [layer]. [now] tells the time of day,
  /// [background] does the heavy work.
  Tiles3DRenderer(
    super.layer, {
    DateTime Function() now = DateTime.now,
    Background? background,
    SplatSorter? sorter,
  }) : _now = now,
       _background = background ?? Background.shared,
       _sorter = sorter ?? SplatSorter.shared,
       _client = layer.httpClient ?? http.Client(),
       _ownsClient = layer.httpClient == null {
    node.name = '3d tiles';
  }

  /// How many files are on their way at a time, as a rule.
  static const int usualLoads = 6;

  // The most tiles whose models are read for the outline of the tileset.
  static const int _maxOutlineTiles = 48;

  // How often a tile may fail before the outline is made without it.
  static const int _maxOutlineFailures = 3;

  // How many tiles are trimmed anew at a time.
  static const int _maxTrims = 3;

  // How often a tile that loads is trimmed again because the layers above
  // changed meanwhile, before it is shown as it is.
  static const int _maxLoadTrims = 3;

  // How many nested tilesets are kept, and for how many frames at least.
  static const int _maxNestedTilesets = 256;
  static const int _nestedTilesetFrames = 300;

  // The least time between two sessions, in which a refusal is not taken
  // for a session that has run out.
  static const Duration _sessionTime = Duration(minutes: 10);

  final DateTime Function() _now;
  final Background _background;

  http.Client _client;
  bool _ownsClient;

  // The headers of the requests for tiles: the layer's, plus what Cesium
  // ion asks for.
  _Access? _access;

  // The schemas of the features of models that keep them in another file.
  final _schemas = <Uri, Future<Map<String, Object?>>>{};

  // What this layer clears in the layers below it.
  List<MapCutout> _cutouts = const [];

  // Whether the outline of the models is still to be worked out, and the
  // tiles it is made from.
  bool _outlinePending = false;
  final List<Tile3D> _outlineTiles = [];

  // Counts the outlines asked for, and whether one is being worked out.
  int _outlineRun = 0;
  bool _outlineBusy = false;

  // The tiles the outline was made without, because they failed.
  final Set<Tile3D> _outlineMissed = {};

  // Whether a layer below would be cut at all.
  bool _cutWanted = false;

  // The ground this layer is, when it is the ground.
  late final _TilesSurface _surface = _TilesSurface(this);
  final _heights = <Tile3D, TileHeights>{};
  List<Tile3D> _ground = const [];

  // Whose data is in view, and for which set of tiles that was worked out.
  String? _credits;
  int _creditsOf = 0;

  // The cutouts of the layers above, and a number that changes with them.
  List<MapCutout> _cuts = const [];
  int _cutVersion = 0;

  bool _warnedUnreadable = false;

  // The tiles on screen that are being trimmed anew.
  final _trimming = <Tile3D>{};

  // The geometry of trimmed tiles as it was loaded, to restore it.
  final _untrimmed = <Tile3D, List<(MeshPrimitive, Geometry)>>{};

  // The material that bends large tiles onto the globe, and the instances
  // of it in loaded tiles.
  Future<FmatTemplate>? _globeTemplate;
  final _bentMaterials = <Tile3D, List<FmatMaterial>>{};

  // The splats in loaded tiles, each with the file they came in.
  final _splatSets = <Tile3D, List<(Uri, OrderedSplats)>>{};
  static const _noSplats = <(Uri, OrderedSplats)>[];
  final SplatSorter _sorter;

  // The splats of a capture that is loaded ahead are sorted anew when the view
  // has turned by some 15 degrees: they are in about the right order then when
  // it is shown, and the ones on screen are sorted first.
  static const double _hiddenView = 0.966;

  // The direction of the last view.
  var _view = Vector3(0, -1, 0);

  // How many splats are kept in memory when they are not in view: a million
  // of them take about 350 MB.
  static const int _maxIdleSplats = 2000000;

  // The loaded tiles that draw nothing but splats.
  final _softTiles = <Tile3D>{};

  bool _hardEdges = true;

  /// Splats fade out toward their rims, so a view of nothing else does
  /// without multisampling, which costs them more than anything.
  @override
  bool get hasHardEdges => _hardEdges;

  // The material of point clouds, and the instances of it in loaded tiles.
  Future<FmatTemplate>? _pointTemplate;
  final _clouds = <Tile3D, List<(Node, FmatMaterial)>>{};

  Tile3D? _root;
  String? _copyright;

  late final RetryClock _clock = RetryClock(() {
    if (isAttached) host.requestFrame();
  });

  late final RetryingLoad<_Root> _rootLoad = RetryingLoad(
    clock: _clock,
    onLoaded: _takeRoot,
    onFailed: (error) {
      debugPrint(
        'flutter_gpu_map: could not read tileset '
        '${withoutSecrets(layer.url)}: ${withoutSecrets('$error')}',
      );
      host.report(MapLoadError.of(error, layer: layer));
    },
    onSettled: () => host.requestFrame(),
  );

  // Whether the tileset was started over because its session had run out:
  // answers in the cache are of an old session then.
  bool _refreshed = false;

  // When the server gave out the session in use, by the time of day (the
  // map draws no frames while it rests); null when it may be one from the
  // cache, of whatever age.
  DateTime? _sessionSince;

  final Set<Tile3D> _loaded = {};

  /// How many files may be on their way at a time. A timeline shares them out
  /// among its captures.
  int maxLoads = usualLoads;

  /// Whether this capture of a timeline is loaded ahead, while another one is
  /// shown: it then does without what only the eye needs.
  bool isHidden = false;

  /// Takes where the tileset is once it is loaded, in place of the layer: a
  /// timeline moves the camera only once for all its captures.
  void Function(Tileset3DInfo info)? onInfo;

  /// How many files are on their way.
  int get activeLoads => _activeLoads + (_rootLoad.isLoading ? 1 : 0);

  /// Whether the last frame asked for files that are still to be downloaded,
  /// because [maxLoads] were on their way.
  bool get hasMoreToLoad => _hasMoreToLoad;
  bool _hasMoreToLoad = false;

  /// Whether the last frame found something to draw for all of the view, if
  /// only coarse.
  bool get coversView => _root != null && _coversView;
  bool _coversView = false;

  /// Whether the last frame found everything that the view asks for, but for
  /// what failed.
  bool get isComplete => coversView && _isComplete;
  bool _isComplete = false;

  /// Whether [cutouts] are worked out, as far as they are needed.
  bool get knowsCutouts => _root != null && !_outlinePending && !_outlineBusy;

  /// About how much memory the loaded tiles take on the GPU.
  int get gpuBytes => _gpuBytes;
  int _gpuBytes = 0;

  // The tiles that were loaded while the layer was hidden, and that the
  // graphics card has not seen yet.
  final _unseen = <Tile3D>[];

  /// Whether there are models that were loaded while the layer [isHidden].
  bool get hasUnseen => _unseen.isNotEmpty;

  /// The nodes of models that were loaded while the layer [isHidden], about
  /// [bytes] of them, at least one. Each is told once, and splats only when
  /// they have arrived on the GPU: they are not drawn before.
  List<Node> takeUnseen(int bytes) {
    final nodes = <Node>[];
    var sum = 0;
    for (var i = _unseen.length - 1; i >= 0 && sum < bytes; i--) {
      final tile = _unseen[i];
      if ((_splatSets[tile] ?? _noSplats).any((each) => !each.$2.set.isOnGpu)) {
        continue;
      }
      _unseen.removeAt(i);
      final holder = tile.node;
      if (holder == null) continue;
      nodes.add(holder);
      sum += tile.gpuBytes;
    }
    return nodes;
  }

  // The tiles whose nested tilesets are loaded.
  final Set<Tile3D> _nested = {};
  // What to draw and what to download, chosen anew every frame.
  final TileSelection _selection = TileSelection();
  List<Tile3D> get _visible => _selection.visible;
  List<TileRequest> get _requests => _selection.requests;
  int _activeLoads = 0;
  int _frame = 0;
  int _epoch = 0;

  @override
  String? get attribution {
    final stated = layer.attribution;
    if (stated != null) return stated;
    final parts = [?_copyright, ?_credits];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  @override
  List<MapCutout> get cutouts => _cutouts;

  @override
  bool get honorsCutouts => true;

  @override
  MapGroundSurface? get surface => layer.isGround ? _surface : null;

  /// The outlines this layer cuts out of the layers below it.
  @visibleForTesting
  List<MapCutout> get debugCutouts => _cutouts;

  /// The number of tiles drawn in the last frame.
  @visibleForTesting
  int get debugVisibleTiles => _visible.length;

  @override
  void attach(MapLayerHost host) {
    super.attach(host);
    _useMapClient();
    _loadRoot();
  }

  /// Takes the client of the map's cache, unless the layer brings its own.
  void _useMapClient() {
    final shared = host.httpClient;
    if (layer.httpClient != null || shared == null) return;
    if (_ownsClient) _client.close();
    _client = shared;
    _ownsClient = false;
  }

  @override
  void didUpdateLayer(Tiles3DLayer oldLayer) {
    if (!identical(oldLayer.httpClient, layer.httpClient)) {
      if (_ownsClient) _client.close();
      _client = layer.httpClient ?? http.Client();
      _ownsClient = layer.httpClient == null;
      _useMapClient();
    }
    if (!showsSameTiles(oldLayer, layer)) {
      _reset();
      _loadRoot();
    } else if (!clearsSame(oldLayer, layer)) {
      // Raised or lowered, the layer sits differently on those below, and
      // on those above.
      _cutVersion++;
      _updateCutout();
    }
    host
      ..layerMetadataChanged()
      ..requestFrame();
  }

  /// Whether the tiles loaded for the layer [before] do for [after] too.
  static bool showsSameTiles(Tiles3DLayer before, Tiles3DLayer after) =>
      identical(before, after) ||
      before.url == after.url &&
          before.ionAssetId == after.ionAssetId &&
          before.ionAccessToken == after.ionAccessToken &&
          before.ionServer == after.ionServer &&
          before.origin == after.origin &&
          before.originHeight == after.originHeight &&
          before.heading == after.heading &&
          before.scale == after.scale &&
          before.isGround == after.isGround &&
          // The features are read while a tile loads.
          (before.keepsFeatures || !after.keepsFeatures) &&
          mapEquals(before.headers, after.headers);

  /// Whether the layers [before] and [after], of the same tiles, clear the
  /// same in the layers below them.
  static bool clearsSame(Tiles3DLayer before, Tiles3DLayer after) =>
      before.replaceBelow == after.replaceBelow &&
      before.cutBelow == after.cutBelow &&
      before.footprintInset == after.footprintInset &&
      before.heightOffset == after.heightOffset &&
      listEquals(before.footprint, after.footprint);

  void _requestFrame() {
    if (isAttached) host.requestFrame();
  }

  void _reset() {
    _epoch++;
    for (final tile in _loaded) {
      final holder = tile.node;
      if (holder != null) node.remove(holder);
    }
    _loaded.clear();
    _scaled.clear();
    _unseen.clear();
    _gpuBytes = 0;
    _coversView = _isComplete = _hasMoreToLoad = false;
    _visible.clear();
    _nested.clear();
    _schemas.clear();
    _trimming.clear();
    _untrimmed.clear();
    _clouds.clear();
    _splatSets.values.forEach(_disposeSplats);
    _splatSets.clear();
    _softTiles.clear();
    _bentMaterials.clear();
    _heights.clear();
    _ground = const [];
    _cutouts = const [];
    _cutWanted = false;
    _outlinePending = false;
    _outlineRun++;
    _outlineBusy = false;
    _outlineTiles.clear();
    _outlineMissed.clear();
    _credits = null;
    _rootLoad.stop();
    _root = null;
    _access = null;
    _copyright = null;
  }

  /// Downloads [uri], with the headers of [access] (those for the tiles when
  /// left out) if it is on the server they are for. With [fresh], what the
  /// cache of the map has does not do.
  ///
  /// Whatever goes wrong on the way is an [http.ClientException]: all other
  /// errors are of files that cannot be read.
  Future<Uint8List> _get(Uri uri, {_Access? access, bool fresh = false}) async {
    access ??= _access;
    final http.Response response;
    try {
      response = await _client.get(
        uri,
        headers: {
          if (access != null && sameOrigin(uri, access.server))
            ...access.headers,
          if (fresh) ...reloadHeadersFor(_client),
        },
      );
    } on http.ClientException {
      rethrow;
    } on Object catch (error) {
      throw http.ClientException(withoutSecrets('$error'), shownUri(uri));
    }
    if (response.statusCode != 200) {
      throw TileRequestException(response.statusCode, shownUri(uri));
    }
    return response.bodyBytes;
  }

  /// Downloads a tileset. The addresses in one may hold the session, so
  /// after that has run out the cache is not asked.
  Future<Map<String, Object?>> _getTileset(Uri uri, {_Access? access}) async {
    final bytes = await _get(uri, access: access, fresh: _refreshed);
    final Object? json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, Object?>) {
      throw FormatException('Not a tileset: ${shownUri(uri)}');
    }
    return json;
  }

  void _loadRoot({bool refresh = false}) {
    if (!isAttached) return;
    _refreshed = refresh;
    _rootLoad.start(_fetchRoot);
  }

  Future<_Root> _fetchRoot() async {
    final layer = this.layer;
    var address = layer.url;
    var headers = layer.headers;
    String? credit;
    final assetId = layer.ionAssetId;
    if (assetId != null) {
      final endpoint = await resolveIonEndpoint(
        _client,
        assetId: assetId,
        accessToken: layer.ionAccessToken ?? '',
        server: layer.ionServer,
        headers: _refreshed ? reloadHeadersFor(_client) : const {},
      );
      address = endpoint.url;
      credit = endpoint.attribution;
      headers = {...headers, ...endpoint.headers};
    }
    final uri = Uri.parse(address);
    final access = (server: uri, headers: headers);
    final json = await _getTileset(uri, access: access);
    final asset = json['asset'] as Map<String, Object?>?;
    final origin = layer.origin;
    final root = parseTileset(
      json,
      uri,
      parentTransform: origin == null
          ? null
          : Mat4d.eastNorthUp(
              origin.latitude * math.pi / 180,
              origin.longitude * math.pi / 180,
              layer.originHeight,
              heading: layer.heading * math.pi / 180,
              scale: layer.scale,
            ),
    );
    if (root == null) {
      throw FormatException('Tileset has no root: ${shownUri(uri)}');
    }
    final copyright = asset?['copyright'] as String?;
    final credits = [?credit, ?copyright].join(' · ');
    return (
      tile: root,
      info: Tileset3DInfo(
        center: LatLng(
          root.latitude * 180 / math.pi,
          root.longitude * 180 / math.pi,
        ),
        height: root.height,
        radius: root.radius,
        version: '${asset?['version'] ?? ''}',
      ),
      access: access,
      copyright: credits.isEmpty ? null : credits,
    );
  }

  void _takeRoot(_Root loaded) {
    _root = loaded.tile;
    _access = loaded.access;
    _copyright = loaded.copyright;
    final mayBeStored = !_refreshed && _client is ReloadingClient;
    _sessionSince = mayBeStored ? null : _now();
    _updateCutout();
    host
      ..layerMetadataChanged()
      ..report(MapLayerReady(layer));
    // A new session is nothing new to the app.
    if (_refreshed) return;
    final info = loaded.info;
    final onInfo = this.onInfo;
    if (onInfo != null) return onInfo(info);
    if (layer.moveCameraOnLoad) lookAt(info, host.controller);
    layer.onLoaded?.call(info);
  }

  /// Moves the camera of [controller] to the tileset at [info].
  static void lookAt(Tileset3DInfo info, MapController controller) =>
      controller.jumpTo(
        MapCamera(
          center: info.center,
          zoom: info.zoomToFit(controller.size?.shortestSide ?? 600),
          pitch: 55,
          bearing: controller.camera.bearing,
        ),
      );

  /// Works out what this layer clears in the layers below it: the outline
  /// the layer states, or else the ground its own models cover, which is
  /// known once the coarsest of them are loaded (see [_gatherOutline]).
  void _updateCutout() {
    _outlineRun++;
    _outlineBusy = false;
    for (final tile in _outlineTiles) {
      tile.pinned = false;
    }
    _outlineTiles.clear();
    // What is cut follows once the coarsest models are loaded: they tell
    // the outline, unless the layer states one, and how low the layers
    // below must lie.
    _outlinePending = _cutWanted && _root != null;
    const cutouts = <MapCutout>[];
    _cutouts = cutouts;
    if (isAttached) host.requestFrame();
  }

  /// Finds the coarsest tiles with models under [tile] and asks for those
  /// that are not loaded. Returns whether all of them are in [_outlineTiles];
  /// null when there are too many to make an outline from. A tile that keeps
  /// failing is left out, until it is there (see [_noteOutline]).
  bool? _gatherOutline(Tile3D tile) {
    bool isDue(Tile3DState state) =>
        state != Tile3DState.failed || _clock.now >= tile.retryAt;
    bool isLeftOut() {
      if (tile.failures < _maxOutlineFailures) return false;
      _outlineMissed.add(tile);
      return true;
    }

    if (tile.isSubtreeRoot && tile.subtreeState != Tile3DState.ready) {
      if (isDue(tile.subtreeState)) {
        _requests.add(TileRequest(tile, 0, subtree: true, first: true));
      }
      return isLeftOut();
    }
    // Where a tile is missing, those below it tell the outline.
    if (tile.hasContent && !tile.hasExternalTileset && !tile.isMissing) {
      if (tile.state != Tile3DState.ready) {
        if (isDue(tile.state)) {
          _requests.add(TileRequest(tile, 0, first: true));
        }
        return isLeftOut();
      }
      if (_outlineTiles.length >= _maxOutlineTiles) return null;
      tile.pinned = true;
      _outlineTiles.add(tile);
      return true;
    }
    if (tile.hasExternalTileset && tile.state != Tile3DState.ready) {
      if (isDue(tile.state)) {
        _requests.add(TileRequest(tile, 0, first: true));
      }
      return isLeftOut();
    }
    var all = true;
    for (final child in tile.children) {
      final done = _gatherOutline(child);
      if (done == null) return null;
      if (!done) all = false;
    }
    return all;
  }

  /// Makes the outline again when [tile], which has just loaded, was left out
  /// of it.
  void _noteOutline(Tile3D tile) {
    if (_outlineMissed.remove(tile) && _cutWanted) _outlinePending = true;
  }

  /// Makes the cutouts of this layer from the models of its coarsest tiles,
  /// once they are loaded.
  void _findOutline(Tile3D root) {
    for (final tile in _outlineTiles) {
      tile.pinned = false;
    }
    _outlineTiles.clear();
    _outlineMissed.clear();
    final done = _gatherOutline(root);
    if (done == false) return;
    _outlinePending = false;
    final stated = layer.footprint;
    final outline = stated != null && stated.length >= 3
        ? MapCutout.fromLatLng(stated)
        : null;
    final job = done == null ? null : _coverOf(root, outline);
    if (job == null) {
      // Too many tiles, or models that cannot be read back: the stated
      // outline or the ground under the bounding volume is cut away.
      for (final tile in _outlineTiles) {
        tile.pinned = false;
      }
      _outlineTiles.clear();
      final volume = root.volume;
      _cutouts = [
        ?outline ?? (volume == null ? null : MapCutout.ofVolume(volume)),
      ];
      host.requestFrame();
      return;
    }
    _takeOutline(job);
  }

  /// Works out the cutouts of this layer from the models in [job] and takes
  /// them, unless others were asked for meanwhile.
  Future<void> _takeOutline(CoverJob job) async {
    final run = ++_outlineRun;
    _outlineBusy = true;
    try {
      final cutouts = await _background.run(findCutouts, job, first: true);
      if (!isAttached || run != _outlineRun) return;
      _cutouts = cutouts;
    } on Object catch (error) {
      if (!isAttached || run != _outlineRun) return;
      debugPrint(
        'flutter_gpu_map: could not work out the outline of a tileset: '
        '${withoutSecrets('$error')}',
      );
      _cutouts = [?job.stated];
    }
    _outlineBusy = false;
    host.requestFrame();
  }

  /// The models in [_outlineTiles], from which the outline of the tileset is
  /// read, with the outline the layer states; null when one of them cannot be
  /// read back.
  CoverJob? _coverOf(Tile3D root, MapCutout? stated) {
    final meshes = <PlacedMesh>[];
    final splats = <PlacedSplats>[];
    // The models that the outline is read from are this far off the finer
    // ones at most; the layers below are pressed that much further down.
    // The splats of a coarse tile lie where they belong, only fewer of them.
    var error = 0.0;
    for (final tile in _outlineTiles) {
      var dx = tile.mercatorX - root.mercatorX;
      if (dx > 0.5) dx -= 1;
      if (dx < -0.5) dx += 1;
      dx *= WebMercator.worldSize;
      // Heights as on the map, not from the middle of the tile.
      final dy = tile.height * tile.unitsPerMeter;
      final dz = -(tile.mercatorY - root.mercatorY) * WebMercator.worldSize;
      final holder = tile.node;
      if (holder == null) continue;
      final (meshes: found, :complete, others: _) = _meshesOf(
        holder,
        before: _untrimmed[tile],
      );
      if (!complete) return null;
      // Points and instanced models stand on the ground, they are not it.
      // The ground of splats is found in another way (see [splatGround]).
      for (final each in found) {
        if (!each.isGround) continue;
        error = math.max(error, tile.geometricError);
        meshes.add((mesh: _workOf(each), dx: dx, dy: dy, dz: dz));
      }
      for (final (_, set) in _splatSets[tile] ?? _noSplats) {
        splats.add((splats: set.set.data, dx: dx, dy: dy, dz: dz));
      }
    }
    return (
      meshes: meshes,
      splats: splats,
      mercatorX: root.mercatorX,
      mercatorY: root.mercatorY,
      unitsPerMeter: root.unitsPerMeter,
      error: error,
      inset: layer.footprintInset,
      lift: layer.heightOffset,
      stated: stated,
      cut: layer.cutBelow,
    );
  }

  /// The meshes of the models in [holder], the node of a tile, with their
  /// geometry as loaded where [before] tells it. They are not `complete` when
  /// a model cannot be read back; `others` is whether there are models of
  /// points or lines too.
  static ({List<_TileMesh> meshes, bool complete, bool others}) _meshesOf(
    Node holder, {
    List<(MeshPrimitive, Geometry)>? before,
  }) {
    final meshes = <_TileMesh>[];
    var complete = true, others = false;
    final original = <MeshPrimitive, Geometry>{
      for (final (primitive, geometry)
          in before ?? const <(MeshPrimitive, Geometry)>[])
        primitive: geometry,
    };
    void visit(Node node, Matrix4 toHolder, bool isGround) {
      // Points and splats are made in their places and shown whole.
      if (_isCloud(node)) return;
      final mesh = node.mesh;
      if (mesh != null) {
        for (final primitive in mesh.primitives) {
          final geometry = original[primitive] ?? primitive.geometry;
          switch (meshKindOf(geometry)) {
            case MeshKind.unreadable:
              complete = false;
            case MeshKind.other:
              others = true;
            case MeshKind.triangles:
              meshes.add((
                primitive: primitive,
                geometry: geometry,
                toHolder: toHolder,
                isGround: isGround,
              ));
          }
        }
      }
      for (final child in node.children) {
        visit(child, toHolder.multiplied(child.localTransform), isGround);
      }
    }

    for (final child in holder.children) {
      visit(child, child.localTransform, child.name != 'instance');
    }
    return (meshes: meshes, complete: complete, others: others);
  }

  static WorkMesh _workOf(_TileMesh mesh) =>
      workMeshOf(mesh.geometry, mesh.toHolder, isGround: mesh.isGround);

  /// The material to draw a re-projected model with: for a model that is a
  /// photograph (unlit), one that bends with the globe and shows the same
  /// image; other models keep theirs and stay on the flat map.
  /// The new materials go into [bent].
  Material _bendable(
    Material original,
    FmatTemplate template,
    List<FmatMaterial> bent,
  ) {
    if (original is! UnlitMaterial) return original;
    final material = template.create();
    final texture = original.baseColorTexture;
    final image = texture?.sampledTexture;
    if (texture != null && image != null) {
      material.parameters.setTexture(
        'image',
        image,
        sampler: texture.sampledSampler,
      );
    }
    material.parameters.setVec4('color', original.baseColorFactor);
    bent.add(material);
    return material;
  }

  /// The height of this layer's models at a place in normalized Mercator, in
  /// scene units, or null where the tiles that tell the height of the ground
  /// have none. Where several do, the finest one counts.
  double? _heightAt(double mercatorX, double mercatorY) {
    double? best;
    var error = double.infinity;
    for (final tile in _ground) {
      if (tile.geometricError >= error) continue;
      final heights = _heights[tile];
      if (heights == null) continue;
      var dx = mercatorX - tile.mercatorX;
      if (dx > 0.5) dx -= 1;
      if (dx < -0.5) dx += 1;
      final local = heights.at(
        dx * WebMercator.worldSize,
        -(mercatorY - tile.mercatorY) * WebMercator.worldSize,
      );
      if (local == null) continue;
      best = local + (tile.height + layer.heightOffset) * tile.unitsPerMeter;
      error = tile.geometricError;
    }
    return best;
  }

  /// The cutouts of the layers above that reach [tile].
  List<MapCutout> _cutsOver(Tile3D tile) {
    if (_cuts.isEmpty) return const [];
    final reach = tile.radius * tile.unitsPerMeter / WebMercator.worldSize;
    return [
      for (final cut in _cuts)
        if (cut.mayTouch(tile.mercatorX, tile.mercatorY, reach)) cut,
    ];
  }

  MeshJob _jobFor(
    Tile3D tile,
    List<_TileMesh> meshes,
    List<MapCutout> cuts, {
    LocalProjection? projection,
    bool wantsHeights = false,
  }) => MeshJob(
    meshes: [for (final mesh in meshes) _workOf(mesh)],
    projection: projection,
    wantsHeights: wantsHeights,
    cuts: cuts,
    mercatorX: tile.mercatorX,
    mercatorY: tile.mercatorY,
    base: (tile.height + layer.heightOffset) * tile.unitsPerMeter,
    unitsPerMeter: tile.unitsPerMeter,
  );

  /// Makes the models of [tile] ready to be shown, off the UI thread: puts
  /// those of a large tile where the map has their places, trims them to the
  /// cutouts of the layers above, and reads the heights of the ground.
  Future<void> _finish(
    Tile3D tile,
    _TileContent content,
    bool Function() isStale,
  ) async {
    final holder = content.holder;
    final (:meshes, :complete, :others) = _meshesOf(holder);
    if (!complete) _warnUnreadable();
    // All or nothing: half a tile in another place helps nobody.
    final projects =
        tile.isProjected && complete && !others && meshes.isNotEmpty;
    MeshWork? work;
    for (var i = 0; i < _maxLoadTrims; i++) {
      final version = _cutVersion;
      final cuts = _cutsOver(tile);
      if (meshes.isNotEmpty &&
          (projects || layer.isGround || cuts.isNotEmpty)) {
        work = await _background.run(
          workOnMeshes,
          _jobFor(
            tile,
            meshes,
            cuts,
            projection: projects ? tile.projection : null,
            wantsHeights: layer.isGround,
          ),
        );
        if (isStale()) return;
      } else {
        work = null;
      }
      content.cutVersion = version;
      if (version == _cutVersion) break;
    }
    if (work == null) return;
    content.heights = work.heights;
    var primitives = [for (final mesh in meshes) mesh.primitive];
    final projected = work.projected;
    if (projected != null) {
      final template = await (_globeTemplate ??= FmatTemplate.load('tiles3d'));
      if (isStale()) return;
      final bent = content.bentMaterials = [];
      primitives = [
        for (final (i, mesh) in projected.indexed)
          MeshPrimitive(
            geometryOf(mesh),
            _bendable(primitives[i].material, template, bent),
          ),
      ];
      for (final node in holder.children.toList()) {
        if (!_isCloud(node)) holder.remove(node);
      }
      for (final primitive in primitives) {
        holder.add(
          Node()
            // Bent onto the globe it is not where its box says it is; the
            // choice of tiles keeps what is out of view away.
            ..frustumCulled = false
            ..mesh = Mesh.primitives(primitives: [primitive]),
        );
      }
    }
    content.untrimmed = _applyTrims(primitives, work.trimmed);
  }

  /// Gives the [primitives] their [trimmed] meshes, and returns those that
  /// have one with the geometry they had.
  static List<(MeshPrimitive, Geometry)> _applyTrims(
    List<MeshPrimitive> primitives,
    List<MadeMesh?> trimmed,
  ) {
    final before = <(MeshPrimitive, Geometry)>[];
    for (final (i, mesh) in trimmed.indexed) {
      if (mesh == null) continue;
      final primitive = primitives[i];
      before.add((primitive, primitive.geometry));
      primitive.geometry = geometryOf(mesh);
    }
    return before;
  }

  void _warnUnreadable() {
    if (_warnedUnreadable) return;
    _warnedUnreadable = true;
    debugPrint(
      'flutter_gpu_map: a 3D tile cannot be trimmed for the layer above it, '
      'because its geometry cannot be read back.',
    );
  }

  /// Trims [tile], which is on the map, to the cutouts that the layers above
  /// have now. Until that is done it stays as it is.
  Future<void> _trim(Tile3D tile) async {
    final version = _cutVersion;
    final holder = tile.node;
    final before = _untrimmed[tile];
    final cuts = _cutsOver(tile);
    if (holder == null || (cuts.isEmpty && before == null)) {
      tile.cutVersion = version;
      return;
    }
    _trimming.add(tile);
    try {
      final (:meshes, complete: _, others: _) = _meshesOf(
        holder,
        before: before,
      );
      final work = cuts.isEmpty
          ? null
          : await _background.run(
              workOnMeshes,
              _jobFor(tile, meshes, cuts),
              first: true,
            );
      // Gone meanwhile, or another one.
      if (!isAttached || !identical(tile.node, holder)) return;
      // Back to the geometry as loaded.
      for (final (primitive, geometry)
          in before ?? const <(MeshPrimitive, Geometry)>[]) {
        primitive.geometry = geometry;
      }
      final changed = work == null
          ? const <(MeshPrimitive, Geometry)>[]
          : _applyTrims([
              for (final mesh in meshes) mesh.primitive,
            ], work.trimmed);
      if (changed.isEmpty) {
        _untrimmed.remove(tile);
      } else {
        _untrimmed[tile] = changed;
      }
      tile.cutVersion = version;
    } on Object catch (error) {
      // It stays as it is.
      tile.cutVersion = version;
      debugPrint(
        'flutter_gpu_map: could not trim a 3D tile: '
        '${withoutSecrets('$error')}',
      );
    } finally {
      _trimming.remove(tile);
      if (isAttached) host.requestFrame();
    }
  }

  bool _loading = true;

  @override
  bool get isLoading => _loading;

  @override
  void frame(MapFrame frame) {
    _frame++;
    _clock.advance(frame.deltaSeconds);
    _rootLoad.retry();
    final root = _root;
    // A tileset that failed is not waited for; it is tried again later.
    _loading = _rootLoad.isLoading;
    if (root == null) return;
    final viewport = frame.viewport;
    _selection.begin(
      viewport,
      maximumScreenSpaceError: layer.maximumScreenSpaceError,
      heightOffset: layer.heightOffset,
      frame: _frame,
      clock: _clock.now,
      mayStandBehind: layer.isGround && viewport.globe.isFlat
          ? _mayStandBehind
          : null,
    );
    final cutWanted = layer.replaceBelow && host.hasCuttableBelow(this);
    if (cutWanted != _cutWanted) {
      _cutWanted = cutWanted;
      _updateCutout();
    }
    if (!isHidden) _unseen.clear();
    // What has failed for now is not waited for, when there is something else.
    _coversView =
        _selection.select(root) || _requests.isEmpty && _visible.isNotEmpty;
    _isComplete = _requests.isEmpty;
    if (_outlinePending) _findOutline(root);

    for (final tile in _loaded) {
      tile.node!.visible = false;
    }
    // What the layers above have claimed for themselves.
    final cuts = host.cutoutsAbove(this);
    if (!listEquals(cuts, _cuts)) {
      _cuts = cuts;
      _cutVersion++;
    }
    final right = Vector3(viewport.rightX, 0, viewport.rightZ);
    final up = Vector3(viewport.upX, viewport.upY, viewport.upZ);
    final view = _view = Vector3(
      viewport.viewX,
      viewport.viewY,
      viewport.viewZ,
    );
    final globe = viewport.globe;
    // Tiles are trimmed while they load; those that are loaded follow a
    // change of the layers above a few at a time, those in view first.
    void follow(Tile3D tile) {
      if (tile.cutVersion != _cutVersion &&
          _trimming.length < _maxTrims &&
          !_trimming.contains(tile)) {
        _trim(tile);
      }
    }

    _visible.forEach(follow);
    final trimmingLeft = _visible.any((tile) => tile.cutVersion != _cutVersion);
    if (!trimmingLeft) _loaded.forEach(follow);
    for (final tile in _visible) {
      var (x, y, z) = _scenePosition(tile, viewport);
      final bent = _bentMaterials[tile];
      if (bent != null) {
        // Large tiles are bent corner by corner in their material.
        for (final material in bent) {
          setGlobe(material, globe);
        }
      } else if (!globe.isFlat) {
        // Small ones go, as they are, to where their place is on the
        // globe, unless that is on its far side.
        if (globe.isHidden(x, z, viewport.eyeX, viewport.eyeY, viewport.eyeZ)) {
          continue;
        }
        (x, y, z) = globe.bend(x, y, z);
      }
      final times = _selection.behind[tile] ?? 1;
      if (times != 1) (x, y, z) = movedBehind(viewport, x, y, z, times);
      final holder = tile.node!..visible = true;
      if (times != 1 || _scaled.contains(tile)) {
        holder.scale = Vector3.all(times);
        times != 1 ? _scaled.add(tile) : _scaled.remove(tile);
      }
      holder.position = Vector3(x, y, z);
      final points = _clouds[tile];
      if (points != null && !isHidden) {
        for (final (node, material) in points) {
          material.parameters
            ..setMat4('cloud_transform', node.globalTransform)
            ..setFloat('point_size', layer.pointSize)
            ..setFloat('units_per_pixel', viewport.unitsPerPixel)
            ..setFloat('camera_distance', viewport.distance)
            ..setVec3('camera_right', right)
            ..setVec3('camera_up', up)
            ..setVec3('view_direction', view);
        }
      }
    }

    _hardEdges = !_visible.every(_softTiles.contains);

    if (layer.isGround) {
      // What the camera stands on: the tiles on screen that are fine
      // enough, and the ones found under the middle of the view.
      _selection.probe(root);
      _ground = [
        for (final tile in _visible)
          if (tile.geometricError <= _selection.groundTolerance &&
              _heights.containsKey(tile))
            tile,
        for (final tile in _selection.ground)
          if (_heights.containsKey(tile)) tile,
      ];
      _surface.made(_ground);
      var low = 0.0, high = 0.0;
      for (final tile in _ground) {
        final heights = _heights[tile]!;
        final base = (tile.height + layer.heightOffset) * tile.unitsPerMeter;
        low = math.min(low, base + heights.low);
        high = math.max(high, base + heights.high);
      }
      _surface
        ..minHeight = low
        ..maxHeight = high
        ..reach =
            viewport.unitsPerPixel *
            viewport.size.shortestSide *
            0.05 /
            WebMercator.worldSize;
    }
    // The credits follow what is on screen.
    final shown = Object.hashAll(_visible);
    if (shown != _creditsOf) {
      _creditsOf = shown;
      _updateCredits();
    }
    _hasMoreToLoad = false;
    if (_requests.isNotEmpty) {
      _selection.sortRequests();
      for (final request in _requests) {
        if (_activeLoads >= maxLoads) {
          _hasMoreToLoad = _requests.any(
            (request) =>
                (request.subtree
                    ? request.tile.subtreeState
                    : request.tile.state) !=
                Tile3DState.loading,
          );
          break;
        }
        final tile = request.tile;
        if (request.subtree) {
          if (tile.subtreeState != Tile3DState.loading) _loadSubtree(tile);
        } else if (tile.state != Tile3DState.loading) {
          _load(tile);
        }
      }
      // The map is asked for a frame when one of them is done.
    }
    // The splats have to be on the GPU and in the order of this view, which a
    // sort has ready some frames later.
    var isSorting = false;
    for (final tile in _visible) {
      for (final (_, splats) in _splatSets[tile] ?? _noSplats) {
        splats.lookAlong(
          view.x,
          view.y,
          view.z,
          within: isHidden ? _hiddenView : null,
        );
        isSorting |= splats.isSorting;
        if (!splats.set.isOnGpu) {
          isSorting = true;
          _requestFrame();
        }
      }
    }
    _loading =
        trimmingLeft ||
        _outlineBusy ||
        isSorting ||
        _activeLoads > 0 ||
        _requests.any(
          (request) =>
              (request.subtree
                  ? request.tile.subtreeState
                  : request.tile.state) !=
              Tile3DState.failed,
        );
    if (_frame % 30 == 0) {
      _evict();
      _pruneNested();
    }
  }

  // The tiles that were put behind finer ones when they were last drawn.
  final Set<Tile3D> _scaled = {};

  /// Whether [tile] may be moved away from the eye, behind finer ones. Only
  /// the ground of the map may: below another layer lies a map, behind which
  /// the tile would vanish. Splats are blended with what is behind them.
  bool _mayStandBehind(Tile3D tile) => !_splatSets.containsKey(tile);

  /// Where the center of [tile] is in the scene: Mercator meters relative
  /// to the camera center, with the height stretched like everything else.
  (double, double, double) _scenePosition(Tile3D tile, MapViewport viewport) {
    var dx = tile.mercatorX - viewport.centerX;
    if (dx > 0.5) dx -= 1;
    if (dx < -0.5) dx += 1;
    return (
      dx * WebMercator.worldSize,
      (tile.height + layer.heightOffset) * tile.unitsPerMeter,
      -(tile.mercatorY - viewport.centerY) * WebMercator.worldSize,
    );
  }

  /// The names in the `asset.copyright` of the models in view, the most
  /// frequent first.
  void _updateCredits() {
    final counts = <String, int>{};
    for (final tile in _visible) {
      for (final name in tile.copyrights) {
        counts[name] = (counts[name] ?? 0) + 1;
      }
    }
    final names = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    final credits = names.isEmpty ? null : names.join(', ');
    if (credits == _credits) return;
    _credits = credits;
    host.layerMetadataChanged();
  }

  /// Downloads the subtree file rooted at [tile] and fills in that part of
  /// the tree.
  Future<void> _loadSubtree(Tile3D tile) async {
    tile.subtreeState = Tile3DState.loading;
    _activeLoads++;
    final epoch = _epoch;
    try {
      final uri = tile.subtreeUri;
      final bytes = await _get(uri);
      final external = <String, Uint8List>{
        for (final name in Subtree.externalBuffers(bytes))
          name: await _get(resolveTileUri(uri, name)),
      };
      if (!isAttached || epoch != _epoch) return;
      tile
        ..applySubtree(
          Subtree.parse(
            bytes,
            octree: tile.implicit!.tiling.isOctree,
            external: external,
          ),
        )
        ..failures = 0;
      _noteOutline(tile);
    } catch (error) {
      if (!isAttached || epoch != _epoch) return;
      // Without its subtree the tile has nothing below it.
      tile.subtreeState = _noteFailure(tile, error, 'a 3D Tiles subtree');
      _refreshIfExpired(error);
    } finally {
      _activeLoads--;
      if (tile.subtreeState == Tile3DState.loading) {
        tile.subtreeState = Tile3DState.unloaded;
      }
      if (isAttached) host.requestFrame();
    }
  }

  Future<void> _load(Tile3D tile) async {
    tile.state = Tile3DState.loading;
    _activeLoads++;
    final epoch = _epoch;
    try {
      if (tile.hasExternalTileset) {
        final uri = tile.contentUris.first;
        final json = await _getTileset(uri);
        if (!isAttached || epoch != _epoch) return;
        final root = parseTileset(
          json,
          uri,
          parentTransform: tile.transform,
          parentAdditive: tile.additive,
          parent: tile,
        );
        if (root != null) tile.children.add(root);
        tile
          ..state = Tile3DState.ready
          ..failures = 0;
        _nested.add(tile);
        _noteOutline(tile);
        return;
      }

      bool isStale() => !isAttached || epoch != _epoch;
      final content = _TileContent(
        Node(name: tile.contentUris.first.pathSegments.lastOrNull ?? ''),
      );
      try {
        await _read(tile, content, isStale);
        if (!isStale()) await _finish(tile, content, isStale);
        if (!isStale()) _show(tile, content);
      } finally {
        // Nobody shows it when the map went on or a part of it failed.
        if (tile.node != content.holder) _disposeSplats(content.splatSets);
      }
    } catch (error) {
      if (!isAttached || epoch != _epoch) return;
      tile.state = _noteFailure(
        tile,
        error,
        '3D tile ${shownUri(tile.contentUris.first)}',
      );
      _refreshIfExpired(error);
    } finally {
      _activeLoads--;
      if (tile.state == Tile3DState.loading) tile.state = Tile3DState.unloaded;
      if (isAttached) host.requestFrame();
    }
  }

  /// Puts [content], which is ready, into the scene as what [tile] shows.
  void _show(Tile3D tile, _TileContent content) {
    final holder = content.holder..visible = false;
    node.add(holder);
    _tileOf[holder] = tile;
    tile
      ..node = holder
      ..cutVersion = content.cutVersion
      ..state = Tile3DState.ready
      ..failures = 0
      ..copyrights = content.copyrights.toList()
      ..lastUsedFrame = _frame;
    _loaded.add(tile);
    _gpuBytes += tile.gpuBytes = gpuBytesOf(holder);
    if (isHidden) _unseen.add(tile);
    if (content.untrimmed.isNotEmpty) _untrimmed[tile] = content.untrimmed;
    if (content.clouds.isNotEmpty) {
      _clouds[tile] = content.clouds;
    }
    if (content.bentMaterials.isNotEmpty) {
      _bentMaterials[tile] = content.bentMaterials;
    }
    if (content.splatSets.isNotEmpty) _splatSets[tile] = content.splatSets;
    if (holder.children.every((node) => node.name == _splatsName)) {
      _softTiles.add(tile);
    }
    if (content.heights case final heights?) _heights[tile] = heights;
    _noteOutline(tile);
  }

  /// Downloads the content files of [tile] and puts nodes of what is in them
  /// into [content].
  Future<void> _read(
    Tile3D tile,
    _TileContent content,
    bool Function() isStale,
  ) async {
    final frame = TileFrame(tile);
    for (final uri in tile.contentUris) {
      final bytes = await _get(uri);
      if (isStale()) return;
      if (uri.path.endsWith('.gltf')) {
        await _readGltf(uri, bytes, frame, content);
      } else {
        await _readFile(uri, bytes, frame, content);
      }
      if (isStale()) return;
    }
  }

  /// Adds a glTF model whose buffers and images are files of their own.
  Future<void> _readGltf(
    Uri uri,
    Uint8List bytes,
    TileFrame frame,
    _TileContent content,
  ) async {
    content.credit(gltfCopyright(bytes));
    final splats = await gltfFileSplats(
      bytes,
      (name) => _get(resolveTileResource(uri, name)),
    );
    if (splats != null) {
      final read = await _background.run(readSplats, (
        model: SplatModel(splats),
        frame: frame,
      ));
      if (read != null) await _addSplats(uri, read, content);
      if (!splats.hasMeshes) return;
      bytes = utf8.encode(jsonEncode(splats.withoutSplats));
    }
    final model = await Node.fromGltfBytes(
      bytes,
      resolveUri: (relative) => _get(resolveTileResource(uri, relative)),
      onWarning: (_) {},
    );
    _addModel(uri, model, frame.modelToLocalScene(), content);
  }

  /// Adds what is in a content file of any other kind.
  Future<void> _readFile(
    Uri uri,
    Uint8List bytes,
    TileFrame frame,
    _TileContent content,
  ) async {
    final parts = await _background.run(readTile, (bytes: bytes, frame: frame));
    for (final part in parts.models) {
      final model = await Node.fromGlbBytes(part.glb, onWarning: (_) {});
      final placed = _addModel(
        uri,
        model,
        frame.modelToLocalScene(
          rtcCenter: part.rtcCenter,
          gltfOffset: part.gltfOffset,
        ),
        content,
      );
      if (layer.keepsFeatures) {
        try {
          final features = await _background.run(_readFeatures, (
            part,
            await _schemaOf(part.glb, uri),
          ));
          if (features != null) _featuresOf[placed] = features;
        } on Object catch (error) {
          // The model is shown all the same, as one feature.
          debugPrint(
            'flutter_gpu_map: could not read the features of '
            '${shownUri(uri)}: ${withoutSecrets('$error')}',
          );
        }
      }
      content.credit(part.copyright);
    }
    for (final (instanced, inFile) in parts.instances) {
      final TileModel file =
          inFile ??
          await _background.run(
            prepareGlb,
            await _get(resolveTileUri(uri, instanced.uri!)),
          );
      content.credit(file.copyright);
      final model = await Node.fromGlbBytes(file.glb, onWarning: (_) {});
      for (final (i, instance) in instanced.transforms.indexed) {
        _addModel(
          uri,
          i == 0 ? model : model.clone(),
          frame.modelToLocalScene(
            instance: instance,
            gltfOffset: file.gltfOffset,
          ),
          content,
        ).name = 'instance';
      }
    }
    for (final splats in parts.splats) {
      await _addSplats(uri, splats, content);
    }
    if (parts.points.isEmpty) return;
    final template = await (_pointTemplate ??= FmatTemplate.load('points'));
    for (final points in parts.points) {
      final material = template.create();
      final node = _pointsNode(points, material);
      content.clouds.add((node, material));
      content.holder.add(node);
    }
  }

  /// Adds an imported [model], which [matrix] takes from glTF space to the
  /// local scene frame of its tile, and returns its node.
  Node _addModel(
    Uri uri,
    Node model,
    Float64List matrix,
    _TileContent content,
  ) {
    final placed = Node(
      localTransform: Matrix4.fromFloat32List(Float32List.fromList(matrix)),
    )..add(model);
    content.holder.add(placed);
    _contentOf[placed] = uri;
    return placed;
  }

  Future<void> _addSplats(
    Uri uri,
    TileSplats read,
    _TileContent content,
  ) async {
    final splats = OrderedSplats(
      SplatSet(read.splats, colorSpace: read.colorSpace, sorter: _sorter)
        ..upload(),
      onOrdered: _requestFrame,
    );
    content
      ..credit(read.copyright)
      ..splatSets.add((uri, splats))
      ..holder.add(
        splatsNode(splats, name: _splatsName)
          // Over the ground of all layers, which is see-through as well,
          // and under the labels.
          ..renderOrder = ModelRenderer.renderOrder,
      );
    // A tile shows once its splats are in order. Until then the coarser one
    // stands in for it.
    splats.lookAlong(_view.x, _view.y, _view.z);
    await splats.ready;
  }

  /// A node that draws [points].
  static Node _pointsNode(PackedPoints points, FmatMaterial material) {
    final transform = points.transform;
    return Node(
        name: 'points',
        localTransform: transform == null
            ? Matrix4.identity()
            : Matrix4.fromFloat32List(transform),
      )
      ..frustumCulled = false
      ..mesh = Mesh(PointGeometry(points.points), material);
  }

  /// Reports that [what] of [tile] failed with [error], the first time it
  /// does, and returns the state it is in now: failed, to be tried again, or
  /// ready without anything in it when another try cannot help, because the
  /// server has no such file or the file cannot be read.
  Tile3DState _noteFailure(Tile3D tile, Object error, String what) {
    if (++tile.failures == 1) {
      debugPrint(
        'flutter_gpu_map: could not load $what: ${withoutSecrets('$error')}',
      );
      host.report(MapLoadError.of(error, layer: layer));
    }
    final isFinal = error is TileRequestException
        ? const {404, 410}.contains(error.statusCode)
        : error is! http.ClientException;
    if (isFinal) {
      tile.isMissing = true;
      _noteOutline(tile);
      return Tile3DState.ready;
    }
    tile.retryAt = _clock.retryAt(tile.failures);
    return Tile3DState.failed;
  }

  /// The schema of the properties of [glb], a model in the file at [uri],
  /// when it is in a file of its own. The models of a tileset share it.
  Future<Map<String, Object?>?> _schemaOf(Uint8List glb, Uri uri) async {
    final name = schemaUriOf(glb);
    if (name == null) return null;
    final address = resolveTileUri(uri, name);
    try {
      return await (_schemas[address] ??= _get(address).then(
        (bytes) => jsonDecode(utf8.decode(bytes)) as Map<String, Object?>,
      ));
    } on Object {
      _schemas.remove(address);
      rethrow;
    }
  }

  /// Starts over with a new root when [error] says that the server no
  /// longer knows this session: the addresses in a tileset of Google's or of
  /// Cesium ion are only good for some hours.
  void _refreshIfExpired(Object error) {
    if (error is! TileRequestException || !isAttached) return;
    if (!const {400, 401, 403}.contains(error.statusCode)) return;
    if (_root == null) return;
    final since = _sessionSince;
    if (since != null && _now().difference(since) < _sessionTime) return;
    _reset();
    _loadRoot(refresh: true);
  }

  static void _disposeSplats(List<(Uri, OrderedSplats)>? sets) {
    for (final (_, splats) in sets ?? _noSplats) {
      splats.set.dispose();
    }
  }

  static int _countSplats(List<(Uri, OrderedSplats)>? sets) =>
      (sets ?? _noSplats).fold(0, (sum, set) => sum + set.$2.set.count);

  void _evict() {
    final excess = _loaded.length - layer.maxLoadedTiles;
    var idleSplats = 0;
    for (final MapEntry(key: tile, value: sets) in _splatSets.entries) {
      if (tile.lastUsedFrame < _frame - 1) idleSplats += _countSplats(sets);
    }
    if (excess <= 0 && idleSplats <= _maxIdleSplats) return;
    final candidates = [
      for (final tile in _loaded)
        if (tile.lastUsedFrame < _frame - 1 && !tile.pinned) tile,
    ]..sort((a, b) => a.lastUsedFrame.compareTo(b.lastUsedFrame));
    for (final (index, tile) in candidates.indexed) {
      final splats = _countSplats(_splatSets[tile]);
      if (index >= excess && (splats == 0 || idleSplats <= _maxIdleSplats)) {
        continue;
      }
      idleSplats -= splats;
      final holder = tile.node;
      if (holder != null) node.remove(holder);
      tile
        ..node = null
        ..cutVersion = -1
        ..state = Tile3DState.unloaded;
      _loaded.remove(tile);
      _gpuBytes -= tile.gpuBytes;
      _untrimmed.remove(tile);
      _clouds.remove(tile);
      _disposeSplats(_splatSets.remove(tile));
      _softTiles.remove(tile);
      _bentMaterials.remove(tile);
      _heights.remove(tile);
      _scaled.remove(tile);
    }
  }

  /// Forgets nested tilesets that were not in view for long: a walk over the
  /// whole world would otherwise keep the tree of every place it passed. They
  /// are downloaded again (from the cache, if there is one) when they are
  /// needed.
  void _pruneNested() {
    if (_nested.length <= _maxNestedTilesets) return;
    bool isInUse(Tile3D tile) =>
        tile.node != null ||
        tile.pinned ||
        tile.state == Tile3DState.loading ||
        tile.subtreeState == Tile3DState.loading ||
        tile.lastUsedFrame >= _frame - _nestedTilesetFrames ||
        tile.children.any(isInUse);
    void forget(Tile3D tile) {
      _nested.remove(tile);
      tile.children.forEach(forget);
    }

    final oldest = _nested.toList()
      ..sort((a, b) => a.lastUsedFrame.compareTo(b.lastUsedFrame));
    for (final tile in oldest) {
      if (_nested.length <= _maxNestedTilesets) break;
      if (!_nested.contains(tile) || isInUse(tile)) continue;
      forget(tile);
      tile
        ..children.clear()
        ..state = Tile3DState.unloaded;
    }
  }

  // What a hit needs to know about the nodes of the models: which tile a
  // holder is of, which file a model came in, and its features.
  static final _tileOf = Expando<Tile3D>('tile');
  static final _contentOf = Expando<Uri>('content');
  static final _featuresOf = Expando<TileFeatures>('features');

  @override
  MapHit? hitTest(MapViewport viewport, Offset point) {
    // On the globe the models are drawn bent, away from where the scene
    // has them.
    if (!isAttached || !viewport.globe.isFlat) return null;
    final ray = viewport.rayThrough(point);
    final hit = raycastNode(
      node,
      Ray.originDirection(
        toWorld(ray.x, ray.y, ray.z),
        toWorld(ray.dx, ray.dy, ray.dz),
      ),
      // Points are corners without an area until the shader spreads them.
      where: (node) => !_isCloud(node),
    );
    final splats = _hitSplats(viewport, ray);
    if (splats != null && (hit == null || splats.distance < hit.distance)) {
      return _hitAt(
        viewport,
        splats.x,
        splats.y,
        splats.z,
        distance: splats.distance,
        content: splats.content,
      );
    }
    if (hit == null) return null;

    // The model the hit is in: the child of its tile's holder.
    Node? model = hit.node;
    while (model != null && !identical(model.parent?.parent, node)) {
      model = model.parent;
    }
    final holder = model?.parent;
    final tile = holder == null ? null : _tileOf[holder];
    final content = model == null ? null : _contentOf[model];

    int? featureId;
    String? featureClass;
    var properties = const <String, Object?>{};
    final features = model == null ? null : _featuresOf[model];
    if (features != null) {
      final found = _featureAt(features, model!, hit);
      if (found != null) {
        featureId = found.id;
        final table = found.table;
        if (table != null && table < features.tables.length) {
          featureClass = features.tables[table].className;
          properties = features.tables[table].row(found.id);
        }
      }
    }

    // A tile behind finer ones is drawn further away than it is.
    final times = _selection.behind[tile] ?? 1;
    final Vector3(x: px, y: py, z: pz) = hit.worldPoint;
    final at = toWorld(px, py, pz);
    final (x, y, z) = movedBehind(viewport, at.x, at.y, at.z, 1 / times);
    return _hitAt(
      viewport,
      x,
      y,
      z,
      distance: hit.distance / times,
      content: content ?? tile?.contentUris.firstOrNull,
      featureId: featureId,
      featureClass: featureClass,
      properties: properties,
    );
  }

  Tiles3DHit _hitAt(
    MapViewport viewport,
    double x,
    double y,
    double z, {
    required double distance,
    Uri? content,
    int? featureId,
    String? featureClass,
    Map<String, Object?> properties = const {},
  }) {
    final position = viewport.sceneToLatLng(x, z);
    final metersPerUnit = WebMercator.metersPerUnit(position.latitude);
    return Tiles3DHit(
      layer: layer,
      position: position,
      altitude: y * metersPerUnit,
      distance: distance * metersPerUnit,
      content: shownUri(content ?? Uri.tryParse(layer.url) ?? Uri()),
      featureId: featureId,
      featureClass: featureClass,
      properties: properties,
    );
  }

  /// Where [ray] meets the splats on screen first.
  ({double x, double y, double z, double distance, Uri content})? _hitSplats(
    MapViewport viewport,
    ({double x, double y, double z, double dx, double dy, double dz}) ray,
  ) {
    ({double x, double y, double z, double distance, Uri content})? nearest;
    final length = math.sqrt(
      ray.dx * ray.dx + ray.dy * ray.dy + ray.dz * ray.dz,
    );
    for (final tile in _visible) {
      final sets = _splatSets[tile];
      if (sets == null) continue;
      final (x, y, z) = _scenePosition(tile, viewport);
      for (final (uri, splats) in sets) {
        final t = hitSplats(
          splats.set.data,
          ray.x - x,
          ray.y - y,
          ray.z - z,
          ray.dx / length,
          ray.dy / length,
          ray.dz / length,
          bounds: splats.set.bounds,
        );
        if (t == null || t >= (nearest?.distance ?? double.infinity)) continue;
        nearest = (
          x: ray.x + ray.dx / length * t,
          y: ray.y + ray.dy / length * t,
          z: ray.z + ray.dz / length * t,
          distance: t,
          content: uri,
        );
      }
    }
    return nearest;
  }

  /// The feature of [model] that [hit] is on, by the [features] read from
  /// its file: null when the hit mesh tells none apart, or is no longer
  /// the mesh of the file (re-projected onto the map, or cut open).
  ({int id, int? table})? _featureAt(
    TileFeatures features,
    Node model,
    SceneRaycastHit hit,
  ) {
    // The hit mesh's number among the meshes of the model, counted the way
    // the file lists them.
    var ordinal = -1, count = 0;
    void visit(Node node) {
      final mesh = node.mesh;
      if (mesh != null) {
        if (identical(node, hit.node)) ordinal = count + hit.primitiveIndex;
        count += mesh.primitives.length;
      }
      node.children.forEach(visit);
    }

    visit(model);
    if (ordinal < 0 || count != features.primitives.length) return null;
    final ids = features.primitives[ordinal];
    final geometry = hit.node.mesh!.primitives[hit.primitiveIndex].geometry;
    if (ids == null || !geometry.isReadable) return null;
    final data = geometry.extractMeshData();
    if (data.vertexCount != features.vertexCounts[ordinal]) return null;
    // The corner of the triangle nearest to the hit.
    final weights = hit.barycentrics;
    final nearest = weights.x >= weights.y && weights.x >= weights.z
        ? 0
        : weights.y >= weights.z
        ? 1
        : 2;
    final at = hit.triangleIndex * 3 + nearest;
    final indices = data.indices;
    final corner = indices == null ? at : indices[at];
    if (corner < 0 || corner >= ids.ids.length) return null;
    final id = ids.ids[corner];
    if (id < 0 || id == ids.nullId) return null;
    return (id: id, table: ids.table);
  }

  @override
  void dispose() {
    _reset();
    _clock.dispose();
    if (_ownsClient) _client.close();
    super.dispose();
  }
}
