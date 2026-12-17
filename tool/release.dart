// Checks a release before it is published, and prints its notes.
//
//   dart tool/release.dart check v1.2.3   the tag fits pubspec.yaml and
//                                         CHANGELOG.md
//   dart tool/release.dart notes 1.2.3    the section of CHANGELOG.md, as
//                                         the text of the release on GitHub
//
// Run it in the root of the package.
import 'dart:io';

final _tag = RegExp(r'^v(\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?)$');

/// The version a release tag stands for (`v1.2.3` is `1.2.3`), or null when
/// [tag] is not a release tag.
String? versionOfTag(String tag) => _tag.firstMatch(tag)?.group(1);

/// The `version:` of a pubspec, or null when it has none.
String? pubspecVersion(String pubspec) => RegExp(
  r'''^version:\s*["']?([^\s"'#]+)''',
  multiLine: true,
).firstMatch(pubspec)?.group(1);

/// The text under the `## [heading]` of a changelog, up to the next heading
/// of that level, or null when there is no such heading.
String? changelogSection(String changelog, String heading) {
  final lines = changelog.split('\n');
  final start = lines.indexWhere((line) {
    if (!line.startsWith('## ')) return false;
    final title = line.substring(3).trim();
    // "## 1.2.3", "## [1.2.3]" and "## 1.2.3 - 2026-01-01" are all 1.2.3.
    final name = title.split(RegExp(r'\s')).first;
    return name == heading || name == '[$heading]';
  });
  if (start < 0) return null;
  var end = lines.indexWhere((line) => line.startsWith('## '), start + 1);
  if (end < 0) end = lines.length;
  return lines.sublist(start + 1, end).join('\n').trim();
}

/// What is wrong with releasing [tag], given the texts of `pubspec.yaml`
/// and `CHANGELOG.md`. Empty when the release is in order.
List<String> releaseProblems({
  required String tag,
  required String pubspec,
  required String changelog,
}) {
  final version = versionOfTag(tag);
  if (version == null) {
    return ['"$tag" is not a release tag. A release tag looks like v1.2.3.'];
  }
  final problems = <String>[];
  final declared = pubspecVersion(pubspec);
  if (declared != version) {
    problems.add(
      'The tag says $version, pubspec.yaml says ${declared ?? 'nothing'}.',
    );
  }
  final notes = changelogSection(changelog, version);
  if (notes == null) {
    problems.add('CHANGELOG.md has no section "## $version".');
  } else if (notes.isEmpty) {
    problems.add('The section "## $version" of CHANGELOG.md is empty.');
  }
  final unreleased = changelogSection(changelog, 'Unreleased');
  if (unreleased != null && unreleased.isNotEmpty) {
    problems.add(
      'CHANGELOG.md still has entries under "## Unreleased". Move them to '
      '"## $version".',
    );
  }
  return problems;
}

/// [notes] without the line breaks inside paragraphs and list entries.
///
/// The changelog is wrapped at a line length; a release on GitHub shows
/// every line break of its text. Headings, tables and fenced code stay as
/// they are.
String unwrapNotes(String notes) {
  final starts = RegExp(r'^\s*([*+-] |\d+[.)] |#|>|\|)');
  bool closes(String line) {
    final text = line.trimLeft();
    return text.isEmpty ||
        text.startsWith('#') ||
        text.startsWith('|') ||
        text.startsWith('```');
  }

  final out = <String>[];
  var inCode = false;
  for (final raw in notes.split('\n')) {
    final line = raw.trimRight();
    final fence = line.trimLeft().startsWith('```');
    if (fence || inCode) {
      out.add(line);
      if (fence) inCode = !inCode;
    } else if (line.isEmpty ||
        starts.hasMatch(line) ||
        out.isEmpty ||
        closes(out.last)) {
      out.add(line);
    } else {
      out[out.length - 1] = '${out.last} ${line.trimLeft()}';
    }
  }
  return out.join('\n');
}

Never _usage() {
  stderr.writeln('Usage: dart tool/release.dart check <tag> | notes <version>');
  exit(64);
}

void main(List<String> arguments) {
  if (arguments.length != 2) _usage();
  final changelog = File('CHANGELOG.md').readAsStringSync();
  switch (arguments[0]) {
    case 'check':
      final problems = releaseProblems(
        tag: arguments[1],
        pubspec: File('pubspec.yaml').readAsStringSync(),
        changelog: changelog,
      );
      if (problems.isEmpty) {
        stdout.writeln('${arguments[1]} is ready to be released.');
        return;
      }
      problems.forEach(stderr.writeln);
      exit(1);
    case 'notes':
      final notes = changelogSection(changelog, arguments[1]);
      if (notes == null || notes.isEmpty) {
        stderr.writeln('CHANGELOG.md has no notes for ${arguments[1]}.');
        exit(1);
      }
      stdout.writeln(unwrapNotes(notes));
    default:
      _usage();
  }
}
