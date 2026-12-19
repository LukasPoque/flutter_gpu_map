import 'dart:convert';
import 'dart:typed_data';

import 'code_pages.dart';

/// An element of an XML document, as [parseXml] reads it.
class XmlElement {
  XmlElement._(this.name, this.namespace, this.attributes);

  /// The name as written, with its prefix: `gx:Track`.
  final String name;

  /// The URI of the element's namespace, or null when it has none.
  final String? namespace;

  /// The attributes by their names as written, `xmlns` ones included.
  final Map<String, String> attributes;

  /// The content: [XmlElement]s and texts ([String]s). Text that is only
  /// white space between elements is left out.
  final List<Object> children = [];

  /// The name without its prefix: `Track`.
  String get local {
    final colon = name.indexOf(':');
    return colon < 0 ? name : name.substring(colon + 1);
  }

  /// The child elements.
  Iterable<XmlElement> get elements => children.whereType<XmlElement>();

  /// The child elements named [local] (without prefix).
  Iterable<XmlElement> elementsNamed(String local) =>
      elements.where((element) => element.local == local);

  /// The first child element named [local] (without prefix), if any.
  XmlElement? element(String local) {
    for (final child in children) {
      if (child is XmlElement && child.local == local) return child;
    }
    return null;
  }

  /// The value of the attribute named [local] (without prefix), if any.
  String? attribute(String local) {
    final value = attributes[local];
    if (value != null) return value;
    for (final entry in attributes.entries) {
      final key = entry.key;
      final colon = key.indexOf(':');
      if (colon >= 0 && key.substring(colon + 1) == local) return entry.value;
    }
    return null;
  }

  /// All text inside the element, that of its descendants included.
  String get text {
    if (children.length == 1 && children.first is String) {
      return children.first as String;
    }
    final out = StringBuffer();
    void collect(XmlElement element) {
      for (final child in element.children) {
        if (child is String) {
          out.write(child);
        } else {
          collect(child as XmlElement);
        }
      }
    }

    collect(this);
    return out.toString();
  }

  @override
  String toString() => '<$name>';
}

/// Reads the XML document [source] and returns its root element.
///
/// A small reader for data files, not a validating parser: it reads
/// elements, attributes, namespaces, text, character and entity
/// references, CDATA sections, comments and processing instructions, and
/// skips a document type declaration. Entities a document declares itself
/// are left as they are written. Throws a [FormatException] where the
/// document is not well-formed.
XmlElement parseXml(String source) => _XmlParser(source).parse();

/// Decodes the bytes of an XML file: by a byte order mark, else by the
/// encoding its declaration names (UTF-8, UTF-16, ISO-8859-1 and
/// Windows-1252 are known), else as UTF-8.
String decodeXmlBytes(List<int> bytes) {
  if (bytes.length >= 2) {
    final b0 = bytes[0], b1 = bytes[1];
    if (b0 == 0xFE && b1 == 0xFF) return _utf16(bytes, 2, bigEndian: true);
    if (b0 == 0xFF && b1 == 0xFE) return _utf16(bytes, 2, bigEndian: false);
    if (b0 == 0 && b1 == 0x3C) return _utf16(bytes, 0, bigEndian: true);
    if (b0 == 0x3C && b1 == 0) return _utf16(bytes, 0, bigEndian: false);
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  // The declaration is in ASCII whatever the encoding.
  final head = latin1.decode(bytes.take(200).toList());
  final declared = RegExp(
    r'''^<\?xml[^>]*encoding\s*=\s*["']([A-Za-z0-9._-]+)["']''',
  ).firstMatch(head)?[1]?.toLowerCase();
  return switch (declared) {
    'iso-8859-1' ||
    'latin1' ||
    'latin-1' ||
    'iso8859-1' => latin1.decode(bytes),
    'windows-1252' || 'cp1252' => decodeWindows1252(bytes),
    'us-ascii' || 'ascii' => latin1.decode(bytes),
    _ => utf8.decode(bytes, allowMalformed: true),
  };
}

String _utf16(List<int> bytes, int start, {required bool bigEndian}) {
  final units = Uint16List((bytes.length - start) ~/ 2);
  for (var i = 0; i < units.length; i++) {
    final a = bytes[start + i * 2], b = bytes[start + i * 2 + 1];
    units[i] = bigEndian ? a << 8 | b : b << 8 | a;
  }
  return String.fromCharCodes(units);
}

class _XmlParser {
  _XmlParser(String source)
    : s = source.contains('\r')
          ? source.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
          : source;

  final String s;
  int i = 0;

  final _open = <XmlElement>[];

  /// The namespaces declared by each open element, or null.
  final _scopes = <Map<String, String>?>[];

  Never _fail(String message, [int? at]) =>
      throw FormatException('Not well-formed XML: $message', s, at ?? i);

  XmlElement parse() {
    if (s.startsWith('﻿')) i = 1;
    XmlElement? root;
    while (i < s.length) {
      final lt = s.indexOf('<', i);
      final end = lt < 0 ? s.length : lt;
      if (end > i) _text(i, end, root != null);
      if (lt < 0) break;
      i = lt;
      if (s.startsWith('<!--', i)) {
        final close = s.indexOf('-->', i + 4);
        if (close < 0) _fail('a comment is not closed');
        i = close + 3;
      } else if (s.startsWith('<![CDATA[', i)) {
        final close = s.indexOf(']]>', i + 9);
        if (close < 0) _fail('a CDATA section is not closed');
        if (_open.isEmpty) _fail('CDATA outside the root element');
        _add(s.substring(i + 9, close));
        i = close + 3;
      } else if (s.startsWith('<?', i)) {
        final close = s.indexOf('?>', i + 2);
        if (close < 0) _fail('a processing instruction is not closed');
        i = close + 2;
      } else if (s.startsWith('<!', i)) {
        if (_open.isNotEmpty || root != null) {
          _fail('a declaration inside the document');
        }
        _skipDeclaration();
      } else if (s.startsWith('</', i)) {
        final start = i;
        i += 2;
        final name = _name();
        _skipSpace();
        if (i >= s.length || s.codeUnitAt(i) != 0x3E) {
          _fail('the end tag </$name> is not closed', start);
        }
        i++;
        if (_open.isEmpty) _fail('the end tag </$name> has no start', start);
        final element = _open.last;
        if (element.name != name) {
          _fail('</$name> where </${element.name}> was expected', start);
        }
        _open.removeLast();
        _scopes.removeLast();
      } else {
        if (root != null && _open.isEmpty) {
          _fail('a second root element');
        }
        final element = _startTag();
        root ??= element;
      }
    }
    if (_open.isNotEmpty) _fail('<${_open.last.name}> is not closed');
    if (root == null) _fail('no element', 0);
    return root;
  }

  void _skipDeclaration() {
    // <!DOCTYPE name [ internal subset ]>, with quoted strings anywhere.
    var depth = 0;
    i += 2;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 0x22 || c == 0x27) {
        final close = s.indexOf(String.fromCharCode(c), i + 1);
        if (close < 0) break;
        i = close + 1;
        continue;
      }
      if (c == 0x5B) depth++;
      if (c == 0x5D) depth--;
      if (c == 0x3C && s.startsWith('<!--', i)) {
        final close = s.indexOf('-->', i + 4);
        if (close < 0) break;
        i = close + 3;
        continue;
      }
      i++;
      if (c == 0x3E && depth <= 0) return;
    }
    _fail('a declaration is not closed');
  }

  XmlElement _startTag() {
    final start = i;
    i++;
    final name = _name();
    if (name.isEmpty) _fail('a tag without a name', start);
    final attributes = <String, String>{};
    Map<String, String>? namespaces;
    var empty = false;
    while (true) {
      _skipSpace();
      if (i >= s.length) _fail('the tag <$name> is not closed', start);
      final c = s.codeUnitAt(i);
      if (c == 0x3E) {
        i++;
        break;
      }
      if (c == 0x2F && i + 1 < s.length && s.codeUnitAt(i + 1) == 0x3E) {
        i += 2;
        empty = true;
        break;
      }
      final key = _name();
      if (key.isEmpty) _fail('unexpected "${s[i]}" in the tag <$name>');
      _skipSpace();
      if (i >= s.length || s.codeUnitAt(i) != 0x3D) {
        _fail('the attribute $key of <$name> has no value');
      }
      i++;
      _skipSpace();
      final quote = i < s.length ? s.codeUnitAt(i) : 0;
      if (quote != 0x22 && quote != 0x27) {
        _fail('the value of the attribute $key of <$name> has no quotes');
      }
      final close = s.indexOf(String.fromCharCode(quote), i + 1);
      if (close < 0) _fail('the value of the attribute $key is not closed');
      final raw = s.substring(i + 1, close);
      if (raw.contains('<')) _fail('"<" in the value of the attribute $key');
      final value = _decode(raw, attribute: true);
      attributes[key] = value;
      if (key == 'xmlns') {
        (namespaces ??= {})[''] = value;
      } else if (key.startsWith('xmlns:')) {
        (namespaces ??= {})[key.substring(6)] = value;
      }
      i = close + 1;
    }
    final colon = name.indexOf(':');
    final element = XmlElement._(
      name,
      _resolve(colon < 0 ? '' : name.substring(0, colon), namespaces),
      attributes,
    );
    if (_open.isNotEmpty) _open.last.children.add(element);
    if (!empty) {
      _open.add(element);
      _scopes.add(namespaces);
    }
    return element;
  }

  String? _resolve(String prefix, Map<String, String>? own) {
    final value = own?[prefix];
    if (value != null) return value.isEmpty ? null : value;
    for (var k = _scopes.length - 1; k >= 0; k--) {
      final uri = _scopes[k]?[prefix];
      if (uri != null) return uri.isEmpty ? null : uri;
    }
    if (prefix == 'xml') return 'http://www.w3.org/XML/1998/namespace';
    return null;
  }

  String _name() {
    final start = i;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 0x20 ||
          c == 0x09 ||
          c == 0x0A ||
          c == 0x3E || // >
          c == 0x2F || // /
          c == 0x3D || // =
          c == 0x3C || // <
          c == 0x22 ||
          c == 0x27) {
        break;
      }
      i++;
    }
    return s.substring(start, i);
  }

  void _skipSpace() {
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c != 0x20 && c != 0x09 && c != 0x0A) return;
      i++;
    }
  }

  void _text(int start, int end, bool afterRoot) {
    if (_open.isEmpty) {
      for (var k = start; k < end; k++) {
        final c = s.codeUnitAt(k);
        if (c != 0x20 && c != 0x09 && c != 0x0A && c != 0xFEFF) {
          _fail(
            afterRoot
                ? 'text after the root element'
                : 'text before the root element',
            k,
          );
        }
      }
      return;
    }
    var blank = true;
    for (var k = start; k < end; k++) {
      final c = s.codeUnitAt(k);
      if (c != 0x20 && c != 0x09 && c != 0x0A) {
        blank = false;
        break;
      }
    }
    if (blank) return;
    _add(_decode(s.substring(start, end)));
  }

  void _add(String text) {
    final children = _open.last.children;
    if (children.isNotEmpty && children.last is String) {
      children.last = '${children.last}$text';
    } else {
      children.add(text);
    }
  }

  static const _entities = {
    'lt': '<',
    'gt': '>',
    'amp': '&',
    'quot': '"',
    'apos': "'",
  };

  /// Replaces the references in [raw]; references that are not known are
  /// left as they are. In an attribute, tabs and line ends become spaces.
  static String _decode(String raw, {bool attribute = false}) {
    final amp = raw.indexOf('&');
    if (amp < 0 && !(attribute && _hasBreak(raw))) return raw;
    final out = StringBuffer();
    var k = 0;
    while (k < raw.length) {
      final c = raw.codeUnitAt(k);
      if (c == 0x26) {
        final semicolon = raw.indexOf(';', k + 1);
        final reference = semicolon < 0 || semicolon - k > 12
            ? null
            : _reference(raw.substring(k + 1, semicolon));
        if (reference != null) {
          out.write(reference);
          k = semicolon + 1;
          continue;
        }
        out.writeCharCode(c);
      } else if (attribute && (c == 0x09 || c == 0x0A)) {
        out.writeCharCode(0x20);
      } else {
        out.writeCharCode(c);
      }
      k++;
    }
    return out.toString();
  }

  static bool _hasBreak(String raw) => raw.contains('\t') || raw.contains('\n');

  static String? _reference(String name) {
    if (name.startsWith('#')) {
      final hex = name.startsWith('#x') || name.startsWith('#X');
      final digits = name.substring(hex ? 2 : 1);
      if (digits.isEmpty) return null;
      final code = int.tryParse(digits, radix: hex ? 16 : 10);
      if (code == null || code <= 0 || code > 0x10FFFF) return null;
      if (code >= 0xD800 && code <= 0xDFFF) return null;
      return String.fromCharCode(code);
    }
    return _entities[name];
  }
}
