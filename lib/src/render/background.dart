import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

/// Runs [work] with [message], for a [Background].
typedef BackgroundRunner =
    Future<R> Function<Q, R>(FutureOr<R> Function(Q message) work, Q message);

/// Runs heavy work off the UI thread, a few pieces at a time: more of them at
/// once than there are cores only slow each other and the UI down.
///
/// The work is a top-level or static function, since it runs in an isolate of
/// its own. On the web, which has none, it runs between two events.
class Background {
  /// Creates a queue that runs up to [atOnce] pieces of work at a time.
  Background({this.atOnce = 4, BackgroundRunner? runner})
    : _runner = runner ?? _isolate;

  /// A queue that runs its work where it is asked for, for tests: these do
  /// not wait for isolates.
  @visibleForTesting
  Background.inline({this.atOnce = 4}) : _runner = _inline;

  /// The queue that all layers share.
  static final Background shared = Background();

  /// How many pieces of work run at a time.
  final int atOnce;

  final BackgroundRunner _runner;
  final _first = Queue<Completer<void>>();
  final _waiting = Queue<Completer<void>>();
  int _running = 0;

  /// Whether a piece of work that is given now starts at once.
  bool get hasRoom => _running < atOnce;

  /// Runs [work] with [message]. With [first], it goes before the work that
  /// waits already.
  Future<R> run<Q, R>(
    FutureOr<R> Function(Q message) work,
    Q message, {
    bool first = false,
  }) async {
    if (hasRoom) {
      _running++;
    } else {
      final turn = Completer<void>();
      (first ? _first : _waiting).add(turn);
      // The piece that is done hands its place on.
      await turn.future;
    }
    try {
      return await _runner(work, message);
    } finally {
      if (_first.isNotEmpty) {
        _first.removeFirst().complete();
      } else if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else {
        _running--;
      }
    }
  }

  static Future<R> _isolate<Q, R>(
    FutureOr<R> Function(Q message) work,
    Q message,
  ) => compute(work, message, debugLabel: 'flutter_gpu_map');

  static Future<R> _inline<Q, R>(
    FutureOr<R> Function(Q message) work,
    Q message,
  ) async => await work(message);
}
