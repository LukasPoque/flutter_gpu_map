import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MouseCursor;

import '../camera/map_controller.dart';
import '../tiles3d/timeline_renderer.dart';
import 'map_hit.dart';
import 'map_layer.dart';
import 'tiles3d_layer.dart';

/// Captures of one place at different times, of which one is shown: the
/// building site of every month, for a time slider.
///
/// ```dart
/// GpuMap(
///   layers: [
///     const Tiles3DLayer.google(apiKey: '...'),
///     Tiles3DTimelineLayer(
///       captures: [
///         for (final month in months) Tiles3DLayer(url: month.tileset),
///       ],
///       index: selected,
///     ),
///   ],
/// )
/// ```
///
/// Every capture is a [Tiles3DLayer], so models, point clouds and Gaussian
/// splats can be mixed. Give the layer another [index] to show another one.
///
/// A layer for each capture, or one whose address changes, would do too, but
/// the place would be empty after every change until the next capture is
/// loaded. This layer keeps the captures around the one shown ready on the
/// graphics card, as many as fit into [maxBytes], and changes from one to the
/// other between two frames. One that is not loaded yet appears as soon as
/// there is something of it for all of the view. Until then the last one
/// stays.
class Tiles3DTimelineLayer extends MapLayer {
  /// Creates a layer that shows the one of [captures] at [index].
  const Tiles3DTimelineLayer({
    required this.captures,
    required this.index,
    this.preload,
    this.maxBytes,
    this.sharedGround = true,
    this.onShown,
  }) : assert(preload == null || preload >= 0),
       assert(maxBytes == null || maxBytes >= 0);

  /// The captures, in the order of the timeline.
  ///
  /// With [Tiles3DLayer.moveCameraOnLoad] the camera moves to the first one
  /// that is shown, and stays where the user moves it from then on.
  /// [Tiles3DLayer.onLoaded] is called once for every capture, also for those
  /// that are loaded ahead.
  final List<Tiles3DLayer> captures;

  /// Which of the [captures] to show. Null shows none, for a time before the
  /// first one.
  final int? index;

  /// How many captures to load ahead of time beside the one shown, the
  /// nearest in the timeline first. Left out: as many as fit into [maxBytes].
  /// 0 loads a capture only when it is asked for, which saves data.
  final int? preload;

  /// About how much memory the captures may take on the graphics card, in
  /// bytes; the one shown is kept whatever it takes. Models take about as much
  /// again beside it. A million points take 16 MB, a million Gaussian splats
  /// 70 to 120 MB. Left out: [defaultMaxBytes].
  final int? maxBytes;

  /// The [maxBytes] of a layer that states none: 1.5 GB on desktops, 400 MB on
  /// phones and in browsers.
  static int get defaultMaxBytes =>
      !kIsWeb &&
          const {
            TargetPlatform.windows,
            TargetPlatform.macOS,
            TargetPlatform.linux,
          }.contains(defaultTargetPlatform)
      ? 1536 << 20
      : 400 << 20;

  /// Whether the layers below make room once for all the captures together
  /// (see [Tiles3DLayer.replaceBelow]): wherever one of them stands, and down
  /// to just under the lowest. They then stay as they are while the timeline
  /// moves.
  ///
  /// With false they make room for the capture that is shown and follow some
  /// moments after every change. That is for captures that do not cover the
  /// same ground: next to a small one, the layers below would otherwise be
  /// seen lowered for the others.
  final bool sharedGround;

  /// Called when another capture is shown, with its place in [captures]. That
  /// is after [index] changed: at once for a capture that is loaded, later
  /// for one that is not.
  final void Function(int index)? onShown;

  @override
  bool get handlesTaps => captures.any((capture) => capture.handlesTaps);

  @override
  bool get handlesHover => captures.any((capture) => capture.handlesHover);

  @override
  void handleHover(MapHit? hit, MapController controller) {
    if (hit != null) return hit.layer.handleHover(hit, controller);
    // Which one the mouse was over is not known here.
    for (final capture in captures) {
      capture.handleHover(null, controller);
    }
  }

  @override
  MouseCursor get hoverCursor {
    for (final capture in captures) {
      final cursor = capture.hoverCursor;
      if (cursor != MouseCursor.defer) return cursor;
    }
    return MouseCursor.defer;
  }

  @override
  MapLayerRenderer createRenderer() => Tiles3DTimelineRenderer(this);
}
