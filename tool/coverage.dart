// Reports how much of the package the tests run, from the lcov file that
// `flutter test --coverage` writes.
//
//   dart tool/coverage.dart [--min <percent>] [--markdown] [--badge <file>]
//       [coverage/lcov.info]
//
// Exits with 1 when the total is below --min. --badge writes the total as
// a file that the coverage badge of the README is drawn from.
import 'dart:convert';
import 'dart:io';

/// How many lines of a source file can run, and how many the tests ran.
typedef FileCoverage = ({int found, int hit});

/// Reads an lcov report: the lines of each source file.
Map<String, FileCoverage> readLcov(String lcov) {
  final files = <String, FileCoverage>{};
  String? file;
  var found = 0, hit = 0;
  for (final raw in lcov.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('SF:')) {
      file = line.substring(3);
      found = hit = 0;
    } else if (line.startsWith('LF:')) {
      found = int.tryParse(line.substring(3)) ?? 0;
    } else if (line.startsWith('LH:')) {
      hit = int.tryParse(line.substring(3)) ?? 0;
    } else if (line == 'end_of_record' && file != null) {
      final before = files[file];
      files[file] = (
        found: found + (before?.found ?? 0),
        hit: hit + (before?.hit ?? 0),
      );
      file = null;
    }
  }
  return files;
}

/// The share of all lines that ran, in percent; 100 when there are none.
double totalPercent(Map<String, FileCoverage> files) {
  var found = 0, hit = 0;
  for (final file in files.values) {
    found += file.found;
    hit += file.hit;
  }
  return found == 0 ? 100 : 100 * hit / found;
}

/// The coverage badge of the README, as shields.io reads it from an
/// address (its "endpoint" badge): the total in [percent], greener the more
/// lines the tests run.
String badgeJson(double percent) => jsonEncode({
  'schemaVersion': 1,
  'label': 'coverage',
  'message': '${percent.toStringAsFixed(1)}%',
  'color': percent >= 90
      ? 'brightgreen'
      : percent >= 80
      ? 'green'
      : percent >= 70
      ? 'yellowgreen'
      : percent >= 60
      ? 'yellow'
      : percent >= 50
      ? 'orange'
      : 'red',
});

String _percent(FileCoverage file) => file.found == 0
    ? '-'
    : '${(100 * file.hit / file.found).toStringAsFixed(1)} %';

/// The report as text: the total, and the [worst] files with the most
/// lines that did not run.
String describe(
  Map<String, FileCoverage> files, {
  bool markdown = false,
  int worst = 15,
}) {
  var found = 0, hit = 0;
  for (final file in files.values) {
    found += file.found;
    hit += file.hit;
  }
  final total =
      '${totalPercent(files).toStringAsFixed(1)} % '
      '($hit of $found lines in ${files.length} files)';
  final missed = files.entries.toList()
    ..sort((a, b) {
      final byMissed = (b.value.found - b.value.hit).compareTo(
        a.value.found - a.value.hit,
      );
      return byMissed != 0 ? byMissed : a.key.compareTo(b.key);
    });
  final rows = [
    for (final entry in missed.take(worst))
      if (entry.value.found > entry.value.hit) entry,
  ];
  final out = StringBuffer();
  if (markdown) {
    out.writeln('### Test coverage: $total');
    if (rows.isNotEmpty) {
      out
        ..writeln()
        ..writeln('| File | Covered | Lines not run |')
        ..writeln('| --- | ---: | ---: |');
      for (final row in rows) {
        out.writeln(
          '| `${row.key}` | ${_percent(row.value)} '
          '| ${row.value.found - row.value.hit} |',
        );
      }
    }
  } else {
    out.writeln('Test coverage: $total');
    for (final row in rows) {
      out.writeln(
        '${_percent(row.value).padLeft(8)} '
        '${'${row.value.found - row.value.hit}'.padLeft(5)} not run  '
        '${row.key}',
      );
    }
  }
  return out.toString();
}

void main(List<String> arguments) {
  double? min;
  String? badge;
  var markdown = false;
  var path = 'coverage/lcov.info';
  for (var i = 0; i < arguments.length; i++) {
    switch (arguments[i]) {
      case '--min':
        min = i + 1 < arguments.length ? double.tryParse(arguments[++i]) : null;
        if (min == null) {
          stderr.writeln('--min needs a number.');
          exit(64);
        }
      case '--markdown':
        markdown = true;
      case '--badge':
        badge = i + 1 < arguments.length ? arguments[++i] : null;
        if (badge == null) {
          stderr.writeln('--badge needs the name of a file.');
          exit(64);
        }
      default:
        path = arguments[i];
    }
  }
  final file = File(path);
  if (!file.existsSync()) {
    stderr.writeln('No $path. Run "flutter test --coverage" first.');
    exit(66);
  }
  final files = readLcov(file.readAsStringSync());
  stdout.write(describe(files, markdown: markdown));
  final total = totalPercent(files);
  if (badge != null) File(badge).writeAsStringSync('${badgeJson(total)}\n');
  if (min != null && total < min) {
    stderr.writeln(
      'Coverage ${total.toStringAsFixed(1)} % is below the minimum of '
      '${min.toStringAsFixed(1)} %.',
    );
    exit(1);
  }
}
