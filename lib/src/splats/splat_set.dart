import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// The engine's SplatGeometry and its shader draw the splats. What is given to
// them here instead of a file they loaded themselves is not all in the public
// API. This file is the only place that reaches for it.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member
import 'package:scene3d/src/geometry/splat_geometry.dart';
import 'package:scene3d/src/material/splat_material.dart';
import 'package:scene3d/src/render/frame_transients.dart'
    show markUpload, uploadHasLanded;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart' show Aabb3, Vector3;

import 'packed_splats.dart';
import 'splat_sorter.dart';

/// The Gaussian splats of a tile or a model: on the GPU, once for all copies
/// that are drawn of them, and with the sorter.
class SplatSet {
  /// Creates the set of [packed], whose colors are in [colorSpace]. [sorter]
  /// is the shared one if left out.
  SplatSet(
    PackedSplats packed, {
    this.colorSpace = SplatColorSpace.displayReferred,
    SplatSorter? sorter,
  }) : data = packed.data,
       bounds = packed.bounds,
       gpuBytes = packed.gpuBytes,
       _sorter = sorter ?? SplatSorter.shared,
       _textures = _Textures(packed, colorSpace);

  /// Where the splats are and how large. Their colors are only on the GPU.
  final SplatData data;

  /// How the colors get into the light of the scene.
  final SplatColorSpace colorSpace;

  /// The box around the splats.
  final Aabb3? bounds;

  /// The memory the splats take on the GPU.
  final int gpuBytes;

  final _Textures _textures;
  final SplatSorter _sorter;
  int? _sorted;
  bool _isDisposed = false;

  /// The number of splats.
  int get count => data.count;

  /// Gives the splats to the GPU now rather than when they are drawn first.
  void upload() {
    if (_hasGpu) _textures.upload();
  }

  /// Whether the splats have arrived on the GPU, to which they are given if
  /// they were not yet. The engine draws none of them before, so a map that
  /// waits for them has to ask for another frame.
  bool get isOnGpu => !_hasGpu || _textures.texturesLanded;

  static final bool _hasGpu = () {
    try {
      gpu.gpuContext;
      return true;
    } on Object {
      return false; // In tests.
    }
  }();

  Future<Float32List?> _sort(Vector3 along) async {
    if (_isDisposed) return null;
    final sorted = _sorted ??= _sorter.add(data.positions);
    return _sorter.sort(sorted, along.x, along.y, along.z);
  }

  /// Lets the sorter forget the splats, which are not drawn any more.
  void dispose() {
    _isDisposed = true;
    if (_sorted case final sorted?) _sorter.remove(sorted);
    _sorted = null;
  }
}

/// Draws a [SplatSet] once, in the order of one view.
///
/// The engine's own geometry sorts when it is drawn, each set in an isolate of
/// its own, shows the splats unsorted until then and tells nobody when it is
/// done. This one is told the view with [lookAlong], before anything is drawn.
class OrderedSplats extends SplatGeometry {
  /// Creates a drawing of [set]. [onOrdered] is called when a new order is
  /// there to be drawn.
  OrderedSplats(this.set, {this.onOrdered}) : super(set._textures);

  /// The splats.
  final SplatSet set;

  /// Called when a new order is there to be drawn.
  final void Function()? onOrdered;

  // The order holds until the view has turned by about a degree.
  static const double _sameView = 0.99982;

  Vector3? _along;
  bool _isSorting = false;
  final _first = Completer<void>();

  // The order that is not on the GPU yet, and those that are: the GPU may
  // still draw with the last ones.
  Float32List? _fresh;
  final _orders = List<gpu.DeviceBuffer?>.filled(3, null);
  int _shown = 0;

  /// Whether only one of the splats is drawn: enough for the graphics card to
  /// take in their textures.
  bool isWarmingUp = false;

  /// Whether there is an order to draw the splats in.
  bool get isReady => _first.isCompleted;

  /// Whether the order for the view that was told last is still to come.
  bool get isSorting => _isSorting;

  /// Completes when [isReady], or when the set was disposed.
  Future<void> get ready => _first.future;

  /// Tells the direction of the view, in the coordinates of the splats. An
  /// order they have already does when the view it was made for is [within]
  /// this cosine of the angle to the new one: about a degree when left out.
  void lookAlong(double x, double y, double z, {double? within}) {
    final along = Vector3(x, y, z);
    if (along.length2 < 1e-24) return;
    along.normalize();
    final last = _along;
    if (last != null && last.dot(along) >= (within ?? _sameView)) return;
    _along = along;
    if (!_isSorting) _sort();
  }

  Future<void> _sort() async {
    _isSorting = true;
    try {
      for (Vector3? along; !identical(along, _along);) {
        along = _along;
        final order = await set._sort(along!);
        if (order == null) return;
        _fresh = order;
        if (!isReady) _first.complete();
        onOrdered?.call();
      }
    } finally {
      _isSorting = false;
      if (!isReady) _first.complete();
    }
  }

  @override
  void bind(
    pass,
    transientsBuffer,
    modelTransform,
    cameraTransform,
    cameraPosition, {
    shaderOverride,
    depthBias = 0.0,
  }) {
    if (_fresh case final order?) {
      _fresh = null;
      _shown = (_shown + 1) % _orders.length;
      (_orders[_shown] ??= gpu.gpuContext.createDeviceBuffer(
        gpu.StorageMode.hostVisible,
        order.lengthInBytes,
      )).overwrite(ByteData.sublistView(order));
    }
    final order = _orders[_shown];
    if (order == null) return;
    super.bind(
      pass,
      transientsBuffer,
      modelTransform,
      cameraTransform,
      cameraPosition,
      depthBias: depthBias,
    );
    // The engine put the order of its one splat there.
    pass.bindVertexBuffer(
      gpu.BufferView(order, offsetInBytes: 0, lengthInBytes: order.sizeInBytes),
      slot: 1,
    );
  }

  @override
  void draw(pass, {instanceCount = 1}) {
    if (_orders[_shown] == null || !set._textures.texturesLanded) return;
    pass.drawIndexed(6, instanceCount: isWarmingUp ? 1 : set.count);
  }
}

/// What the engine's geometry sees of a [SplatSet]: its textures, and a
/// single splat, so that it has nothing to sort.
class _Textures implements GaussianSplats {
  _Textures(PackedSplats packed, this.colorSpace)
    : _packed = packed,
      paramsWidth = packed.width,
      paramsHeight = packed.height,
      shWidth = packed.shWidth,
      shHeight = packed.shHeight,
      shStride = packed.shStride,
      data = SplatData.zeroed(1, shDegree: packed.shDegree) {
    bounds = packed.bounds;
  }

  // Let go once it is on the GPU.
  PackedSplats? _packed;
  gpu.Texture? _splats, _harmonics;

  @override
  final SplatData data;

  @override
  final SplatColorSpace colorSpace;

  @override
  late final Aabb3? bounds;

  @override
  final int paramsWidth, paramsHeight, shWidth, shHeight, shStride;

  @override
  int get count => 1;

  @override
  gpu.Texture get paramsTexture {
    upload();
    return _splats!;
  }

  @override
  gpu.Texture? get shTexture {
    upload();
    return _harmonics;
  }

  // What tells whether the graphics card has the textures.
  int _upload = 0;

  @override
  bool get texturesLanded {
    upload();
    return uploadHasLanded(_upload);
  }

  void upload() {
    final packed = _packed;
    if (packed == null) return;
    _splats = _texture(
      packed.texels,
      paramsWidth,
      paramsHeight,
      gpu.PixelFormat.r32g32b32a32Float,
    );
    if (packed.shTexels case final harmonics?) {
      _harmonics = _texture(
        harmonics,
        shWidth,
        shHeight,
        gpu.PixelFormat.r16g16b16a16Float,
      );
    }
    _packed = null;
    _upload = markUpload();
  }

  static gpu.Texture _texture(
    TypedData texels,
    int width,
    int height,
    gpu.PixelFormat format,
  ) => gpu.gpuContext.createTexture(
    gpu.StorageMode.hostVisible,
    width,
    height,
    format: format,
  )..overwrite(ByteData.sublistView(texels));
}

/// A node that draws [splats].
Node splatsNode(OrderedSplats splats, {required String name}) =>
    Node(name: name)
      ..addComponent(MeshComponent(Mesh(splats, SplatMaterial())));
