import '../camera/map_viewport.dart';
import '../layers/map_layer.dart';

/// Decides whether the map is drawn with multisampling, which smooths the
/// edges of triangles.
///
/// It is the most costly part of a flat map on a graphics chip without
/// memory of its own, and most of what lies on such a map does without:
/// image tiles have no edges to see, and lines, circles, labels and markers
/// fade out over their last pixel by themselves. Areas, buildings, models,
/// the ground of a map with terrain, the horizon and the globe need it.
class EdgeSmoothing {
  /// Going without starts only after this many seconds without a need, so
  /// that a layer that comes and goes does not switch it back and forth.
  static const double rest = 0.5;

  double _unneeded = double.infinity;

  /// Whether to draw with multisampling now.
  bool get isOn => _unneeded < rest;

  /// Whether the need is gone, but not for long enough: another frame is
  /// wanted.
  bool get isSettling => isOn && _unneeded > 0;

  /// Looks at a frame that comes [deltaSeconds] after the last one.
  void frame(
    MapViewport viewport,
    Iterable<MapLayerRenderer> renderers,
    double deltaSeconds, {
    required bool hasTerrain,
  }) {
    final needed =
        hasTerrain ||
        !viewport.globe.isFlat ||
        viewport.farDistance > viewport.fadeDistance ||
        renderers.any((renderer) => renderer.hasHardEdges);
    _unneeded = needed ? 0 : _unneeded + deltaSeconds;
  }
}
