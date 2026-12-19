import 'dart:convert';

import 'package:flutter_gpu_map/src/data/formats/code_pages.dart';
import 'package:flutter_gpu_map/src/data/formats/xml.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseXml', () {
    test('reads elements, attributes and text', () {
      final root = parseXml('''
<root a="1" b='two' empty="">
  <child id="x">Hello <b>bold</b> world</child>
  <leaf/>
  <leaf name = "second" />
</root>''');
      expect(root.name, 'root');
      expect(root.attributes, {'a': '1', 'b': 'two', 'empty': ''});
      expect(root.elements.map((e) => e.name), ['child', 'leaf', 'leaf']);
      final child = root.element('child')!;
      expect(child.attribute('id'), 'x');
      expect(child.text, 'Hello bold world');
      expect(child.element('b')!.text, 'bold');
      expect(root.elementsNamed('leaf').last.attribute('name'), 'second');
      expect(root.element('leaf')!.children, isEmpty);
      expect(root.element('missing'), isNull);
      expect(root.attribute('missing'), isNull);
    });

    test('decodes character and entity references', () {
      final root = parseXml(
        '<t q="a &quot;b&quot; &amp; &#65;&#x42;">'
        '&lt;tag&gt; &amp; &apos;x&apos; &#233;&#xE9; &#x1F600; '
        '&nbsp; AT&T &#0; &;</t>',
      );
      expect(root.attribute('q'), 'a "b" & AB');
      expect(root.text, "<tag> & 'x' éé 😀 &nbsp; AT&T &#0; &;");
    });

    test('keeps CDATA as it is, and skips comments and instructions', () {
      final root = parseXml('''
<?xml version="1.0" encoding="UTF-8"?>
<!-- before -->
<!DOCTYPE kml [
  <!ENTITY e "x>y">
  <!ELEMENT kml ANY>
]>
<?style sheet?>
<r><!-- inside <r> --><d><![CDATA[<b>bold</b> &amp; ]]]]><![CDATA[>]]></d><?pi x?>text</r>
<!-- after -->
''');
      expect(root.element('d')!.text, '<b>bold</b> &amp; ]]>');
      expect(root.text, '<b>bold</b> &amp; ]]>text');
    });

    test('resolves namespaces and prefixes', () {
      final root = parseXml('''
<kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2">
  <Placemark>
    <gx:Track xmlns:gx="urn:other"><gx:coord>1 2 3</gx:coord></gx:Track>
    <gx:Tour/>
    <x:unknown/>
    <plain xmlns=""/>
  </Placemark>
</kml>''');
      expect(root.namespace, 'http://www.opengis.net/kml/2.2');
      expect(root.local, 'kml');
      final placemark = root.element('Placemark')!;
      expect(placemark.namespace, 'http://www.opengis.net/kml/2.2');
      final track = placemark.element('Track')!;
      expect(track.name, 'gx:Track');
      expect(track.local, 'Track');
      expect(track.namespace, 'urn:other');
      expect(track.element('coord')!.namespace, 'urn:other');
      expect(
        placemark.element('Tour')!.namespace,
        'http://www.google.com/kml/ext/2.2',
      );
      expect(placemark.element('unknown')!.namespace, isNull);
      expect(placemark.element('plain')!.namespace, isNull);
      expect(root.attribute('gx'), 'http://www.google.com/kml/ext/2.2');
    });

    test(
      'normalizes line ends, attribute whitespace and a byte order mark',
      () {
        final root = parseXml('﻿<r a="x\ty\nz&#10;">one\r\ntwo\rthree</r>');
        expect(root.attribute('a'), 'x y z\n');
        expect(root.text, 'one\ntwo\nthree');
      },
    );

    test('rejects what is not well-formed', () {
      for (final text in [
        '',
        '   ',
        'just text',
        '<a>',
        '<a><b></a></b>',
        '<a></b>',
        '<a b="1></a>',
        '<a b=1></a>',
        '<a><!-- open </a>',
        '<a><![CDATA[ open </a>',
        '<a/><b/>',
        '<a/>tail',
        '< a/>',
      ]) {
        expect(
          () => parseXml(text),
          throwsA(isA<FormatException>()),
          reason: text,
        );
      }
    });

    test('says where the error is', () {
      expect(
        () => parseXml('<a>\n<b>\n</c>\n</a>'),
        throwsA(
          isA<FormatException>()
              .having((e) => e.message, 'message', contains('</c>'))
              .having((e) => e.offset, 'offset', 8),
        ),
      );
    });

    test(
      'decodes the bytes of a file by its byte order mark or declaration',
      () {
        List<int> bytes(String text) => text.codeUnits;
        expect(decodeXmlBytes(utf8.encode('<a>é</a>')), '<a>é</a>');
        expect(
          decodeXmlBytes([0xEF, 0xBB, 0xBF, ...utf8.encode('<a/>')]),
          '<a/>',
        );
        expect(
          decodeXmlBytes(
            bytes('<?xml version="1.0" encoding="ISO-8859-1"?><a>é</a>'),
          ),
          endsWith('<a>é</a>'),
        );
        expect(
          decodeXmlBytes([
            ...bytes("<?xml version='1.0' encoding='windows-1252'?><a>"),
            0x80,
            0xE9,
            ...bytes('</a>'),
          ]),
          endsWith('<a>€é</a>'),
        );
        final utf16 = [0xFF, 0xFE];
        for (final unit in '<a>ü</a>'.codeUnits) {
          utf16.addAll([unit & 0xFF, unit >> 8]);
        }
        expect(decodeXmlBytes(utf16), '<a>ü</a>');
        expect(decodeWindows1252([0x41, 0x93, 0x94, 0x81]), 'A“”\x81');
      },
    );

    test('reads a large document in linear time', () {
      final points = StringBuffer('<trkseg>');
      for (var i = 0; i < 50000; i++) {
        points.write('<trkpt lat="$i" lon="1"><ele>$i</ele></trkpt>\n');
      }
      points.write('</trkseg>');
      final watch = Stopwatch()..start();
      final root = parseXml(points.toString());
      expect(root.elements, hasLength(50000));
      expect(root.elements.last.element('ele')!.text, '49999');
      expect(watch.elapsedMilliseconds, lessThan(3000));
    });
  });
}
