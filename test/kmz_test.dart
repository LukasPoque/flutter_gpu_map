import 'dart:convert';
import 'dart:io' show ZLibEncoder;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/data/formats/inflate.dart';
import 'package:flutter_gpu_map/src/data/formats/zip.dart';
import 'package:flutter_test/flutter_test.dart';

/// [data] compressed with raw DEFLATE at [level] (0 stores it).
Uint8List deflate(List<int> data, {int level = 6}) =>
    Uint8List.fromList(ZLibEncoder(raw: true, level: level).convert(data));

/// A zip archive of [files], each stored or compressed. [claimedSize] is
/// the size its central directory gives every file, in place of the true
/// one.
Uint8List zip(
  Map<String, List<int>> files, {
  bool compress = true,
  int flags = 0,
  bool dataDescriptor = false,
  int? claimedSize,
}) {
  final out = BytesBuilder();
  final directory = BytesBuilder();
  void u16(BytesBuilder b, int v) => b.add([v & 0xFF, v >> 8 & 0xFF]);
  void u32(BytesBuilder b, int v) =>
      b.add([v & 0xFF, v >> 8 & 0xFF, v >> 16 & 0xFF, v >> 24 & 0xFF]);
  for (final MapEntry(key: name, value: data) in files.entries) {
    final stored = !compress || name.endsWith('/');
    final body = stored ? data : deflate(data);
    final nameBytes = utf8.encode(name);
    final offset = out.length;
    final flag = flags | (dataDescriptor ? 8 : 0) | 0x800;
    u32(out, 0x04034b50);
    u16(out, 20);
    u16(out, flag);
    u16(out, stored ? 0 : 8);
    u32(out, 0); // time and date
    u32(out, 0); // CRC, not checked
    u32(out, dataDescriptor ? 0 : body.length);
    u32(out, dataDescriptor ? 0 : data.length);
    u16(out, nameBytes.length);
    u16(out, 3);
    out.add(nameBytes);
    out.add([1, 2, 3]); // an extra field
    out.add(body);
    if (dataDescriptor) {
      u32(out, 0x08074b50);
      u32(out, 0);
      u32(out, body.length);
      u32(out, data.length);
    }
    u32(directory, 0x02014b50);
    u16(directory, 20);
    u16(directory, 20);
    u16(directory, flag);
    u16(directory, stored ? 0 : 8);
    u32(directory, 0);
    u32(directory, 0);
    u32(directory, body.length);
    u32(directory, claimedSize ?? data.length);
    u16(directory, nameBytes.length);
    u16(directory, 0);
    u16(directory, 0);
    u16(directory, 0);
    u16(directory, 0);
    u32(directory, 0);
    u32(directory, offset);
    directory.add(nameBytes);
  }
  final directoryOffset = out.length;
  final directoryBytes = directory.takeBytes();
  out.add(directoryBytes);
  u32(out, 0x06054b50);
  u16(out, 0);
  u16(out, 0);
  u16(out, files.length);
  u16(out, files.length);
  u32(out, directoryBytes.length);
  u32(out, directoryOffset);
  final comment = utf8.encode('made in a test');
  u16(out, comment.length);
  out.add(comment);
  return out.takeBytes();
}

const _kml =
    '<kml xmlns="http://www.opengis.net/kml/2.2"><Document>'
    '<Placemark><name>Gate</name>'
    '<Point><coordinates>13.3777,52.5163</coordinates></Point></Placemark>'
    '</Document></kml>';

void main() {
  group('inflate', () {
    final random = math.Random(7);
    final text = utf8.encode(
      List.generate(
        4000,
        (i) => 'line $i of a text that repeats ${i % 17} times. ',
      ).join(),
    );
    final noise = Uint8List.fromList(
      List.generate(100000, (_) => random.nextInt(256)),
    );
    final cases = {
      'nothing': <int>[],
      'one byte': [42],
      'a short text': utf8.encode('Hello, Hello, Hello!'),
      'a long text': text,
      'noise': noise,
      'runs': List.filled(70000, 7),
    };

    for (final MapEntry(key: what, value: data) in cases.entries) {
      test('reads $what at every level of compression', () {
        for (final level in [0, 1, 6, 9]) {
          expect(
            inflate(deflate(data, level: level)),
            data,
            reason: 'level $level',
          );
        }
      });
    }

    test('reads from the middle of a buffer', () {
      final packed = deflate(text);
      final buffer = Uint8List(packed.length + 20)
        ..setRange(10, 10 + packed.length, packed);
      expect(inflate(buffer, start: 10, end: 10 + packed.length), text);
    });

    test('refuses what is broken', () {
      final packed = deflate(text);
      for (final broken in [
        Uint8List.sublistView(packed, 0, packed.length ~/ 2),
        Uint8List.fromList([0x07]), // a block of the reserved type 3
        Uint8List.fromList([0x01, 0x05, 0x00, 0x00, 0x00]), // LEN != ~NLEN
        // A fixed block that copies from before the start: the length 3
        // (code 257) at the distance 1.
        Uint8List.fromList([0x03, 0x02]),
        Uint8List(0),
      ]) {
        expect(() => inflate(broken), throwsFormatException);
      }
    });

    test('broken bytes throw a FormatException or make something', () {
      final good = deflate(text);
      for (var round = 0; round < 2000; round++) {
        final bytes = Uint8List.fromList(good);
        for (var k = 0; k <= random.nextInt(4); k++) {
          bytes[random.nextInt(bytes.length)] = random.nextInt(256);
        }
        final end = random.nextBool()
            ? bytes.length
            : random.nextInt(bytes.length);
        try {
          inflate(bytes, end: end);
        } on FormatException {
          // What the decoder may throw.
        }
      }
    });
  });

  group('readZip', () {
    test('lists the files and reads them, stored and compressed', () {
      for (final compress in [true, false]) {
        for (final descriptor in [false, true]) {
          final archive = zip(
            {
              'doc.kml': utf8.encode(_kml),
              'files/': <int>[],
              'files/ä.png': [1, 2, 3, 4],
            },
            compress: compress,
            dataDescriptor: descriptor,
          );
          final entries = readZip(archive);
          expect(entries.map((e) => e.name), [
            'doc.kml',
            'files/',
            'files/ä.png',
          ]);
          expect(utf8.decode(entries.first.read()), _kml);
          expect(entries.last.read(), [1, 2, 3, 4]);
          expect(entries[1].isDirectory, isTrue);
        }
      }
    });

    test('does not trust the size the archive claims', () {
      final text = utf8.encode(_kml);
      for (final claimed in [0xFFFFFFF0, 3, 0]) {
        final entry = readZip(
          zip({'doc.kml': text}, claimedSize: claimed),
        ).single;
        final content = entry.read();
        expect(content, text);
        // DEFLATE makes at most 1032 bytes of one: room for more than
        // that is not taken, whatever the archive says.
        expect(content.buffer.lengthInBytes, lessThan(1 << 20));
      }
      // The size given, when it is true, is taken as it is.
      final exact = readZip(zip({'doc.kml': text})).single.read();
      expect(exact.buffer.lengthInBytes, text.length);
    });

    test('refuses what is not a zip archive, or one it cannot read', () {
      expect(() => readZip(Uint8List(10)), throwsFormatException);
      expect(() => readZip(utf8.encode(_kml)), throwsFormatException);
      final encrypted = readZip(zip({'doc.kml': utf8.encode(_kml)}, flags: 1));
      expect(() => encrypted.single.read(), throwsFormatException);
      final archive = zip({'doc.kml': utf8.encode(_kml)});
      expect(
        () => readZip(Uint8List.sublistView(archive, 0, archive.length - 30)),
        throwsFormatException,
      );
    });
  });

  group('MapFeature.fromKmz', () {
    test('reads doc.kml', () {
      final features = MapFeature.fromKmz(
        zip({
          'images/icon.png': [1, 2, 3],
          'other.kml': utf8.encode('<kml/>'),
          'doc.kml': utf8.encode(_kml),
        }),
      );
      expect(features.single.properties['name'], 'Gate');
    });

    test('or the first KML file there is', () {
      final features = MapFeature.fromKmz(
        zip({
          'images/icon.png': [1, 2, 3],
          'files/Tour.KML': utf8.encode(_kml),
          'later.kml': utf8.encode('<kml/>'),
        }),
      );
      expect(features.single.properties['name'], 'Gate');
    });

    test('refuses an archive without KML', () {
      expect(
        () => MapFeature.fromKmz(zip({'a.txt': utf8.encode('text')})),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('KML'),
          ),
        ),
      );
      expect(
        () => MapFeature.fromKmz(Uint8List.fromList(utf8.encode(_kml))),
        throwsFormatException,
      );
    });

    test('MapData.kmz', () {
      final data = MapData.kmz(
        zip({'doc.kml': utf8.encode(_kml)}),
        maxZoom: 12,
      );
      expect(data.features.single.type, GeometryType.point);
      expect(data.maxZoom, 12);
    });
  });
}
