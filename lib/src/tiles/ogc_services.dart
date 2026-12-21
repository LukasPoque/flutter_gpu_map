import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../geo/tile_id.dart';
import '../geo/web_mercator.dart';

/// The placeholder of a tile URL template for the bounding box of the tile
/// in EPSG:3857 meters, as MapLibre names it.
const bboxPlaceholder = '{bbox-epsg-3857}';

/// The bounding box of [tile] in EPSG:3857 (Web Mercator) meters, as WMS
/// wants it: `minx,miny,maxx,maxy`, east before north.
String bboxEpsg3857(TileId tile) {
  final n = 1 << tile.z;
  // Fractions of a power of two minus a half are exact, so the edges of
  // neighbors are the same numbers and the middle of the world is 0.
  double east(int x) => (x / n - 0.5) * WebMercator.worldSize;
  double north(int y) => (0.5 - y / n) * WebMercator.worldSize;
  return [
    east(tile.x),
    north(tile.y + 1),
    east(tile.x + 1),
    north(tile.y),
  ].map(_number).join(',');
}

/// [value] without a trailing `.0`, and the same on every platform: the web
/// writes whole doubles without it.
String _number(double value) =>
    value == value.truncateToDouble() ? '${value.toInt()}' : '$value';

/// The tile URL template of a WMS source: a GetMap request per tile, in
/// EPSG:3857, with the box of the tile in [bboxPlaceholder].
String wmsTemplate(
  String url, {
  required List<String> layers,
  required List<String> styles,
  required String format,
  required bool transparent,
  required String version,
  required int tileSize,
  required Map<String, String> parameters,
}) => _withQuery(url, [
  ('SERVICE', 'WMS'),
  ('VERSION', version),
  ('REQUEST', 'GetMap'),
  ('LAYERS', _encode(layers.join(','))),
  ('STYLES', _encode(styles.join(','))),
  ('FORMAT', _encode(format)),
  ('TRANSPARENT', transparent ? 'TRUE' : 'FALSE'),
  // 1.3.0 renamed the parameter. EPSG:3857 has its axes east, north in
  // both versions, so the box is written the same way.
  (version.startsWith('1.3') ? 'CRS' : 'SRS', 'EPSG:3857'),
  ('WIDTH', '$tileSize'),
  ('HEIGHT', '$tileSize'),
  ('BBOX', bboxPlaceholder),
], parameters);

final _restPlaceholders = RegExp(
  r'\{(TileMatrix|TileRow|TileCol)\}',
  caseSensitive: false,
);

/// The placeholders of a RESTful template that the source fills itself, in
/// lower case.
const _ownPlaceholders = {
  'tilematrixset',
  'tilematrix',
  'tilerow',
  'tilecol',
  'style',
  'layer',
};

/// The tile URL template of a WMTS source. A [url] with `{TileMatrix}`,
/// `{TileRow}` or `{TileCol}` is a RESTful template; any other is the
/// address of GetTile requests in key-value pairs (KVP).
///
/// In a RESTful template, [parameters] fill the placeholders of their
/// names, in any case (a dimension such as `{Time}`); the others go into
/// the query, as they do for KVP requests.
String wmtsTemplate(
  String url, {
  required String layer,
  required String style,
  required String tileMatrixSet,
  required String tileMatrix,
  required String format,
  required Map<String, String> parameters,
}) {
  if (_restPlaceholders.hasMatch(url)) {
    var template = url;
    final query = <String, String>{};
    // First, so that a value cannot hold a placeholder of the source.
    for (final MapEntry(:key, :value) in parameters.entries) {
      final placeholder = RegExp(RegExp.escape('{$key}'), caseSensitive: false);
      if (!_ownPlaceholders.contains(key.toLowerCase()) &&
          placeholder.hasMatch(template)) {
        template = template.replaceAll(placeholder, _encodePath(value));
      } else {
        query[key] = value;
      }
    }
    for (final (name, value) in [
      ('TileMatrixSet', tileMatrixSet),
      ('TileMatrix', tileMatrix),
      ('TileRow', '{y}'),
      ('TileCol', '{x}'),
      ('Style', style),
      ('Layer', layer),
    ]) {
      template = template.replaceAll(
        RegExp(RegExp.escape('{$name}'), caseSensitive: false),
        value,
      );
    }
    return _withQuery(template, const [], query);
  }
  return _withQuery(url, [
    ('SERVICE', 'WMTS'),
    ('REQUEST', 'GetTile'),
    ('VERSION', '1.0.0'),
    ('LAYER', _encode(layer)),
    ('STYLE', _encode(style)),
    ('FORMAT', _encode(format)),
    ('TILEMATRIXSET', _encode(tileMatrixSet)),
    // The zoom goes in where the name has `{z}`.
    ('TILEMATRIX', tileMatrix.split('{z}').map(_encode).join('{z}')),
    ('TILEROW', '{y}'),
    ('TILECOL', '{x}'),
  ], parameters);
}

/// [url] with [own] and [more] parameters in its query. What the query
/// of [url] has already is kept, except parameters of the same name, and
/// [more] replace [own] parameters of the same name. Names are compared
/// in any case, as OGC services read them.
String _withQuery(
  String url,
  List<(String, String)> own,
  Map<String, String> more,
) {
  final added = [
    for (final (name, value) in own)
      if (!more.keys.any((key) => key.toLowerCase() == name.toLowerCase()))
        '$name=$value',
    for (final MapEntry(:key, :value) in more.entries)
      '${_encode(key)}=${_encode(value)}',
  ];
  if (added.isEmpty) return url;
  final names = {
    for (final (name, _) in own) name.toLowerCase(),
    for (final key in more.keys) key.toLowerCase(),
  };
  final start = url.indexOf('?');
  final base = start < 0 ? url : url.substring(0, start);
  final kept = [
    if (start >= 0)
      for (final part in url.substring(start + 1).split('&'))
        if (part.isNotEmpty && !names.contains(queryName(part))) part,
  ];
  return '$base?${[...kept, ...added].join('&')}';
}

/// The name of the query parameter [part] (`name=value`), decoded and in
/// lower case; as it is written, in lower case, when it cannot be decoded.
String queryName(String part) {
  final name = part.split('=').first;
  try {
    return Uri.decodeQueryComponent(name).toLowerCase();
  } on ArgumentError {
    // A broken escape.
    return name.toLowerCase();
  } on FormatException {
    // Escapes of bytes that are not UTF-8.
    return name.toLowerCase();
  }
}

/// [value] encoded for a query, with `:`, `,` and `/` left as they are:
/// they are allowed there and make names such as `topp:states`, lists of
/// layers and `image/png` readable.
String _encode(String value) => Uri.encodeQueryComponent(
  value,
).replaceAll('%3A', ':').replaceAll('%2C', ',').replaceAll('%2F', '/');

/// [value] encoded for a segment of a path, with `:` and `,` left as they
/// are: times such as `2026-12-19T06:00:00Z` stay readable.
String _encodePath(String value) =>
    Uri.encodeComponent(value).replaceAll('%3A', ':').replaceAll('%2C', ',');

/// Whether [bytes] are a text document that starts with a tag, XML or
/// HTML: never a tile, but what servers send to report an error.
bool isMarkup(Uint8List bytes) {
  var i = 0;
  // A UTF-8 byte order mark.
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    i = 3;
  }
  while (i < bytes.length &&
      const [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i])) {
    i++;
  }
  return i < bytes.length && bytes[i] == 0x3C; // <
}

final _page = RegExp(r'<(?:!doctype\s+html|html|head|body)\b');

/// Whether [bytes] are a web page: an HTML document from its start.
bool isHtmlPage(Uint8List bytes) =>
    isMarkup(bytes) && _page.hasMatch(_head(bytes).toLowerCase());

/// The start of [bytes] as text, enough to tell a report by.
String _head(Uint8List bytes) =>
    latin1.decode(bytes.length > 4096 ? bytes.sublist(0, 4096) : bytes);

/// Whether [bytes] are the exception report of an OGC service (WMS,
/// WMTS): an error, sent by WMS servers with the status 200.
bool isExceptionReport(Uint8List bytes) =>
    isMarkup(bytes) && _head(bytes).contains('ExceptionReport');

final _code = RegExp(
  r'''\s(?:exceptionCode|code)\s*=\s*["']([A-Za-z0-9_.:\-]{1,64})["']''',
);

/// The code of the first exception in the report [bytes], such as
/// `LayerNotDefined` or `TileOutOfRange`, or null. Only the code: the text
/// of a report may repeat the request, keys included.
String? exceptionCode(Uint8List bytes) {
  if (!isMarkup(bytes)) return null;
  return _code.firstMatch(_head(bytes))?.group(1);
}
