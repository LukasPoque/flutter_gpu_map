import '../style/indoor_style.dart';
import '../style/levels.dart';
import '../style/map_style.dart';
import '../tiles/tile_source.dart';
import 'vector_tile_layer.dart';

/// The styles made for indoor layers, so that the same level keeps the
/// same style object (the map compares styles by identity).
final _styles = <(String, String, String?, String?), MapStyle>{};

/// The inside of buildings from [indoor=](https://indoorequal.org): the
/// rooms, corridors and platforms, walls and doors, steps, escalators and
/// elevators, shops and names of one level, from OpenStreetMap data.
///
/// ```dart
/// final floors = MapFloorController();
///
/// GpuMap(
///   layers: [
///     VectorTileLayer(style: MapStyles.openFreeMap(buildings3d: false)),
///     IndoorLayer(apiKey: '...', floors: floors),
///   ],
///   children: [
///     MapFloorSwitcher(controller: floors, builder: ...),
///   ],
/// )
/// ```
///
/// indoor='s server at `tiles.indoorequal.org` needs a free API key from
/// [indoorequal.com](https://indoorequal.com). A server of your own, run
/// with indoor='s open source backend, needs none: pass its address as
/// [url].
///
/// [floors] holds the level that is shown and learns the levels in view;
/// build a floor switcher from it with `MapFloorSwitcher`. Without one the
/// layer shows [level]. Another level is drawn from the tiles that are
/// already loaded, without downloading them again.
///
/// indoor= has rooms in its tiles from zoom 17 on; the layer draws nothing
/// before that. Put it on a map without 3D buildings: the buildings of the
/// map below would stand over its floors.
class IndoorLayer extends VectorTileLayer {
  /// Creates a layer of indoor maps. [apiKey] is the key for indoor='s
  /// server; [url] is the address of another server's TileJSON.
  const IndoorLayer({
    this.apiKey,
    this.url = defaultUrl,
    super.floors,
    this.level = '0',
    this.language,
    this.fontFamily,
    super.httpClient,
    super.showLabels,
    super.maxCachedTiles,
    super.onTap,
  }) : assert(
         (apiKey != null && apiKey != '') || url != defaultUrl,
         'indoor= needs an API key: get one free at https://indoorequal.com',
       );

  /// The address of indoor='s TileJSON.
  static const defaultUrl = 'https://tiles.indoorequal.org/';

  /// The credit line indoor= asks for, with the data it is made from.
  static const attributionText =
      '© indoor= © OpenMapTiles © OpenStreetMap contributors';

  /// The API key for indoor='s server, sent as the `key` parameter of every
  /// request. Not needed for a server of your own.
  final String? apiKey;

  /// The address of the TileJSON of the tiles: indoor='s server, or one of
  /// your own that runs indoor='s backend.
  final String url;

  /// The level shown when there is no [floors] controller: `'0'` for the
  /// ground floor, `'1'` for the one above, `'-1'` for the one below.
  final String level;

  /// The language of the names, as an ISO 639-1 code (`'en'`, `'de'`);
  /// null shows the names as they are written on the spot.
  final String? language;

  /// The font family of the names, a font of the app; null uses the
  /// platform's.
  final String? fontFamily;

  /// The level drawn now: that of [floors], or [level].
  String get shownLevel => floors?.level ?? level;

  /// Where the tiles come from: [url] with [apiKey].
  VectorTileSource get source {
    final key = apiKey;
    final address = key == null || key.isEmpty
        ? url
        : '$url${url.contains('?') ? '&' : '?'}'
              'key=${Uri.encodeQueryComponent(key)}';
    return VectorTileSource.tileJson(address, attribution: attributionText);
  }

  @override
  MapStyle get effectiveStyle {
    final source = this.source;
    final level = canonicalLevel(shownLevel);
    final key = (source.tileJsonUrl!, level, language, fontFamily);
    final known = _styles.remove(key);
    final style =
        known ??
        indoorStyle(
          source: source,
          level: level,
          language: language,
          fontFamily: fontFamily,
        );
    // Kept as the most recent; the oldest go.
    _styles[key] = style;
    if (_styles.length > 24) _styles.remove(_styles.keys.first);
    return style;
  }
}
