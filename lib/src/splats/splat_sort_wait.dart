/// Keeps the map drawing for as long as splats may still be in the order of
/// an earlier view.
///
/// The engine sorts splats back to front in the background when the view or
/// the splats turn, and tells nobody when it is done. A map at rest draws
/// no more frames, and would go on showing the old order.
class SplatSortWait {
  /// How long a sort may take, in seconds: a million splats need a fraction
  /// of it.
  static const double seconds = 0.5;

  Object? _order;
  double _left = 0;

  /// Whether a frame has to follow.
  bool get isWaiting => _left > 0;

  /// Tells what the order of the splats of this frame depends on, null when
  /// there are none, and how long ago the last frame was.
  void frame(Object? order, double deltaSeconds) {
    if (order == null) {
      _left = 0;
    } else {
      _left = order == _order ? _left - deltaSeconds : seconds;
    }
    _order = order;
  }
}
