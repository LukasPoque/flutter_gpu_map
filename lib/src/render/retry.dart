import 'dart:async';

/// How many seconds to wait before something that failed [failures] times
/// is tried again: 1, 2, 4 and so on, up to 32.
double retryDelay(int failures) => (1 << (failures - 1).clamp(0, 5)).toDouble();

/// The time by which a renderer tries failed downloads again.
///
/// The map draws no frames while nothing changes, and a clock that only
/// counts frames would stand still meanwhile. This one is moved on by the
/// frames ([advance]) and, for every retry that waits, by a timer: when the
/// time of one has come it calls the function it was made with, which asks
/// the map for a frame. So nothing has to be drawn just to wait.
class RetryClock {
  /// Creates a clock that calls [onDue] whenever the time of a retry has
  /// come.
  RetryClock(this._onDue);

  final void Function() _onDue;
  final _waiting = <Timer, double>{};
  bool _disposed = false;

  /// The time in seconds.
  double get now => _now;
  double _now = 0;

  /// Moves the time on by the [seconds] since the last frame.
  void advance(double seconds) {
    _now += seconds;
    var due = false;
    _waiting.removeWhere((timer, at) {
      if (at > _now) return false;
      timer.cancel();
      return due = true;
    });
    if (due) _onDue();
  }

  /// The time at which something that has now failed [failures] times is to
  /// be tried again. The clock reports when that time has come.
  double retryAt(int failures) {
    final delay = retryDelay(failures);
    final at = _now + delay;
    if (_disposed) return at;
    late final Timer timer;
    timer = Timer(Duration(milliseconds: (delay * 1000).round()), () {
      _waiting.remove(timer);
      if (_now < at) _now = at;
      _onDue();
    });
    _waiting[timer] = at;
    return at;
  }

  /// Stops all timers.
  void dispose() {
    _disposed = true;
    for (final timer in _waiting.keys) {
      timer.cancel();
    }
    _waiting.clear();
  }
}

/// Something a renderer needs once before it can draw, such as the
/// description of its tile source: loaded, tried again with a growing delay
/// when that fails, and loaded anew when something else is wanted.
class RetryingLoad<T extends Object> {
  /// Creates a load that waits by [clock]. [onLoaded] gets what was loaded,
  /// [onFailed] the first error since the last success or [start]; [onSettled]
  /// is called after every attempt, whether it worked or not, to ask for a
  /// frame.
  RetryingLoad({
    required this.clock,
    required this.onLoaded,
    required this.onFailed,
    required this.onSettled,
  });

  /// The time of the retries.
  final RetryClock clock;

  /// See the constructor.
  final void Function(T value) onLoaded;

  /// See the constructor.
  final void Function(Object error) onFailed;

  /// See the constructor.
  final void Function() onSettled;

  Future<T> Function()? _load;

  // Which call of [start] an attempt belongs to: the answer to an older one
  // is dropped.
  int _run = 0;
  bool _running = false;
  double _retryAt = 0;

  /// What was loaded, or null.
  T? get value => _value;
  T? _value;

  /// How many attempts have failed since the last success or [start].
  int get failures => _failures;
  int _failures = 0;

  /// Whether [start] was called, and not [stop] since.
  bool get isStarted => _load != null;

  /// Whether an answer is on its way that is worth waiting for: false once
  /// it failed and waits to be tried again.
  bool get isLoading => _load != null && _value == null && _running;

  /// Forgets what was loaded and loads with [load] from now on. An attempt
  /// that is still under way for something else no longer counts.
  void start(Future<T> Function() load) {
    stop();
    _load = load;
    _attempt();
  }

  /// Forgets what was loaded and loads nothing more.
  void stop() {
    _run++;
    _load = null;
    _value = null;
    _running = false;
    _failures = 0;
    _retryAt = 0;
  }

  /// Tries again when the last attempt failed and its time has come. To be
  /// called every frame.
  void retry() {
    if (_load == null || _value != null || _running) return;
    if (clock.now >= _retryAt) _attempt();
  }

  Future<void> _attempt() async {
    final load = _load!;
    final run = _run;
    _running = true;
    try {
      final value = await load();
      if (run != _run) return;
      _running = false;
      _failures = 0;
      _value = value;
      onLoaded(value);
    } catch (error) {
      if (run != _run) return;
      _running = false;
      _failures++;
      _retryAt = clock.retryAt(_failures);
      if (_failures == 1) onFailed(error);
    }
    if (run == _run) onSettled();
  }
}
