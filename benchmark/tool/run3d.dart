import 'dart:convert';
import 'dart:io';

import 'world/server.dart';

/// Measures 3D Tiles and prints a table. See the README of the benchmark.
///
///     dart tool/run3d.dart [scenes=flight,on:mesh,time:splats:1000000,...]
///         [card=fast] [mbit=50] [latency=40] [exe=path] [save=results.json]
///         [timeline=0] [preload=3] [budget=500000000]
///
/// Scenes of captures of your own: `files=folder` with a folder for each kind,
/// `folder/name-points/2024-05-01/tileset.json` and so on, and
/// `folder/name.json` with their `lat` and `lng`. Their kind is `name-points`,
/// so `time:name-points`. `base=google` puts them on Google's Photorealistic
/// 3D Tiles, for which the environment has to hold `CESIUM_ION_TOKEN`.
///
/// The files of the made-up world are kept in `build/world`. A scene that
/// needs files that are not there yet runs once more: only then the time of
/// the answers is that of the line.
const _scenes =
    'flight,on:mesh,on:points:1000000,on:splats:1000000,'
    'time:mesh,time:points:1000000,time:splats:1000000';

Future<void> main(List<String> args) async {
  final options = {
    for (final arg in args)
      if (arg.indexOf('=') case final at when at > 0)
        arg.substring(0, at): arg.substring(at + 1),
  };
  // Windows starts a program by a relative path only with backslashes.
  final exe = File(
    options['exe'] ?? 'build/windows/x64/runner/Profile/map_benchmark.exe',
  ).absolute.path;
  final folder = Directory.systemTemp.createTempSync('map_benchmark');
  final results = <Map<String, Object?>>[];
  if (await _isOnBattery()) {
    stdout.writeln(
      'On battery: Windows and the driver of the graphics card hold the '
      'frames back. These numbers do not count.',
    );
  }
  final store = Directory('build/world');
  if (store.existsSync() && !_isCurrent(store)) {
    store.deleteSync(recursive: true);
  }
  store.createSync(recursive: true);
  if (options['pictures'] case final path?) {
    Directory(path).createSync(recursive: true);
  }
  File('${store.path}/made_by.txt').writeAsStringSync(_makers());
  for (final scene in (options['scenes'] ?? _scenes).split(',')) {
    for (var run = 1; run <= 4; run++) {
      final (result, made) = await _measure(
        scene,
        options,
        exe,
        folder,
        store,
        options['files'] == null ? null : Directory(options['files']!),
      );
      if (made > 5 && run < 4) {
        stdout.writeln('$scene: $made files made, once more');
        continue;
      }
      if (result == null) break;
      results.add({'name': scene, ...result, 'made': made});
      _show(scene, result);
      break;
    }
  }
  if (options['save'] case final path?) {
    File(path)
        .writeAsStringSync(const JsonEncoder.withIndent(' ').convert(results));
  }
  folder.deleteSync(recursive: true);
}

/// Whether the files in [store] were made by the program as it is now.
bool _isCurrent(Directory store) {
  final mark = File('${store.path}/made_by.txt');
  return mark.existsSync() && mark.readAsStringSync() == _makers();
}

String _makers() => [
  for (final name in ['surface', 'tile_files', 'server'])
    File('tool/world/$name.dart').readAsStringSync(),
].join();

/// Runs [scene] once, with a server of its own, so that the traffic is that
/// of the scene alone. Returns what the app measured and how many files the
/// server had to make.
Future<(Map<String, Object?>?, int)> _measure(
  String scene,
  Map<String, String> options,
  String exe,
  Directory results,
  Directory store,
  Directory? folder,
) async {
  final server = WorldServer(
    latency: Duration(milliseconds: int.parse(options['latency'] ?? '40')),
    megabits: double.parse(options['mbit'] ?? '50'),
    store: store,
    folder: folder,
  );
  await server.start();
  final [name, ...rest] = scene.split(':');
  final out = File('${results.path}/${scene.replaceAll(':', '-')}.json');
  if (out.existsSync()) out.deleteSync();
  final captures = rest.isEmpty ? null : _capturesOf(folder, rest.first);
  final process = await Process.start(exe, [
    'server=http://127.0.0.1:${server.port}',
    'scene=$name',
    if (rest.isNotEmpty) 'kind=${rest.first}',
    if (rest.length > 1) 'n=${rest[1]}',
    'out=${out.path}',
    'linger=8000',
    if (captures != null) ...[
      'captures=${captures.map((path) => 'http://127.0.0.1:${server.port}/files/$path/tileset.json').join(',')}',
      ..._placeOf(folder!, rest.first),
    ],
    if (options['pictures'] case final path?)
      'picture=${Directory(path).absolute.path}\\'
          '${scene.replaceAll(':', '-')}.png',
    for (final key in [
      'card', 'cache', 'months', 'month', 'base', //
      'zoom', 'pitch', 'bearing', 'timeline', 'preload', 'budget',
    ])
      if (options[key] case final value?) '$key=$value',
  ]);
  _showTrouble(process.stdout);
  _showTrouble(process.stderr);
  var isRunning = true;
  process.exitCode.then((_) => isRunning = false).ignore();
  final time = Stopwatch()..start();
  while (isRunning && !out.existsSync()) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (time.elapsed > const Duration(minutes: 6)) break;
  }
  if (!out.existsSync()) {
    process.kill();
    stdout.writeln('$scene did not finish');
    await server.stop();
    return (null, server.made);
  }
  final gpu = await _graphicsMemory(process.pid);
  process.kill();
  await process.exitCode;
  await server.stop();
  final result = {
    ...jsonDecode(out.readAsStringSync()) as Map<String, Object?>,
    'gpuMb': gpu,
  };
  return (result, server.made);
}

/// Prints what the map or the engine says went wrong: a thing that is not drawn
/// is fast.
void _showTrouble(Stream<List<int>> output) {
  final seen = <String>{};
  output
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .where((line) => line.startsWith(RegExp('flutter_(scene|gpu_map):')))
      .where(seen.add)
      .listen(stdout.writeln);
}

/// The captures of [kind] in [folder], a folder with a tileset for each date,
/// oldest first; null when there is no such folder.
List<String>? _capturesOf(Directory? folder, String kind) {
  final dates = Directory('${folder?.path}/$kind');
  if (folder == null || !dates.existsSync()) return null;
  return [
    for (final date in dates.listSync())
      if (File('${date.path}/tileset.json').existsSync())
        '$kind/${date.uri.pathSegments.lastWhere((name) => name.isNotEmpty)}',
  ]..sort();
}

/// Where the captures are: `<name>.json` for the kinds `<name>-<kind>`.
List<String> _placeOf(Directory folder, String kind) {
  final file = File('${folder.path}/${kind.split('-').first}.json');
  final place = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  return ['lat=${place['lat']}', 'lng=${place['lng']}'];
}

Future<bool> _isOnBattery() async {
  // 1 is a battery that is being emptied; no battery gives no answer.
  final asked = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    '(Get-CimInstance Win32_Battery).BatteryStatus',
  ]);
  return '${asked.stdout}'.trim() == '1';
}

/// The memory of the graphics card that the program [pid] holds, in MB.
Future<double?> _graphicsMemory(int pid) async {
  final asked = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    "((Get-Counter '\\GPU Process Memory(pid_${pid}_*)\\Total Committed')"
        '.CounterSamples | Measure-Object CookedValue -Sum).Sum',
  ]);
  final bytes = double.tryParse('${asked.stdout}'.trim());
  return bytes == null ? null : bytes / (1 << 20);
}

void _show(String scene, Map<String, Object?> result) {
  String number(Object? value, [int digits = 0]) =>
      value is num ? value.toStringAsFixed(digits) : '-';
  String percent(Object? value) =>
      value is num ? '${(value * 100).toStringAsFixed(1)} %' : '-';
  stdout.writeln(
    '\n$scene: first view ${number(result['firstView'])} ms, '
    '${result['firstRequests']} files, '
    '${number(result['firstMegabytes'])} MB, '
    '${result['cityTiles']} tiles of the city and ${result['siteTiles']} of '
    'the site, ${number(result['gpuMb'])} MB on the graphics card',
  );
  for (final MapEntry(key: phase, value: values) in result.entries) {
    if (values is! Map || !values.containsKey('frame')) continue;
    final picture = values['picture'] as Map, ui = values['ui'] as Map;
    final raster = values['raster'] as Map;
    stdout.writeln(
      '  ${phase.padRight(12)} ${number(values['pictures'])} pictures a '
      'second (${number(values['fps'])} frames), '
      'p50 ${number(picture['p50'], 1)} p99 ${number(picture['p99'], 1)} '
      'max ${number(picture['max'])} ms, late ${percent(values['late'])}, '
      '${values['over33']} over 33 ms, UI p99 ${number(ui['p99'], 1)}, '
      'raster p99 ${number(raster['p99'], 1)}, ${values['requests']} files, '
      '${number(values['megabytes'])} MB, process '
      '${number(values['memoryMb'])} MB',
    );
    if (values['loaded'] case final loaded?) {
      stdout.writeln(
        '  ${''.padRight(12)} ${values['captures']} captures loaded after '
        '${number(loaded)} ms, ${number(values['graphicsMb'])} MB',
      );
    }
    if (values['empty'] case final Map empty) {
      final first = values['first'] as Map, whole = values['whole'] as Map;
      stdout.writeln(
        '  ${''.padRight(12)} empty for p50 ${number(empty['p50'])} max '
        '${number(empty['max'])} ms, something of it after p50 '
        '${number(first['p50'])} max ${number(first['max'])} ms, all after '
        'p50 ${number(whole['p50'])} max ${number(whole['max'])} ms, '
        '${values['missed']} not in time',
      );
    }
    if (values['emptyShare'] case final share?) {
      stdout.writeln(
        '  ${''.padRight(12)} empty ${percent(share)}, part of it missing '
        '${percent(values['partialShare'])}, an earlier month shown '
        '${percent(values['behindShare'])} of the time',
      );
    }
  }
}
