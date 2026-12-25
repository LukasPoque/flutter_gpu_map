import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'splat_sorter.dart';

/// A sorter with isolates of its own.
SplatSorter createSplatSorter() => IsolateSplatSorter();

/// Sorts in [workers] isolates, which live for as long as there are splats.
class IsolateSplatSorter implements SplatSorter {
  /// Creates a sorter; it has no isolate until the first set comes.
  IsolateSplatSorter({int workers = 2})
    : _workers = [for (var i = 0; i < workers; i++) _Worker()];

  final List<_Worker> _workers;
  final _workerOf = <int, _Worker>{};
  int _next = 0;

  /// How many isolates there are.
  int get running => _workers.where((worker) => worker.isRunning).length;

  @override
  int add(Float32List positions) {
    final set = _next++;
    final least = _workers.reduce((a, b) => b.load < a.load ? b : a);
    _workerOf[set] = least..add(set, positions);
    return set;
  }

  @override
  void remove(int set) => _workerOf.remove(set)?.remove(set);

  @override
  Future<Float32List?> sort(int set, double x, double y, double z) async =>
      _workerOf[set]?.sort(set, x, y, z);
}

class _Worker {
  final _sizes = <int, int>{};
  final _waiting = <int, Completer<Float32List?>>{};
  int _asked = 0;

  /// The splats it has.
  int load = 0;

  Future<(SendPort, ReceivePort)>? _ports;

  bool get isRunning => _ports != null;

  void add(int set, Float32List positions) {
    _sizes[set] = positions.length;
    load += positions.length;
    // A copy, since the map keeps the places too, for taps.
    _send([
      set,
      TransferableTypedData.fromList([positions]),
    ]);
  }

  void remove(int set) {
    load -= _sizes.remove(set) ?? 0;
    if (_sizes.isNotEmpty) {
      _send([set]);
      return;
    }
    // Nothing left to sort: no isolate either.
    _ports?.then((ports) {
      ports.$1.send(null);
      ports.$2.close();
    });
    _ports = null;
    final waiting = _waiting.values.toList();
    _waiting.clear();
    for (final one in waiting) {
      one.complete(null);
    }
  }

  Future<Float32List?> sort(int set, double x, double y, double z) {
    final number = _asked++;
    final answer = _waiting[number] = Completer<Float32List?>();
    _send([set, number, x, y, z]);
    return answer.future;
  }

  void _send(List<Object> message) =>
      (_ports ??= _start()).then((ports) => ports.$1.send(message));

  Future<(SendPort, ReceivePort)> _start() async {
    final fromWorker = ReceivePort();
    final ready = Completer<SendPort>();
    fromWorker.listen((message) {
      switch (message) {
        case final SendPort port:
          ready.complete(port);
        case [final int number, final TransferableTypedData? order]:
          _waiting
              .remove(number)
              ?.complete(order?.materialize().asFloat32List());
      }
    });
    await Isolate.spawn(
      _work,
      fromWorker.sendPort,
      debugName: 'flutter_gpu_map splat sorter',
    );
    return (await ready.future, fromWorker);
  }
}

/// What the isolate does: `[set, positions]` brings a set, `[set]` takes it
/// away, `[set, number, x, y, z]` asks for its order, null is the end.
void _work(SendPort answers) {
  final requests = ReceivePort();
  final sets = <int, Float32List>{};
  answers.send(requests.sendPort);
  requests.listen((message) {
    switch (message) {
      case null:
        requests.close();
      case [final int set, final TransferableTypedData positions]:
        sets[set] = positions.materialize().asFloat32List();
      case [final int set]:
        sets.remove(set);
      case [
        final int set,
        final int number,
        final double x,
        final double y,
        final double z,
      ]:
        final positions = sets[set];
        answers.send([
          number,
          positions == null
              ? null
              : TransferableTypedData.fromList([
                  sortedSplats(positions, x, y, z),
                ]),
        ]);
    }
  });
}
