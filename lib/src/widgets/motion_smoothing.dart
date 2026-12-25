/// Decides whether the map goes without multisampling while it moves,
/// because the graphics chip is too slow for it.
///
/// Edges that are not smooth are hard to see in a picture that moves, and a
/// chip in the processor draws Gaussian splats and point clouds up to three
/// times as fast without. So when the pictures come too slowly in a motion,
/// this class tries it, keeps it where it helps and goes back where it does
/// not. A map at rest is always drawn in full quality.
class MotionSmoothing {
  /// For how many seconds after the last change the map counts as moving.
  static const double rest = 0.3;

  /// More seconds than this from one picture to the next are too slow: less
  /// than a display with 50 pictures a second shows.
  static const double slow = 0.021;

  // How long the pictures of a decision take together, in seconds, how many
  // there are at least, and how many after a change do not count.
  static const double _window = 0.25;
  static const int _least = 3;
  static const int _skipped = 2;

  // Going without has to save this share of the time.
  static const double _gain = 0.15;

  // After how many seconds of motion the other way is looked at again, the
  // first time and at most.
  static const double _soon = 10;
  static const double _late = 160;

  double _still = double.infinity;
  bool _without = false;
  final _times = <double>[];
  int _skip = _skipped;
  double _since = 0;

  // The time of a picture with multisampling, while it is not known yet
  // whether going without helps.
  double? _before;

  // The seconds of motion since the last decision, and how many of them it
  // holds for.
  double _age = double.infinity;
  double _holds = _soon;

  /// Whether to draw without multisampling now.
  bool get isOff => _without && isMoving;

  /// Whether the map moves, or did a moment ago.
  bool get isMoving => _still < rest;

  /// Looks at a frame that comes [deltaSeconds] after the last one (0 for the
  /// first one after a pause).
  ///
  /// [isNew] says whether the last frame showed a new picture, and not the one
  /// before it again because the graphics chip was busy. [isSmoothed] says
  /// whether the map has edges that need multisampling.
  void frame(
    double deltaSeconds, {
    required bool moved,
    required bool isNew,
    required bool isSmoothed,
  }) {
    final wasMoving = isMoving;
    _still = moved ? 0 : _still + deltaSeconds;
    if (!isMoving || !isSmoothed) return;
    if (!wasMoving || deltaSeconds <= 0) {
      _startOver();
      // Whether multisampling is still too slow is looked at when a motion
      // begins, not in the middle of one.
      if (_without && _before == null && _age >= _holds) {
        _without = false;
        _holds = _longer;
        _age = double.infinity;
      }
      return;
    }
    _age += deltaSeconds;
    _since += deltaSeconds;
    if (!isNew) return;
    final time = _since;
    _since = 0;
    if (_skip > 0) {
      _skip--;
      return;
    }
    _times.add(time);
    if (_times.length < _least ||
        _times.fold(0.0, (sum, each) => sum + each) < _window) {
      return;
    }
    _decide((_times..sort())[_times.length ~/ 2]);
    _times.clear();
  }

  void _decide(double time) {
    final before = _before;
    if (!_without) {
      if (time <= slow || _age < _holds) return;
      _without = true;
      _before = time;
      _startOver();
    } else if (before != null) {
      _before = null;
      _age = 0;
      if (time > before * (1 - _gain)) {
        _without = false;
        _holds = _longer;
        _startOver();
      }
    }
  }

  double get _longer => _holds * 2 > _late ? _late : _holds * 2;

  void _startOver() {
    _times.clear();
    _skip = _skipped;
    _since = 0;
  }
}
