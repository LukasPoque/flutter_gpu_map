import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'fm_scene.dart';
import 'gpu_scene.dart';
import 'scene_data.dart';
import 'world_app.dart';

/// Runs one scene in one of the two map packages, moves the camera along a
/// fixed path and writes how long the frames took. See the README.
///
///     map_benchmark.exe map=gpu scene=markers n=10000 out=result.json
Future<void> main(List<String> args) async {
  final options = {
    for (final arg in args)
      if (arg.split('=') case [final key, final value]) key: value,
  };
  WidgetsFlutterBinding.ensureInitialized();
  // Scenes of 3D Tiles, which come from a server.
  if (options.containsKey('server')) {
    runApp(WorldBenchmark(options: options));
    return;
  }
  final data = await SceneData.make(
    scene: options['scene'] ?? 'tiles',
    count: int.parse(options['n'] ?? '1000'),
    // How far things lie apart: 1 fills the view, 10 leaves most outside.
    spread: double.parse(options['spread'] ?? '1'),
  );
  runApp(BenchmarkApp(options: options, data: data));
}

class BenchmarkApp extends StatefulWidget {
  const BenchmarkApp({super.key, required this.options, required this.data});

  final Map<String, String> options;
  final SceneData data;

  @override
  State<BenchmarkApp> createState() => _BenchmarkAppState();
}

class _BenchmarkAppState extends State<BenchmarkApp>
    with SingleTickerProviderStateMixin {
  static const _warmUp = Duration(seconds: 3);
  late final Duration _measured = Duration(
    seconds: int.parse(widget.options['seconds'] ?? '6'),
  );
  // Whether the camera moves while the frames are measured.
  late final bool _moves = widget.options['still'] != '1';

  final _start = Stopwatch()..start();
  final _pose = ValueNotifier(poseAt(0));
  final _tick = ValueNotifier(0);
  final _boundary = GlobalKey();
  final _setUp = <ui.FrameTiming>[];
  final _frames = <ui.FrameTiming>[];
  // When the frames that were measured began, in milliseconds, and how many
  // had shown an old picture until then.
  final _ticks = <double>[];
  final _repeated = <int>[];
  Duration? _from;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback((timings) {
      (_from == null ? _setUp : _frames).addAll(timings);
    });
    createTicker(_onTick).start();
  }

  void _onTick(Duration _) {
    final now = _start.elapsed;
    if (_done) return;
    // Things that move do so ten times a second.
    if (widget.data.scene == 'moving') {
      _tick.value = now.inMilliseconds ~/ 100;
    }
    if (now < _warmUp) return;
    final from = _from ??= now;
    _ticks.add(now.inMicroseconds / 1000);
    _repeated.add(repeatedFrames);
    if (now - from > _measured) {
      _done = true;
      _finish(now - from);
      return;
    }
    if (_moves) _pose.value = poseAt((now - from).inMicroseconds / 1e6);
  }

  Future<void> _finish(Duration took) async {
    // Timings of frames come in batches, up to a second late.
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    double ms(Duration d) => d.inMicroseconds / 1000;
    Map<String, double> stats(List<double> values) {
      values.sort();
      if (values.isEmpty) return const {};
      double at(double p) => values[((values.length - 1) * p).round()];
      return {
        'mean': values.reduce((a, b) => a + b) / values.length,
        'p50': at(0.5),
        'p90': at(0.9),
        'p99': at(0.99),
        'max': values.last,
      };
    }

    final counted = _frames
        .where((f) => f.timestampInMicroseconds(ui.FramePhase.buildStart) > 0)
        .toList();
    // The times between pictures that are new.
    final pictures = <double>[];
    var since = 0.0;
    for (var i = 1; i < _ticks.length; i++) {
      since += _ticks[i] - _ticks[i - 1];
      if (_repeated[i] != _repeated[i - 1]) continue;
      pictures.add(since);
      since = 0;
    }
    double rate(int count) =>
        count == 0 ? 0 : count * 1000 / (_ticks.last - _ticks.first);
    final result = {
      'map': widget.options['map'] ?? 'gpu',
      'scene': widget.data.scene,
      'n': widget.data.count,
      'spread': widget.data.spread,
      'fps': rate(pictures.length),
      'frames': rate(math.max(_ticks.length - 1, 0)),
      'interval': stats(pictures),
      'ui': stats([for (final f in counted) ms(f.buildDuration)]),
      'raster': stats([for (final f in counted) ms(f.rasterDuration)]),
      'setUpWorstUi': _setUp.isEmpty
          ? 0
          : _setUp.map((f) => ms(f.buildDuration)).reduce(math.max),
      'memoryMb': ProcessInfo.currentRss / (1 << 20),
    };
    final text = jsonEncode(result);
    if (widget.options['out'] case final path?) {
      File(path).writeAsStringSync('$text\n', mode: FileMode.append);
    } else {
      stdout.writeln(text);
    }
    if (widget.options['picture'] case final path?) {
      final boundary =
          _boundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File(path).writeAsBytesSync(Uint8List.sublistView(png!));
    }
    exit(0);
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: RepaintBoundary(
        key: _boundary,
        child: widget.options['map'] == 'fm'
            ? FlutterMapScene(data: widget.data, pose: _pose, tick: _tick)
            : GpuMapScene(
                data: widget.data,
                pose: _pose,
                tick: _tick,
                options: widget.options,
              ),
      ),
    );
  }
}
