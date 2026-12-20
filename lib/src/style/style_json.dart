import 'dart:convert';
import 'dart:ui' show Color;

import 'package:http/http.dart' as http;

import '../camera/map_camera.dart';
import '../data/map_data.dart';
import '../geo/image_corners.dart';
import '../geo/lat_lng.dart';
import '../layers/data_layer.dart';
import '../layers/heatmap_layer.dart';
import '../layers/hillshade_layer.dart';
import '../layers/image_overlay_layer.dart';
import '../layers/map_layer.dart';
import '../layers/raster_tile_layer.dart';
import '../layers/vector_tile_layer.dart';
import '../mvt/vector_tile.dart';
import '../terrain/map_terrain.dart';
import '../tiles/pmtiles.dart';
import '../tiles/tile_source.dart';
import '../widgets/map_sky.dart';
import '../layers/map_event.dart' show withoutSecrets;
import 'css_color.dart';
import 'expression.dart';
import 'filter.dart';
import 'map_style.dart';
import 'style_layer.dart';
import 'zoom_value.dart';

/// Reads MapLibre / Mapbox GL style documents (`style.json`) into
/// [MapStyle]s, so that a map can use the many styles made for those
/// renderers: OpenFreeMap's Liberty, Bright and Positron, MapTiler's styles,
/// or your own from the Maputnik editor.
///
/// ```dart
/// final style = await MapStyleJson.load(
///   'https://tiles.openfreemap.org/styles/liberty',
/// );
/// // Keep the style; a layer compares styles by identity.
/// GpuMap(layers: [VectorTileLayer(style: style)])
/// ```
///
/// What is read: the background, `fill`, `line`, `circle`,
/// `fill-extrusion` and `symbol` layers of one vector source, their filters
/// (both the old and the expression syntax), and their values: constants,
/// zoom functions, and expressions, also those that are worked out from
/// the properties of each feature (see [Expression]). A value that cannot
/// differ from feature to feature within one layer here (line caps and
/// joins, dashes, patterns, fonts, placement) and depends on the feature
/// through `match` or `case` is honored by drawing the layer once per
/// case.
///
/// [loadDocument] reads a style as a whole instead: every vector source,
/// `geojson` sources as data of the app's own (`DataLayer`), `raster` and
/// `hillshade` layers, pictures of `image` sources, and the terrain, sky
/// and camera the style names. `line-gradient` and `line-trim-offset` are
/// read, as in MapLibre, from layers of GeoJSON sources with `lineMetrics`.
///
/// What is not read: the operators `collator`, `within`, `distance` and
/// those of other kinds of layers (`heatmap-density`, `line-progress`
/// outside `line-gradient`). A value that uses them is replaced by its
/// default and reported to `onWarning`, a filter that uses them leaves
/// its layer out.
abstract final class MapStyleJson {
  /// Converts the decoded style document [json].
  ///
  /// [baseUri] is where the document came from, for relative URLs in it.
  /// A document with several vector sources is read for [sourceId], or for
  /// the source most of its layers use. [language] prefers `name:<language>`
  /// for labels. [headers] are sent with every tile request.
  ///
  /// [fonts] lets labels use the fonts the style names. It maps font names
  /// of the style to font families of your app, as declared in its
  /// `pubspec.yaml`: either a full name (`'Noto Sans Bold'`) or a family
  /// (`'Noto Sans'`, for all its weights). A font that is not in the map is
  /// looked for under the family name the style gives it, so with an empty
  /// map a style's `Noto Sans Regular` uses a font family `Noto Sans` of
  /// the app or the system. Left out, labels use the font of the platform.
  /// Weight and slant are always taken from the style's font names.
  static MapStyle parse(
    Map<String, Object?> json, {
    Uri? baseUri,
    String? sourceId,
    String? language,
    Map<String, String> headers = const {},
    Map<String, String>? fonts,
    void Function(String warning)? onWarning,
  }) => _StyleReader(
    json,
    baseUri: baseUri,
    sourceId: sourceId,
    language: language,
    headers: headers,
    fonts: fonts,
    onWarning: onWarning,
  ).read();

  /// Converts the decoded style document [json] as a whole: into the map
  /// layers of all its sources, in drawing order, with the terrain, sky and
  /// camera it names. See [MapStyleDocument]; the arguments are those of
  /// [parse].
  static MapStyleDocument parseDocument(
    Map<String, Object?> json, {
    Uri? baseUri,
    String? language,
    Map<String, String> headers = const {},
    Map<String, String>? fonts,
    void Function(String warning)? onWarning,
  }) => _StyleReader(
    json,
    baseUri: baseUri,
    language: language,
    headers: headers,
    fonts: fonts,
    onWarning: onWarning,
  ).readDocument();

  /// Downloads the style document at [url] and converts it as a whole; see
  /// [parseDocument].
  ///
  /// ```dart
  /// final document = await MapStyleJson.loadDocument(url);
  /// // Keep the document: its layers are compared by identity.
  /// GpuMap(
  ///   layers: document.layers,
  ///   terrain: document.terrain,
  ///   backgroundColor: document.background,
  /// )
  /// ```
  ///
  /// Throws a [FormatException] when the response is not a style document,
  /// and an [http.ClientException] when it cannot be downloaded.
  ///
  /// The GeoJSON of `geojson` sources that the style gives by its address
  /// is downloaded too.
  static Future<MapStyleDocument> loadDocument(
    String url, {
    http.Client? httpClient,
    Map<String, String> headers = const {},
    String? language,
    Map<String, String>? fonts,
    void Function(String warning)? onWarning,
  }) async {
    final client = httpClient ?? http.Client();
    try {
      final json = await _download(url, client, headers);
      final base = Uri.parse(url);
      // The GeoJSON sources the style gives by their address.
      final geoJson = <String, Object?>{};
      final sources = json['sources'];
      if (sources is Map<String, Object?>) {
        for (final MapEntry(:key, :value) in sources.entries) {
          if (value is! Map || value['type'] != 'geojson') continue;
          final data = value['data'];
          if (data is! String) continue;
          try {
            // An address, not a template: its escapes stay as they are.
            geoJson[key] = await _downloadJson(
              data.contains('://') ? data : base.resolve(data).toString(),
              client,
              headers,
            );
          } on Exception catch (error) {
            geoJson[key] = _notThere;
            onWarning?.call(
              'The GeoJSON of source "$key" is not there: '
              '${withoutSecrets('$error')}',
            );
          }
        }
      }
      return _StyleReader(
        json,
        baseUri: base,
        language: language,
        headers: headers,
        fonts: fonts,
        onWarning: onWarning,
        geoJson: geoJson,
      ).readDocument();
    } finally {
      if (httpClient == null) client.close();
    }
  }

  static Future<Map<String, Object?>> _download(
    String url,
    http.Client? httpClient,
    Map<String, String> headers,
  ) async {
    final client = httpClient ?? http.Client();
    try {
      final json = await _downloadJson(url, client, headers);
      if (json is! Map<String, Object?> || json['layers'] is! List) {
        throw FormatException('Not a style document: $url');
      }
      return json;
    } finally {
      if (httpClient == null) client.close();
    }
  }

  static Future<Object?> _downloadJson(
    String url,
    http.Client client,
    Map<String, String> headers,
  ) async {
    final uri = Uri.parse(url);
    final response = await client.get(uri, headers: headers);
    if (response.statusCode != 200) {
      throw http.ClientException('HTTP ${response.statusCode}', uri);
    }
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  /// Downloads the style document at [url] and converts it; see [parse].
  ///
  /// Throws a [FormatException] when the response is not a style document,
  /// and an [http.ClientException] when it cannot be downloaded.
  static Future<MapStyle> load(
    String url, {
    http.Client? httpClient,
    Map<String, String> headers = const {},
    String? sourceId,
    String? language,
    Map<String, String>? fonts,
    void Function(String warning)? onWarning,
  }) async => parse(
    await _download(url, httpClient, headers),
    baseUri: Uri.parse(url),
    sourceId: sourceId,
    language: language,
    headers: headers,
    fonts: fonts,
    onWarning: onWarning,
  );
}

/// A style document read as a whole by [MapStyleJson.loadDocument]: the
/// map layers of all its sources, and what it says about the map around
/// them.
///
/// Where [MapStyleJson.load] gives the [MapStyle] of one vector source,
/// this also has the `raster` and `hillshade` layers of the style, its
/// `image` sources as `ImageOverlayLayer`s, and the layers of further
/// vector sources, each as a map layer of its own, in the order the style
/// draws them:
///
/// ```dart
/// GpuMap(
///   layers: document.layers,
///   terrain: document.terrain,
///   sky: document.sky ?? const MapSky(),
///   backgroundColor: document.background,
///   initialCamera: document.camera,
/// )
/// ```
///
/// Layers of one vector source that the style draws in one go become one
/// `VectorTileLayer`; those of a GeoJSON source a `DataLayer`. Where the style puts a layer of another source in
/// between, they become two, and the labels of the two do not make room
/// for each other.
class MapStyleDocument {
  /// Creates the description of a style document.
  const MapStyleDocument({
    required this.name,
    required this.layers,
    required this.background,
    this.terrain,
    this.sky,
    this.camera,
  });

  /// The name the style gives itself.
  final String name;

  /// The layers of the style, bottom layer first: for `GpuMap.layers`.
  final List<MapLayer> layers;

  /// The background color of the style: for `GpuMap.backgroundColor`.
  final Color background;

  /// The terrain of the style, or null when it has none: for
  /// `GpuMap.terrain`.
  final MapTerrain? terrain;

  /// The sky of the style, or null when it describes none: for
  /// `GpuMap.sky`.
  final MapSky? sky;

  /// Where the style wants the map to look at first, or null when it does
  /// not say: for `GpuMap.initialCamera`.
  final MapCamera? camera;
}

/// The font family in a font name of a style, which names one face of it:
/// `Noto Sans` for `Noto Sans Bold Italic`, `Roboto` for `Roboto Regular`.
String styleFontFamily(String name) {
  const faces = {
    'thin', 'hairline', 'light', 'regular', 'normal', 'book', 'roman', //
    'medium', 'bold', 'black', 'heavy', 'italic', 'oblique',
    'extralight', 'ultralight', 'semilight', 'demilight', 'semibold',
    'demibold', 'extrabold', 'ultrabold', 'extrablack', 'ultrablack',
  };
  // Before a word of a face, as in "Extra Bold".
  const modifiers = {'extra', 'ultra', 'semi', 'demi'};
  final words = name.trim().split(RegExp(r'\s+'));
  var end = words.length;
  while (end > 1) {
    final word = words[end - 1].toLowerCase().replaceAll('-', '');
    final isFace = faces.contains(word);
    final isModifier = end < words.length && modifiers.contains(word);
    if (!isFace && !isModifier) break;
    end--;
  }
  return words.take(end).join(' ');
}

/// Thrown inside the reader for a construct it cannot translate.
class _Unsupported implements Exception {
  _Unsupported(this.what);

  final String what;

  @override
  String toString() => what;
}

const _vectorLayerTypes = {
  'fill',
  'line',
  'circle',
  'fill-extrusion',
  'symbol',
};

/// The kinds of layers [MapStyleJson.parseDocument] draws.
const _documentLayerTypes = {
  ..._vectorLayerTypes,
  'raster',
  'hillshade',
  'heatmap',
};

/// A way features differ that a paint or layout value depends on: the value
/// of one property, the geometry type, or a condition.
class _Discriminator {
  _Discriminator.key(String this.key) : condition = null;
  _Discriminator.condition(Object this.condition) : key = null;

  /// The feature property, or `$type` for the geometry type.
  final String? key;

  /// The values of [key] that are told apart; every other value is "else".
  final values = <Object>[];

  /// The condition, for a `case` branch.
  final Object? condition;

  int get cases => key != null ? values.length + 1 : 2;
}

/// One choice per [_Discriminator]: an index into its values, or
/// `values.length` for "else"; for a condition 0 is true and 1 false.
typedef _Scenario = List<int>;

class _StyleReader {
  _StyleReader(
    this.json, {
    this.baseUri,
    this.sourceId,
    this.language,
    this.headers = const {},
    Map<String, String>? fonts,
    this.onWarning,
    this.geoJson = const {},
  }) : fonts = fonts == null
           ? null
           : {
               for (final entry in fonts.entries)
                 entry.key.toLowerCase(): entry.value,
             };

  final Map<String, Object?> json;

  /// Font names of the style, in lower case, to font families of the app;
  /// null when labels use the font of the platform.
  final Map<String, String>? fonts;
  final Uri? baseUri;
  final String? sourceId;
  final String? language;
  final Map<String, String> headers;
  final void Function(String warning)? onWarning;

  /// The GeoJSON of the sources that give it by its address, by source:
  /// downloaded by [MapStyleJson.loadDocument].
  final Map<String, Object?> geoJson;

  /// Whether the source of the layer being read knows how far along its
  /// lines every point is (a GeoJSON source with `lineMetrics`), which
  /// `line-gradient` and `line-trim-offset` need.
  bool _lineMetrics = false;

  /// The data of the GeoJSON sources, by source.
  final _data = <String, MapData>{};

  final _warned = <String>{};

  /// The most scenarios a layer is split into.
  static const int _maxScenarios = 48;

  void _warn(String message) {
    if (_warned.add(message)) onWarning?.call(message);
  }

  MapStyle read() {
    final layers = [
      for (final layer in (json['layers'] as List? ?? const []))
        if (layer is Map<String, Object?>) layer,
    ];
    final source = _pickSource(layers);
    var background = const Color(0xFFF2EFE9);
    final out = <StyleLayer>[];
    for (final layer in layers) {
      final type = layer['type'];
      final id = '${layer['id'] ?? type}';
      final layout = _map(layer['layout']);
      if (layout['visibility'] == 'none') continue;
      _layerId = id;
      _valueName = null;
      if (type == 'background') {
        final color = _zoomColor(_map(layer['paint'])['background-color']);
        if (color != null) background = color.at(12);
        continue;
      }
      if (!_vectorLayerTypes.contains(type)) {
        _warn('Layers of type "$type" are not drawn (layer "$id").');
        continue;
      }
      if (layer['source'] != source.id) continue;
      try {
        out.addAll(_layer(layer, id));
      } on _Unsupported catch (error) {
        _warn('Layer "$id" is not drawn: $error.');
      }
    }
    return MapStyle(
      name: '${json['name'] ?? 'style'}',
      source: source.source,
      background: background,
      layers: out,
      sprite: _sprite(),
    );
  }

  /// Reads the document as a whole: see [MapStyleDocument].
  MapStyleDocument readDocument() {
    final sources = _map(json['sources']);
    final sprite = _sprite();
    final name = '${json['name'] ?? 'style'}';
    var background = const Color(0xFFF2EFE9);
    // The background comes first, whatever the style draws before it would
    // be hidden.
    for (final layer in json['layers'] as List? ?? const []) {
      if (layer is! Map<String, Object?> || layer['type'] != 'background') {
        continue;
      }
      if (_map(layer['layout'])['visibility'] == 'none') continue;
      final color = _zoomColor(_map(layer['paint'])['background-color']);
      if (color != null) background = color.at(12);
      break;
    }

    final out = <MapLayer>[];
    // The vector layers gathered since the last layer of another kind.
    String? runSource;
    var run = <StyleLayer>[];
    final sourcesDrawn = <String>{};
    void flush() {
      final id = runSource;
      if (id != null && run.isNotEmpty) {
        if (!sourcesDrawn.add(id)) {
          _warn(
            'The layers of source "$id" are drawn in several goes; their '
            'labels do not make room for each other.',
          );
        }
        final data = _data[id];
        out.add(
          data != null
              ? DataLayer(data: data, styles: run, sprite: sprite)
              : VectorTileLayer(
                  style: MapStyle(
                    name: sourcesDrawn.length == 1 ? name : '$name ($id)',
                    source: _vectorSource(id, _map(sources[id])),
                    background: background,
                    layers: run,
                    sprite: sprite,
                  ),
                ),
        );
      }
      runSource = null;
      run = [];
    }

    for (final layer in json['layers'] as List? ?? const []) {
      if (layer is! Map<String, Object?>) continue;
      final type = layer['type'];
      final id = '${layer['id'] ?? type}';
      if (type == 'background') continue;
      if (_map(layer['layout'])['visibility'] == 'none') continue;
      _layerId = id;
      _valueName = null;
      if (!_documentLayerTypes.contains(type)) {
        _warn('Layers of type "$type" are not drawn (layer "$id").');
        continue;
      }
      final sourceId = layer['source'];
      final source = _map(sources[sourceId]);
      try {
        if (sourceId is! String || source.isEmpty) {
          throw _Unsupported('it has no source');
        }
        if (_vectorLayerTypes.contains(type)) {
          final isGeoJson = source['type'] == 'geojson';
          if (source['type'] != 'vector' && !isGeoJson) {
            throw _Unsupported('its source "$sourceId" has no vector tiles');
          }
          // Data of a GeoJSON source is drawn as data of the app's own,
          // whose lines are known as a whole.
          if (isGeoJson) _geoJsonData(sourceId, source);
          _lineMetrics = isGeoJson && source['lineMetrics'] == true;
          final layers = _layer(layer, id, sourceLayer: isGeoJson ? '' : null);
          if (layers.isEmpty) continue;
          if (runSource != sourceId) flush();
          runSource = sourceId;
          run.addAll(layers);
        } else if (type == 'raster') {
          final raster = source['type'] == 'image'
              ? _imageLayer(layer, sourceId, source)
              : _rasterLayer(layer, sourceId, source);
          flush();
          out.add(raster);
        } else if (type == 'hillshade') {
          final hillshade = _hillshadeLayer(layer, sourceId, source);
          flush();
          out.add(hillshade);
        } else if (type == 'heatmap') {
          final heatmap = _heatmapLayer(layer, sourceId, source);
          flush();
          out.add(heatmap);
        }
      } on _Unsupported catch (error) {
        _warn('Layer "$id" is not drawn: $error.');
      } on FormatException catch (error) {
        _warn('Layer "$id" is not drawn: ${error.message}');
      }
    }
    flush();

    return MapStyleDocument(
      name: name,
      layers: List.unmodifiable(out),
      background: background,
      terrain: _terrain(sources),
      sky: _sky(),
      camera: _camera(),
    );
  }

  /// The data of the GeoJSON source [id], made once.
  MapData _geoJsonData(String id, Map<String, Object?> source) {
    final known = _data[id];
    if (known != null) return known;
    var data = source['data'];
    if (data is String) {
      if (identical(geoJson[id], _notThere)) {
        throw _Unsupported('the GeoJSON of its source "$id" is not there');
      }
      if (!geoJson.containsKey(id)) {
        throw _Unsupported(
          'the GeoJSON of its source "$id" is at an address, which only '
          'MapStyleJson.loadDocument downloads',
        );
      }
      data = geoJson[id];
    }
    if (data == null) throw _Unsupported('its source "$id" has no data');
    return _data[id] = MapData.geoJson(
      data,
      maxZoom: ((source['maxzoom'] as num?)?.toInt() ?? 16).clamp(0, 22),
      attribution: source['attribution'] as String?,
    );
  }

  String? _sprite() {
    final sprite = switch (json['sprite']) {
      final String url => url,
      // Several sheets: the first one is used.
      [{'url': final String url}, ...] => url,
      _ => null,
    };
    return sprite == null ? null : _resolve(sprite);
  }

  /// The tile URL template of [source], or null when it names a TileJSON
  /// document instead (its `url`).
  String? _template(String id, Map<String, Object?> source) {
    final tiles = source['tiles'];
    if (tiles is! List || tiles.isEmpty) {
      if (source['url'] is String) return null;
      throw FormatException('Source "$id" has neither "url" nor "tiles".');
    }
    var template = _resolve('${tiles.first}');
    if (template.contains('{quadkey}')) {
      throw _Unsupported('its tile addresses use {quadkey}');
    }
    // Rows counted from the south.
    if (source['scheme'] == 'tms') {
      template = template.replaceAll('{y}', '{-y}');
    }
    return template;
  }

  RasterTileLayer _rasterLayer(
    Map<String, Object?> layer,
    String id,
    Map<String, Object?> source,
  ) {
    if (source['type'] == 'video') {
      throw _Unsupported('its source "$id" is a video');
    }
    if (source['type'] != 'raster') {
      throw _Unsupported('its source "$id" has no image tiles');
    }
    final tileSize = (source['tileSize'] as num?)?.toInt() ?? 512;
    final attribution = source['attribution'] as String?;
    final template = _template(id, source);
    final archive = _archive(source);
    final tiles = archive != null
        ? RasterTileSource.pmtiles(
            archive,
            tileSize: tileSize,
            attribution: attribution,
            headers: headers,
          )
        : template == null
        ? RasterTileSource.tileJson(
            _resolve(source['url'] as String),
            tileSize: tileSize,
            attribution: attribution,
            headers: headers,
          )
        : RasterTileSource.xyz(
            template,
            minZoom: (source['minzoom'] as num?)?.toInt() ?? 0,
            maxZoom: (source['maxzoom'] as num?)?.toInt() ?? 22,
            tileSize: tileSize,
            attribution: attribution,
            headers: headers,
          );
    final opacity = _zoomDouble(_map(layer['paint'])['raster-opacity']);
    return RasterTileLayer(
      source: tiles,
      opacity: (opacity?.at(12) ?? 1).clamp(0.0, 1.0),
    );
  }

  /// A `raster` layer on an `image` source: one picture on four corners,
  /// which the source lists as `[lng, lat]` from the top left clockwise.
  ImageOverlayLayer _imageLayer(
    Map<String, Object?> layer,
    String id,
    Map<String, Object?> source,
  ) {
    final url = source['url'];
    if (url is! String || url.isEmpty) {
      throw FormatException('Source "$id" has no "url".');
    }
    final corners = switch (source['coordinates']) {
      [final a, final b, final c, final d] => [
        for (final corner in [a, b, c, d])
          if (corner case [final num lng, final num lat, ...])
            LatLng(lat.toDouble(), lng.toDouble()),
      ],
      _ => const <LatLng>[],
    };
    if (corners.length != 4) {
      throw FormatException(
        'Source "$id" does not give four corners as [lng, lat].',
      );
    }
    final opacity = _zoomDouble(_map(layer['paint'])['raster-opacity']);
    return ImageOverlayLayer.url(
      _resolve(url),
      corners: ImageCorners(
        topLeft: corners[0],
        topRight: corners[1],
        bottomRight: corners[2],
        bottomLeft: corners[3],
      ),
      headers: headers,
      opacity: (opacity?.at(12) ?? 1).clamp(0.0, 1.0),
      attribution: source['attribution'] as String?,
    );
  }

  ElevationSource _elevationSource(String id, Map<String, Object?> source) {
    if (source['type'] != 'raster-dem') {
      throw _Unsupported('its source "$id" has no elevation tiles');
    }
    final encoding = switch (source['encoding']) {
      null || 'mapbox' => ElevationEncoding.mapbox,
      'terrarium' => ElevationEncoding.terrarium,
      final other => throw _Unsupported('its heights are stored as "$other"'),
    };
    if (_archive(source) != null) {
      throw _Unsupported('its heights are in a PMTiles archive');
    }
    final attribution = source['attribution'] as String?;
    final template = _template(id, source);
    return template == null
        ? ElevationSource.tileJson(
            _resolve(source['url'] as String),
            encoding: encoding,
            attribution: attribution,
            headers: headers,
          )
        : ElevationSource.xyz(
            template,
            encoding: encoding,
            minZoom: (source['minzoom'] as num?)?.toInt() ?? 0,
            maxZoom: (source['maxzoom'] as num?)?.toInt() ?? 12,
            attribution: attribution,
            headers: headers,
          );
  }

  HillshadeLayer _hillshadeLayer(
    Map<String, Object?> layer,
    String id,
    Map<String, Object?> source,
  ) {
    final paint = _map(layer['paint']);
    // The style's strength of 0 to 1 (0.5 unless given) is the alpha of our
    // shadows and lights; 0.5 gives the look of HillshadeLayer's defaults.
    final strength =
        (_zoomDouble(paint['hillshade-exaggeration'])?.at(12) ?? 0.5).clamp(
          0.0,
          1.0,
        );
    final shadow =
        _zoomColor(paint['hillshade-shadow-color'])?.at(12) ??
        const Color(0xFF000000);
    final highlight =
        _zoomColor(paint['hillshade-highlight-color'])?.at(12) ??
        const Color(0xFFFFFFFF);
    final direction = _zoomDouble(paint['hillshade-illumination-direction']);
    return HillshadeLayer(
      source: _elevationSource(id, source),
      shadowColor: shadow.withValues(
        alpha: (shadow.a * strength * 1.1).clamp(0.0, 1.0),
      ),
      highlightColor: highlight.withValues(
        alpha: (highlight.a * strength * 0.7).clamp(0.0, 1.0),
      ),
      lightDirection: direction?.at(12) ?? 335,
    );
  }

  HeatmapLayer _heatmapLayer(
    Map<String, Object?> layer,
    String id,
    Map<String, Object?> source,
  ) {
    if (source['type'] != 'vector') {
      throw _Unsupported('its source "$id" has no vector tiles');
    }
    final sourceLayer = layer['source-layer'];
    if (sourceLayer is! String) throw _Unsupported('it has no source-layer');
    final rawFilter = layer['filter'];
    final paint = _map(layer['paint']);
    final weight = _heatWeight(paint['heatmap-weight']);
    return HeatmapLayer(
      source: _vectorSource(id, source),
      sourceLayer: sourceLayer,
      filter: rawFilter == null ? null : _filter(rawFilter),
      radius: _zoomDouble(paint['heatmap-radius']) ?? const ZoomDouble(30),
      intensity: _zoomDouble(paint['heatmap-intensity']) ?? const ZoomDouble(1),
      weight: weight.weight,
      weightProperty: weight.property,
      weightStops: weight.stops,
      colors: _heatColors(paint['heatmap-color']),
      heatOpacity: _zoomDouble(paint['heatmap-opacity']) ?? const ZoomDouble(1),
      minZoom: (layer['minzoom'] as num?)?.toDouble() ?? 0,
      maxZoom: (layer['maxzoom'] as num?)?.toDouble() ?? 24,
    );
  }

  /// How a heatmap weighs its points: a number, a property of the feature,
  /// or a property mapped to weights along straight lines.
  ({double weight, String? property, List<(double, double)>? stops})
  _heatWeight(Object? value) {
    String? propertyOf(Object? input) => switch (input) {
      ['get', final String name] => name,
      ['to-number', ['get', final String name], ...] => name,
      ['number', ['get', final String name], ...] => name,
      _ => null,
    };
    List<(double, double)>? pairs(List<Object?> flat) {
      final stops = <(double, double)>[];
      for (var i = 0; i + 1 < flat.length; i += 2) {
        final v = flat[i], w = flat[i + 1];
        if (v is! num || w is! num) return null;
        stops.add((v.toDouble(), w.toDouble()));
      }
      return stops.isEmpty ? null : stops;
    }

    switch (value) {
      case null:
        return (weight: 1, property: null, stops: null);
      case final num number:
        return (weight: number.toDouble(), property: null, stops: null);
      case ['interpolate', ['linear'], final input, ...final rest]:
        final property = propertyOf(input);
        final stops = pairs(rest);
        if (property != null && stops != null) {
          return (weight: 1, property: property, stops: stops);
        }
      case {'property': final String property, 'stops': final List stops}:
        final flat = <Object?>[
          for (final stop in stops)
            if (stop is List && stop.length == 2) ...stop,
        ];
        final read = pairs(flat);
        if (read != null) return (weight: 1, property: property, stops: read);
      case {'property': final String property}:
        return (weight: 1, property: property, stops: null);
      default:
        final property = propertyOf(value);
        if (property != null) {
          return (weight: 1, property: property, stops: null);
        }
    }
    _warn('A heatmap weight is not understood; every point counts the same.');
    return (weight: 1, property: null, stops: null);
  }

  /// The colors of a heatmap by heat, from its `heatmap-color`.
  List<(double, Color)> _heatColors(Object? value) {
    if (value == null) return HeatmapLayer.defaultColors;
    List<(double, Color)>? read() {
      switch (value) {
        case ['interpolate', [_, ...], ['heatmap-density'], ...final rest]:
          final stops = <(double, Color)>[];
          for (var i = 0; i + 1 < rest.length; i += 2) {
            final t = rest[i];
            final color = _color(rest[i + 1]);
            if (t is! num || color == null) return null;
            stops.add((t.toDouble(), color));
          }
          return stops.isEmpty ? null : stops;
        case ['step', ['heatmap-density'], final first, ...final rest]:
          // Steps: each color holds up to the next heat.
          var color = _color(first);
          if (color == null) return null;
          final stops = <(double, Color)>[(0, color)];
          for (var i = 0; i + 1 < rest.length; i += 2) {
            final t = rest[i];
            final next = _color(rest[i + 1]);
            if (t is! num || next == null) return null;
            stops
              ..add((t.toDouble() - 1e-4, color!))
              ..add((t.toDouble(), next));
            color = next;
          }
          return stops;
      }
      return null;
    }

    final stops = read();
    if (stops == null) {
      _warn('The colors of a heatmap are not understood; it uses the default.');
      return HeatmapLayer.defaultColors;
    }
    return stops;
  }

  /// The colors along a line from its `line-gradient`: an `interpolate` or
  /// a `step` over `line-progress`.
  List<(double, Color)>? _lineGradient(Object? value) {
    if (value == null) return null;
    List<(double, Color)>? read() {
      switch (value) {
        case [
          'interpolate' || 'interpolate-hcl' || 'interpolate-lab',
          [_, ...],
          ['line-progress'],
          ...final rest,
        ]:
          final stops = <(double, Color)>[];
          for (var i = 0; i + 1 < rest.length; i += 2) {
            final t = rest[i];
            final color = _color(rest[i + 1]);
            if (t is! num || color == null) return null;
            stops.add((t.toDouble(), color));
          }
          return stops.isEmpty ? null : stops;
        case ['step', ['line-progress'], final first, ...final rest]:
          // Steps: each color holds up to the next stop.
          var color = _color(first);
          if (color == null) return null;
          final stops = <(double, Color)>[(0, color)];
          for (var i = 0; i + 1 < rest.length; i += 2) {
            final t = rest[i];
            final next = _color(rest[i + 1]);
            if (t is! num || next == null) return null;
            stops
              ..add((t.toDouble() - 1e-4, color!))
              ..add((t.toDouble(), next));
            color = next;
          }
          return stops..add((1, color!));
      }
      return null;
    }

    final stops = read();
    if (stops == null) {
      _warn('A line-gradient is not understood; the line has its color.');
    }
    return stops;
  }

  MapTerrain? _terrain(Map<String, Object?> sources) {
    final terrain = _map(json['terrain']);
    final id = terrain['source'];
    if (id is! String) return null;
    try {
      return MapTerrain(
        source: _elevationSource(id, _map(sources[id])),
        exaggeration: (terrain['exaggeration'] as num?)?.toDouble() ?? 1,
      );
    } on _Unsupported catch (error) {
      _warn('The terrain is not drawn: $error.');
    } on FormatException catch (error) {
      _warn('The terrain is not drawn: ${error.message}');
    }
    return null;
  }

  MapSky? _sky() {
    final sky = json['sky'];
    if (sky is! Map<String, Object?>) return null;
    return MapSky(
      zenithColor: _zoomColor(sky['sky-color'])?.at(12),
      horizonColor: _zoomColor(sky['horizon-color'])?.at(12),
    );
  }

  MapCamera? _camera() {
    final center = json['center'];
    if (center is! List || center.length < 2) return null;
    final lng = center[0], lat = center[1];
    if (lng is! num || lat is! num) return null;
    return MapCamera(
      center: LatLng(lat.toDouble(), lng.toDouble()),
      zoom: (json['zoom'] as num?)?.toDouble() ?? 12,
      bearing: (json['bearing'] as num?)?.toDouble() ?? 0,
      pitch: (json['pitch'] as num?)?.toDouble() ?? 0,
    );
  }

  static Map<String, Object?> _map(Object? value) =>
      value is Map<String, Object?> ? value : const {};

  // ---------------------------------------------------------------- sources

  ({String id, VectorTileSource source}) _pickSource(
    List<Map<String, Object?>> layers,
  ) {
    final sources = _map(json['sources']);
    String? id = sourceId;
    if (id == null) {
      final uses = <String, int>{};
      for (final layer in layers) {
        final name = layer['source'];
        if (name is! String || !_vectorLayerTypes.contains(layer['type'])) {
          continue;
        }
        if (_map(sources[name])['type'] != 'vector') continue;
        uses[name] = (uses[name] ?? 0) + 1;
      }
      for (final entry in uses.entries) {
        if (id == null || entry.value > uses[id]!) id = entry.key;
      }
      // No layer draws from a vector source: take the first one there is.
      for (final entry in sources.entries) {
        if (id == null && _map(entry.value)['type'] == 'vector') id = entry.key;
      }
      if (uses.length > 1) {
        _warn(
          'The style has ${uses.length} vector sources; only "$id" is drawn.',
        );
      }
    }
    final description = _map(sources[id]);
    if (id == null || description['type'] != 'vector') {
      throw const FormatException('The style has no vector source to draw.');
    }
    return (id: id, source: _vectorSource(id, description));
  }

  VectorTileSource _vectorSource(String id, Map<String, Object?> description) {
    final attribution = description['attribution'] as String?;
    final url = description['url'];
    if (_archive(description) case final archive?) {
      return VectorTileSource.pmtiles(
        archive,
        attribution: attribution,
        headers: headers,
      );
    }
    if (url is String) {
      return VectorTileSource.tileJson(
        _resolve(url),
        attribution: attribution,
        headers: headers,
      );
    }
    final tiles = description['tiles'];
    if (tiles is List && tiles.isNotEmpty) {
      return VectorTileSource.xyz(
        _resolve('${tiles.first}'),
        minZoom: (description['minzoom'] as num?)?.toInt() ?? 0,
        maxZoom: (description['maxzoom'] as num?)?.toInt() ?? 14,
        attribution: attribution,
        headers: headers,
      );
    }
    throw FormatException('Source "$id" has neither "url" nor "tiles".');
  }

  /// The PMTiles archive of [source]: its `url` with the `pmtiles://`
  /// prefix of MapLibre's PMTiles protocol, or null.
  PMTilesArchive? _archive(Map<String, Object?> source) {
    const prefix = 'pmtiles://';
    final url = source['url'];
    if (url is! String || !url.startsWith(prefix)) return null;
    return PMTilesArchive.url(_resolve(url.substring(prefix.length)));
  }

  String _resolve(String url) {
    final base = baseUri;
    if (base == null || url.contains('://')) return url;
    // Uri.resolve would percent-encode the braces of a template.
    return Uri.decodeFull(base.resolve(url).toString());
  }

  // ----------------------------------------------------------------- layers

  List<StyleLayer> _layer(
    Map<String, Object?> layer,
    String id, {
    String? sourceLayer,
  }) {
    final type = layer['type'] as String;
    sourceLayer ??= switch (layer['source-layer']) {
      final String name => name,
      _ => throw _Unsupported('it has no source-layer'),
    };
    final rawFilter = layer['filter'];
    final filter = rawFilter == null ? null : _filter(rawFilter);
    final minZoom = (layer['minzoom'] as num?)?.toDouble() ?? 0;
    final maxZoom = (layer['maxzoom'] as num?)?.toDouble() ?? 24;
    final properties = {..._map(layer['layout']), ..._map(layer['paint'])};

    if (type == 'symbol' &&
        properties['text-field'] == null &&
        properties['icon-image'] == null) {
      throw _Unsupported('it has neither text nor an icon');
    }

    // Which of the layer's values that are the same for all its features
    // depend on the feature, and how. Others are worked out for each
    // feature.
    final relevant = _relevant[type]!;
    final perLayer = _perLayer[type]!;
    final discriminators = <_Discriminator>[];
    for (final name in relevant) {
      if (perLayer.contains(name)) _collect(properties[name], discriminators);
    }
    var total = 1;
    var used = 0;
    for (final d in discriminators) {
      if (total * d.cases > _maxScenarios) break;
      total *= d.cases;
      used++;
    }
    if (used < discriminators.length) {
      _warn(
        'Layer "$id" depends on the feature in too many ways; some of its '
        'values use their default.',
      );
      discriminators.length = used;
    }

    // One variant of the layer per group of scenarios that look the same.
    final variants =
        <String, ({Map<String, Object?> values, List<_Scenario> scenarios})>{};
    for (var n = 0; n < total; n++) {
      final scenario = <int>[];
      var rest = n;
      for (final d in discriminators) {
        scenario.add(rest % d.cases);
        rest ~/= d.cases;
      }
      final values = <String, Object?>{
        for (final name in relevant)
          if (properties[name] != null)
            name: perLayer.contains(name)
                ? _reduce(properties[name], discriminators, scenario)
                : properties[name],
      };
      final key = jsonEncode(values);
      (variants[key] ??= (
        values: values,
        scenarios: [],
      )).scenarios.add(scenario);
    }

    final out = <StyleLayer>[];
    var index = 0;
    for (final variant in variants.values) {
      final Filter? scenarioFilter = variants.length == 1
          ? null
          : _scenarioFilter(discriminators, variant.scenarios);
      final combined = switch ((filter, scenarioFilter)) {
        (null, final only) => only,
        (final only, null) => only,
        (final a?, final b?) => Filter.all([a, b]),
      };
      final built = _build(
        type,
        index == 0 ? id : '$id#${index + 1}',
        sourceLayer,
        combined,
        minZoom,
        maxZoom,
        variant.values,
      );
      if (built != null) out.add(built);
      index++;
    }
    return out;
  }

  /// The properties that shape each kind of layer.
  static const _relevant = <String, List<String>>{
    'fill': ['fill-color', 'fill-opacity', 'fill-pattern'],
    'line': [
      'line-color',
      'line-width',
      'line-opacity',
      'line-gap-width',
      'line-cap',
      'line-join',
      'line-dasharray',
      'line-offset',
      'line-pattern',
      'line-gradient',
      'line-trim-offset',
    ],
    'circle': [
      'circle-radius',
      'circle-color',
      'circle-opacity',
      'circle-stroke-width',
      'circle-stroke-color',
      'circle-stroke-opacity',
    ],
    'fill-extrusion': ['fill-extrusion-color', 'fill-extrusion-opacity'],
    'symbol': [
      'text-size',
      'text-color',
      'text-halo-color',
      'text-halo-width',
      'icon-rotate',
      'icon-opacity',
      'text-font',
      'text-transform',
      'text-letter-spacing',
      'text-max-width',
      'text-padding',
      'symbol-placement',
      'text-rotation-alignment',
      'icon-image',
      'icon-size',
      'icon-text-fit',
      'icon-rotation-alignment',
      'icon-pitch-alignment',
      'text-anchor',
    ],
  };

  /// The properties of [_relevant] that have one value for all features of
  /// a layer here: a layer whose value of one of them depends on the
  /// feature is drawn once per case. The others are worked out for each
  /// feature.
  static const _perLayer = <String, Set<String>>{
    'fill': {'fill-pattern'},
    'line': {
      'line-cap',
      'line-join',
      'line-dasharray',
      'line-pattern',
      'line-gradient',
      'line-trim-offset',
    },
    'circle': {},
    'fill-extrusion': {},
    'symbol': {
      'text-font',
      'text-transform',
      'text-letter-spacing',
      'text-max-width',
      'text-padding',
      'symbol-placement',
      'text-rotation-alignment',
      'icon-text-fit',
      'icon-rotation-alignment',
      'icon-pitch-alignment',
      'text-anchor',
    },
  };

  StyleLayer? _build(
    String type,
    String id,
    String sourceLayer,
    Filter? filter,
    double minZoom,
    double maxZoom,
    Map<String, Object?> values,
  ) {
    _layerId = id;
    // Values that may be worked out for each feature, with the default of
    // the style specification where a feature gives none.
    ZoomDouble number(String name, double fallback) {
      _valueName = name;
      return _zoomDouble(values[name], perFeature: fallback) ??
          ZoomDouble(fallback);
    }

    ZoomColor color(String name, Color fallback) {
      _valueName = name;
      return _zoomColor(values[name], perFeature: fallback) ??
          ZoomColor(fallback);
    }

    const black = Color(0xFF000000);

    switch (type) {
      case 'fill':
        return FillStyle(
          id: id,
          sourceLayer: sourceLayer,
          filter: filter,
          minZoom: minZoom,
          maxZoom: maxZoom,
          color: color('fill-color', black),
          opacity: number('fill-opacity', 1),
          pattern: _imageName(values['fill-pattern']),
        );
      case 'circle':
        return CircleStyle(
          id: id,
          sourceLayer: sourceLayer,
          filter: filter,
          minZoom: minZoom,
          maxZoom: maxZoom,
          radius: number('circle-radius', 5),
          color: color('circle-color', black),
          opacity: number('circle-opacity', 1),
          strokeWidth: number('circle-stroke-width', 0),
          strokeColor: color('circle-stroke-color', black),
          strokeOpacity: number('circle-stroke-opacity', 1),
        );
      case 'line':
        final dash = _numbers(values['line-dasharray']);
        var gradient = _lineGradient(values['line-gradient']);
        var trim = switch (values['line-trim-offset']) {
          [final num a, final num b] ||
          [
            'literal',
            [final num a, final num b],
          ] => (a.toDouble(), b.toDouble()),
          _ => null,
        };
        if ((gradient != null || trim != null) && !_lineMetrics) {
          // As in MapLibre: only lines known as a whole know how far
          // along them a point is.
          _warn(
            'Layer "$id": line-gradient and line-trim-offset need a GeoJSON '
            'source with "lineMetrics": true; the line is drawn whole, in '
            'its color.',
          );
          gradient = null;
          trim = null;
        }
        return LineStyle(
          id: id,
          sourceLayer: sourceLayer,
          filter: filter,
          minZoom: minZoom,
          maxZoom: maxZoom,
          color: color('line-color', black),
          width: number('line-width', 1),
          opacity: number('line-opacity', 1),
          gapWidth: values['line-gap-width'] == null
              ? null
              : number('line-gap-width', 0),
          cap: switch (_choice(values['line-cap'])) {
            'round' => LineCap.round,
            'square' => LineCap.square,
            _ => LineCap.butt,
          },
          join: switch (_choice(values['line-join'])) {
            'round' => LineJoin.round,
            'bevel' => LineJoin.bevel,
            _ => LineJoin.miter,
          },
          dash: dash != null && dash.length >= 2 ? [dash[0], dash[1]] : null,
          offset: number('line-offset', 0),
          pattern: _imageName(values['line-pattern']),
          gradient: gradient,
          trim: trim,
        );
      case 'fill-extrusion':
        return _extrusion(id, sourceLayer, filter, minZoom, maxZoom, values);
      default:
        return _symbol(id, sourceLayer, filter, minZoom, maxZoom, values);
    }
  }

  // The height and base of an extrusion, the text of a label and its sort
  // key are read from the whole layer, not per scenario.
  final _extrusionSource = <String, Map<String, Object?>>{};

  StyleLayer _extrusion(
    String id,
    String sourceLayer,
    Filter? filter,
    double minZoom,
    double maxZoom,
    Map<String, Object?> values,
  ) {
    final layer = _layerById(id);
    final paint = _map(layer['paint']);
    final height = paint['fill-extrusion-height'];
    final base = paint['fill-extrusion-base'];
    final heightProperty = _simpleProperty(height);
    final baseProperty = _simpleProperty(base);
    // A height worked out otherwise is an expression for each feature.
    ZoomDouble? computed(String name, Object? value, String? property) {
      if (value == null || property != null || _number(value) != null) {
        return null;
      }
      _valueName = name;
      return _zoomDouble(value, perFeature: 0);
    }

    _valueName = 'fill-extrusion-color';
    final color = _zoomColor(
      values['fill-extrusion-color'],
      perFeature: const Color(0xFF000000),
    );
    _valueName = 'fill-extrusion-opacity';
    final opacity = _zoomDouble(
      values['fill-extrusion-opacity'],
      perFeature: 1,
    );
    return ExtrusionStyle(
      id: id,
      sourceLayer: sourceLayer,
      filter: filter,
      minZoom: minZoom,
      maxZoom: maxZoom,
      color: color ?? const ZoomColor(Color(0xFFD9D0C9)),
      opacity: opacity ?? const ZoomDouble(1),
      heightProperty: heightProperty,
      baseProperty: baseProperty,
      defaultHeight: _number(height) ?? 8,
      height: computed('fill-extrusion-height', height, heightProperty),
      base: computed('fill-extrusion-base', base, baseProperty),
    );
  }

  /// The feature property [value] reads as it is, as a number: `["get",
  /// key]`, an identity function, or such a property that the value grows
  /// to with the zoom (buildings that rise as the map zooms in rise here by
  /// themselves). Null for anything else.
  static String? _simpleProperty(Object? value) {
    String? direct(Object? v) => switch (v) {
      ['get', final String key] => key,
      ['to-number' || 'number', ['get', final String key]] => key,
      {'property': final String key, 'type': 'identity'} => key,
      _ => null,
    };
    final key = direct(value);
    if (key != null || value is! List || value.length < 4) return key;
    bool isZoom(Object? input) =>
        input is List && input.length == 1 && input.first == 'zoom';
    final Iterable<Object?> outputs;
    if (value.first == 'interpolate' && isZoom(value[2])) {
      outputs = [for (var i = 4; i < value.length; i += 2) value[i]];
    } else if (value.first == 'step' && isZoom(value[1])) {
      outputs = [for (var i = 2; i < value.length; i += 2) value[i]];
    } else {
      return null;
    }
    String? found;
    for (final output in outputs) {
      if (output is num) continue;
      final key = direct(output);
      if (key == null || (found != null && key != found)) return null;
      found = key;
    }
    return found;
  }

  Map<String, Object?> _layerById(String id) {
    final plain = id.contains('#') ? id.substring(0, id.indexOf('#')) : id;
    return _extrusionSource[plain] ??= () {
      for (final layer in (json['layers'] as List)) {
        if (layer is Map<String, Object?> && '${layer['id']}' == plain) {
          return layer;
        }
      }
      return const <String, Object?>{};
    }();
  }

  StyleLayer? _symbol(
    String id,
    String sourceLayer,
    Filter? filter,
    double minZoom,
    double maxZoom,
    Map<String, Object?> values,
  ) {
    final layer = _layerById(id);
    final layout = _map(layer['layout']);
    _valueName = 'text-field';
    final text = _labelText(layout['text-field']);
    _valueName = 'icon-image';
    final iconValue = values['icon-image'];
    final icon = _imageName(iconValue);
    final iconExpression = iconValue == null || icon != null
        ? null
        : _expression(iconValue, tokens: true, interpolatable: false);
    final hasText = text.properties.isNotEmpty || text.expression != null;
    if (!hasText && icon == null && iconExpression == null) return null;
    final placement = _choice(values['symbol-placement']);
    final alongLine = placement == 'line' || placement == 'line-center';
    // Road shields: placed along the road, but facing the reader.
    final facesScreen = !hasText
        ? _choice(values['icon-rotation-alignment']) == 'viewport'
        : _choice(values['text-rotation-alignment']) == 'viewport';
    final fontStack = [
      for (final font in _list(values['text-font']) ?? const <Object?>[])
        '$font',
    ];
    final families = _families(fontStack);
    final fonts = [
      for (final font in fontStack) ...[
        font.toLowerCase(),
        // "Extra Bold" is "ExtraBold".
        font.toLowerCase().replaceAll(' ', ''),
      ],
    ].join(' ');
    final weight = fonts.contains('black') || fonts.contains('heavy')
        ? 900
        : fonts.contains('extrabold')
        ? 800
        : fonts.contains('semibold') || fonts.contains('demibold')
        ? 600
        : fonts.contains('bold')
        ? 700
        : fonts.contains('medium')
        ? 500
        : fonts.contains('light')
        ? 300
        : 400;
    final sortValue = layout['symbol-sort-key'];
    final sortProperty = _simpleProperty(sortValue);
    _valueName = 'symbol-sort-key';
    // Features without a sort key are placed after those with one.
    final sortKey = sortValue == null || sortProperty != null
        ? null
        : _zoomDouble(sortValue, perFeature: 1e6);
    ZoomDouble number(String name, double fallback) {
      _valueName = name;
      return _zoomDouble(values[name], perFeature: fallback) ??
          ZoomDouble(fallback);
    }

    ZoomColor color(String name, Color fallback) {
      _valueName = name;
      return _zoomColor(values[name], perFeature: fallback) ??
          ZoomColor(fallback);
    }

    // A label here is the icon and the text together: it shows over others
    // only when each part it has may, and keeps others away unless each
    // part ignores placement. "*-overlap" replaces "*-allow-overlap";
    // "cooperative" is read as "never".
    final hasIcon = icon != null || iconExpression != null;
    bool overlaps(String part) => switch (_choice(layout['$part-overlap'])) {
      'always' => true,
      'never' || 'cooperative' => false,
      _ => _choice(layout['$part-allow-overlap']) == true,
    };
    bool ignores(String part) =>
        _choice(layout['$part-ignore-placement']) == true;
    SymbolAlignment alignment(String name) => switch (_choice(values[name])) {
      'map' => SymbolAlignment.map,
      'viewport' => SymbolAlignment.viewport,
      _ => SymbolAlignment.auto,
    };
    return SymbolStyle(
      id: id,
      sourceLayer: sourceLayer,
      filter: filter,
      minZoom: minZoom,
      maxZoom: maxZoom,
      textProperties: text.properties,
      text: text.expression,
      placement: alongLine ? SymbolPlacement.line : SymbolPlacement.point,
      size: number('text-size', 16),
      color: color('text-color', const Color(0xFF000000)),
      haloColor: color('text-halo-color', const Color(0x00000000)),
      haloWidth: number('text-halo-width', 0),
      fontWeight: weight,
      italic: fonts.contains('italic') || fonts.contains('oblique'),
      fontFamily: families.isEmpty ? null : families.first,
      fontFamilyFallback: families.length < 2 ? null : families.sublist(1),
      uppercase: _choice(values['text-transform']) == 'uppercase',
      letterSpacing: _zoomDouble(values['text-letter-spacing'])?.at(12) ?? 0,
      maxWidthEms: _zoomDouble(values['text-max-width'])?.at(12) ?? 10,
      padding: _zoomDouble(values['text-padding'])?.at(12) ?? 2,
      sortProperty: sortProperty,
      sortKey: sortKey,
      iconImage: icon,
      icon: iconExpression,
      iconSize: number('icon-size', 1),
      iconRotate: number('icon-rotate', 0),
      iconOpacity: number('icon-opacity', 1),
      iconRotationAlignment: alignment('icon-rotation-alignment'),
      iconPitchAlignment: alignment('icon-pitch-alignment'),
      iconTextFit: switch (_choice(values['icon-text-fit'])) {
        null || 'none' => false,
        _ => true,
      },
      // Unless the style moves the text off the anchor, it lies on the
      // icon; styles hang it below with a "top" anchor.
      textOverIcon: switch (_choice(values['text-anchor'])) {
        null || 'center' => true,
        _ => false,
      },
      upright: alongLine && facesScreen,
      allowOverlap:
          (!hasText || overlaps('text')) && (!hasIcon || overlaps('icon')),
      ignorePlacement:
          (!hasText || ignores('text')) && (!hasIcon || ignores('icon')),
    );
  }

  /// One of a property's named choices (`line`, `viewport`, `uppercase`).
  /// A choice that changes with the zoom is read as the one for the closest
  /// zooms, since a layer here has one choice for all of them.
  Object? _choice(Object? value) {
    if (value is Map) {
      final stops = value['stops'];
      if (stops is List && stops.isNotEmpty) {
        final last = stops.last;
        if (last is List && last.length == 2) return _choice(last[1]);
      }
      return null;
    }
    if (value is List && value.isNotEmpty) {
      return switch (value.first) {
        'step' || 'interpolate' when value.length >= 3 => _choice(value.last),
        'literal' when value.length == 2 => _choice(value[1]),
        _ => null,
      };
    }
    return value;
  }

  /// The name of a sprite image as [value] gives it, with `{property}` for
  /// the parts read from the feature; null when it is not that simple and
  /// is worked out as an expression instead.
  String? _imageName(Object? value) {
    if (value is String) return value.isEmpty ? null : value;
    if (value is! List || value.isEmpty) return null;
    switch (value.first) {
      case 'get' when value.length == 2 && value[1] is String:
        return '{${value[1]}}';
      case 'literal' || 'image' || 'to-string' || 'string'
          when value.length == 2:
        final inner = value[1];
        // A text in an expression is the text itself, without tokens.
        if (inner is String) return inner.contains('{') ? null : inner;
        return _imageName(inner);
      case 'concat':
        final parts = [
          for (final part in value.skip(1))
            part is String && part.contains('{') ? null : _imageName(part),
        ];
        if (parts.isEmpty || parts.contains(null)) return null;
        return parts.join();
    }
    return null;
  }

  /// What a `text-field` shows: the feature properties it reads, in the
  /// order it prefers them, where it shows the first of them a feature
  /// has; or else the expression that works the text out.
  ({List<String> properties, Expression? expression}) _labelText(
    Object? field,
  ) {
    const none = (properties: <String>[], expression: null);
    if (field == null) return none;
    final names = _textProperties(field);
    if (names != null) {
      final out = <String>[];
      for (final name in names) {
        final preferred = language;
        if (preferred != null && name.startsWith('name')) {
          final localized = 'name:$preferred';
          if (!out.contains(localized)) out.add(localized);
        }
        if (!out.contains(name)) out.add(name);
      }
      return (properties: out, expression: null);
    }
    var json = field is Map
        ? _legacyFunction(field, tokens: true, interpolatable: false)
        : field is String
        ? _tokenString(field)
        : field;
    if (json == null) {
      _warn('$_where the text is not read.');
      return none;
    }
    // A name is shown in the language asked for, where the feature has it.
    final preferred = language;
    if (preferred != null && _readsName(json)) {
      json = [
        'coalesce',
        ['get', 'name:$preferred'],
        json,
      ];
    }
    return (properties: const [], expression: _expression(json));
  }

  /// The feature properties a `text-field` reads when it shows the first
  /// of them a feature has: one token, `["get", name]`, or a `coalesce` of
  /// them. Null when it works its text out otherwise.
  static List<String>? _textProperties(Object? field) {
    switch (field) {
      case final String text:
        final match = RegExp(r'^\{([^{}]+)\}$').firstMatch(text);
        return match == null ? null : [match.group(1)!];
      case ['get', final String key]:
        return [key];
      case ['to-string' || 'string', final inner]:
        return field[1] is String ? null : _textProperties(inner);
      case ['format', final inner] || ['format', final inner, Map()]:
        return inner is String ? null : _textProperties(inner);
      case ['coalesce', ...final values] when values.isNotEmpty:
        final out = <String>[];
        for (final value in values) {
          if (value is String) return null;
          final names = _textProperties(value);
          if (names == null) return null;
          out.addAll(names);
        }
        return out;
    }
    return null;
  }

  /// Whether [json] reads a property whose name starts with `name`.
  static bool _readsName(Object? json) => switch (json) {
    ['get', final String key, ...] => key.startsWith('name'),
    final List list => list.any(_readsName),
    final Map map => map.values.any(_readsName),
    _ => false,
  };

  /// A text with `{property}` tokens as the expression MapLibre makes of
  /// it: the values of the properties in their places, nothing for those
  /// a feature lacks.
  static Object _tokenString(String text) {
    final tokens = RegExp(r'\{([^{}]+)\}');
    if (!tokens.hasMatch(text)) return text;
    final parts = <Object>[];
    var at = 0;
    for (final match in tokens.allMatches(text)) {
      if (match.start > at) parts.add(text.substring(at, match.start));
      parts.add(['get', match.group(1)!]);
      at = match.end;
    }
    if (at < text.length) parts.add(text.substring(at));
    return ['concat', ...parts];
  }

  /// A function of the old syntax (`{"property": ..., "stops": ...}`) as
  /// an expression, or null when it cannot be read. [tokens] replaces
  /// `{property}` in its texts; [interpolatable] is whether its outputs are
  /// numbers or colors, which makes `exponential` the default type.
  Object? _legacyFunction(
    Map value, {
    bool tokens = false,
    bool interpolatable = true,
  }) {
    Object? output(Object? v) => switch (v) {
      final String text when tokens => _tokenString(text),
      final List list => ['literal', list],
      final Map map => ['literal', map],
      _ => v,
    };
    final property = value['property'];
    final fallback = value['default'];
    final type =
        value['type'] as String? ??
        (interpolatable ? 'exponential' : 'interval');
    if (type == 'identity') {
      if (property is! String) return null;
      final get = ['get', property];
      return fallback == null ? get : ['coalesce', get, output(fallback)];
    }
    final stops = value['stops'];
    if (stops is! List || stops.isEmpty) return null;
    final base = value['base'] is num ? value['base'] as num : 1;
    final curve = base == 1 ? ['linear'] : ['exponential', base];
    // The function of [input] over [pairs] of input and output.
    Object? over(Object input, List<(Object?, Object?)> pairs) {
      switch (type) {
        case 'categorical':
          if (pairs.every((p) => p.$1 is String || p.$1 is num)) {
            return [
              'match',
              input,
              for (final (label, out) in pairs) ...[label, output(out)],
              output(fallback),
            ];
          }
          return [
            'case',
            for (final (label, out) in pairs) ...[
              ['==', input, label],
              output(out),
            ],
            output(fallback),
          ];
        case 'interval':
          if (!pairs.every((p) => p.$1 is num)) return null;
          return [
            'step',
            input,
            output(pairs.first.$2),
            for (final (at, out) in pairs.skip(1)) ...[at, output(out)],
          ];
        case 'exponential':
          if (!pairs.every((p) => p.$1 is num)) return null;
          return [
            'interpolate',
            curve,
            input,
            for (final (at, out) in pairs) ...[at, output(out)],
          ];
      }
      return null;
    }

    final pairs = <(Object?, Object?)>[
      for (final stop in stops)
        if (stop is List && stop.length == 2) (stop[0], stop[1]),
    ];
    if (pairs.length != stops.length) return null;
    if (property is! String) return over(['zoom'], pairs);
    final get = ['get', property];
    if (pairs.first.$1 is! Map) {
      final function = over(get, pairs);
      // Where the property is no number, the default.
      if (function == null || fallback == null || type == 'categorical') {
        return function;
      }
      return [
        'case',
        [
          '==',
          ['typeof', get],
          'number',
        ],
        function,
        output(fallback),
      ];
    }
    // A function of the zoom and the property: one of the property per
    // zoom, and between the zooms as the type says.
    final byZoom = <num, List<(Object?, Object?)>>{};
    for (final (key, out) in pairs) {
      if (key is! Map || key['zoom'] is! num) return null;
      (byZoom[key['zoom'] as num] ??= []).add((key['value'], out));
    }
    final zooms = byZoom.keys.toList()..sort();
    final inner = [for (final zoom in zooms) over(get, byZoom[zoom]!)];
    if (inner.contains(null)) return null;
    if (type == 'exponential') {
      return [
        'interpolate',
        curve,
        ['zoom'],
        for (var i = 0; i < zooms.length; i++) ...[zooms[i], inner[i]],
      ];
    }
    return [
      'step',
      ['zoom'],
      inner.first,
      for (var i = 1; i < zooms.length; i++) ...[zooms[i], inner[i]],
    ];
  }

  /// The layer whose values are being read, and the value, for warnings.
  String? _layerId;
  String? _valueName;

  String get _where {
    final parts = [
      if (_layerId != null) 'Layer "$_layerId"',
      if (_valueName != null) '"$_valueName"',
    ];
    return parts.isEmpty ? 'A value:' : '${parts.join(', ')}:';
  }

  /// [value] as an expression; null, and a warning that says why, where it
  /// cannot be read. A function of the old syntax is read as MapLibre
  /// reads it; with [tokens] so are `{property}` tokens in texts.
  Expression? _expression(
    Object? value, {
    bool tokens = false,
    bool interpolatable = true,
  }) {
    var json = value;
    if (json is Map) {
      json = _legacyFunction(
        json,
        tokens: tokens,
        interpolatable: interpolatable,
      );
    } else if (tokens && json is String) {
      json = _tokenString(json);
    }
    if (json == null) {
      _warn('$_where its function is not read; it uses its default.');
      return null;
    }
    final Expression expression;
    try {
      expression = Expression.fromJson(json);
    } on ArgumentError catch (error) {
      _warn('$_where ${error.message} It uses its default.');
      return null;
    }
    // A value that is the same for every feature and zoom and fails, fails
    // everywhere.
    if (!expression.dependsOnFeature && !expression.readsZoom) {
      try {
        expression.evaluate();
      } on ExpressionException catch (error) {
        _warn('$_where ${error.message} It uses its default.');
        return null;
      }
    }
    return expression;
  }

  // ------------------------------------------------- feature-dependent values

  /// The input of a `match`: a property name, or `$type` for the geometry.
  static String? _matchKey(Object? input) {
    if (input is! List || input.isEmpty) return null;
    switch (input.first) {
      case 'get' when input.length == 2 && input[1] is String:
        return input[1] as String;
      case 'geometry-type':
        return r'$type';
      case 'to-string' || 'to-number' || 'string' || 'number'
          when input.length == 2:
        return _matchKey(input[1]);
    }
    return null;
  }

  _Discriminator _keyed(List<_Discriminator> into, String key) {
    for (final d in into) {
      if (d.key == key) return d;
    }
    final created = _Discriminator.key(key);
    into.add(created);
    return created;
  }

  /// Finds the `match` and `case` expressions in [value] and notes what they
  /// tell apart.
  void _collect(Object? value, List<_Discriminator> into) {
    if (value is Map) {
      final property = value['property'];
      final stops = value['stops'];
      if (property is String && stops is List && value['type'] != 'identity') {
        final d = _keyed(into, property);
        for (final stop in stops) {
          if (stop is List && stop.length == 2 && stop[0] != null) {
            if (!d.values.contains(stop[0])) d.values.add(stop[0] as Object);
          }
        }
      }
      if (stops is List) {
        for (final stop in stops) {
          if (stop is List && stop.length == 2) _collect(stop[1], into);
        }
      }
      return;
    }
    if (value is! List || value.isEmpty) return;
    if (value.first == 'match' && value.length >= 5) {
      final key = _matchKey(value[1]);
      if (key != null) {
        final d = _keyed(into, key);
        for (var i = 2; i + 1 < value.length; i += 2) {
          final labels = value[i] is List ? value[i] as List : [value[i]];
          for (final label in labels) {
            if (label != null && !d.values.contains(label)) {
              d.values.add(label as Object);
            }
          }
        }
      }
    } else if (value.first == 'case' && value.length >= 4) {
      for (var i = 1; i + 1 < value.length; i += 2) {
        final condition = value[i] as Object;
        final known = into.any(
          (d) =>
              d.condition != null &&
              jsonEncode(d.condition) == jsonEncode(condition),
        );
        if (known) continue;
        try {
          _filter(condition);
          into.add(_Discriminator.condition(condition));
        } on _Unsupported {
          // Stays undecided: the branch is never taken.
        }
      }
    }
    for (final child in value.skip(1)) {
      _collect(child, into);
    }
  }

  /// [value] with every `match` and `case` replaced by the branch that
  /// [scenario] takes.
  Object? _reduce(
    Object? value,
    List<_Discriminator> discriminators,
    _Scenario scenario,
  ) {
    Object? choiceOf(String key) {
      for (var i = 0; i < discriminators.length; i++) {
        final d = discriminators[i];
        if (d.key != key) continue;
        return scenario[i] < d.values.length ? d.values[scenario[i]] : null;
      }
      return null;
    }

    if (value is Map) {
      final property = value['property'];
      final stops = value['stops'];
      if (property is String && stops is List && value['type'] != 'identity') {
        final chosen = choiceOf(property);
        for (final stop in stops) {
          if (stop is List && stop.length == 2 && stop[0] == chosen) {
            return _reduce(stop[1], discriminators, scenario);
          }
        }
        return _reduce(value['default'], discriminators, scenario);
      }
      if (stops is List) {
        return {
          ...value,
          'stops': [
            for (final stop in stops)
              if (stop is List && stop.length == 2)
                [stop[0], _reduce(stop[1], discriminators, scenario)]
              else
                stop,
          ],
        };
      }
      return value;
    }
    if (value is! List || value.isEmpty) return value;
    if (value.first == 'match' && value.length >= 5) {
      final key = _matchKey(value[1]);
      final chosen = key == null ? null : choiceOf(key);
      if (chosen != null) {
        for (var i = 2; i + 1 < value.length; i += 2) {
          final labels = value[i] is List ? value[i] as List : [value[i]];
          if (labels.contains(chosen)) {
            return _reduce(value[i + 1], discriminators, scenario);
          }
        }
      }
      return _reduce(value.last, discriminators, scenario);
    }
    if (value.first == 'case' && value.length >= 4) {
      for (var i = 1; i + 1 < value.length; i += 2) {
        final encoded = jsonEncode(value[i]);
        for (var d = 0; d < discriminators.length; d++) {
          final condition = discriminators[d].condition;
          if (condition == null || jsonEncode(condition) != encoded) continue;
          if (scenario[d] == 0) {
            return _reduce(value[i + 1], discriminators, scenario);
          }
        }
      }
      return _reduce(value.last, discriminators, scenario);
    }
    return [
      value.first,
      for (final child in value.skip(1))
        _reduce(child, discriminators, scenario),
    ];
  }

  /// The filter that selects the features of [scenarios].
  Filter _scenarioFilter(
    List<_Discriminator> discriminators,
    List<_Scenario> scenarios,
  ) {
    Filter one(_Discriminator d, int choice) {
      final condition = d.condition;
      if (condition != null) {
        final filter = _filter(condition);
        return choice == 0 ? filter : Filter.not(filter);
      }
      final key = d.key!;
      if (key == r'$type') {
        if (choice < d.values.length) return _geometry(d.values[choice]);
        return Filter.not(Filter.any([for (final v in d.values) _geometry(v)]));
      }
      return choice < d.values.length
          ? Filter.eq(key, d.values[choice])
          : Filter.notIn(key, d.values);
    }

    if (discriminators.length == 1) {
      // The common case, written compactly.
      final d = discriminators.single;
      final choices = {for (final s in scenarios) s[0]};
      final key = d.key;
      if (key != null && key != r'$type') {
        if (!choices.contains(d.values.length)) {
          return Filter.isIn(key, [for (final c in choices) d.values[c]]);
        }
        return Filter.notIn(key, [
          for (var i = 0; i < d.values.length; i++)
            if (!choices.contains(i)) d.values[i],
        ]);
      }
      return Filter.any([for (final c in choices) one(d, c)]);
    }
    return Filter.any([
      for (final scenario in scenarios)
        Filter.all([
          for (var i = 0; i < discriminators.length; i++)
            one(discriminators[i], scenario[i]),
        ]),
    ]);
  }

  // ------------------------------------------------------------------ values

  /// The font families of the app for a font stack of the style; empty
  /// when labels use the font of the platform.
  List<String> _families(List<String> stack) {
    final fonts = this.fonts;
    if (fonts == null) return const [];
    final families = <String>[];
    for (final name in stack) {
      final family = styleFontFamily(name);
      final mapped =
          fonts[name.trim().toLowerCase()] ??
          fonts[family.toLowerCase()] ??
          family;
      if (mapped.isNotEmpty && !families.contains(mapped)) families.add(mapped);
    }
    return families;
  }

  static List<Object?>? _list(Object? value) {
    if (value is List && value.length == 2 && value.first == 'literal') {
      return value[1] is List ? value[1] as List : null;
    }
    return value is List ? value : null;
  }

  List<double>? _numbers(Object? value) {
    final list = _list(value);
    if (list == null) return null;
    final out = <double>[];
    for (final item in list) {
      final n = _number(item);
      if (n == null) return null;
      out.add(n);
    }
    return out;
  }

  /// [value] as a number, if it is one or computes one from constants.
  double? _number(Object? value) {
    if (value is num) return value.toDouble();
    if (value is! List || value.isEmpty) return null;
    final arguments = [for (final a in value.skip(1)) _number(a)];
    if (arguments.isEmpty || arguments.contains(null)) return null;
    final numbers = arguments.cast<double>();
    switch (value.first) {
      case 'literal' || 'number' || 'to-number':
        return numbers.first;
      case '+':
        return numbers.fold<double>(0, (a, b) => a + b);
      case '*':
        return numbers.fold<double>(1, (a, b) => a * b);
      case '-':
        return numbers.length == 1 ? -numbers[0] : numbers[0] - numbers[1];
      case '/' when numbers.length == 2:
        return numbers[0] / numbers[1];
    }
    return null;
  }

  /// The zoom stops of [value] with outputs converted by [convert]; null
  /// when [value] is not a function of the zoom alone.
  ({List<(double, T)> stops, double base})? _stops<T>(
    Object? value,
    T? Function(Object? output) convert,
  ) {
    final stops = <(double, T)>[];
    var base = 1.0;
    if (value is Map) {
      final list = value['stops'];
      if (list is! List || value['property'] != null) return null;
      // A zoom function interpolates (exponential, the default here) or
      // keeps the output of a stop up to the next one (interval).
      final type = value['type'] ?? 'exponential';
      if (type != 'exponential' && type != 'interval') return null;
      base = (value['base'] as num?)?.toDouble() ?? 1;
      T? previous;
      for (final stop in list) {
        if (stop is! List || stop.length != 2 || stop[0] is! num) return null;
        final output = convert(stop[1]);
        if (output == null) return null;
        final zoom = (stop[0] as num).toDouble();
        // A jump: the old output right up to the stop.
        if (type == 'interval' && previous != null) {
          stops.add((zoom - 1e-6, previous));
        }
        stops.add((zoom, output));
        previous = output;
      }
      return stops.isEmpty ? null : (stops: stops, base: base);
    }
    if (value is! List || value.length < 4) return null;
    bool isZoom(Object? input) =>
        input is List && input.length == 1 && input.first == 'zoom';
    switch (value.first) {
      case 'interpolate' || 'interpolate-hcl' || 'interpolate-lab'
          when isZoom(value[2]) && value.length.isOdd:
        final kind = value[1];
        if (kind is List && kind.length == 2 && kind.first == 'exponential') {
          base = (kind[1] as num?)?.toDouble() ?? 1;
        }
        for (var i = 3; i + 1 < value.length; i += 2) {
          final output = convert(value[i + 1]);
          if (value[i] is! num || output == null) return null;
          stops.add(((value[i] as num).toDouble(), output));
        }
      case 'step' when isZoom(value[1]) && value.length.isOdd:
        var previous = convert(value[2]);
        if (previous == null) return null;
        for (var i = 3; i + 1 < value.length; i += 2) {
          final output = convert(value[i + 1]);
          if (value[i] is! num || output == null) return null;
          final zoom = (value[i] as num).toDouble();
          // A jump: the old value right up to the step.
          stops
            ..add((zoom - 1e-6, previous as T))
            ..add((zoom, output));
          previous = output;
        }
      default:
        return null;
    }
    return stops.isEmpty ? null : (stops: stops, base: base);
  }

  /// [value] as a number of the zoom, or worked out for each feature by
  /// an expression where [perFeature] is given: the default where a
  /// feature has none. Without [perFeature] a value that depends on the
  /// feature is not read.
  ZoomDouble? _zoomDouble(Object? value, {double? perFeature}) {
    if (value == null) return null;
    final constant = _number(value);
    if (constant != null) return ZoomDouble(constant);
    final function = _stops<double>(value, _number);
    if (function != null) {
      return ZoomDouble.stops(function.stops, base: function.base);
    }
    // A zoom function scaled by a constant.
    if (value is List && value.length == 3) {
      final a = _number(value[1]), b = _number(value[2]);
      final scaled = _stops<double>(a == null ? value[1] : value[2], _number);
      final factor = a ?? b;
      if (scaled != null && factor != null) {
        final op = value.first;
        if (op == '*' || (op == '/' && b != null)) {
          return ZoomDouble.stops([
            for (final (z, v) in scaled.stops)
              (z, op == '*' ? v * factor : v / factor),
          ], base: scaled.base);
        }
      }
    }
    final expression = _expression(value);
    if (expression == null) return null;
    if (perFeature == null && expression.dependsOnFeature) {
      _warn('A value that depends on the feature uses its default.');
      return null;
    }
    return ZoomDouble.expression(expression, fallback: perFeature ?? 0);
  }

  Color? _color(Object? value) {
    if (value is String) return parseCssColor(value);
    if (value is! List || value.isEmpty) return null;
    switch (value.first) {
      case 'literal' || 'to-color' when value.length >= 2:
        return _color(value[1]);
      case 'rgb' || 'rgba':
        final parts = [for (final v in value.skip(1)) _number(v)];
        if (parts.length < 3 || parts.contains(null)) return null;
        return Color.fromARGB(
          ((parts.length > 3 ? parts[3]! : 1.0).clamp(0.0, 1.0) * 255).round(),
          parts[0]!.round().clamp(0, 255),
          parts[1]!.round().clamp(0, 255),
          parts[2]!.round().clamp(0, 255),
        );
    }
    return null;
  }

  /// [value] as a color of the zoom, or worked out for each feature by an
  /// expression where [perFeature] is given: the default where a feature
  /// has none. Without [perFeature] a color that depends on the feature is
  /// not read.
  ZoomColor? _zoomColor(Object? value, {Color? perFeature}) {
    if (value == null) return null;
    final constant = _color(value);
    if (constant != null) return ZoomColor(constant);
    final function = _stops<Color>(value, _color);
    if (function != null) return ZoomColor.stops(function.stops);
    // A text that is no color.
    if (value is String) return null;
    final expression = _expression(value);
    if (expression == null) return null;
    if (perFeature == null && expression.dependsOnFeature) {
      _warn('A color that depends on the feature uses its default.');
      return null;
    }
    return ZoomColor.expression(
      expression,
      fallback: perFeature ?? const Color(0xFF000000),
    );
  }

  // ----------------------------------------------------------------- filters

  static Filter _geometry(Object? name) => Filter.geometry(switch (name) {
    'Point' || 'MultiPoint' => GeometryType.point,
    'LineString' || 'MultiLineString' => GeometryType.lineString,
    'Polygon' || 'MultiPolygon' => GeometryType.polygon,
    _ => throw _Unsupported('unknown geometry type "$name"'),
  });

  /// What a filter operand refers to: a property name, or `$type`.
  static String? _operandKey(Object? operand) {
    if (operand is String) return operand;
    return _matchKey(operand);
  }

  static Object? _constant(Object? operand) {
    if (operand is num || operand is String || operand is bool) return operand;
    if (operand is List && operand.length == 2 && operand.first == 'literal') {
      return operand[1];
    }
    return null;
  }

  /// [filter] as a filter. One in the old syntax is read as it always was;
  /// one written as an expression becomes the filters of the package where
  /// they decide exactly as MapLibre does ([_exactFilter]), and a
  /// [Filter.expression] otherwise.
  Filter _filter(Object? filter) {
    if (!_isExpressionFilter(filter)) return _nativeFilter(filter);
    final exact = _exactFilter(filter);
    if (exact != null) return exact;
    try {
      return Filter.expression(Expression.fromJson(filter));
    } on ArgumentError catch (error) {
      throw _Unsupported('its filter is not read: ${error.message}');
    }
  }

  /// [filter], written as an expression, as the filters of the package
  /// where they decide exactly as MapLibre does; null where they cannot.
  ///
  /// A part of an expression that fails (`["<", ["get", "x"], 5]` where
  /// `x` is no number) makes the whole filter leave the feature out; a
  /// filter of the package cannot fail, it is false. That is the same at
  /// the top and inside `all`, where a false part leaves the feature out
  /// too, but not below `any` and `!` ([strict]): there only parts that
  /// never fail are read, comparisons of a property, the geometry type or
  /// the feature state with a text, number or boolean by `==` and `!=`,
  /// `has`, and `in` and `match` over lists of them.
  static Filter? _exactFilter(Object? filter, {bool strict = false}) {
    if (filter == true) return const Filter.all([]);
    if (filter == false) return const Filter.any([]);
    if (filter is! List || filter.isEmpty) return null;
    final args = filter.sublist(1);
    List<Filter>? parts({required bool strict}) {
      final out = <Filter>[];
      for (final arg in args) {
        final part = _exactFilter(arg, strict: strict);
        if (part == null) return null;
        out.add(part);
      }
      return out;
    }

    switch (filter.first) {
      case 'all':
        final all = parts(strict: strict);
        return all == null ? null : Filter.all(all);
      case 'any':
        final any = parts(strict: true);
        return any == null ? null : Filter.any(any);
      case '!' when args.length == 1:
        final inner = _exactFilter(args.single, strict: true);
        return inner == null ? null : Filter.not(inner);
      case 'has' when args.length == 1 && args.single is String:
        return Filter.has(args.single as String);
      // ["boolean", ["feature-state", key], false]: where the state is true.
      case 'boolean'
          when args.length >= 2 && args.skip(1).every((a) => a == false):
        final key = _stateKey(args.first);
        if (key != null) return Filter.state(key);
        return _exactFilter(args.first, strict: strict);
      case 'boolean' when args.length == 1:
        return _exactFilter(args.single, strict: strict);
      // Fails where the state is not a boolean, which leaves the feature
      // out, as Filter.state does.
      case 'feature-state'
          when !strict && args.length == 1 && args.single is String:
        return Filter.state(args.single as String);
      case final String op when op == '==' || op == '!=':
        if (args.length != 2) return null;
        return _exactEquality(op, args[0], args[1]) ??
            _exactEquality(op, args[1], args[0]);
      // Fails where the property is no number, which leaves the feature
      // out, as the filters of the package do.
      case final String op
          when !strict && const {'<', '<=', '>', '>='}.contains(op):
        if (args.length != 2) return null;
        if (args[0] case ['get', final String key]) {
          if (_literal(args[1]) case final num value) {
            return _order(op, key, value);
          }
        }
        if (args[1] case ['get', final String key]) {
          if (_literal(args[0]) case final num value) {
            final swapped = switch (op) {
              '<' => '>',
              '<=' => '>=',
              '>' => '<',
              _ => '<=',
            };
            return _order(swapped, key, value);
          }
        }
        return null;
      case 'in' when args.length == 2:
        final haystack = _literalList(args[1]);
        if (haystack == null) return null;
        return switch (args[0]) {
          ['get', final String key] => Filter.isIn(key, haystack),
          ['geometry-type'] => Filter.any([
            for (final value in haystack) _geometryIs(value),
          ]),
          _ => null,
        };
      case 'match' when args.length >= 4 && args.length.isEven:
        final fallback = args.last;
        if (fallback is! bool) return null;
        final yes = <Object>[], no = <Object>[];
        for (var i = 1; i + 1 < args.length; i += 2) {
          final output = args[i + 1];
          if (output is! bool) return null;
          final label = args[i];
          final labels = label is List ? label : [label];
          if (labels.isEmpty || !labels.every((l) => l is String || l is num)) {
            return null;
          }
          (output ? yes : no).addAll(labels.cast<Object>());
        }
        switch (args[0]) {
          case ['get', final String key]:
            return fallback ? Filter.notIn(key, no) : Filter.isIn(key, yes);
          case ['geometry-type']:
            if (!fallback) {
              return Filter.any([for (final v in yes) _geometryIs(v)]);
            }
            return Filter.not(Filter.any([for (final v in no) _geometryIs(v)]));
        }
        return null;
    }
    return null;
  }

  /// `==` or `!=` ([op]) of [operand] and the literal [value], where they
  /// never fail; null for others.
  static Filter? _exactEquality(String op, Object? operand, Object? value) {
    final literal = _literal(value);
    if (literal == null) return null;
    final equal = op == '==';
    switch (operand) {
      case ['get', final String key]:
        return equal ? Filter.eq(key, literal) : Filter.notEq(key, literal);
      case ['geometry-type']:
        final filter = _geometryIs(literal);
        return equal ? filter : Filter.not(filter);
      case ['feature-state', final String key]:
        final filter = Filter.state(key, literal);
        return equal ? filter : Filter.not(filter);
    }
    return null;
  }

  /// Whether the geometry type is [name], as MapLibre's `geometry-type`
  /// names the features of vector tiles: `Point`, `LineString`, `Polygon`
  /// (never `Multi...`) or `Unknown`.
  static Filter _geometryIs(Object? name) => switch (name) {
    'Point' => const Filter.geometry(GeometryType.point),
    'LineString' => const Filter.geometry(GeometryType.lineString),
    'Polygon' => const Filter.geometry(GeometryType.polygon),
    'Unknown' => const Filter.geometry(GeometryType.unknown),
    _ => const Filter.any([]),
  };

  static Filter _order(String op, String key, num value) => switch (op) {
    '<' => Filter.lt(key, value),
    '<=' => Filter.lte(key, value),
    '>' => Filter.gt(key, value),
    _ => Filter.gte(key, value),
  };

  /// A text, number or boolean, plain or as `["literal", value]`.
  static Object? _literal(Object? value) {
    final plain = value is List && value.length == 2 && value[0] == 'literal'
        ? value[1]
        : value;
    return plain is String || plain is num || plain is bool ? plain : null;
  }

  /// A `["literal", [...]]` of texts, numbers and booleans.
  static List<Object>? _literalList(Object? value) {
    if (value is! List || value.length != 2 || value[0] != 'literal') {
      return null;
    }
    final list = value[1];
    if (list is! List) return null;
    if (!list.every((v) => v is String || v is num || v is bool)) return null;
    return list.cast<Object>();
  }

  /// Whether [filter] is written as an expression rather than in the old
  /// syntax, as MapLibre tells them apart.
  static bool _isExpressionFilter(Object? filter) {
    if (filter is bool) return true;
    if (filter is! List || filter.isEmpty) return false;
    final arguments = filter.length - 1;
    switch (filter.first) {
      case 'has':
        return arguments >= 1 && filter[1] != r'$id' && filter[1] != r'$type';
      case 'in':
        return arguments >= 2 && (filter[1] is! String || filter[2] is List);
      case '!in' || '!has' || 'none':
        return false;
      case '==' || '!=' || '>' || '>=' || '<' || '<=':
        return arguments != 2 || filter[1] is List || filter[2] is List;
      case 'any' || 'all':
        return filter
            .skip(1)
            .every((part) => part is bool || _isExpressionFilter(part));
    }
    return true;
  }

  Filter _nativeFilter(Object? expression) {
    if (expression == true) return const Filter.all([]);
    if (expression == false) return const Filter.any([]);
    if (expression is! List || expression.isEmpty) {
      throw _Unsupported('its filter is not understood');
    }
    final op = expression.first;
    final arguments = expression.sublist(1);
    switch (op) {
      case 'all':
        return Filter.all([for (final a in arguments) _nativeFilter(a)]);
      case 'any':
        return Filter.any([for (final a in arguments) _nativeFilter(a)]);
      case 'none':
        return Filter.not(
          Filter.any([for (final a in arguments) _nativeFilter(a)]),
        );
      case '!' when arguments.length == 1:
        return Filter.not(_nativeFilter(arguments[0]));
      case 'boolean' || 'to-boolean' when arguments.isNotEmpty:
        return _nativeFilter(arguments[0]);
      // The feature state of a feature (MapController.setFeatureState).
      case 'feature-state' when arguments.length == 1 && arguments[0] is String:
        return Filter.state(arguments[0] as String);
      case '==' || '!='
          when arguments.length == 2 &&
              _stateKey(arguments[0]) != null &&
              _constant(arguments[1]) != null:
        final filter = Filter.state(
          _stateKey(arguments[0])!,
          _constant(arguments[1])!,
        );
        return op == '==' ? filter : Filter.not(filter);
      case 'has' when arguments.length == 1 && arguments[0] is String:
        return Filter.has(arguments[0] as String);
      case '!has' when arguments.length == 1 && arguments[0] is String:
        return Filter.notHas(arguments[0] as String);
      case '==' || '!=' || '<' || '<=' || '>' || '>='
          when arguments.length == 2:
        return _comparison(op as String, arguments[0], arguments[1]);
      case 'in' || '!in' when arguments.length >= 2:
        return _membership(op == 'in', arguments);
      case 'match' when arguments.length >= 4:
        return _matchFilter(arguments);
    }
    throw _Unsupported('its filter uses "$op"');
  }

  /// The key of a `["feature-state", key]` expression, or null.
  static String? _stateKey(Object? operand) =>
      operand is List &&
          operand.length == 2 &&
          operand.first == 'feature-state' &&
          operand[1] is String
      ? operand[1] as String
      : null;

  Filter _comparison(String op, Object? left, Object? right) {
    // ["==", ["typeof", ["get", key]], "number"]: features that have the
    // property. Comparisons with numbers already ignore other types.
    if (left is List && left.length == 2 && left.first == 'typeof') {
      final typed = _matchKey(left[1]);
      if (typed != null && typed != r'$type' && right is String) {
        return switch (op) {
          '==' => Filter.has(typed),
          '!=' => Filter.notHas(typed),
          _ => throw _Unsupported('its filter orders types'),
        };
      }
    }
    var key = _operandKey(left);
    var value = _constant(right);
    var operator = op;
    // A legacy filter always has the key first; an expression may have the
    // constant first.
    if (left is! String && (key == null || value == null)) {
      final swappedKey = _operandKey(right);
      final swappedValue = _constant(left);
      if (swappedKey != null && right is! String && swappedValue != null) {
        key = swappedKey;
        value = swappedValue;
        operator = switch (op) {
          '<' => '>',
          '<=' => '>=',
          '>' => '<',
          '>=' => '<=',
          _ => op,
        };
      }
    }
    if (key == null || value == null) {
      throw _Unsupported('its filter compares two computed values');
    }
    if (key == r'$type') {
      return switch (operator) {
        '==' => _geometry(value),
        '!=' => Filter.not(_geometry(value)),
        _ => throw _Unsupported('its filter orders geometry types'),
      };
    }
    switch (operator) {
      case '==':
        return Filter.eq(key, value);
      case '!=':
        return Filter.notEq(key, value);
    }
    if (value is! num) throw _Unsupported('its filter orders text');
    return switch (operator) {
      '<' => Filter.lt(key, value),
      '<=' => Filter.lte(key, value),
      '>' => Filter.gt(key, value),
      _ => Filter.gte(key, value),
    };
  }

  Filter _membership(bool isIn, List<Object?> arguments) {
    final key = _operandKey(arguments[0]);
    if (key == null) throw _Unsupported('its filter searches a computed value');
    // Legacy: the values follow the key. Expression: one literal array.
    final List<Object?> values;
    if (arguments[0] is String) {
      values = arguments.sublist(1);
    } else {
      final haystack = _constant(arguments[1]);
      if (haystack is! List) {
        throw _Unsupported('its filter searches in text');
      }
      values = haystack;
    }
    final Filter filter;
    if (key == r'$type') {
      filter = Filter.any([for (final v in values) _geometry(v)]);
    } else {
      filter = Filter.isIn(key, [for (final v in values) ?v]);
    }
    return isIn ? filter : Filter.not(filter);
  }

  /// A `match` used as a filter: its outputs are `true` and `false`.
  Filter _matchFilter(List<Object?> arguments) {
    final key = _matchKey(arguments[0]);
    final fallback = arguments.last;
    if (key == null || fallback is! bool) {
      throw _Unsupported('its filter matches a computed value');
    }
    final yes = <Object>[], no = <Object>[];
    for (var i = 1; i + 1 < arguments.length; i += 2) {
      final output = arguments[i + 1];
      if (output is! bool) throw _Unsupported('its filter is not a yes or no');
      final labels = arguments[i] is List
          ? arguments[i] as List
          : [arguments[i]];
      (output ? yes : no).addAll(labels.whereType<Object>());
    }
    if (key == r'$type') {
      final matched = Filter.any([for (final v in yes) _geometry(v)]);
      if (!fallback) return matched;
      return Filter.not(Filter.any([for (final v in no) _geometry(v)]));
    }
    return fallback ? Filter.notIn(key, no) : Filter.isIn(key, yes);
  }
}

// Stands for a GeoJSON source whose download failed.
const _notThere = Object();
