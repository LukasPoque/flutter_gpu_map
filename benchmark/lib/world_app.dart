// The measurements look at what a renderer draws, which an app does not see.
// ignore_for_file: implementation_imports
// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/tiles3d/tiles3d_renderer.dart';
import 'package:flutter_gpu_map/src/tiles3d/timeline_renderer.dart';

/// What a layer of 3D Tiles is doing, frame by frame.
class LayerWatch {
  /// The tiles drawn in the last frame.
  int visible = 0;

  /// Whether something was still on its way in the last frame.
  bool isLoading = true;

  /// When the tiles that are drawn changed the last time.
  Duration changed = Duration.zero;

  /// How often the engine showed the last picture again, because the graphics
  /// card was not done with it.
  int held = 0;

  /// The tileset that was drawn in the last frame.
  String url = '';

  /// How many captures are loaded or loading, and the memory they take on the
  /// graphics card, by the count of the layer.
  int captures = 0;
  double megabytes = 0;
}

class _WatchedTiles extends Tiles3DLayer {
  const _WatchedTiles({
    required super.url,
    required this.watch,
    required this.clock,
    super.isGround,
    super.maxLoadedTiles,
  });

  /// Google's Photorealistic 3D Tiles, as Cesium ion hands them out.
  const _WatchedTiles.google({
    required super.accessToken,
    required this.watch,
    required this.clock,
  }) : super.ion(
         assetId: 2275207,
         isGround: true,
         maxLoadedTiles: 400,
         features: false,
       );

  final LayerWatch watch;
  final Stopwatch clock;

  @override
  MapLayerRenderer createRenderer() => _WatchedRenderer(this);
}

class _WatchedRenderer extends Tiles3DRenderer {
  _WatchedRenderer(super.layer);

  @override
  void frame(MapFrame frame) {
    super.frame(frame);
    final watched = layer as _WatchedTiles;
    // A tileset without a root draws nothing.
    final visible = node.children.where((child) => child.visible).length;
    if (visible != watched.watch.visible) {
      watched.watch.changed = watched.clock.elapsed;
    }
    watched.watch
      ..visible = visible
      ..held = host.scene.pacedFrameCount
      ..url = watched.url
      ..isLoading = isLoading;
  }
}

class _WatchedTimeline extends Tiles3DTimelineLayer {
  const _WatchedTimeline({
    required super.captures,
    required super.index,
    required this.watch,
    required this.clock,
    super.preload,
    super.maxBytes,
  });

  final LayerWatch watch;
  final Stopwatch clock;

  @override
  MapLayerRenderer createRenderer() => _WatchedTimelineRenderer(this);
}

class _WatchedTimelineRenderer extends Tiles3DTimelineRenderer {
  _WatchedTimelineRenderer(super.layer);

  @override
  void frame(MapFrame frame) {
    super.frame(frame);
    final watched = layer as _WatchedTimeline;
    final visible = debugVisibleTiles;
    if (visible != watched.watch.visible) {
      watched.watch.changed = watched.clock.elapsed;
    }
    final shown = debugShown;
    watched.watch
      ..visible = visible
      ..url = shown == null ? '' : layer.captures[shown].url
      ..isLoading = isLoading
      ..captures = debugKept.length
      ..megabytes = debugGpuBytes / 1e6;
  }
}

/// Measures 3D Tiles: a flight over a city that is loaded on the way, a
/// capture on top of the city, and a time slider through twelve captures.
/// See the README.
class WorldBenchmark extends StatefulWidget {
  const WorldBenchmark({super.key, required this.options});

  final Map<String, String> options;

  @override
  State<WorldBenchmark> createState() => _WorldBenchmarkState();
}

class _WorldBenchmarkState extends State<WorldBenchmark>
    with SingleTickerProviderStateMixin {
  late final String _server = widget.options['server']!;
  // `flight`, `on`, `time`, or `look` for a picture; and `mesh`, `points` or
  // `splats`.
  late final String _scene = widget.options['scene']!;
  late final String _kind = widget.options['kind'] ?? 'mesh';
  late final int _count = int.parse(widget.options['n'] ?? '1000000');

  // Captures other than the made-up ones, and where they are.
  late final List<String>? _captures = widget.options['captures']?.split(',');
  late final _middle = LatLng(_number('lat', 52.52), _number('lng', 13.40));
  late final int _months =
      _captures?.length ?? int.parse(widget.options['months'] ?? '12');
  late final _isGoogle = widget.options['base'] == 'google';

  // The slider as a Tiles3DTimelineLayer, or as one layer whose address
  // changes.
  late final _hasTimeline =
      _scene == 'time' && widget.options['timeline'] != '0';
  late final _timeline = [
    for (var i = 0; i < _months; i++) Tiles3DLayer(url: _siteUrl(i)),
  ];
  late final _preload = int.tryParse(widget.options['preload'] ?? '');
  late final _budget = int.tryParse(widget.options['budget'] ?? '');

  double _number(String name, double otherwise) =>
      double.parse(widget.options[name] ?? '$otherwise');

  // As an app would do it that goes back and forth in time.
  late final MapCache? _cache = widget.options['cache'] == '0'
      ? null
      : MapCache(store: MemoryCacheStore(maxBytes: 1 << 30));

  late final _controller = MapController(
    camera: _scene == 'flight' ? _flightAt(0) : _over(0),
  );
  final _boundary = GlobalKey();
  final _clock = Stopwatch()..start();
  final _city = LayerWatch(), _site = LayerWatch();
  int? _month;

  // When the frames came, in milliseconds, and the work each one took.
  final _ticks = <double>[];

  // How many of the frames so far showed the last picture again, at every
  // one of [_ticks].
  final _held = <int>[];
  final _timings = <ui.FrameTiming>[];
  final _waiting = <Completer<void>>[];

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    createTicker((_) {
      _ticks.add(_clock.elapsedMicroseconds / 1000);
      _held.add(_city.held);
      final waiting = _waiting.toList();
      _waiting.clear();
      for (final next in waiting) {
        next.complete();
      }
    }).start();
    unawaited(_run());
  }

  Future<void> _nextFrame() {
    final next = Completer<void>();
    _waiting.add(next);
    return next.future;
  }

  MapCamera _over(double degrees) => MapCamera(
    center: _middle,
    zoom: _number('zoom', 17.2),
    pitch: _number('pitch', 58),
    bearing: _number('bearing', 0) + degrees,
  );

  /// A flight of a kilometer and a half across the city, at 100 m a second.
  MapCamera _flightAt(double seconds) {
    const metersPerDegree = 111320;
    final north = -750 + 100 * seconds;
    final east = 260 * math.sin(seconds * 0.5);
    return MapCamera(
      center: LatLng(
        _middle.latitude + north / metersPerDegree,
        _middle.longitude +
            east / metersPerDegree / math.cos(_middle.latitude * math.pi / 180),
      ),
      zoom: 17,
      pitch: 62,
      bearing: 12 * math.sin(seconds * 0.4),
    );
  }

  String _siteUrl(int month) =>
      _captures?[month] ??
      '$_server/$_kind/${_kind == 'mesh' ? '$month' : '$month-$_count'}'
          '/tileset.json';

  /// Waits until nothing is on its way for a moment. Returns false after
  /// [limit].
  Future<bool> _settled(Duration limit) async {
    final start = _clock.elapsed;
    var calm = 0;
    while (calm < 6) {
      await _nextFrame();
      final busy =
          _city.isLoading ||
          (_month != null && (_site.isLoading || _site.visible == 0));
      calm = busy ? 0 : calm + 1;
      if (_clock.elapsed - start > limit) return false;
    }
    return true;
  }

  Future<Map<String, Object?>> _sent() async {
    final client = HttpClient();
    final request = await client.getUrl(Uri.parse('$_server/stats'));
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    client.close();
    return jsonDecode(text) as Map<String, Object?>;
  }

  /// Runs [body] and tells how the frames came meanwhile.
  Future<Map<String, Object?>> _measure(
    Future<Map<String, Object?>> Function() body,
  ) async {
    await _sent();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final from = _ticks.length;
    final fromTime = Timeline.now;
    final result = await body();
    final toTime = Timeline.now;
    final ticks = _ticks.sublist(from), held = _held.sublist(from);
    final sent = await _sent();
    // The timings of frames come in batches, up to a second late.
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final timings = _timings.where((t) {
      final at = t.timestampInMicroseconds(ui.FramePhase.buildStart);
      return at >= fromTime && at <= toTime;
    }).toList();
    final gaps = [
      for (var i = 1; i < ticks.length; i++) ticks[i] - ticks[i - 1],
    ];
    // The same between pictures that are new: while the graphics card is
    // busy, the engine shows the last picture again.
    final pictures = <double>[];
    var since = 0.0;
    for (var i = 1; i < ticks.length; i++) {
      since += gaps[i - 1];
      if (held[i] != held[i - 1]) continue;
      pictures.add(since);
      since = 0;
    }
    final time = ticks.isEmpty ? 0.0 : ticks.last - ticks.first;
    return {
      ...result,
      'seconds': time / 1000,
      'fps': time == 0 ? 0 : gaps.length * 1000 / time,
      'frame': _stats(gaps),
      'pictures': time == 0 ? 0 : pictures.length * 1000 / time,
      'picture': _stats(pictures),
      // The share of the time in pictures that came too late for 60 a second.
      'late':
          pictures.where((g) => g > 16.7).fold(0.0, (sum, g) => sum + g) /
          math.max(time, 1),
      'over33': pictures.where((g) => g > 33.4).length,
      'ui': _stats([
        for (final t in timings) t.buildDuration.inMicroseconds / 1000,
      ]),
      'raster': _stats([
        for (final t in timings) t.rasterDuration.inMicroseconds / 1000,
      ]),
      'requests': sent['requests'],
      'megabytes': (sent['bytes']! as int) / 1e6,
      'memoryMb': ProcessInfo.currentRss / (1 << 20),
    };
  }

  static Map<String, double> _stats(List<double> values) {
    if (values.isEmpty) return const {};
    final sorted = values.toList()..sort();
    double at(double p) => sorted[((sorted.length - 1) * p).round()];
    return {
      'p50': at(0.5),
      'p90': at(0.9),
      'p99': at(0.99),
      'max': sorted.last,
    };
  }

  Future<void> _run() async {
    final results = <String, Object?>{
      'scene': _scene,
      if (_scene != 'flight') 'kind': _kind,
      if (_scene != 'flight' && _kind != 'mesh') 'n': _count,
    };
    if (_scene != 'flight') {
      setState(() => _month = int.parse(widget.options['month'] ?? '0'));
    }
    // How long the first view takes.
    final settled = await _settled(const Duration(seconds: 60));
    results['firstView'] = settled ? _clock.elapsedMilliseconds : null;
    results['cityTiles'] = _city.visible;
    results['siteTiles'] = _site.visible;
    final sent = await _sent();
    results['firstRequests'] = sent['requests'];
    results['firstMegabytes'] = (sent['bytes']! as int) / 1e6;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    switch (_scene) {
      case 'flight':
        results['flight'] = await _measure(() => _moving(15, _flightAt));
        // The same way again, with all of it in the cache.
        _controller.jumpTo(_flightAt(0));
        await _settled(const Duration(seconds: 10));
        results['again'] = await _measure(() => _moving(15, _flightAt));
      case 'look':
        break;
      case 'on':
        results['turning'] = await _measure(
          () => _moving(8, (s) => _over(s * 20)),
        );
      case 'time':
        final full = <int, int>{_month!: _site.visible};
        if (_hasTimeline) results['preload'] = await _measure(_loadAhead);
        results['firstVisit'] = await _measure(() => _visit(full));
        results['secondVisit'] = await _measure(() => _visit(full));
        results['scrub'] = await _measure(() => _scrub(full));
    }
    final text = jsonEncode(results);
    if (widget.options['picture'] case final path?) await _picture(path);
    if (widget.options['out'] case final path?) {
      File(path).writeAsStringSync(text);
    } else {
      stdout.writeln(text);
    }
    // What the graphics card holds is read from outside while it is there.
    await Future<void>.delayed(
      Duration(milliseconds: int.parse(widget.options['linger'] ?? '0')),
    );
    exit(0);
  }

  Future<Map<String, Object?>> _moving(
    double seconds,
    MapCamera Function(double seconds) at,
  ) async {
    final start = _clock.elapsedMicroseconds;
    var least = 1 << 30;
    while (true) {
      final now = (_clock.elapsedMicroseconds - start) / 1e6;
      if (now > seconds) return {'leastTiles': least};
      _controller.jumpTo(at(now));
      await _nextFrame();
      least = math.min(least, _city.visible);
    }
  }

  /// Waits until the captures around the first one are loaded.
  Future<Map<String, Object?>> _loadAhead() async {
    final start = _clock.elapsed;
    var last = start, megabytes = _site.megabytes;
    while (_clock.elapsed - last < const Duration(milliseconds: 700)) {
      await _nextFrame();
      if (_site.megabytes != megabytes) last = _clock.elapsed;
      megabytes = _site.megabytes;
      if (_clock.elapsed - start > const Duration(seconds: 60)) break;
    }
    return {
      'loaded': (last - start).inMicroseconds / 1000,
      'captures': _site.captures,
      'graphicsMb': megabytes,
    };
  }

  /// Goes from month to month, each as soon as the one before is there, and
  /// tells how long the place was empty, how long it took until something of
  /// the next capture was drawn, and until all of it was, with the city around
  /// it pressed down.
  Future<Map<String, Object?>> _visit(Map<int, int> full) async {
    final empty = <double>[], first = <double>[], whole = <double>[];
    var missed = 0;
    for (var i = 1; i <= _months; i++) {
      final month = i % _months;
      final start = _clock.elapsed;
      setState(() => _month = month);
      Duration? shown;
      var last = start, before = start, calm = 0;
      var nothing = Duration.zero;
      while (calm < 6) {
        await _nextFrame();
        final now = _clock.elapsed;
        final isDrawn = _site.url == _siteUrl(month) && _site.visible > 0;
        if (isDrawn) shown ??= now;
        if (_site.visible == 0) nothing += now - before;
        before = now;
        if (_city.isLoading) last = now;
        if (_site.changed > last) last = _site.changed;
        calm = _site.isLoading || _city.isLoading || !isDrawn ? 0 : calm + 1;
        if (now - start > const Duration(seconds: 12)) break;
      }
      if (calm < 6) missed++;
      full[month] = math.max(full[month] ?? 0, _site.visible);
      double ms(Duration time) => (time - start).inMicroseconds / 1000;
      empty.add(nothing.inMicroseconds / 1000);
      first.add(ms(shown ?? _clock.elapsed));
      whole.add(ms(last));
    }
    return {
      'empty': _stats(empty),
      'first': _stats(first),
      'whole': _stats(whole),
      'missed': missed,
    };
  }

  /// Pulls the slider through a year in three seconds, twice, while the
  /// camera turns.
  Future<Map<String, Object?>> _scrub(Map<int, int> full) async {
    const step = 0.25;
    final start = _clock.elapsedMicroseconds;
    var before = 0.0, empty = 0.0, partial = 0.0, behind = 0.0;
    while (true) {
      final now = (_clock.elapsedMicroseconds - start) / 1e6;
      if (now > step * _months * 2) {
        return {
          'emptyShare': empty / now,
          'partialShare': partial / now,
          'behindShare': behind / now,
        };
      }
      final month = now ~/ step % _months;
      if (month != _month) setState(() => _month = month);
      _controller.jumpTo(_over(now * 5));
      await _nextFrame();
      final shown = _site.visible;
      final after = (_clock.elapsedMicroseconds - start) / 1e6;
      if (shown == 0) {
        empty += after - before;
      } else if (_site.url != _siteUrl(month)) {
        behind += after - before;
      } else if (shown < 0.9 * (full[month] ?? 0)) {
        partial += after - before;
      }
      before = after;
    }
  }

  Future<void> _picture(String path) async {
    final boundary =
        _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File(path).writeAsBytesSync(Uint8List.sublistView(png!));
  }

  @override
  Widget build(BuildContext context) {
    final month = _month;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: RepaintBoundary(
        key: _boundary,
        child: GpuMap(
          controller: _controller,
          cache: _cache,
          layers: [
            if (_isGoogle)
              _WatchedTiles.google(
                accessToken: Platform.environment['CESIUM_ION_TOKEN'] ?? '',
                watch: _city,
                clock: _clock,
              )
            else
              _WatchedTiles(
                url: '$_server/city/tileset.json',
                watch: _city,
                clock: _clock,
                isGround: true,
                maxLoadedTiles: 400,
              ),
            if (month != null && _hasTimeline)
              _WatchedTimeline(
                captures: _timeline,
                index: month,
                watch: _site,
                clock: _clock,
                preload: _preload,
                maxBytes: _budget,
              )
            else if (month != null)
              _WatchedTiles(url: _siteUrl(month), watch: _site, clock: _clock),
          ],
        ),
      ),
    );
  }
}
