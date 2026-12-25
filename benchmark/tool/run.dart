import 'dart:convert';
import 'dart:io';

/// Runs the scenes one after the other, each in a process of its own, and
/// prints a table. See the README of the benchmark.
///
///     dart tool/run.dart [exe=path] [maps=gpu,fm] [scenes=markers:1000,...]
const _scenes =
    'tiles:0,markers:1000,markers:10000,markers:50000,'
    'circles:1000,circles:10000,circles:50000,moving:1000,moving:10000,'
    'lines:100,lines:1000,track:10000,track:100000,'
    'polygons:1000,polygons:10000';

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
  final maps = (options['maps'] ?? 'gpu,fm').split(',');
  final folder = Directory.systemTemp.createTempSync('map_benchmark');
  stdout.writeln(
    '| scene | n | map | fps | frames | UI p50 | UI p99 | raster p50 | raster p99 '
    '| frame p99 | worst UI at start | MB |\n'
    '|---|---|---|---|---|---|---|---|---|---|---|---|',
  );
  for (final scene in (options['scenes'] ?? _scenes).split(',')) {
    final [name, count, ...rest] = scene.split(':');
    for (final map in maps) {
      final out = File(
        '${folder.path}/${scene.replaceAll(':', '-')}-$map.json',
      );
      final process = await Process.start(exe, [
        'map=$map',
        'scene=$name',
        'n=$count',
        if (rest.isNotEmpty) 'spread=${rest.first}',
        'seconds=${options['seconds'] ?? 4}',
        'out=${out.path}',
        if (options['cluster'] case final value?) 'cluster=$value',
        if (options['card'] case final value?) 'card=$value',
      ]);
      process
        ..stdout.drain<void>()
        ..stderr.drain<void>();
      // A scene that is far beyond the limit never finishes its warm-up.
      var late = false;
      await process.exitCode.timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          late = true;
          process.kill();
          return process.exitCode;
        },
      );
      if (late || !out.existsSync()) {
        stdout.writeln('| $name | $count | $map | did not finish ||||||||');
        continue;
      }
      final r = jsonDecode(out.readAsStringSync()) as Map<String, Object?>;
      String of(String key, String p) =>
          ((r[key]! as Map)[p] as num?)?.toStringAsFixed(1) ?? '-';
      String number(String key) => (r[key]! as num).toStringAsFixed(0);
      stdout.writeln(
        '| $name${rest.isEmpty ? '' : ' x${rest.first}'} | $count | $map '
        '| ${number('fps')} | ${number('frames')} | ${of('ui', 'p50')} | ${of('ui', 'p99')} '
        '| ${of('raster', 'p50')} | ${of('raster', 'p99')} '
        '| ${of('interval', 'p99')} | ${number('setUpWorstUi')} '
        '| ${number('memoryMb')} |',
      );
    }
  }
  folder.deleteSync(recursive: true);
}
