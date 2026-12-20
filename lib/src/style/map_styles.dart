import 'dart:ui' show Color;

import '../mvt/vector_tile.dart';
import '../tiles/tile_source.dart';
import 'filter.dart';
import 'map_style.dart';
import 'map_theme.dart';
import 'style_layer.dart';
import 'zoom_value.dart';

/// Ready-made [MapStyle]s for OpenStreetMap vector tiles.
///
/// Two tile schemas are covered:
///
/// * **OpenMapTiles**, served free of charge and without an API key by
///   [OpenFreeMap](https://openfreemap.org). Carries building heights, so it
///   is the one to use for 2.5D maps. See [openFreeMap] and [openMapTiles].
/// * **Shortbread**, the schema of the OpenStreetMap Foundation's own vector
///   tiles at `vector.openstreetmap.org`. See [osm] and [shortbread].
///
/// Every style takes a [MapTheme], so a dark map is
/// `MapStyles.openFreeMap(theme: MapTheme.dark)`.
abstract final class MapStyles {
  /// OpenStreetMap data from OpenFreeMap's public tile server, in the
  /// OpenMapTiles schema.
  ///
  /// [language] is an ISO 639-1 code (`'en'`, `'de'`, `'ja'`, ...) to prefer
  /// for labels; null shows local names. [buildings3d] extrudes buildings
  /// from zoom 14; set it to false for a flat map. [fontFamily] is the font
  /// of the labels, a font family of your app; null uses the platform's.
  static MapStyle openFreeMap({
    MapTheme theme = MapTheme.light,
    String? language,
    bool buildings3d = true,
    String? fontFamily,
  }) => openMapTiles(
    source: const VectorTileSource.tileJson(
      'https://tiles.openfreemap.org/planet',
      attribution: 'OpenFreeMap © OpenMapTiles Data from OpenStreetMap',
    ),
    theme: theme,
    language: language,
    buildings3d: buildings3d,
    fontFamily: fontFamily,
    name: 'openfreemap',
  );

  /// A map for cyclists, from OpenFreeMap's tiles: cycle ways stand out in
  /// blue, ways open to bicycles are dashed, and the roads for cars step
  /// back.
  ///
  /// Put signposted cycle routes on top with
  /// `RasterTileLayer(source: RasterSources.waymarkedTrails(TrailKind.cycling))`,
  /// and hills with `HillshadeLayer` and `ContourLayer`.
  ///
  /// [source] is any server with the OpenMapTiles schema; OpenFreeMap's by
  /// default. [cycleColor] is the color of the cycle ways.
  static MapStyle cycling({
    VectorTileSource? source,
    String? language,
    bool buildings3d = false,
    Color cycleColor = const Color(0xFF1F6FD6),
    String? fontFamily,
  }) => _memoized(
    ('cycling', source, language, buildings3d, cycleColor, fontFamily),
    () {
      final base = _openMapTiles(
        source ??
            const VectorTileSource.tileJson(
              'https://tiles.openfreemap.org/planet',
              attribution: 'OpenFreeMap © OpenMapTiles Data from OpenStreetMap',
            ),
        // Roads for cars in quiet greys, so that the cycle ways lead the eye.
        MapTheme.light.copyWith(
          motorway: const Color(0xFFE4E1DC),
          motorwayCasing: const Color(0xFFC4C0B9),
          major: const Color(0xFFF1EFEA),
          majorCasing: const Color(0xFFCFCBC4),
          path: const Color(0xFFBFB5AB),
        ),
        language,
        buildings3d,
        'cycling',
      );
      const isLine = Filter.geometry(GeometryType.lineString);
      // Built for bicycles: a cycle way, or a path signed for them.
      const dedicated = Filter.all([
        isLine,
        Filter.isIn('class', ['path', 'track']),
        Filter.any([
          Filter.eq('subclass', 'cycleway'),
          Filter.eq('bicycle', 'designated'),
        ]),
      ]);
      // Open to bicycles, but not built for them.
      const allowed = Filter.all([
        isLine,
        Filter.isIn('class', ['path', 'track']),
        Filter.notEq('subclass', 'cycleway'),
        Filter.isIn('bicycle', ['yes', 'permissive']),
      ]);
      const width = ZoomDouble.stops([
        (11, 0.9),
        (14, 2.4),
        (18, 7),
      ], base: 1.3);
      final cycleLayers = <StyleLayer>[
        const LineStyle(
          id: 'cycle-allowed',
          sourceLayer: 'transportation',
          filter: allowed,
          minZoom: 12,
          color: ZoomColor(Color(0xFF5B93E0)),
          width: ZoomDouble.stops([(12, 0.8), (14, 1.6), (18, 4)], base: 1.3),
          dash: [3, 2],
        ),
        const LineStyle(
          id: 'cycle-way-casing',
          sourceLayer: 'transportation',
          filter: dedicated,
          minZoom: 11,
          color: ZoomColor(Color(0xCCFFFFFF)),
          width: ZoomDouble(1),
          gapWidth: width,
          cap: LineCap.round,
          join: LineJoin.round,
        ),
        LineStyle(
          id: 'cycle-way',
          sourceLayer: 'transportation',
          filter: dedicated,
          minZoom: 11,
          color: ZoomColor(cycleColor),
          width: width,
          cap: LineCap.round,
          join: LineJoin.round,
        ),
      ];
      // Above the roads, below the buildings and the labels.
      final layers = [...base.layers];
      var at = layers.indexWhere(
        (l) => l is ExtrusionStyle || l is SymbolStyle,
      );
      if (at < 0) at = layers.length;
      layers.insertAll(at, cycleLayers);
      return base.copyWith(layers: layers, fontFamily: fontFamily);
    },
  );

  /// OpenStreetMap data from the OpenStreetMap Foundation's vector tile
  /// server, in the Shortbread schema.
  ///
  /// Mind the [tile usage policy](https://operations.osmfoundation.org/policies/vector/)
  /// before shipping an app on this server. Shortbread tiles carry no
  /// building heights, so [buildings3d] extrudes every building to a default
  /// height. [language] may be `'en'` or `'de'`; null shows local names.
  static MapStyle osm({
    MapTheme theme = MapTheme.light,
    String? language,
    bool buildings3d = false,
    String? fontFamily,
  }) => shortbread(
    source: const VectorTileSource.xyz(
      'https://vector.openstreetmap.org/shortbread_v1/{z}/{x}/{y}.mvt',
      maxZoom: 14,
      attribution: '© OpenStreetMap contributors',
    ),
    theme: theme,
    language: language,
    buildings3d: buildings3d,
    fontFamily: fontFamily,
    name: 'osm',
  );

  /// A style for any tile server using the
  /// [OpenMapTiles schema](https://openmaptiles.org/schema/) (OpenFreeMap,
  /// MapTiler, self-hosted Planetiler or OpenMapTiles output).
  static MapStyle openMapTiles({
    required VectorTileSource source,
    MapTheme theme = MapTheme.light,
    String? language,
    bool buildings3d = true,
    String? fontFamily,
    String name = 'openmaptiles',
  }) => _memoized(
    ('openmaptiles', source, theme, language, buildings3d, fontFamily, name),
    () => _openMapTiles(
      source,
      theme,
      language,
      buildings3d,
      name,
    ).copyWith(fontFamily: fontFamily),
  );

  // Styles are compared by identity when a map rebuilds, so calling a style
  // function again with the same arguments must return the same object:
  // otherwise `VectorTileLayer(style: MapStyles.openFreeMap())` in a build
  // method would re-mesh every tile on each rebuild.
  static final _cache = <Object, MapStyle>{};

  static MapStyle _memoized(Object key, MapStyle Function() build) {
    final cached = _cache.remove(key);
    final style = cached ?? build();
    _cache[key] = style;
    if (_cache.length > 8) _cache.remove(_cache.keys.first);
    return style;
  }

  static MapStyle _openMapTiles(
    VectorTileSource source,
    MapTheme theme,
    String? language,
    bool buildings3d,
    String name,
  ) {
    final t = theme;
    final names = [
      if (language != null) 'name:$language',
      'name:latin',
      'name',
    ];
    const isLine = Filter.geometry(GeometryType.lineString);
    const isPolygon = Filter.geometry(GeometryType.polygon);

    FillStyle landcover(String cls, ZoomColor color, {double opacity = 1}) =>
        FillStyle(
          id: 'landcover-$cls',
          sourceLayer: 'landcover',
          filter: Filter.eq('class', cls),
          color: color,
          opacity: ZoomDouble(opacity),
        );
    FillStyle landuse(String id, List<Object> classes, ZoomColor color) =>
        FillStyle(
          id: 'landuse-$id',
          sourceLayer: 'landuse',
          filter: Filter.isIn('class', classes),
          color: color,
        );

    List<StyleLayer> roads(
      String prefix,
      Filter brunnel, {
      bool tunnel = false,
    }) {
      Filter where(List<Object> classes) =>
          Filter.all([isLine, brunnel, Filter.isIn('class', classes)]);
      final casingDash = tunnel ? const [2.0, 1.0] : null;
      LineStyle casing(
        String id,
        List<Object> classes,
        ZoomDouble width,
        ZoomColor color,
        double minZoom,
      ) => LineStyle(
        id: '$prefix-$id-casing',
        sourceLayer: 'transportation',
        filter: where(classes),
        minZoom: minZoom,
        color: color,
        width: const ZoomDouble.stops([(8, 0.5), (13, 0.9), (17, 1.4)]),
        gapWidth: width,
        cap: tunnel ? LineCap.butt : LineCap.round,
        join: LineJoin.round,
        dash: casingDash,
      );
      LineStyle fill(
        String id,
        List<Object> classes,
        ZoomDouble width,
        ZoomColor color,
        double minZoom,
      ) => LineStyle(
        id: '$prefix-$id',
        sourceLayer: 'transportation',
        filter: where(classes),
        minZoom: minZoom,
        color: tunnel ? ZoomColor(t.tunnel) : color,
        width: width,
        cap: LineCap.round,
        join: LineJoin.round,
      );
      const service = ['service', 'track'];
      const minor = ['minor', 'busway'];
      const mid = ['secondary', 'tertiary'];
      const major = ['trunk', 'primary'];
      const motorway = ['motorway'];
      return [
        casing('service', service, _serviceWidth, ZoomColor(t.minorCasing), 15),
        casing('minor', minor, _minorWidth, ZoomColor(t.minorCasing), 13),
        casing('mid', mid, _midWidth, ZoomColor(t.majorCasing), 10),
        casing('major', major, _majorWidth, ZoomColor(t.majorCasing), 8),
        casing(
          'motorway',
          motorway,
          _motorwayWidth,
          ZoomColor(t.motorwayCasing),
          6,
        ),
        LineStyle(
          id: '$prefix-path',
          sourceLayer: 'transportation',
          filter: where(const ['path', 'pedestrian']),
          minZoom: 14,
          color: ZoomColor(t.path),
          width: _pathWidth,
          dash: const [3, 1.5],
        ),
        fill('service', service, _serviceWidth, ZoomColor(t.minor), 14),
        fill('minor', minor, _minorWidth, ZoomColor(t.minor), 12),
        fill('mid', mid, _midWidth, ZoomColor(t.major), 8),
        fill('major', major, _majorWidth, ZoomColor(t.major), 6),
        fill('motorway', motorway, _motorwayWidth, ZoomColor(t.motorway), 5),
        LineStyle(
          id: '$prefix-rail',
          sourceLayer: 'transportation',
          filter: where(const ['rail', 'transit']),
          minZoom: 11,
          color: ZoomColor(t.rail),
          width: _railWidth,
          dash: tunnel ? const [3, 2] : null,
        ),
      ];
    }

    final layers = <StyleLayer>[
      landcover('ice', ZoomColor(t.ice)),
      landcover('farmland', ZoomColor(t.farmland)),
      landcover('grass', ZoomColor(t.grass)),
      landcover('wood', ZoomColor(t.wood)),
      landcover('wetland', ZoomColor(t.wetland)),
      landcover('sand', ZoomColor(t.sand)),
      landuse('residential', const [
        'residential',
        'suburb',
        'neighbourhood',
        'quarter',
      ], ZoomColor(t.residential)),
      landuse('commercial', const [
        'commercial',
        'retail',
      ], ZoomColor(t.commercial)),
      landuse('industrial', const [
        'industrial',
        'railway',
        'garages',
        'quarry',
      ], ZoomColor(t.industrial)),
      landuse('cemetery', const ['cemetery'], ZoomColor(t.cemetery)),
      landuse('hospital', const ['hospital'], ZoomColor(t.hospital)),
      landuse('school', const [
        'school',
        'university',
        'college',
        'kindergarten',
        'library',
      ], ZoomColor(t.school)),
      FillStyle(
        id: 'park',
        sourceLayer: 'park',
        filter: isPolygon,
        color: ZoomColor(t.park),
        opacity: const ZoomDouble.stops([(6, 0.35), (12, 0.7)]),
      ),
      landuse('pitch', const [
        'pitch',
        'stadium',
        'playground',
        'track',
      ], ZoomColor(t.pitch)),
      FillStyle(
        id: 'water',
        sourceLayer: 'water',
        filter: const Filter.notEq('brunnel', 'tunnel'),
        color: ZoomColor(t.water),
      ),
      LineStyle(
        id: 'waterway-small',
        sourceLayer: 'waterway',
        filter: const Filter.all([
          Filter.notIn('class', ['river', 'canal']),
          Filter.notEq('brunnel', 'tunnel'),
        ]),
        minZoom: 12,
        color: ZoomColor(t.water),
        width: const ZoomDouble.stops([(12, 0.6), (16, 2), (20, 8)], base: 1.3),
        cap: LineCap.round,
        join: LineJoin.round,
      ),
      LineStyle(
        id: 'waterway-river',
        sourceLayer: 'waterway',
        filter: const Filter.all([
          Filter.isIn('class', ['river', 'canal']),
          Filter.notEq('brunnel', 'tunnel'),
        ]),
        color: ZoomColor(t.water),
        width: const ZoomDouble.stops([
          (8, 0.8),
          (12, 2),
          (16, 6),
          (20, 18),
        ], base: 1.3),
        cap: LineCap.round,
        join: LineJoin.round,
      ),
      FillStyle(
        id: 'aeroway-area',
        sourceLayer: 'aeroway',
        filter: isPolygon,
        minZoom: 10,
        color: ZoomColor(t.aeroway),
      ),
      LineStyle(
        id: 'aeroway-taxiway',
        sourceLayer: 'aeroway',
        filter: const Filter.all([isLine, Filter.eq('class', 'taxiway')]),
        minZoom: 11,
        color: ZoomColor(t.minor),
        width: const ZoomDouble.stops([
          (11, 0.8),
          (14, 3),
          (18, 18),
        ], base: 1.5),
      ),
      LineStyle(
        id: 'aeroway-runway',
        sourceLayer: 'aeroway',
        filter: const Filter.all([isLine, Filter.eq('class', 'runway')]),
        minZoom: 10,
        color: ZoomColor(t.minor),
        width: const ZoomDouble.stops([
          (10, 1.5),
          (14, 12),
          (18, 90),
        ], base: 1.5),
      ),
      FillStyle(
        id: 'pedestrian-area',
        sourceLayer: 'transportation',
        filter: const Filter.all([
          isPolygon,
          Filter.notIn('brunnel', ['bridge', 'tunnel']),
        ]),
        minZoom: 13,
        color: ZoomColor(t.pedestrian),
      ),
      FillStyle(
        id: 'building',
        sourceLayer: 'building',
        minZoom: 13,
        maxZoom: buildings3d ? 14 : 24,
        color: ZoomColor(t.building),
        opacity: const ZoomDouble.stops([(13, 0.6), (14, 1)]),
      ),
      if (!buildings3d)
        LineStyle(
          id: 'building-outline',
          sourceLayer: 'building',
          minZoom: 15,
          color: ZoomColor(t.buildingOutline),
          width: const ZoomDouble(0.8),
        ),
      ...roads('tunnel', const Filter.eq('brunnel', 'tunnel'), tunnel: true),
      ...roads('road', const Filter.notIn('brunnel', ['bridge', 'tunnel'])),
      FillStyle(
        id: 'bridge-area',
        sourceLayer: 'transportation',
        filter: const Filter.all([isPolygon, Filter.eq('brunnel', 'bridge')]),
        minZoom: 13,
        color: ZoomColor(t.pedestrian),
      ),
      ...roads('bridge', const Filter.eq('brunnel', 'bridge')),
      LineStyle(
        id: 'boundary-state',
        sourceLayer: 'boundary',
        filter: const Filter.all([
          Filter.isIn('admin_level', [3, 4]),
          Filter.notEq('maritime', 1),
        ]),
        minZoom: 3,
        color: ZoomColor(t.boundary),
        opacity: const ZoomDouble(0.8),
        width: const ZoomDouble.stops([(3, 0.5), (8, 1), (14, 1.6)]),
        dash: const [3, 2],
      ),
      LineStyle(
        id: 'boundary-country',
        sourceLayer: 'boundary',
        filter: const Filter.all([
          Filter.eq('admin_level', 2),
          Filter.notEq('maritime', 1),
        ]),
        color: ZoomColor(t.boundary),
        width: const ZoomDouble.stops([(0, 0.6), (4, 1.2), (10, 2.2)]),
      ),
      if (buildings3d)
        ExtrusionStyle(
          id: 'building-3d',
          sourceLayer: 'building',
          filter: const Filter.notEq('hide_3d', true),
          minZoom: 14,
          color: ZoomColor(t.building3d),
          heightProperty: 'render_height',
          baseProperty: 'render_min_height',
          defaultHeight: 6,
        ),
      // Labels: later layers win when labels collide.
      SymbolStyle(
        id: 'poi',
        sourceLayer: 'poi',
        filter: const Filter.lte('rank', 20),
        minZoom: 15,
        textProperties: names,
        size: const ZoomDouble(11),
        color: ZoomColor(t.secondaryText),
        haloColor: ZoomColor(t.textHalo),
        sortProperty: 'rank',
        maxWidthEms: 8,
      ),
      SymbolStyle(
        id: 'road-label-minor',
        sourceLayer: 'transportation_name',
        filter: const Filter.all([
          isLine,
          Filter.notIn('class', [
            'motorway',
            'trunk',
            'primary',
            'secondary',
            'tertiary',
          ]),
        ]),
        minZoom: 14,
        placement: SymbolPlacement.line,
        textProperties: names,
        size: const ZoomDouble.stops([(14, 10.5), (18, 13)]),
        color: ZoomColor(t.roadText),
        haloColor: ZoomColor(t.textHalo),
      ),
      SymbolStyle(
        id: 'road-label-major',
        sourceLayer: 'transportation_name',
        filter: const Filter.all([
          isLine,
          Filter.isIn('class', [
            'motorway',
            'trunk',
            'primary',
            'secondary',
            'tertiary',
          ]),
        ]),
        minZoom: 12,
        placement: SymbolPlacement.line,
        textProperties: names,
        size: const ZoomDouble.stops([(12, 10.5), (18, 14)]),
        color: ZoomColor(t.roadText),
        haloColor: ZoomColor(t.textHalo),
        fontWeight: 500,
      ),
      SymbolStyle(
        id: 'waterway-label',
        sourceLayer: 'waterway',
        filter: isLine,
        minZoom: 13,
        placement: SymbolPlacement.line,
        textProperties: names,
        size: const ZoomDouble(12),
        color: ZoomColor(t.waterText),
        haloColor: ZoomColor(t.textHalo),
        italic: true,
      ),
      SymbolStyle(
        id: 'water-label',
        sourceLayer: 'water_name',
        filter: const Filter.geometry(GeometryType.point),
        textProperties: names,
        size: const ZoomDouble.stops([(0, 10), (6, 13), (12, 15)]),
        color: ZoomColor(t.waterText),
        haloColor: ZoomColor(t.textHalo),
        italic: true,
        maxWidthEms: 6,
      ),
      SymbolStyle(
        id: 'place-other',
        sourceLayer: 'place',
        filter: const Filter.isIn('class', [
          'suburb',
          'neighbourhood',
          'quarter',
          'hamlet',
          'isolated_dwelling',
        ]),
        minZoom: 11,
        textProperties: names,
        size: const ZoomDouble.stops([(11, 10.5), (16, 13.5)]),
        color: ZoomColor(t.secondaryText),
        haloColor: ZoomColor(t.textHalo),
        uppercase: true,
        letterSpacing: 0.08,
        sortProperty: 'rank',
        maxWidthEms: 8,
      ),
      SymbolStyle(
        id: 'place-village',
        sourceLayer: 'place',
        filter: const Filter.eq('class', 'village'),
        minZoom: 9,
        textProperties: names,
        size: const ZoomDouble.stops([(9, 10.5), (15, 16)]),
        color: ZoomColor(t.placeText),
        haloColor: ZoomColor(t.textHalo),
        sortProperty: 'rank',
      ),
      SymbolStyle(
        id: 'place-town',
        sourceLayer: 'place',
        filter: const Filter.eq('class', 'town'),
        minZoom: 6,
        maxZoom: 16,
        textProperties: names,
        size: const ZoomDouble.stops([(6, 11), (11, 14.5), (15, 19)]),
        color: ZoomColor(t.placeText),
        haloColor: ZoomColor(t.textHalo),
        fontWeight: 500,
        sortProperty: 'rank',
      ),
      SymbolStyle(
        id: 'place-state',
        sourceLayer: 'place',
        filter: const Filter.isIn('class', ['state', 'province']),
        minZoom: 4,
        maxZoom: 8,
        textProperties: names,
        size: const ZoomDouble.stops([(4, 10), (7, 13)]),
        color: ZoomColor(t.secondaryText),
        haloColor: ZoomColor(t.textHalo),
        uppercase: true,
        letterSpacing: 0.12,
        sortProperty: 'rank',
        maxWidthEms: 7,
      ),
      SymbolStyle(
        id: 'place-city',
        sourceLayer: 'place',
        filter: const Filter.eq('class', 'city'),
        minZoom: 3,
        maxZoom: 14,
        textProperties: names,
        size: const ZoomDouble.stops([(3, 11), (7, 14.5), (11, 21), (14, 25)]),
        color: ZoomColor(t.placeText),
        haloColor: ZoomColor(t.textHalo),
        fontWeight: 600,
        sortProperty: 'rank',
      ),
      SymbolStyle(
        id: 'place-country',
        sourceLayer: 'place',
        filter: const Filter.eq('class', 'country'),
        minZoom: 1,
        maxZoom: 9,
        textProperties: names,
        size: const ZoomDouble.stops([(1, 10.5), (4, 15), (7, 20)]),
        color: ZoomColor(t.placeText),
        haloColor: ZoomColor(t.textHalo),
        fontWeight: 600,
        sortProperty: 'rank',
        maxWidthEms: 6,
      ),
      SymbolStyle(
        id: 'place-continent',
        sourceLayer: 'place',
        filter: const Filter.eq('class', 'continent'),
        maxZoom: 1,
        textProperties: names,
        size: const ZoomDouble(13),
        color: ZoomColor(t.secondaryText),
        haloColor: ZoomColor(t.textHalo),
        uppercase: true,
        letterSpacing: 0.15,
      ),
    ];
    return MapStyle(
      name: name,
      source: source,
      background: t.land,
      layers: layers,
    );
  }

  /// A style for any tile server using the
  /// [Shortbread schema](https://shortbread-tiles.org/schema/1.0/)
  /// (vector.openstreetmap.org, VersaTiles, Geofabrik).
  static MapStyle shortbread({
    required VectorTileSource source,
    MapTheme theme = MapTheme.light,
    String? language,
    bool buildings3d = false,
    String? fontFamily,
    String name = 'shortbread',
  }) => _memoized(
    ('shortbread', source, theme, language, buildings3d, fontFamily, name),
    () => _shortbread(
      source,
      theme,
      language,
      buildings3d,
      name,
    ).copyWith(fontFamily: fontFamily),
  );

  static MapStyle _shortbread(
    VectorTileSource source,
    MapTheme theme,
    String? language,
    bool buildings3d,
    String name,
  ) {
    final t = theme;
    final names = [
      if (language == 'en') 'name_en',
      if (language == 'de') 'name_de',
      'name',
    ];

    FillStyle land(String id, List<Object> kinds, ZoomColor color) => FillStyle(
      id: 'land-$id',
      sourceLayer: 'land',
      filter: Filter.isIn('kind', kinds),
      color: color,
    );
    FillStyle site(String id, List<Object> kinds, ZoomColor color) => FillStyle(
      id: 'site-$id',
      sourceLayer: 'sites',
      filter: Filter.isIn('kind', kinds),
      color: color,
    );

    List<StyleLayer> roads(String prefix, Filter where, {bool tunnel = false}) {
      Filter kinds(List<Object> k) =>
          Filter.all([where, Filter.isIn('kind', k)]);
      LineStyle casing(
        String id,
        List<Object> k,
        ZoomDouble width,
        ZoomColor color,
        double minZoom,
      ) => LineStyle(
        id: '$prefix-$id-casing',
        sourceLayer: 'streets',
        filter: kinds(k),
        minZoom: minZoom,
        color: color,
        width: const ZoomDouble.stops([(8, 0.5), (13, 0.9), (17, 1.4)]),
        gapWidth: width,
        cap: tunnel ? LineCap.butt : LineCap.round,
        join: LineJoin.round,
        dash: tunnel ? const [2.0, 1.0] : null,
      );
      LineStyle fill(
        String id,
        List<Object> k,
        ZoomDouble width,
        ZoomColor color,
        double minZoom,
      ) => LineStyle(
        id: '$prefix-$id',
        sourceLayer: 'streets',
        filter: kinds(k),
        minZoom: minZoom,
        color: tunnel ? ZoomColor(t.tunnel) : color,
        width: width,
        cap: LineCap.round,
        join: LineJoin.round,
      );
      const service = ['service', 'track'];
      const minor = ['unclassified', 'residential', 'living_street', 'busway'];
      const mid = ['secondary', 'tertiary'];
      const major = ['trunk', 'primary'];
      const motorway = ['motorway'];
      const paths = ['footway', 'path', 'cycleway', 'steps', 'bridleway'];
      const rails = [
        'rail',
        'light_rail',
        'subway',
        'tram',
        'narrow_gauge',
        'funicular',
        'monorail',
      ];
      return [
        casing('service', service, _serviceWidth, ZoomColor(t.minorCasing), 15),
        casing('minor', minor, _minorWidth, ZoomColor(t.minorCasing), 13),
        casing('mid', mid, _midWidth, ZoomColor(t.majorCasing), 10),
        casing('major', major, _majorWidth, ZoomColor(t.majorCasing), 8),
        casing(
          'motorway',
          motorway,
          _motorwayWidth,
          ZoomColor(t.motorwayCasing),
          6,
        ),
        LineStyle(
          id: '$prefix-path',
          sourceLayer: 'streets',
          filter: kinds(paths),
          minZoom: 14,
          color: ZoomColor(t.path),
          width: _pathWidth,
          dash: const [3, 1.5],
        ),
        fill(
          'pedestrian',
          const ['pedestrian'],
          _serviceWidth,
          ZoomColor(t.pedestrian),
          13,
        ),
        fill('service', service, _serviceWidth, ZoomColor(t.minor), 14),
        fill('minor', minor, _minorWidth, ZoomColor(t.minor), 12),
        fill('mid', mid, _midWidth, ZoomColor(t.major), 8),
        fill('major', major, _majorWidth, ZoomColor(t.major), 6),
        fill('motorway', motorway, _motorwayWidth, ZoomColor(t.motorway), 5),
        LineStyle(
          id: '$prefix-rail',
          sourceLayer: 'streets',
          filter: kinds(rails),
          minZoom: 11,
          color: ZoomColor(t.rail),
          width: _railWidth,
          dash: tunnel ? const [3, 2] : null,
        ),
      ];
    }

    SymbolStyle place(
      String id,
      List<Object> kinds,
      ZoomDouble size, {
      double minZoom = 0,
      double maxZoom = 24,
      int weight = 400,
      bool minorLabel = false,
    }) => SymbolStyle(
      id: 'place-$id',
      sourceLayer: 'place_labels',
      filter: Filter.isIn('kind', kinds),
      minZoom: minZoom,
      maxZoom: maxZoom,
      textProperties: names,
      size: size,
      color: ZoomColor(minorLabel ? t.secondaryText : t.placeText),
      haloColor: ZoomColor(t.textHalo),
      fontWeight: weight,
      uppercase: minorLabel,
      letterSpacing: minorLabel ? 0.08 : 0,
      sortProperty: 'population',
      sortDescending: true,
      maxWidthEms: 8,
    );

    final layers = <StyleLayer>[
      land('residential', const [
        'residential',
        'garages',
      ], ZoomColor(t.residential)),
      land('commercial', const [
        'commercial',
        'retail',
      ], ZoomColor(t.commercial)),
      land('industrial', const [
        'industrial',
        'railway',
        'quarry',
        'landfill',
        'brownfield',
        'greenfield',
      ], ZoomColor(t.industrial)),
      land('farmland', const [
        'farmland',
        'farmyard',
        'orchard',
        'vineyard',
        'allotments',
        'greenhouse_horticulture',
        'plant_nursery',
      ], ZoomColor(t.farmland)),
      land('grass', const [
        'grass',
        'meadow',
        'grassland',
        'heath',
        'scrub',
        'village_green',
        'recreation_ground',
      ], ZoomColor(t.grass)),
      land('park', const [
        'park',
        'garden',
        'golf_course',
        'miniature_golf',
        'playground',
      ], ZoomColor(t.park)),
      land('wood', const ['forest'], ZoomColor(t.wood)),
      land('wetland', const [
        'swamp',
        'bog',
        'marsh',
        'string_bog',
        'wet_meadow',
      ], ZoomColor(t.wetland)),
      land('sand', const [
        'sand',
        'beach',
        'bare_rock',
        'scree',
        'shingle',
      ], ZoomColor(t.sand)),
      land('cemetery', const ['cemetery', 'grave_yard'], ZoomColor(t.cemetery)),
      site('hospital', const ['hospital'], ZoomColor(t.hospital)),
      site('school', const [
        'school',
        'university',
        'college',
      ], ZoomColor(t.school)),
      site('pitch', const ['sports_center', 'pitch'], ZoomColor(t.pitch)),
      FillStyle(id: 'ocean', sourceLayer: 'ocean', color: ZoomColor(t.water)),
      FillStyle(
        id: 'glacier',
        sourceLayer: 'water_polygons',
        filter: const Filter.eq('kind', 'glacier'),
        color: ZoomColor(t.ice),
      ),
      FillStyle(
        id: 'water',
        sourceLayer: 'water_polygons',
        filter: const Filter.notEq('kind', 'glacier'),
        color: ZoomColor(t.water),
      ),
      LineStyle(
        id: 'waterway-small',
        sourceLayer: 'water_lines',
        filter: const Filter.all([
          Filter.notIn('kind', ['river', 'canal']),
          Filter.notEq('tunnel', true),
        ]),
        minZoom: 12,
        color: ZoomColor(t.water),
        width: const ZoomDouble.stops([(12, 0.6), (16, 2), (20, 8)], base: 1.3),
        cap: LineCap.round,
        join: LineJoin.round,
      ),
      LineStyle(
        id: 'waterway-river',
        sourceLayer: 'water_lines',
        filter: const Filter.all([
          Filter.isIn('kind', ['river', 'canal']),
          Filter.notEq('tunnel', true),
        ]),
        color: ZoomColor(t.water),
        width: const ZoomDouble.stops([
          (8, 0.8),
          (12, 2),
          (16, 6),
          (20, 18),
        ], base: 1.3),
        cap: LineCap.round,
        join: LineJoin.round,
      ),
      FillStyle(
        id: 'pier',
        sourceLayer: 'pier_polygons',
        color: ZoomColor(t.land),
      ),
      FillStyle(
        id: 'street-area',
        sourceLayer: 'street_polygons',
        filter: const Filter.notIn('kind', ['runway', 'taxiway']),
        minZoom: 13,
        color: ZoomColor(t.pedestrian),
      ),
      FillStyle(
        id: 'aeroway-area',
        sourceLayer: 'street_polygons',
        filter: const Filter.isIn('kind', ['runway', 'taxiway']),
        minZoom: 11,
        color: ZoomColor(t.minor),
      ),
      LineStyle(
        id: 'aeroway-taxiway',
        sourceLayer: 'streets',
        filter: const Filter.eq('kind', 'taxiway'),
        minZoom: 11,
        color: ZoomColor(t.minor),
        width: const ZoomDouble.stops([
          (11, 0.8),
          (14, 3),
          (18, 18),
        ], base: 1.5),
      ),
      LineStyle(
        id: 'aeroway-runway',
        sourceLayer: 'streets',
        filter: const Filter.eq('kind', 'runway'),
        minZoom: 10,
        color: ZoomColor(t.minor),
        width: const ZoomDouble.stops([
          (10, 1.5),
          (14, 12),
          (18, 90),
        ], base: 1.5),
      ),
      FillStyle(
        id: 'building',
        sourceLayer: 'buildings',
        minZoom: 14,
        maxZoom: buildings3d ? 15 : 24,
        color: ZoomColor(t.building),
      ),
      if (!buildings3d)
        LineStyle(
          id: 'building-outline',
          sourceLayer: 'buildings',
          minZoom: 15,
          color: ZoomColor(t.buildingOutline),
          width: const ZoomDouble(0.8),
        ),
      ...roads('tunnel', const Filter.eq('tunnel', true), tunnel: true),
      ...roads(
        'road',
        const Filter.all([
          Filter.notEq('tunnel', true),
          Filter.notEq('bridge', true),
        ]),
      ),
      FillStyle(
        id: 'bridge-area',
        sourceLayer: 'bridges',
        minZoom: 13,
        color: ZoomColor(t.pedestrian),
      ),
      ...roads('bridge', const Filter.eq('bridge', true)),
      LineStyle(
        id: 'boundary-state',
        sourceLayer: 'boundaries',
        filter: const Filter.all([
          Filter.eq('admin_level', 4),
          Filter.notEq('maritime', true),
        ]),
        minZoom: 3,
        color: ZoomColor(t.boundary),
        opacity: const ZoomDouble(0.8),
        width: const ZoomDouble.stops([(3, 0.5), (8, 1), (14, 1.6)]),
        dash: const [3, 2],
      ),
      LineStyle(
        id: 'boundary-country',
        sourceLayer: 'boundaries',
        filter: const Filter.all([
          Filter.eq('admin_level', 2),
          Filter.notEq('maritime', true),
        ]),
        color: ZoomColor(t.boundary),
        width: const ZoomDouble.stops([(0, 0.6), (4, 1.2), (10, 2.2)]),
      ),
      if (buildings3d)
        ExtrusionStyle(
          id: 'building-3d',
          sourceLayer: 'buildings',
          minZoom: 15,
          color: ZoomColor(t.building3d),
          defaultHeight: 9,
        ),
      SymbolStyle(
        id: 'street-label',
        sourceLayer: 'street_labels',
        minZoom: 13,
        placement: SymbolPlacement.line,
        textProperties: names,
        size: const ZoomDouble.stops([(13, 10.5), (18, 13.5)]),
        color: ZoomColor(t.roadText),
        haloColor: ZoomColor(t.textHalo),
      ),
      SymbolStyle(
        id: 'waterway-label',
        sourceLayer: 'water_lines_labels',
        minZoom: 13,
        placement: SymbolPlacement.line,
        textProperties: names,
        size: const ZoomDouble(12),
        color: ZoomColor(t.waterText),
        haloColor: ZoomColor(t.textHalo),
        italic: true,
      ),
      SymbolStyle(
        id: 'water-label',
        sourceLayer: 'water_polygons_labels',
        textProperties: names,
        size: const ZoomDouble.stops([(5, 10.5), (12, 14)]),
        color: ZoomColor(t.waterText),
        haloColor: ZoomColor(t.textHalo),
        italic: true,
        sortProperty: 'way_area',
        sortDescending: true,
        maxWidthEms: 6,
      ),
      place(
        'small',
        const [
          'suburb',
          'quarter',
          'neighbourhood',
          'hamlet',
          'isolated_dwelling',
          'farm',
        ],
        const ZoomDouble.stops([(11, 10.5), (16, 13.5)]),
        minZoom: 11,
        minorLabel: true,
      ),
      place(
        'village',
        const ['village'],
        const ZoomDouble.stops([(9, 10.5), (15, 16)]),
        minZoom: 9,
      ),
      place(
        'town',
        const ['town'],
        const ZoomDouble.stops([(6, 11), (11, 14.5), (15, 19)]),
        minZoom: 6,
        maxZoom: 16,
        weight: 500,
      ),
      SymbolStyle(
        id: 'boundary-label-state',
        sourceLayer: 'boundary_labels',
        filter: const Filter.eq('admin_level', 4),
        minZoom: 4,
        maxZoom: 8,
        textProperties: names,
        size: const ZoomDouble.stops([(4, 10), (7, 13)]),
        color: ZoomColor(t.secondaryText),
        haloColor: ZoomColor(t.textHalo),
        uppercase: true,
        letterSpacing: 0.12,
        sortProperty: 'way_area',
        sortDescending: true,
        maxWidthEms: 7,
      ),
      place(
        'city',
        const ['city', 'state_capital', 'capital'],
        const ZoomDouble.stops([(3, 11), (7, 14.5), (11, 21), (14, 25)]),
        minZoom: 3,
        maxZoom: 14,
        weight: 600,
      ),
      SymbolStyle(
        id: 'boundary-label-country',
        sourceLayer: 'boundary_labels',
        filter: const Filter.eq('admin_level', 2),
        minZoom: 1,
        maxZoom: 9,
        textProperties: names,
        size: const ZoomDouble.stops([(1, 10.5), (4, 15), (7, 20)]),
        color: ZoomColor(t.placeText),
        haloColor: ZoomColor(t.textHalo),
        fontWeight: 600,
        sortProperty: 'way_area',
        sortDescending: true,
        maxWidthEms: 6,
      ),
    ];
    return MapStyle(
      name: name,
      source: source,
      background: t.land,
      layers: layers,
    );
  }
}

// Road surface widths in logical pixels, shared by both schemas.
const _motorwayWidth = ZoomDouble.stops([
  (5, 0.8),
  (8, 1.4),
  (11, 2.4),
  (14, 5),
  (16, 10),
  (18, 22),
  (20, 48),
]);
const _majorWidth = ZoomDouble.stops([
  (6, 0.6),
  (9, 1.2),
  (12, 2.4),
  (14, 4.5),
  (16, 9),
  (18, 20),
  (20, 44),
]);
const _midWidth = ZoomDouble.stops([
  (8, 0.5),
  (11, 1.2),
  (14, 3.5),
  (16, 8),
  (18, 17),
  (20, 38),
]);
const _minorWidth = ZoomDouble.stops([
  (12, 0.5),
  (14, 2.2),
  (16, 6),
  (18, 13),
  (20, 30),
]);
const _serviceWidth = ZoomDouble.stops([(14, 0.8), (16, 3), (18, 7), (20, 16)]);
const _pathWidth = ZoomDouble.stops([(14, 0.7), (16, 1.2), (18, 2.5), (20, 5)]);
const _railWidth = ZoomDouble.stops([(11, 0.5), (14, 1), (17, 2), (20, 4)]);
