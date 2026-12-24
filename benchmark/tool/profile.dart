import 'dart:convert';
import 'dart:io';

/// Runs one scene in a profile build, samples what the UI thread does and
/// prints the functions that take the most time.
///
///     dart tool/profile.dart map=gpu scene=markers n=10000 [at=setup] [exe=path]
///
/// `at=setup` looks at the first seconds instead of the moving camera,
/// `under=name` prints who calls the function with that name. For a scene of
/// 3D Tiles run `tool/world/server.dart` first and add `server=address` and
/// `wait=20000`: how many milliseconds after its start to look at the app.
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
  final setup = options['at'] == 'setup';
  final process = await Process.start(
    exe,
    [...args, 'seconds=${setup ? 4 : 8}'],
    environment: {
      'FLUTTER_ENGINE_SWITCHES': '4',
      'FLUTTER_ENGINE_SWITCH_1': 'disable-service-auth-codes',
      'FLUTTER_ENGINE_SWITCH_2': 'profile-startup',
      'FLUTTER_ENGINE_SWITCH_3': 'vm-service-port=0',
      'FLUTTER_ENGINE_SWITCH_4': 'enable-dart-profiling',
    },
  );
  final lines = process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .asBroadcastStream();
  process.stderr.drain<void>();
  final service = await lines
      .map((l) => RegExp(r'listening on (http://\S+)').firstMatch(l)?.group(1))
      .firstWhere((uri) => uri != null)
      .timeout(const Duration(seconds: 20));
  final socket = await WebSocket.connect(
    '${service!.replaceFirst('http', 'ws')}ws',
  );
  final answers = socket
      .map((text) => jsonDecode(text as String) as Map<String, Object?>)
      .asBroadcastStream();
  var asked = 0;
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> parameters = const {},
  ]) async {
    final id = '${asked++}';
    final answer = answers.firstWhere((a) => a['id'] == id);
    socket.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': parameters,
      }),
    );
    return switch (await answer) {
      {'result': final Map<String, Object?> result} => result,
      final other => throw StateError('$method: ${other['error']}'),
    };
  }

  // The camera starts to move after three seconds.
  await Future<void>.delayed(
    Duration(milliseconds: setup ? 2800 : int.parse(options['wait'] ?? '4000')),
  );
  final vm = await call('getVM');
  final isolate = (vm['isolates']! as List).cast<Map<String, Object?>>().first;
  final id = isolate['id']! as String;
  if (!setup) {
    await call('clearCpuSamples', {'isolateId': id});
    await Future<void>.delayed(const Duration(seconds: 5));
  }
  final profile = await call('getCpuSamples', {
    'isolateId': id,
    'timeOriginMicros': 0,
    'timeExtentMicros': 1 << 52,
  });
  process.kill();
  await socket.close();

  final functions = (profile['functions']! as List).cast<Map>();
  String nameOf(int index) {
    final function = functions[index]['function'] as Map;
    final owner = function['owner'];
    final of = owner is Map && owner['type'] == '@Class'
        ? '${owner['name']}.'
        : '';
    return '$of${function['name']}';
  }

  final samples = (profile['samples']! as List).cast<Map>();
  final self = <String, int>{}, total = <String, int>{};
  final callers = <String, int>{};
  for (final sample in samples) {
    final stack = [for (final f in sample['stack'] as List) nameOf(f as int)];
    if (stack.isEmpty) continue;
    self.update(stack.first, (n) => n + 1, ifAbsent: () => 1);
    for (final name in stack.toSet()) {
      total.update(name, (n) => n + 1, ifAbsent: () => 1);
    }
    if (options['under'] case final wanted?) {
      final at = stack.indexWhere((name) => name.contains(wanted));
      if (at >= 0) {
        final path = stack.skip(at).take(7).join(' < ');
        callers.update(path, (n) => n + 1, ifAbsent: () => 1);
      }
    }
  }
  if (options['waits'] == '1') {
    // Where the thread stood still, and what ran just before and after.
    samples.sort(
      (a, b) => (a['timestamp'] as int).compareTo(b['timestamp'] as int),
    );
    String path(Map sample) => [
      for (final f in (sample['stack'] as List))
        if (nameOf(f as int) case final n when !n.startsWith('[Native]')) n,
    ].take(9).join(' < ');
    bool waits(Map sample) => path(sample).startsWith('ZwWait');
    for (var i = 1; i < samples.length; i++) {
      if (!waits(samples[i]) || waits(samples[i - 1])) continue;
      var end = i;
      while (end + 1 < samples.length && waits(samples[end + 1])) {
        end++;
      }
      if (end - i < 10) continue;
      stdout.writeln(
        '\nwaits ${end - i + 1} samples\n  before ${path(samples[i - 1])}'
        '\n  while ${path(samples[i])}'
        '\n  after ${end + 1 < samples.length ? path(samples[end + 1]) : ''}',
      );
    }
  }
  final period = (profile['samplePeriod']! as int) / 1000;
  stdout.writeln('${samples.length} samples, one each $period ms');
  void table(String title, Map<String, int> counts, int rows) {
    final sorted = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    stdout.writeln('\n$title');
    for (final e in sorted.take(rows)) {
      final share = (100 * e.value / samples.length).toStringAsFixed(1);
      final ms = (e.value * period).round();
      stdout.writeln('${share.padLeft(6)} %  ${'$ms'.padLeft(6)} ms  ${e.key}');
    }
  }

  table('In the function itself', self, 25);
  table('With what it calls', total, int.parse(options['rows'] ?? '60'));
  if (callers.isNotEmpty) table('Callers', callers, 15);
}
