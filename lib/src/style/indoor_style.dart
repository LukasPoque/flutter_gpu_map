import 'dart:ui' show Color;

import '../mvt/vector_tile.dart';
import '../tiles/tile_source.dart';
import 'filter.dart';
import 'map_style.dart';
import 'style_layer.dart';
import 'zoom_value.dart';

// The look of indoor maps in the vector tile schema of indoor=
// (https://indoorequal.com/doc/schema): the source layers `area` (the
// floor of a level, rooms, corridors, platforms, columns and walls, with
// `class`, `subclass`, `is_poi` and `access`), `area_name` (names of
// rooms), `transportation` (steps, `conveying` on escalators) and `poi`
// (shops, doors as `entrance`, elevators, toilets, with `name` and `rank`).
// Every feature has a `level`. indoor= puts its data into the tiles of
// zoom 17 and closer.

/// The zoom from which indoor= has rooms in its tiles.
const indoorMinZoom = 17.0;

const _floor = Color(0xFFEEEAE3);
const _corridor = Color(0xFFF8F6F1);
const _platform = Color(0xFFE2E7EC);
const _room = Color(0xFFFBF0D9);
const _place = Color(0xFFE3EDF8);
const _closed = Color(0xFFE6E4E1);
const _column = Color(0xFFA8A097);
const _edge = Color(0xFFD5CEC3);
const _roomEdge = Color(0xFFA2968A);
const _floorEdge = Color(0xFFB7AEA3);
const _wall = Color(0xFF7A7166);
const _steps = Color(0xFF8C8174);
const _escalator = Color(0xFF5F86B3);
const _door = Color(0xFF7E6248);
const _toilets = Color(0xFF2E8C80);
const _elevator = Color(0xFF3667AD);
const _white = Color(0xFFFFFFFF);
const _name = Color(0xFF57504A);
const _placeName = Color(0xFF8A5A2B);
const _halo = Color(0xFFFBF8F2);

/// The style of indoor= tiles from [source] that shows [level]: rooms,
/// corridors and platforms, walls and doors, steps, escalators and
/// elevators, places and names. [language] prefers names in that language
/// (`name:de`); [fontFamily] is the font of the names.
MapStyle indoorStyle({
  required VectorTileSource source,
  required String level,
  String? language,
  String? fontFamily,
}) {
  final on = Filter.onLevel(level);
  Filter where(List<Filter> filters) => Filter.all([on, ...filters]);
  const polygon = Filter.geometry(GeometryType.polygon);
  final names = [if (language != null) 'name:$language', 'name', 'ref'];
  return MapStyle(
    name: 'indoor',
    source: source,
    // Drawn on another map: nothing of its own behind it.
    background: const Color(0x00000000),
    fontFamily: fontFamily,
    layers: [
      FillStyle(
        id: 'indoor-floor',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([polygon, const Filter.eq('class', 'level')]),
        color: const ZoomColor(_floor),
      ),
      FillStyle(
        id: 'indoor-corridor',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([
          polygon,
          const Filter.isIn('class', ['area', 'corridor']),
        ]),
        color: const ZoomColor(_corridor),
      ),
      FillStyle(
        id: 'indoor-platform',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([polygon, const Filter.eq('class', 'platform')]),
        color: const ZoomColor(_platform),
      ),
      FillStyle(
        id: 'indoor-room',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([polygon, const Filter.eq('class', 'room')]),
        color: const ZoomColor(_room),
      ),
      // Shops, offices, toilets: rooms and areas that are places.
      FillStyle(
        id: 'indoor-place',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([
          polygon,
          const Filter.eq('is_poi', true),
          const Filter.isIn('class', ['room', 'area']),
        ]),
        color: const ZoomColor(_place),
      ),
      FillStyle(
        id: 'indoor-private',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([
          polygon,
          const Filter.isIn('access', ['no', 'private']),
          const Filter.notIn('class', ['level', 'wall', 'column']),
        ]),
        color: const ZoomColor(_closed),
      ),
      FillStyle(
        id: 'indoor-column',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([polygon, const Filter.eq('class', 'column')]),
        color: const ZoomColor(_column),
      ),
      LineStyle(
        id: 'indoor-corridor-edge',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([
          const Filter.isIn('class', ['area', 'corridor', 'platform']),
        ]),
        color: const ZoomColor(_edge),
        width: const ZoomDouble.stops([(17, 0.5), (20, 1.2)]),
      ),
      LineStyle(
        id: 'indoor-floor-edge',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([const Filter.eq('class', 'level')]),
        color: const ZoomColor(_floorEdge),
        width: const ZoomDouble.stops([(17, 0.8), (20, 2)]),
      ),
      LineStyle(
        id: 'indoor-room-edge',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([const Filter.eq('class', 'room')]),
        color: const ZoomColor(_roomEdge),
        width: const ZoomDouble.stops([(17, 0.7), (19, 1.4), (21, 3)]),
        join: LineJoin.round,
      ),
      LineStyle(
        id: 'indoor-wall',
        sourceLayer: 'area',
        minZoom: indoorMinZoom,
        filter: where([const Filter.eq('class', 'wall')]),
        color: const ZoomColor(_wall),
        width: const ZoomDouble.stops([(17, 1), (19, 2.4), (21, 5)]),
        cap: LineCap.round,
        join: LineJoin.round,
      ),
      // Steps as a row of treads; escalators in blue.
      LineStyle(
        id: 'indoor-steps',
        sourceLayer: 'transportation',
        minZoom: indoorMinZoom,
        filter: where([
          const Filter.eq('class', 'steps'),
          const Filter.notHas('conveying'),
        ]),
        color: const ZoomColor(_steps),
        width: const ZoomDouble.stops([(17, 1.5), (19, 5), (21, 14)]),
        dash: const [0.25, 0.25],
      ),
      LineStyle(
        id: 'indoor-escalator',
        sourceLayer: 'transportation',
        minZoom: indoorMinZoom,
        filter: where([
          const Filter.eq('class', 'steps'),
          const Filter.has('conveying'),
        ]),
        color: const ZoomColor(_escalator),
        width: const ZoomDouble.stops([(17, 1.5), (19, 5), (21, 14)]),
        dash: const [0.25, 0.25],
      ),
      // Doors and entrances on the walls.
      CircleStyle(
        id: 'indoor-door',
        sourceLayer: 'poi',
        minZoom: indoorMinZoom,
        filter: where([const Filter.eq('class', 'entrance')]),
        radius: const ZoomDouble.stops([(17, 1.6), (20, 3.5)]),
        color: const ZoomColor(_door),
        strokeWidth: const ZoomDouble(1),
        strokeColor: const ZoomColor(_white),
      ),
      CircleStyle(
        id: 'indoor-toilets',
        sourceLayer: 'poi',
        minZoom: indoorMinZoom,
        filter: where([const Filter.eq('class', 'toilets')]),
        radius: const ZoomDouble.stops([(17, 2.5), (20, 5.5)]),
        color: const ZoomColor(_toilets),
        strokeWidth: const ZoomDouble(1),
        strokeColor: const ZoomColor(_white),
      ),
      CircleStyle(
        id: 'indoor-elevator',
        sourceLayer: 'poi',
        minZoom: indoorMinZoom,
        filter: where([const Filter.eq('class', 'elevator')]),
        radius: const ZoomDouble.stops([(17, 3), (20, 6.5)]),
        color: const ZoomColor(_elevator),
        strokeWidth: const ZoomDouble(1.5),
        strokeColor: const ZoomColor(_white),
      ),
      SymbolStyle(
        id: 'indoor-room-name',
        sourceLayer: 'area_name',
        minZoom: indoorMinZoom,
        filter: on,
        textProperties: names,
        size: const ZoomDouble.stops([(17, 10), (20, 14)]),
        color: const ZoomColor(_name),
        haloColor: const ZoomColor(_halo),
        fontWeight: 500,
        maxWidthEms: 6,
      ),
      SymbolStyle(
        id: 'indoor-place-name',
        sourceLayer: 'poi',
        minZoom: indoorMinZoom,
        filter: where([
          const Filter.notIn('class', ['entrance', 'elevator', 'toilets']),
        ]),
        textProperties: names,
        size: const ZoomDouble.stops([(17, 10), (20, 12)]),
        color: const ZoomColor(_placeName),
        haloColor: const ZoomColor(_halo),
        sortProperty: 'rank',
        dot: true,
      ),
    ],
  );
}
