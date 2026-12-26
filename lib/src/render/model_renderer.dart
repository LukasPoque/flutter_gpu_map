import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_scene/scene.dart';
import 'package:http/http.dart' as http;
import 'package:vector_math/vector_math.dart' show Matrix4;
import 'package:vector_math/vector_math_64.dart' as v64;

import '../camera/map_controller.dart';
import '../camera/map_viewport.dart';
import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../geometry/model_placement.dart';
import '../geometry/model_shape.dart';
import '../layers/map_event.dart';
import '../layers/map_hit.dart';
import '../layers/map_layer.dart';
import '../layers/model_layer.dart';
import '../splats/gltf_splats.dart';
import '../splats/splat_files.dart';
import '../splats/splat_set.dart';
import '../terrain/terrain_provider.dart';
import '../tiles/tile_fetcher.dart';
import '../tiles/url_privacy.dart' show shownUri;
import '../tiles3d/tile_content.dart'
    show TileModel, gltfCopyright, prepareGlb, separateSplats;
import '../tiles3d/tile_uri.dart';
import '../tiles3d/tiles3d_renderer.dart' show TileRequestException;
import 'retry.dart';

export '../tiles3d/tile_uri.dart' show resolveModelResource;

/// Reads the file of [source]: from the app's assets, from memory, or
/// from its address with [client]. Throws an [http.ClientException] for
/// any answer but the file, without the query of the address (which may
/// hold a key).
Future<Uint8List> readModelFile(ModelSource source, http.Client client) async {
  if (source.bytes case final bytes?) return bytes;
  if (source.asset case final asset?) {
    final data = await (source.bundle ?? rootBundle).load(asset);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }
  return _download(Uri.parse(source.url!), source.headers, client);
}

/// The headers for [uri], a file that the `.gltf` file of [source] names:
/// the headers of the source (a key, a token) on the server of the model
/// only, not on another one.
Map<String, String> modelResourceHeaders(ModelSource source, Uri uri) {
  final url = source.url;
  if (url == null) return const {};
  return sameOrigin(Uri.parse(url), uri) ? source.headers : const {};
}

/// Reads a file that the `.gltf` file of [source] names as [name]: a buffer
/// or a picture, next to it (on the server, among the assets) or at an
/// address of its own.
Future<Uint8List> readModelResource(
  ModelSource source,
  String name,
  http.Client client,
) async {
  if (source.asset case final asset? when !isAddress(name)) {
    // Asset names are looked up as written, not encoded.
    final path = Uri.decodeFull(
      Uri(path: asset).resolveUri(Uri(path: name)).path,
    );
    final data = await (source.bundle ?? rootBundle).load(path);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }
  final url = source.url;
  if (url == null && !isAddress(name)) {
    throw FormatException('A model in memory cannot name a file: $name');
  }
  final uri = resolveModelResource(url == null ? Uri() : Uri.parse(url), name);
  return _download(uri, modelResourceHeaders(source, uri), client);
}

/// Reads the files a `.gltf` file names for the importer, and keeps the
/// first one that could not be read.
///
/// The importer does without a picture it cannot read: it draws a
/// placeholder. The layer counts that as a model that failed to load
/// ([check] throws), which it reports, and tries again when it was the
/// network's failure.
class GltfResources {
  /// Reads the files of the `.gltf` file of [source] with [client].
  GltfResources(this.source, this.client);

  /// The model whose files are read.
  final ModelSource source;

  /// The client for files on a server.
  final http.Client client;

  (Object, StackTrace)? _failure;

  /// Whether a file could not be read.
  bool get failed => _failure != null;

  /// Reads the file the `.gltf` file names as [name]; for the importer.
  Future<Uint8List> read(String name) async {
    try {
      return await readModelResource(source, name, client);
    } catch (error, stack) {
      _failure ??= (error, stack);
      rethrow;
    }
  }

  /// Throws what kept the first file that could not be read from being
  /// read, if one could not.
  void check() {
    if (_failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }
}

Future<Uint8List> _download(
  Uri uri,
  Map<String, String> headers,
  http.Client client,
) async {
  final response = await client.get(
    uri,
    headers: TileFetcher.withUserAgent(headers),
  );
  if (response.statusCode != 200) {
    throw TileRequestException(response.statusCode, shownUri(uri));
  }
  if (response.bodyBytes.isEmpty) {
    throw http.ClientException('empty answer', shownUri(uri));
  }
  return response.bodyBytes;
}

/// Whether [bytes] are a binary glTF file (`.glb`).
bool isGlb(Uint8List bytes) =>
    bytes.length >= 12 &&
    bytes[0] == 0x67 && // g
    bytes[1] == 0x6C && // l
    bytes[2] == 0x54 && // T
    bytes[3] == 0x46; // F

/// The files a `.gltf` file names, relative to it: its buffers and
/// pictures, without those inside it (`data:`). Empty for a `.glb` file,
/// which holds everything, and for anything that is not a glTF file.
List<String> gltfResources(Uint8List bytes) {
  if (isGlb(bytes)) return const [];
  try {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map) return const [];
    return {
      for (final key in const ['buffers', 'images'])
        if (json[key] case final List<Object?> list)
          for (final item in list)
            if (item case {
              'uri': final String uri,
            } when uri.isNotEmpty && !uri.startsWith('data:'))
              Uri.decodeFull(uri),
    }.toList();
  } on Object {
    return const [];
  }
}

/// One mesh of a model as it is drawn: what to draw, and where it sits
/// in the model.
class ModelPart {
  /// Creates a part.
  ModelPart(this.geometry, this.material, this.transform);

  /// The triangles.
  final Geometry geometry;

  /// What they look like.
  final Material material;

  /// From the part's coordinates to the model's, column by column.
  final Float64List transform;
}

/// A model file as a [ModelLayer] draws it: its meshes, and its shape for
/// finding what a tap hits.
class LoadedModel {
  /// Creates a loaded model.
  LoadedModel({
    required this.shape,
    this.parts = const [],
    this.root,
    this.copyright,
  });

  /// The meshes of [root] at rest and the splats of the model, for hits.
  final ModelShape shape;

  /// The meshes, drawn with one instanced draw each for all copies of the
  /// model. Empty when [root] is drawn instead.
  final List<ModelPart> parts;

  /// The model as the importer made it, for a model that cannot be drawn
  /// instanced (a skinned or morphing mesh): one copy of it per model.
  final Node? root;

  /// The Gaussian splats of the model, drawn once per model from one copy
  /// of them.
  SplatSet? get splats => shape.splats;

  /// Whether the model draws triangles, and not splats alone.
  bool get hasMeshes => root != null || parts.isNotEmpty;

  /// The copyright the model file states.
  final String? copyright;

  /// The parts and the shape of the model [root], as the glTF importer
  /// made it, and of its [splats], which the importer does not know.
  factory LoadedModel.of(Node root, {String? copyright, SplatSet? splats}) {
    final parts = <ModelPart>[];
    final shapes = <ModelShapePart>[];
    var instanced = true;
    void visit(Node node, v64.Matrix4 toModel) {
      if (!node.visible) return;
      // Lights, cameras and environments of the file would light or look
      // at the whole map: only the meshes are kept.
      for (final component in node.getComponents<Component>().toList()) {
        if (component is! MeshComponent) node.removeComponent(component);
      }
      final transform = toModel.multiplied(
        v64.Matrix4.fromList(node.localTransform.storage),
      );
      final mesh = node.mesh;
      if (mesh != null) {
        if (node.skin != null || mesh.morphTargets != null) instanced = false;
        for (final primitive in mesh.primitives) {
          if (!primitive.visible) continue;
          final geometry = primitive.geometry;
          if (geometry is SkinnedGeometry) instanced = false;
          parts.add(
            ModelPart(
              geometry,
              primitive.material,
              Float64List.fromList(transform.storage),
            ),
          );
          _lightMetal(primitive.material);
          // The importer keeps triangles only, and their corners.
          if (!geometry.isReadable) continue;
          final data = geometry.extractMeshData();
          final indices = data.indices;
          shapes.add(
            ModelShapePart(
              transform: transform,
              positions: data.positions,
              indices: indices == null ? null : Uint32List.fromList(indices),
            ),
          );
        }
      }
      for (final child in node.children) {
        visit(child, transform);
      }
    }

    visit(root, v64.Matrix4.identity());
    return LoadedModel(
      shape: ModelShape(shapes, splats: splats),
      parts: instanced ? parts : const [],
      root: instanced ? null : root,
      copyright: copyright,
    );
  }

  static EnvironmentMap? _reflections;

  /// Gives a metal surface something to reflect. The map lights its
  /// scene with an even light from all sides and a sun, which has nothing
  /// to mirror: metal would be black but for the sun's highlight.
  static void _lightMetal(Material material) {
    if (material is! PhysicallyBasedMaterial ||
        material.metallicFactor <= 0 ||
        material.environment != null) {
      return;
    }
    try {
      material.environment = _reflections ??= EnvironmentMap.studio();
    } on Object {
      // Without reflections it is drawn all the same.
    }
  }
}

/// Loads the model of [source] with [client], ready to draw.
typedef ModelLoader =
    Future<LoadedModel> Function(ModelSource source, http.Client client);

/// Downloads and imports the model of [source]: a `.glb` file, a `.gltf`
/// file and the files it names, or a file of Gaussian splats.
Future<LoadedModel> importModel(ModelSource source, http.Client client) async {
  final bytes = await readModelFile(source, client);
  final resources = GltfResources(source, client);
  void warn(GltfImportWarning warning) {
    // A file that could not be read fails the model and is reported as
    // that; what the importer does instead does not matter.
    if (resources.failed) return;
    debugPrint('flutter_gpu_map: $source: ${withoutSecrets('$warning')}');
  }

  final name =
      source.asset ?? (source.url == null ? null : Uri.parse(source.url!).path);
  if (SplatFile.of(bytes, name: name) case final file?) {
    final splats = await loadModelSplats((
      bytes: bytes,
      file: file,
      gltf: null,
    ));
    return LoadedModel(shape: ModelShape(const [], splats: splats));
  }
  Future<SplatSet?> read(GltfSplats? gltf) async => gltf == null
      ? null
      : loadModelSplats((bytes: null, file: null, gltf: gltf));

  if (isGlb(bytes)) {
    final prepared = prepareGlb(bytes);
    final (:TileModel? model, splats: found) = separateSplats(prepared);
    final splats = await read(found?.splats);
    if (model == null) {
      return LoadedModel(
        shape: ModelShape(const [], splats: splats),
        copyright: prepared.copyright,
      );
    }
    final root = await Node.fromGlbBytes(model.glb, onWarning: warn);
    return LoadedModel.of(root, copyright: prepared.copyright, splats: splats);
  }
  final found = await gltfFileSplats(bytes, resources.read);
  final splats = await read(found);
  if (found != null && !found.hasMeshes) {
    return LoadedModel(
      shape: ModelShape(const [], splats: splats),
      copyright: gltfCopyright(bytes),
    );
  }
  final root = await Node.fromGltfBytes(
    found == null ? bytes : utf8.encode(jsonEncode(found.withoutSplats)),
    resolveUri: resources.read,
    onWarning: warn,
  );
  // A picture that could not be read is a placeholder in [root]: the
  // model failed, to be tried again.
  resources.check();
  return LoadedModel.of(root, copyright: gltfCopyright(bytes), splats: splats);
}

/// What is known of the file of one [ModelSource].
class _Entry {
  LoadedModel? model;
  bool loading = false;
  int failures = 0;

  /// Whether a failure is worth trying again: the network's.
  bool retry = false;
  double retryAt = 0;
  Timer? timer;

  /// The frame in which a model last used it.
  int lastUsed = 0;

  void dispose() {
    timer?.cancel();
    model?.splats?.dispose();
  }
}

/// The copies of one model file on the map, drawn together.
class _Group {
  /// [onOrdered] is called when splats of the group are there in a new order,
  /// and while they are on their way to the GPU: when it takes another frame.
  _Group(this.model, {required this.onOrdered}) {
    node.renderOrder = ModelRenderer.renderOrder;
    for (final part in model.parts) {
      final mesh = InstancedMesh(
        geometry: part.geometry,
        material: part.material,
        cullInstances: true,
      );
      _meshes.add(mesh);
      node.add(
        Node(name: 'model part')
          ..renderOrder = ModelRenderer.renderOrder
          ..addComponent(InstancedMeshComponent(mesh)),
      );
    }
  }

  // Gives [node] and all nodes under it the render order of models: a
  // node's order is its own, not its parent's.
  static void _ordered(Node node) {
    node.renderOrder = ModelRenderer.renderOrder;
    for (final child in node.children) {
      _ordered(child);
    }
  }

  final LoadedModel model;
  final void Function() onOrdered;
  final Node node = Node(name: 'model');
  final _meshes = <InstancedMesh>[];
  final _copies = <Node>[];
  final _splats = <Node>[];
  final _orders = <OrderedSplats>[];

  /// Whether splats are not in the order of this view yet, or not on the GPU.
  bool get isOrdering =>
      _isUploading || _orders.any((splats) => splats.isSorting);
  bool _isUploading = false;

  /// The places of the copies in `ModelLayer.models`.
  List<int> indices = const [];

  static final _zero = Matrix4.zero();

  void setIndices(List<int> indices) {
    if (listEquals(indices, this.indices)) return;
    this.indices = indices;
    if (model.splats case final splats?) {
      while (_splats.length > indices.length) {
        node.remove(_splats.removeLast());
        _orders.removeLast();
      }
      while (_splats.length < indices.length) {
        final order = OrderedSplats(splats, onOrdered: onOrdered);
        final copy = splatsNode(order, name: 'model splats')
          ..renderOrder = ModelRenderer.renderOrder;
        _orders.add(order);
        _splats.add(copy);
        node.add(copy);
      }
    }
    final root = model.root;
    if (root == null) {
      for (final mesh in _meshes) {
        mesh.clearInstances();
        for (var i = 0; i < indices.length; i++) {
          mesh.addInstance(_zero);
        }
      }
      return;
    }
    while (_copies.length > indices.length) {
      node.remove(_copies.removeLast());
    }
    while (_copies.length < indices.length) {
      final copy = Node(name: 'model copy')..add(root.clone());
      _ordered(copy);
      _copies.add(copy);
      node.add(copy);
    }
  }

  /// Puts the copies where [placements] say, one for each of [indices];
  /// null hides a copy. The view is along ([viewX], [viewY], [viewZ]).
  void place(
    List<ModelPlacement?> placements,
    double viewX,
    double viewY,
    double viewZ,
  ) {
    _placeNodes(_splats, placements);
    _isUploading =
        placements.any((placement) => placement != null) &&
        !(model.splats?.isOnGpu ?? true);
    if (_isUploading) onOrdered();
    for (var i = 0; i < _orders.length; i++) {
      final m = placements[i]?.matrix.storage;
      if (m == null) continue;
      // The direction of the view in the coordinates of the model.
      _orders[i].lookAlong(
        m[0] * viewX + m[1] * viewY + m[2] * viewZ,
        m[4] * viewX + m[5] * viewY + m[6] * viewZ,
        m[8] * viewX + m[9] * viewY + m[10] * viewZ,
      );
      _splats[i].visible = _orders[i].isReady;
    }
    if (model.root == null) {
      for (var p = 0; p < _meshes.length; p++) {
        final part = model.parts[p].transform;
        _meshes[p].updateInstanceTransforms((transforms) {
          for (var i = 0; i < transforms.length; i++) {
            final placement = i < placements.length ? placements[i] : null;
            final out = transforms[i].storage;
            if (placement == null) {
              out.fillRange(0, 16, 0);
            } else {
              _multiply(out, placement.matrix.storage, part);
            }
          }
        });
      }
      return;
    }
    _placeNodes(_copies, placements);
  }

  static void _placeNodes(List<Node> copies, List<ModelPlacement?> placements) {
    for (var i = 0; i < copies.length; i++) {
      final placement = i < placements.length ? placements[i] : null;
      final copy = copies[i];
      copy.visible = placement != null;
      if (placement != null) {
        copy.localTransform = Matrix4.fromFloat32List(
          Float32List.fromList(placement.matrix.storage),
        );
      }
    }
  }

  /// [out] = [a] × [b], all column by column.
  static void _multiply(Float32List out, Float64List a, Float64List b) {
    for (var column = 0; column < 4; column++) {
      final b0 = b[column * 4], b1 = b[column * 4 + 1];
      final b2 = b[column * 4 + 2], b3 = b[column * 4 + 3];
      for (var row = 0; row < 4; row++) {
        out[column * 4 + row] =
            a[row] * b0 + a[4 + row] * b1 + a[8 + row] * b2 + a[12 + row] * b3;
      }
    }
  }
}

/// The place a dragged model is held at.
class _Held {
  _Held(this.model, this.index, this.position);

  /// The model, as the layer has it now.
  MapModel model;

  /// Where [model] is in the layer's models.
  int index;

  LatLng position;

  /// Whether the finger has lifted: the place is held until the app gives
  /// the layer the model at its new place, or for a few frames.
  bool ended = false;
  int framesSinceEnd = 0;
}

double _stopwatchSeconds() => _stopwatch.elapsedMicroseconds / 1e6;
final _stopwatch = Stopwatch()..start();

/// Draws a [ModelLayer]: loads every model file once, draws all copies of
/// it with one instanced draw per mesh, places them again every frame
/// (the scene's origin follows the camera), and finds what a line of sight
/// hits.
class ModelRenderer extends MapLayerRenderer<ModelLayer> {
  /// Creates the renderer of [layer]. [loader] and [clock] are for tests:
  /// what makes a model of a file, and the time in seconds.
  ModelRenderer(super.layer, {ModelLoader? loader, double Function()? clock})
    : _loader = loader ?? importModel,
      _now = clock ?? _stopwatchSeconds {
    node.name = 'models';
    _models = List.of(layer.models, growable: false);
    _sourcesChanged();
  }

  final ModelLoader _loader;
  final double Function() _now;
  http.Client? _ownClient;

  /// The `Node.renderOrder` of the models: above the ground of every layer
  /// (`groundRenderOrder`, `order * 10` and the nine values above it) and
  /// under the overlays (`overlayRenderOrder`, from 100000), so that the
  /// translucent parts of a model, its glass, are drawn after the ground
  /// behind them. Opaque parts are sorted by depth all the same.
  static const double renderOrder = 99999;

  /// The models as they were when the layer's list was last read: a copy,
  /// so that a list the app changed in place is noticed too.
  List<MapModel> _models = const [];

  /// The sources the models use, in the order they first appear.
  Set<ModelSource> _used = const {};
  final _entries = <ModelSource, _Entry>{};
  final _groups = <ModelSource, _Group>{};
  bool _groupsDirty = true;
  bool _readyPending = true;
  int _frame = 0;
  _Held? _held;

  /// How many model files that no model uses any more are kept, for a
  /// model that comes back.
  static const int _spare = 4;

  // The renderer that made a hit, for dragging what was hit.
  static final _rendererOf = Expando<ModelRenderer>('model hit');

  http.Client get _client =>
      layer.httpClient ?? host.httpClient ?? (_ownClient ??= http.Client());

  /// How many times taller than life the terrain is drawn.
  double get _exaggeration => switch (host.terrain) {
    final TerrainProvider terrain => terrain.config.exaggeration,
    _ => 1.0,
  };

  /// The loaded file of [source], if it is loaded.
  @visibleForTesting
  LoadedModel? modelOf(ModelSource source) => _entries[source]?.model;

  @override
  String? get attribution {
    final stated = layer.attribution;
    if (stated != null) return stated;
    final copyrights = {
      for (final source in _used) ?_entries[source]?.model?.copyright,
    };
    return copyrights.isEmpty ? null : copyrights.join(' · ');
  }

  /// Splats fade out toward their rims: models of nothing else do without
  /// multisampling, which costs them more than anything.
  @override
  bool get hasHardEdges =>
      _groups.isEmpty || _groups.values.any((group) => group.model.hasMeshes);

  @override
  bool get isLoading {
    if (_groups.values.any((group) => group.isOrdering)) return true;
    for (final source in _used) {
      final entry = _entries[source];
      if (entry == null) return true;
      if (entry.model == null && (entry.loading || entry.failures == 0)) {
        return true;
      }
    }
    return false;
  }

  @override
  void attach(MapLayerHost host) {
    super.attach(host);
    _load();
  }

  @override
  void didUpdateLayer(ModelLayer oldLayer) {
    _followModels();
    // A model that was dropped stays at its new place until the app has
    // had its say; now it has.
    if (_held case final held? when held.ended) _held = null;
    if (oldLayer.attribution != layer.attribution) host.layerMetadataChanged();
    _load();
    host.requestFrame();
  }

  /// Whether the layer's models differ from those last read. The models
  /// of an unchanged list are the same objects, which is quick to tell.
  bool _modelsChanged() {
    final models = layer.models, seen = _models;
    if (models.length != seen.length) return true;
    for (var i = 0; i < models.length; i++) {
      final model = models[i], before = seen[i];
      if (!identical(model, before) && model != before) return true;
    }
    return false;
  }

  /// Reads the layer's models again when they changed: in a new list, or
  /// in the same list changed in place.
  void _followModels() {
    if (!_modelsChanged()) return;
    _models = List.of(layer.models, growable: false);
    final before = _used;
    _sourcesChanged();
    if (!setEquals(before, _used)) _readyPending = true;
    _groupsDirty = true;
    _followHeld();
  }

  void _sourcesChanged() {
    _used = {for (final model in _models) model.source};
  }

  /// Finds the model held by a drag among the new models: by its value,
  /// or, when the app changed it while the finger moves (moved it along),
  /// by its value but its position; where it was first. Lets it go when it
  /// is not among them.
  void _followHeld() {
    final held = _held;
    if (held == null) return;
    final models = _models, model = held.model;
    int find(bool Function(MapModel other) same) {
      if (held.index < models.length && same(models[held.index])) {
        return held.index;
      }
      return models.indexWhere(same);
    }

    var index = find((other) => other == model);
    if (index < 0) {
      index = find(
        (other) => other.copyWith(position: model.position) == model,
      );
    }
    if (index < 0) {
      _held = null;
      return;
    }
    held
      ..index = index
      ..model = models[index];
  }

  /// Starts the loads that are due: files not asked for yet, and failed
  /// downloads whose time to try again has come.
  void _load() {
    if (!isAttached) return;
    final now = _now();
    for (final source in _used) {
      final entry = _entries[source] ??= _Entry();
      entry.lastUsed = _frame;
      if (entry.model != null || entry.loading) continue;
      if (entry.failures > 0 && (!entry.retry || now < entry.retryAt)) {
        continue;
      }
      _start(source, entry);
    }
  }

  Future<void> _start(ModelSource source, _Entry entry) async {
    entry.loading = true;
    bool current() => isAttached && identical(_entries[source], entry);
    try {
      final model = await _loader(source, _client);
      if (!current()) return;
      entry
        ..model = model
        ..loading = false
        ..failures = 0;
      _groupsDirty = true;
      if (model.copyright != null && layer.attribution == null) {
        host.layerMetadataChanged();
      }
      host.requestFrame();
    } catch (error) {
      if (!current()) return;
      entry
        ..loading = false
        ..failures += 1
        ..retry = error is http.ClientException;
      if (entry.retry) {
        final delay = retryDelay(entry.failures);
        entry
          ..retryAt = _now() + delay
          ..timer?.cancel()
          ..timer = Timer(Duration(seconds: delay.round()), () {
            if (current()) host.requestFrame();
          });
      }
      if (entry.failures == 1) {
        debugPrint(
          'flutter_gpu_map: could not load the model $source: '
          '${withoutSecrets('$error')}',
        );
        host.report(MapLoadError.of(error, layer: layer));
      }
      host.requestFrame();
    }
  }

  /// Makes the groups of copies fit the models: one group per loaded file
  /// in use. Files no model uses are let go, but for a few.
  void _requestFrame() {
    if (isAttached) host.requestFrame();
  }

  void _syncGroups() {
    _groupsDirty = false;
    final models = _models;
    final indices = <ModelSource, List<int>>{};
    for (var i = 0; i < models.length; i++) {
      (indices[models[i].source] ??= []).add(i);
    }
    for (final source in _groups.keys.toList()) {
      final group = _groups[source]!;
      final model = _entries[source]?.model;
      if (!indices.containsKey(source) || !identical(model, group.model)) {
        node.remove(group.node);
        _groups.remove(source);
      }
    }
    for (final MapEntry(key: source, value: copies) in indices.entries) {
      final model = _entries[source]?.model;
      if (model == null) continue;
      final group = _groups.putIfAbsent(source, () {
        final group = _Group(model, onOrdered: _requestFrame);
        node.add(group.node);
        return group;
      });
      group.setIndices(copies);
    }
    final unused = [
      for (final MapEntry(key: source, value: entry) in _entries.entries)
        if (!_used.contains(source)) (source, entry),
    ]..sort((a, b) => b.$2.lastUsed.compareTo(a.$2.lastUsed));
    for (final (source, entry) in unused.skip(_spare)) {
      entry.dispose();
      _entries.remove(source);
    }
    // A file still loading for nothing is not kept waiting for either.
    for (final (source, entry) in unused.take(_spare)) {
      if (entry.model == null && !entry.loading) {
        entry.dispose();
        _entries.remove(source);
      }
    }
  }

  /// Where the model at [index] of the layer is drawn in [viewport].
  ModelPlacement? _place(
    MapViewport viewport,
    int index,
    double size,
    double exaggeration,
  ) {
    final model = _models[index];
    final held = _held;
    return placeModel(
      viewport,
      position: held != null && held.index == index
          ? held.position
          : model.position,
      altitude: model.altitude,
      aboveSea: model.altitudeMode == AltitudeMode.sea,
      heading: model.heading,
      pitch: model.pitch,
      roll: model.roll,
      scale: model.scale,
      minPixelSize: model.minPixelSize,
      size: size,
      exaggeration: exaggeration,
    );
  }

  @override
  void frame(MapFrame frame) {
    _frame++;
    _followModels();
    _load();
    if (_groupsDirty) _syncGroups();

    final viewport = frame.viewport;
    final exaggeration = _exaggeration;
    for (final group in _groups.values) {
      final size = group.model.shape.size;
      group.place(
        [
          for (final index in group.indices)
            _place(viewport, index, size, exaggeration),
        ],
        viewport.viewX,
        viewport.viewY,
        viewport.viewZ,
      );
    }

    if (_held case final held? when held.ended) {
      // The app did not take the new place: back to the old one.
      if (++held.framesSinceEnd > 3) _held = null;
      host.requestFrame();
    }
    if (_readyPending && _used.every((s) => _entries[s]?.model != null)) {
      _readyPending = false;
      host.report(MapLayerReady(layer));
    }
  }

  @override
  MapHit? hitTest(MapViewport viewport, Offset point) {
    if (!isAttached) return null;
    _followModels();
    final ray = viewport.rayThrough(point);
    final exaggeration = _exaggeration;
    final models = _models;
    ModelHit? nearest;
    var nearestT = double.infinity;
    for (var i = 0; i < models.length; i++) {
      final shape = _entries[models[i].source]?.model?.shape;
      if (shape == null || shape.isEmpty) continue;
      final placement = _place(viewport, i, shape.size, exaggeration);
      if (placement == null) continue;
      final t = shape.hit(
        placement.matrix,
        ray.x,
        ray.y,
        ray.z,
        ray.dx,
        ray.dy,
        ray.dz,
      );
      if (t == null || t >= nearestT) continue;
      nearestT = t;
      final length = v64.Vector3(ray.dx, ray.dy, ray.dz).length;
      final (x, y, z) = placement.flatOf(
        ray.x + ray.dx / length * t,
        ray.y + ray.dy / length * t,
        ray.z + ray.dz / length * t,
      );
      final position = viewport.sceneToLatLng(x, z);
      final metersPerUnit = WebMercator.metersPerUnit(position.latitude);
      nearest = ModelHit(
        layer: layer,
        position: position,
        // The height of the origin, drawn exaggerated as the terrain is,
        // and the height above it in the model, which is not.
        altitude:
            (placement.y / (exaggeration > 0 ? exaggeration : 1) +
                y -
                placement.y) *
            metersPerUnit,
        distance: t * metersPerUnit,
        model: models[i],
        index: i,
      );
    }
    if (nearest != null) _rendererOf[nearest] = this;
    return nearest;
  }

  @override
  List<MapHit> featuresIn(MapViewport viewport, Rect area) {
    if (!isAttached) return const [];
    _followModels();
    final exaggeration = _exaggeration;
    final models = _models;
    final found = <MapHit>[];
    for (var i = 0; i < models.length; i++) {
      final shape = _entries[models[i].source]?.model?.shape;
      if (shape == null) continue;
      final placement = _place(viewport, i, shape.size, exaggeration);
      if (placement == null) continue;
      final screen = viewport.sceneToScreen(
        placement.x,
        placement.y,
        placement.z,
      );
      if (screen == null || !area.contains(screen)) continue;
      final position = viewport.sceneToLatLng(placement.x, placement.z);
      final metersPerUnit = WebMercator.metersPerUnit(position.latitude);
      final (bx, by, bz) = placement.drawnOrigin;
      final hit = ModelHit(
        layer: layer,
        position: position,
        altitude:
            placement.y * metersPerUnit / (exaggeration > 0 ? exaggeration : 1),
        distance: viewport.distanceTo(bx, by, bz) * metersPerUnit,
        model: models[i],
        index: i,
      );
      _rendererOf[hit] = this;
      found.add(hit);
    }
    return found;
  }

  /// Starts a drag of the model [hit] found, for `ModelLayer.dragFor`.
  static MapLayerDrag? dragFor(
    ModelHit hit,
    MapController controller,
    Offset point,
  ) {
    final renderer = _rendererOf[hit];
    if (renderer == null || !renderer.isAttached) return null;
    return renderer._drag(hit, controller, point);
  }

  MapLayerDrag? _drag(ModelHit hit, MapController controller, Offset point) {
    _followModels();
    final index = hit.index;
    final model = hit.model;
    final models = _models;
    if (index >= models.length || models[index] != model) return null;
    final viewport = controller.viewport;
    if (viewport == null) return null;
    final size = _entries[model.source]?.model?.shape.size ?? 0;
    final placement = _place(viewport, index, size, _exaggeration);
    if (placement == null) return null;
    final anchor = viewport.sceneToScreen(
      placement.x,
      placement.y,
      placement.z,
    );
    if (anchor == null) return null;
    // The finger holds the model where it took it, and moves its origin
    // over the ground, or at its height when it is above the ground.
    final grip = anchor - point;
    final onGround =
        model.altitudeMode == AltitudeMode.ground && model.altitude == 0;
    final height = placement.y;
    LatLng? at(Offset finger) {
      final view = controller.viewport;
      if (view == null) return null;
      final s = view.screenToScene(
        finger + grip,
        planeY: onGround ? null : height,
      );
      return s == null ? null : view.sceneToLatLng(s.x, s.z);
    }

    final held = _Held(
      model,
      index,
      _held?.model == model ? _held!.position : model.position,
    );
    _held = held;
    layer.onModelDragStart?.call(model);
    host.requestFrame();
    return MapLayerDrag(
      update: (finger) {
        if (!isAttached || !identical(_held, held)) return;
        final position = at(finger);
        if (position == null) return;
        held.position = position;
        host.requestFrame();
        layer.onModelDrag?.call(held.model, position);
      },
      end: (finger) {
        if (!isAttached || !identical(_held, held)) return;
        final position = at(finger) ?? held.position;
        held
          ..position = position
          ..ended = true;
        host.requestFrame();
        layer.onModelDragEnd?.call(held.model, position);
      },
    );
  }

  @override
  void dispose() {
    for (final entry in _entries.values) {
      entry.dispose();
    }
    _entries.clear();
    _groups.clear();
    _ownClient?.close();
    super.dispose();
  }
}
