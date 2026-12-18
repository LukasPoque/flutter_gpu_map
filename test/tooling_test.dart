import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/coverage.dart';
import '../tool/release.dart';

void main() {
  group('coverage report', () {
    const lcov = '''
SF:lib/a.dart
DA:1,1
DA:2,0
LF:10
LH:9
end_of_record
SF:lib/b.dart
LF:30
LH:0
end_of_record
SF:lib/c.dart
LF:0
LH:0
end_of_record
''';

    test('reads the lines of every file', () {
      final files = readLcov(lcov);
      expect(files.keys, ['lib/a.dart', 'lib/b.dart', 'lib/c.dart']);
      expect(files['lib/a.dart'], (found: 10, hit: 9));
      expect(files['lib/b.dart'], (found: 30, hit: 0));
    });

    test('adds up a file that is reported twice', () {
      final files = readLcov(
        'SF:lib/a.dart\nLF:4\nLH:1\nend_of_record\n'
        'SF:lib/a.dart\r\nLF:6\r\nLH:2\r\nend_of_record\r\n',
      );
      expect(files['lib/a.dart'], (found: 10, hit: 3));
    });

    test('the total counts lines, not files', () {
      expect(totalPercent(readLcov(lcov)), closeTo(22.5, 1e-9));
    });

    test('nothing to cover is fully covered', () {
      expect(totalPercent(readLcov('')), 100);
      expect(describe(readLcov('')), contains('100.0 %'));
    });

    test('lists the files with the most lines not run first', () {
      final text = describe(readLcov(lcov));
      expect(text, contains('22.5 % (9 of 40 lines in 3 files)'));
      expect(text.indexOf('lib/b.dart'), lessThan(text.indexOf('lib/a.dart')));
      // A file that is covered completely is not listed.
      expect(text, isNot(contains('lib/c.dart')));
    });

    test('writes a table for the summary of a workflow', () {
      final text = describe(readLcov(lcov), markdown: true, worst: 1);
      expect(text, startsWith('### Test coverage: 22.5 %'));
      expect(text, contains('| `lib/b.dart` | 0.0 % | 30 |'));
      expect(text, isNot(contains('lib/a.dart')));
    });
  });

  group('coverage badge', () {
    test('is an endpoint that shields.io can read', () {
      expect(jsonDecode(badgeJson(70.64)), {
        'schemaVersion': 1,
        'label': 'coverage',
        'message': '70.6%',
        'color': 'yellowgreen',
      });
    });

    test('is greener the more lines the tests run', () {
      String color(double percent) =>
          (jsonDecode(badgeJson(percent)) as Map)['color'] as String;
      expect(color(100), 'brightgreen');
      expect(color(90), 'brightgreen');
      expect(color(89.9), 'green');
      expect(color(80), 'green');
      expect(color(70), 'yellowgreen');
      expect(color(60), 'yellow');
      expect(color(50), 'orange');
      expect(color(49.9), 'red');
      expect(color(0), 'red');
    });
  });

  group('release check', () {
    const pubspec = 'name: some_package\nversion: 1.2.3\n';
    const changelog = '''
## Unreleased

## 1.2.3

* A new thing.
* **Breaking:** an old thing is gone.

## 1.2.2

* A fix.
''';

    test('reads the version of a tag', () {
      expect(versionOfTag('v1.2.3'), '1.2.3');
      expect(versionOfTag('v2.0.0-beta.1'), '2.0.0-beta.1');
      expect(versionOfTag('1.2.3'), isNull);
      expect(versionOfTag('v1.2'), isNull);
      expect(versionOfTag('release-1.2.3'), isNull);
    });

    test('reads the version of a pubspec', () {
      expect(pubspecVersion(pubspec), '1.2.3');
      expect(pubspecVersion('version: "0.1.0+4" # first\n'), '0.1.0+4');
      expect(pubspecVersion('name: x\n  version: 9.9.9\n'), isNull);
      expect(pubspecVersion('name: x\n'), isNull);
    });

    test('cuts the section of a version out of the changelog', () {
      expect(
        changelogSection(changelog, '1.2.3'),
        '* A new thing.\n* **Breaking:** an old thing is gone.',
      );
      expect(changelogSection(changelog, '1.2.2'), '* A fix.');
      expect(changelogSection(changelog, 'Unreleased'), '');
      expect(changelogSection(changelog, '1.2'), isNull);
      expect(changelogSection(changelog, '9.9.9'), isNull);
    });

    test('knows headings with brackets and dates', () {
      const dated = '## [1.2.3] - 2026-01-01\n\n* Text.\n### Sub\n* More.\n';
      expect(changelogSection(dated, '1.2.3'), '* Text.\n### Sub\n* More.');
    });

    test('a release in order has no problems', () {
      expect(
        releaseProblems(tag: 'v1.2.3', pubspec: pubspec, changelog: changelog),
        isEmpty,
      );
    });

    test('a tag that is not a release tag is refused', () {
      expect(
        releaseProblems(tag: '1.2.3', pubspec: pubspec, changelog: changelog),
        [contains('not a release tag')],
      );
    });

    test('the tag has to be the version of the pubspec', () {
      expect(
        releaseProblems(tag: 'v1.2.2', pubspec: pubspec, changelog: changelog),
        [contains('pubspec.yaml says 1.2.3')],
      );
    });

    test('the changelog needs notes for the version', () {
      expect(
        releaseProblems(
          tag: 'v1.2.3',
          pubspec: pubspec,
          changelog: '## 1.2.2\n\n* A fix.\n',
        ),
        [contains('no section "## 1.2.3"')],
      );
      expect(
        releaseProblems(
          tag: 'v1.2.3',
          pubspec: pubspec,
          changelog: '## 1.2.3\n\n## 1.2.2\n\n* A fix.\n',
        ),
        [contains('is empty')],
      );
    });

    test('entries that are still unreleased are a problem', () {
      expect(
        releaseProblems(
          tag: 'v1.2.3',
          pubspec: pubspec,
          changelog: '## Unreleased\n\n* Forgotten.\n\n$changelog',
        ),
        [contains('still has entries under "## Unreleased"')],
      );
    });
  });

  group('release notes for GitHub', () {
    test('lines of one paragraph and of one entry are joined', () {
      expect(
        unwrapNotes('''
First version: a map
widget in pure Dart.

* An entry that is
  wrapped twice
  here.
* A short one.
1. A numbered
   entry.'''),
        '''
First version: a map widget in pure Dart.

* An entry that is wrapped twice here.
* A short one.
1. A numbered entry.''',
      );
    });

    test('headings, tables and code keep their lines', () {
      const notes = '''
### The map

Text after a heading
goes on.

| a | b |
| - | - |
| 1 | 2 |

```dart
final a = 1;
final b = 2;
```
After the code.''';
      expect(unwrapNotes(notes), '''
### The map

Text after a heading goes on.

| a | b |
| - | - |
| 1 | 2 |

```dart
final a = 1;
final b = 2;
```
After the code.''');
    });

    test('the notes of this package have no wrapped line left', () {
      final notes = unwrapNotes(
        changelogSection(File('CHANGELOG.md').readAsStringSync(), '0.1.0')!,
      );
      for (final line in notes.split('\n')) {
        // A continuation line of an entry would start with two spaces.
        expect(line.startsWith('  '), isFalse, reason: line);
      }
      expect(notes, contains('### The map'));
    }, skip: !File('CHANGELOG.md').existsSync());
  });

  group('files of the package', () {
    // The rules of an ignore file: its lines without comments.
    List<String> rules(String path) => [
      for (final line in File(path).readAsLinesSync())
        if (line.trim().isNotEmpty && !line.startsWith('#')) line.trim(),
    ];

    test(
      '.pubignore repeats every rule of .gitignore',
      () {
        // pub reads .pubignore instead of the .gitignore beside it. A rule
        // that is missing there puts ignored files (build output, a file
        // with keys) into the package that is published.
        expect(rules('.pubignore'), containsAll(rules('.gitignore')));
      },
      // The published package holds neither file.
      skip:
          !File('.pubignore').existsSync() || !File('.gitignore').existsSync(),
    );
  });
}
