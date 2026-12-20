## Unreleased

* **Breaking:** `GpuMap.cameraBounds` keeps the whole view in the area,
  not only the camera center: no place outside the area shows, the part
  under `padding` included, and the map zooms in where the area is
  smaller than the view, as MapLibre's `maxBounds` does. The view counts
  as it is when it looks straight down, turned with the bearing, so a
  tilted view still reaches past the area in the distance. An area across
  the antimeridian is now kept in longitude too. A drag stops at the edge
  and a fling ends there. `GpuMap.cameraBoundsMode` (`CameraBoundsMode`)
  chooses, and `MapController.boundsMode` tells; to keep only the center
  in the area as before, set `cameraBoundsMode: CameraBoundsMode.center`.
* **Breaking:** `SymbolStyle.haloColor` is a `ZoomColor` and
  `SymbolStyle.haloWidth` a `ZoomDouble`, so that they can change with
  the zoom and the feature. The way back: `haloColor: ZoomColor(color)`,
  `haloWidth: ZoomDouble(width)`. `SymbolStyle.textProperties` is no
  longer required.
* **Breaking:** The labels of all layers are placed together, once per
  frame, as MapLibre places them: from the top layer of `GpuMap.layers`
  down, so the labels of an upper layer win, and within a layer the most
  important ones, as before. Before, every layer placed its own labels,
  and the labels of different layers covered each other. Now the labels
  of lower layers hide under the labels and markers of upper layers: a
  name of the base map under a name of the app's data, or under a marker
  of a `MarkerLayer`. Markers (and the labels of a `SymbolStyle` with
  `allowOverlap`) still always show. The heights of a `ContourLayer` give
  way to the labels of every other layer. The way back:
  `ignorePlacement: true` on the `MarkerLayer`, or on the `SymbolStyle`s
  of the upper layer, leaves the labels under them alone.
* Fixed: with `padding`, the camera kept half the height of the map
  around the camera center inside the world, so at a low zoom a map with
  a sheet could show past the north or south edge of the world. It now
  keeps the whole map inside, and a new padding moves the camera back in.
* Values from feature properties: `Expression` is a value worked out for
  each feature from its properties, its feature state and the zoom, with
  the operators and the rules of MapLibre's style expressions:
  `ZoomDouble.expression(Expression.get('lanes') * 2)`,
  `ZoomColor.expression(...)`, `Filter.expression(...)`,
  `SymbolStyle.text` and `SymbolStyle.icon`, `ExtrusionStyle.height` and
  `base`, `SymbolStyle.sortKey`. `Expression.fromJson` reads the JSON form
  of MapLibre. Expressions compare by value; values that do not depend on
  the feature cost nothing more. A style layer whose values read the
  feature state is built again when a state changes. Numbers are
  JavaScript's (`["%", 5, 0]` is NaN, whole numbers do not wrap around);
  a value that fails for a feature gives that feature its fallback, and
  `evaluate` throws only an `ExpressionException`. `coalesce` passes over
  an `image` that the sprite sheet lacks, as MapLibre does
  (`evaluate(availableImages:)`).
* `SymbolStyle.iconRotate` turns icons and `SymbolStyle.iconOpacity`
  makes them translucent. `SymbolStyle.iconRotationAlignment` and
  `iconPitchAlignment` (`SymbolAlignment.map`, `viewport`, `auto`) turn
  icons on points with the map and lay them on the ground, as MapLibre's
  `icon-rotation-alignment` and `icon-pitch-alignment`, which style
  documents now read. The label material turns such an icon and makes it
  translucent, so all its turns share one picture.
* Markers turn, lie on the ground, have a draw order and an opacity:
  `MapPin.rotation` (degrees clockwise from north: the icon turns with the
  map), `MapPin.flat`, `MapPin.zIndex` (higher in front; of one z order
  the markers further south, as before) and `MapPin.opacity`, for a
  `MarkerLayer` with or without clusters. With clusters, `zIndex` orders
  the markers of one kind only (upright, turned or lying, pin or dot):
  each kind is a symbol layer of its own. A marker of opacity 0 is left
  out: not drawn, not hit, and it keeps no label away (with clusters it
  is not counted in them either). A tap, the cursor and
  `renderedFeatures` find a turned or lying marker by its shape.
* A `MarkerLayer` without clusters draws its markers as one set that is
  updated in place, without tiles: build it again with markers that moved
  (vehicles, every second) and only what changed is sent to the GPU; one
  picture holds their icons and texts and is made again only for new
  ones. A marker that moved glides to its new place in
  `MarkerLayer.glideDuration` (300 ms) and turns the short way; it jumps
  when the platform asks for less motion, when it moves further than the
  view is wide, and when the user dropped it after a drag. `MapPin.id`
  keeps markers apart when the list changes; without one they are matched
  by their place in the list. A list changed in place is seen too. When
  more icons than one picture of 4096 pixels a side holds are needed, the
  markers whose icons do not fit are left out, and the map says so once.
* `MarkerIcon.fromWidget(widget, context: context)` makes the icon of GPU
  markers from a widget of the app: it draws the widget once, off screen,
  with the theme, text direction, media query, localizations and asset
  bundle of `context`, at the screen's pixel ratio, and waits a moment for
  the images in it and for localizations that load asynchronously.
  `MarkerIcon.dispose` releases the picture. The widget is drawn outside
  the app's `Material`: put Material widgets and text in
  `Material(type: MaterialType.transparency)`, or give the text a style
  of its own. Widgets that find their parts by a `GlobalKey` (Material's
  `Ink`, in chips and list tiles) or need an `Overlay` (`Tooltip`) cannot
  be drawn.
* Style documents: numbers, colors, label texts, icon names and sort keys
  computed from feature properties are read (`["*", ["get", "lanes"], 2]`,
  `["concat", ...]`, `interpolate` over a property, functions of the old
  syntax) instead of being replaced by their default. A `match` or `case`
  on such a value is worked out for each feature; the layer is no longer
  drawn once per case (which kept its features in another order and gave
  the parts ids such as `roads#2`). Values that cannot differ within one
  layer here (caps, joins, dashes, patterns, fonts, placement) are still
  drawn once per case. Filters written as expressions are read as
  `Filter.expression` wherever the filters of the package would decide
  otherwise than MapLibre. A text field of several tokens
  (`{name:latin}\n{name:nonlatin}`) now shows all of them, as in MapLibre.
  `icon-rotate`, `icon-opacity` and `text-halo-*` that change with the
  zoom are read. A value that fails for every feature is reported to
  `onWarning` and takes its default.
* Style documents: a text field computed from several properties now
  shows what MapLibre shows. OpenFreeMap's Liberty, Bright and Positron
  write names as `["case", ["has", "name:nonlatin"], ..., ["coalesce",
  ["get", "name_en"], ["get", "name"]]]`: features with an English name
  (`name_en`) now show it ("Red City Hall" where it was "Rotes Rathaus"),
  as in MapLibre, unless a `language` is given to `MapStyleJson`. Before,
  the first of the properties the field names was shown (`name:latin`).
* Fixed: style documents read filters written as expressions as MapLibre
  does where they convert or test types: `["to-number", ["get", ...]]`,
  `["to-string", ...]` and `["typeof", ...]` were taken for the bare
  property, `["in", "text", ["get", "key"]]` (a text search) for the old
  `in`, `["==", ["geometry-type"], "MultiPolygon"]` matched polygons, and
  a part that fails (`["<", ["get", "x"], 5]` where `x` is no number)
  under `any` or `!` did not leave the feature out.
* Fixed: functions of the old syntax of the zoom with `"type":
  "interval"` keep the output of a stop up to the next one; they were
  interpolated.
* Fixed: label texts read from `SymbolStyle.textProperties` write numbers
  as MapLibre does, `2962` rather than `2962.0`, on every platform.
* `SymbolStyle.ignorePlacement` and `MarkerLayer.ignorePlacement`: labels
  and markers that keep no other label away. Style documents read
  `text-allow-overlap`, `icon-allow-overlap`, `text-overlap`,
  `icon-overlap`, `text-ignore-placement` and `icon-ignore-placement`; a
  label of an icon and a text shows over others when both may, and keeps
  others away unless both ignore placement.
* A tile keeps up to 8192 labels with `allowOverlap` (markers) and, beside
  them, as many other labels as the tiles of any layer. Before, one layer
  of markers in a style let the names of its tiles grow to 8192 too.
* 3D models: `ModelLayer` shows glTF models (`.glb`, or `.gltf` with the
  files it names, next to it or at addresses of their own) from
  `ModelSource.url`, `.asset` or `.bytes`. A
  `MapModel` has its real size in meters times `scale`, a `heading`,
  `pitch` and `roll`, and an `altitude` above the ground or above sea
  level (`AltitudeMode`); `minPixelSize` keeps it visible when zoomed out.
  Each file is loaded once, through the map's cache, and all copies of it
  are drawn together, one instanced draw per mesh. Models stand on
  terrain and on a 3D Tiles ground, bend with the globe, and take part in
  taps, hover, `MapController.hitTest` and `renderedFeatures`
  (`ModelHit`); a `draggable` model follows the finger
  (`onModelDragEnd`). Region downloads take the files along. The layer
  reports `MapLayerReady` and `MapLoadError`; a file a `.gltf` file names
  that cannot be read fails the model and is tried again, also a picture.
  Translucent parts of models are drawn over the ground behind them. A
  list of models changed in place is noticed too.
* Fixed: zooming or turning around a point at a limit of the camera (the
  edge of the world, or of `cameraBounds`) moved the view twice as far as
  the limit asked, away from the edge. The view now stays on the edge and
  the point under the pointer stays where the limit allows.
* Fixed: with `CameraBoundsMode.center` (the way `cameraBounds` worked
  before), an area across the antimeridian kept the center in latitude
  only, and one with its east edge past 180 (`170` to `190`) moved a center
  inside it, at -175 say, to its west edge. The longitude is now kept in
  such areas, at the nearest edge.
* Fixed: after a long flight over the globe the map could draw nothing
  or flicker. flutter_scene raised the near plane of the camera to the
  nearest bounds it saw and kept it beyond the far plane; the map now
  keeps its own near plane (`Scene.fitNearPlane` is off).
* Feature state: `MapController.setFeatureState(layer, id, {'hover':
  true})` gives a feature of a vector layer values that the style can
  depend on with `Filter.state('hover')`, for a highlight under the mouse
  or a selection. `featureState` reads them, `removeFeatureState` takes
  them away, and `MapFeatureHit.stateId` is the id of a hit feature. Only
  the tiles that hold the feature are built again, without a download.
  Style documents read `feature-state` in filters and in `case`
  expressions.
* `MapController.snapshot` takes a picture of the map, with its labels and
  credit line, and with `withChildren` also the widgets over it.
* Keyboard: while the map has the focus (after a click into it, or with
  Tab), the arrows pan, `+` and `-` zoom, and Shift with the arrows turns
  and tilts. `MapInteractions.keyboard` turns it off. Keys typed into text
  fields are left alone.
* Accessibility: a screen reader reads the map as one region with its
  place and zoom (`GpuMap.semanticsLabel` names it) and zooms it with the
  increase and decrease actions; `MapMarker.semanticsLabel` (with
  `MapMarker.onTap`, as a button) and the scale bar's distance are read;
  camera moves jump instead of gliding when the platform asks for less
  motion.
* The location of the user: `UserLocationLayer` draws a dot, an accuracy
  circle in meters and a heading cone from a `MapUserLocation` that the
  app gives (from any location plugin; the package asks for no
  permission). They lie on the ground and on terrain, bend with the globe,
  glide to a new location, and can take a look of their own
  (`UserLocationStyle`, `dotBuilder`). `MapController.followMode`
  (`MapFollowMode.position`, `heading`) keeps the location in the middle,
  and the map turned to the heading; a drag of the map ends it.
  `MapLocateButton` gives the logic of a button for it.
* Controls without a look of their own: `MapCompass` (the bearing and a way
  back to north), `MapScaleBar` (a round distance and its length, in
  `MapScaleUnits.metric`, `imperial`, `nautical` or `both`) and
  `MapZoomButtons` (zoom in and out, and whether the limits are reached).
  Each takes a builder; the app draws them in its own style.
* The credit line becomes a small round button on maps 640 pixels wide or
  narrower, which opens and closes the credits. `GpuMap.attributionBuilder`
  draws the credits in an app's own way.
* Dragging markers: `MapMarker(draggable: true)` follows the finger and
  reports `onDragStart`, `onDrag` and `onDragEnd`; a `MapPin` with
  `draggable: true` is dragged with a picture of it under the finger and
  reports to `MarkerLayer.onMarkerDragStart`, `onMarkerDrag` and
  `onMarkerDragEnd`. The map does not pan while a marker is dragged.
  Custom layers take part through `MapLayer.handlesDrags` and `dragFor`
  (`MapLayerDrag`).
* `MapPopup`: any widget standing above a place of the map and pointing at
  it, kept inside the map; hidden while the place is out of view.
* Hover: `onHover` on `VectorTileLayer`, `DataLayer`, `PolylineLayer`,
  `PolygonLayer`, `MarkerLayer` and `Tiles3DLayer` tells what the mouse is
  over (on the web and on desktops), and null when it leaves; each layer
  hears of its own features. `cursor` sets the mouse cursor over a layer;
  a layer with `onTap` shows a hand by default. Custom layers take part
  through `MapLayer.handlesHover`, `handleHover` and `hoverCursor`.
* `MapController.renderedFeatures` lists what the layers draw in an area of
  the screen, or in the whole view: features of vector maps and own data,
  and the labels and markers that show. `MapViewport.groundUnder` gives the
  ground under a screen rectangle.
* `MapController.events`: a stream of what happens while the map loads.
  `MapLayerReady` when a layer has its tile source, sprite sheet or
  tileset; `MapRendered` once everything in view is drawn and the camera
  rests (failed tiles do not hold it back); `MapLoadError` for every
  download or decoding that fails, with the layer, the address without its
  query, and the HTTP status. Custom layers take part through
  `MapLayerRenderer.isLoading` and `MapLayerHost.report`.
* Camera padding: `MapController.padding` (and `GpuMap.padding`) is the
  part of the map that the app covers, such as a bottom sheet or a side
  panel. The camera center is drawn in the middle of what is left free, and
  every camera move, `fitBounds`, zooming without a focal point and the
  momentum of a drag work there. `animateTo` and `flyTo` take a `padding`
  to move it along with the camera. `MapViewport.padding`,
  `centerOnScreen` and `frustum` tell custom layers about it.
* The tiles of a view now reach every corner of the screen: the far end of
  the view was measured along the top edge only.
* Lines beside their geometry: `LineStyle.offset` and `MapPolyline.offset`
  move a line by a number of logical pixels to its right (to its left when
  negative), with the corners of the moved line. Style documents give it as
  `line-offset`. A tap finds the line where it is drawn.
* Lines drawn with a picture: `LineStyle.pattern` repeats an image of the
  sprite sheet along the line, as high as the line is wide. Style documents
  give it as `line-pattern`.
* Colors along a line: `LineStyle.gradient` and `MapPolyline.gradient`
  color a line by how far along it a point is, from 0 at its start to 1 at
  its end. `MapFeature.line(pointColors: ...)` and
  `MapPolyline.pointColors` give every point a color of its own, for a
  `LineStyle` with `pointColors`. Both need lines whose whole length is
  known, so they work on data of the app (`MapData`, `DataLayer`,
  `PolylineLayer`); lines of a tile server keep their color.
* Trims: `LineStyle.trim` and `MapPolyline.trim` hide a range of a line,
  such as the part of a route that is already travelled. A trim can change
  every frame; the tiles are not built again.
* Great circles: `MapFeature.line(geodesic: true)` and
  `MapPolyline.geodesic` make a line follow the shortest way on the globe.
  Lines of the app whose longitudes run past ±180 are drawn across the
  antimeridian.
* Style documents: `MapStyleJson.loadDocument` and `parseDocument` read
  `geojson` sources as `DataLayer`s, and `line-gradient` and
  `line-trim-offset` of their layers when the source has `lineMetrics`.
  `loadDocument` downloads GeoJSON that a source gives by its address.
* In the tiles of a `MapData`, every piece of a line is a feature of its
  own, with the properties `$start` and `$end` (how far along the line the
  piece runs) and, for colors per point, `$colors`.
* WMS: `RasterTileSource.wms` shows the layers of a WMS server, one GetMap
  image per map tile in EPSG:3857 (Web Mercator), with WMS 1.3.0 or 1.1.1.
* WMTS: `RasterTileSource.wmts` shows a WMTS layer whose tile matrix set is
  Web Mercator (`GoogleMapsCompatible`), from a RESTful template or with
  GetTile requests in key-value pairs. `tileMatrix` takes identifiers such
  as `EPSG:3857:{z}`. A tile outside the area of the layer
  (`TileOutOfRange`) counts as empty, also offline: the cache keeps it as
  a tile that is not there. In a RESTful template, `parameters` fill the
  placeholders of their names, such as a dimension `{Time}`.
* Tile addresses understand `{bbox-epsg-3857}`, the bounding box of the
  tile, as MapLibre does. Style documents with such raster sources are no
  longer left out.
* A tile request that gets a text instead of a tile, such as the exception
  report of a WMS server, fails with the code of the report
  (`LayerNotDefined`, for example). The cache does not keep such reports,
  and a region download counts them as failed.
* Region downloads (`cache.download`) take WMS and WMTS layers.
* The documentation shows how to add satellite images (EOxCloudless,
  Esri World Imagery, MapTiler) and traffic (TomTom, HERE), with the terms
  of each.
* Errors of tile requests no longer show the query of the address, where
  keys are: before, a failed request of a source with a key in its address
  (`RasterSources.thunderforest`, for example) printed the key in the log.
* PMTiles: `VectorTileSource.pmtiles` and `RasterTileSource.pmtiles` show
  the tiles of a PMTiles archive (version 3). `PMTilesArchive.url` reads an
  archive on a server in parts, with HTTP range requests through the map's
  client and cache; `PMTilesArchive.file` (not on the web),
  `PMTilesArchive.asset` and `PMTilesArchive.bytes` read one on the device.
  The zoom levels and the credit line come from the archive. Gzip is read;
  an archive with brotli or zstd compression, or of the wrong kind for its
  source, shows nothing and says why once in the log. `PMTilesReader` opens
  an archive for its header and metadata. A MapLibre style document can
  name an archive as `pmtiles://<url>`. A broken archive (numbers of 2^53
  or more, a directory or metadata larger than 16 MiB, data that cannot be
  unpacked) throws a `PMTilesException`, and so does an archive that
  changes on its server again while it is read anew.
* `RasterTileSource.memory` takes a function that reads image tiles, as
  `VectorTileSource.memory` does for vector tiles: for MBTiles files, for
  example, as the README shows. Gzipped tiles from such a function are
  unpacked.
* `MapCache` keeps a part of a file that is asked for with a `Range` header
  as an entry of its own: the range follows the address in its key, after
  a `#`. Before, a stored answer for the whole file answered a request for
  a part of it. A region download (`cache.download`) fetches the parts of a
  PMTiles archive on a server that the region needs.
* `ImageOverlayLayer`: one picture on the map, placed by its four corners
  (`ImageCorners`, or `ImageCorners.bounds` for a rectangle): a scanned
  historic map, a floor plan, a drone photo. Any four corners that make a
  convex shape will do; the picture is mapped with a perspective transform,
  so the lines of a turned or skewed picture stay straight. It lies on the
  terrain, bends with the globe and fades into the haze like image tiles.
  The picture is an `ImageProvider` (asset, file, memory, network), or a
  file from an address (`ImageOverlayLayer.url`) that is downloaded through
  the map's cache and saved by `MapCache.download` for offline use.
* `MapStyleJson.loadDocument` and `parseDocument` read `image` sources (a
  `raster` layer on a picture with four `coordinates`) as
  `ImageOverlayLayer`s.
* Clusters carry totals of a property of their points:
  `MapClustering(totals: {'seats': ClusterTotal.sum('seats')})`, with
  `ClusterTotal.sum`, `min`, `max`, `count` and `mean`. They are properties
  of the cluster, so style layers filter and label clusters by them, and a
  tap on a cluster finds them in `MapFeatureHit.properties` (also in
  `MarkerLayer.onClusterTap`). Only numbers count; a cluster where no point
  has one gets no total. A mean is that of all the points, also for a
  cluster made of clusters. `MapPin.properties` gives markers the values.
* Files of your own data: `MapData` reads KML and KMZ (`MapData.kml`,
  `MapData.kmz`), GPX (`MapData.gpx`), TopoJSON (`MapData.topoJson`),
  FlatGeobuf (`MapData.flatGeobuf`) and shapefiles (`MapData.shapefile`), in
  Dart, on every platform and without new dependencies.
  `MapFeature.fromKml`, `fromKmz`, `fromGpx`, `fromTopoJson`,
  `fromFlatGeobuf` and `fromShapefile` give the features. The style of a KML
  placemark becomes properties (`stroke`, `stroke-width`, `fill`, `icon`,
  ...); GPX routes and tracks keep a height and a time for each point
  (`elevations`, `times`). FlatGeobuf files and shapefiles are read in
  longitude and latitude (WGS 84) only; other coordinate systems are refused
  with a `FormatException`. Broken records are left out, on the web too; a
  TopoJSON polygon with a broken hole keeps its outline.
* **Breaking:** Own data: properties that are not texts, numbers or
  booleans (lists, maps, dates) are no longer written into the tiles of a
  `MapData`. Before, lists and maps went in as their JSON text: style
  layers could show or compare that text, and `MapFeatureHit.properties`
  and `renderedFeatures` had it; a `DateTime` stopped the tile from being
  made. `MapFeatureHit.feature` still has every property as it was given.
  The way back: read such values from `hit.feature!.properties`, or put
  the text into the properties yourself, for example
  `{...properties, 'tags': jsonEncode(properties['tags'])}`.
* Region downloads of an area all around the world (west -180, east 180)
  fetched only the first column of tiles; they take every column now, and
  the picture of an `ImageOverlayLayer.url` on it.
* `MapCache.defaultKey` also leaves out the signatures of presigned
  addresses: `X-Amz-Signature`, `X-Amz-Credential`, `X-Amz-Security-Token`,
  `X-Amz-Date` and `X-Amz-Expires` (Amazon S3), `X-Goog-Signature`,
  `X-Goog-Credential`, `X-Goog-Date` and `X-Goog-Expires` (Google Cloud
  Storage). They are not written to the store, and a file is found again
  after its address was signed anew. Answers stored under such addresses
  are downloaded once more.
* `MapCache.defaultKey` no longer throws for a query parameter whose name
  escapes bytes that are not UTF-8 (`%FF`); every request to such an
  address failed.
* The errors of a region download (`MapDownload.errors`) show addresses
  without their query, whatever its parameters are called.
* Indoor maps: `IndoorLayer` shows the inside of buildings from
  [indoor=](https://indoorequal.org), OpenStreetMap data of rooms,
  corridors, platforms, walls, doors, steps, escalators, elevators, shops
  and names, one level at a time, in a style of its own. indoor='s server
  needs a free API key (`apiKey`); a server of your own (`url`) needs none.
  The credit line names indoor=, OpenMapTiles and OpenStreetMap.
* Floors: `MapFloorController` holds the level a map shows and learns the
  levels of the features in view; `MapFloorSwitcher` rebuilds a floor
  switcher of the app's own look when they change. Another level is drawn
  from the tiles already loaded. `VectorTileLayer` and `DataLayer` take a
  controller too (`floors`).
* `Filter.onLevel` filters features by the level of a building, as
  OpenStreetMap writes it: a feature on `0;1` or on the range `-1-2` shows
  on each of those levels. For data of your own as well.
* A vector layer whose style layers all hide at the zoom of the view no
  longer downloads tiles there.

## 0.1.1

* Windows: the file cache (`FileCacheStore`) no longer fails with "Access
  is denied" when it replaces or removes an entry that is being read at the
  same moment, and an offline region that was removed while the map read
  from it no longer comes back when the app starts again.

## 0.1.0

First version: a map widget for Flutter in pure Dart, drawn on the GPU with
[flutter_scene](https://github.com/bdero/flutter_scene). It wraps no native
map SDK, so one code base runs on Android, iOS, the web, macOS, Linux and
Windows. It needs Flutter 3.47 or newer and the Flutter GPU switch of each
native platform.

### The map

* `GpuMap`: an interactive map as one widget. Without any parameter it shows
  OpenStreetMap data from OpenFreeMap, which needs no key.
* Gestures: drag with a fling, pinch and mouse wheel around the pointer,
  twist, two-finger tilt, right-button drag, double tap.
  `GpuMap.interactions` (`MapInteractions`) turns them off one by one.
* `MapController`: `jumpTo`, `animateTo`, `flyTo`, `fitBounds`, `zoomBy`,
  the conversion between screen and geographic positions, `visibleBounds`
  and `isMoving`. `GpuMap.controllerOf(context)` gives it to widgets below
  the map.
* Camera limits and events: `cameraBounds`, `minZoom`, `maxZoom`,
  `maxPitch`, `onCameraChanged`, and `onCameraIdle` for the moment the
  camera has come to rest.
* Globe: zoomed out, the map is a sphere (`MapProjection.globe`, the
  default): round below zoom 5, flat from 6.5, changing smoothly in between.
  Tiles, labels, markers, gestures and hit-testing follow it.
  `GpuMap.projection` selects the flat map at every zoom, `spaceColor` what
  is around the globe.
* Sky: above the horizon of a tilted map the widget draws a sky
  (`GpuMap.sky`, `MapSky`), a day sky over a light map and a night sky over
  a dark one, optionally with a sun (`MapSun`). The map fades into its haze
  between `hazeStart` and `hazeEnd`. `MapSky.custom` takes any sky source of
  flutter_scene. With a sky the camera tilts up to 80°, without one to 60°.
* The credits of the layers show in the bottom right corner and go on in a
  further line when they are wider than the map; `showAttribution: false`
  leaves them to the app.
* Where Flutter GPU is not available (in `flutter test`, or without the
  platform switch) the widget shows its background, its children and a
  note instead of failing.

### Vector maps

* `VectorTileLayer`: OpenStreetMap vector tiles in the OpenMapTiles and
  Shortbread schemas, with fills, lines, labels, icons, road shields, fill
  patterns and buildings that rise when the map is tilted.
* Ready-made styles: `MapStyles.openFreeMap()`, `osm()`, `openMapTiles()`,
  `shortbread()` and `cycling()`, with the light and dark `MapTheme` and a
  `language` for the names.
* Styles in Dart: a `MapStyle` is a list of `FillStyle`, `LineStyle`,
  `ExtrusionStyle`, `SymbolStyle` and `CircleStyle` layers with `Filter`s
  and the zoom-dependent values `ZoomDouble` and `ZoomColor`.
* `MapStyleJson.load` and `parse` read MapLibre / Mapbox GL style
  documents: layers, filters in the old and the expression syntax, zoom
  functions, `interpolate` and `step` expressions, values that depend on
  the feature, and the sprite sheet of the style. `loadDocument` and
  `parseDocument` read a style as a whole into a `MapStyleDocument`: its
  `raster`, `hillshade` and `heatmap` layers as map layers in drawing
  order, and the terrain, sky and camera it names.
* Sources: `VectorTileSource.tileJson`, `.xyz` and `.memory`, which takes a
  function that makes tiles.
* Labels are laid out by Flutter's text engine: street names bend with their
  roads, labels make room for each other and hide behind terrain.
  `fontFamily` on styles, style layers and the ready-made styles selects the
  font, and `MapStyleJson.load(fonts: ...)` maps the font names of a style.
* Sprites: `MapStyle.sprite` names a MapLibre sprite sheet for
  `SymbolStyle.iconImage` and `FillStyle.pattern`; `SpriteSheet.fromImages`
  and `SpriteSheet.paint` make one in the app.
* `VectorTileLayer(labelsOnly: true)` draws only the names, for on top of an
  image map or a 3D model.

### Image maps

* `RasterTileLayer`: maps from image tiles (XYZ, TMS, TileJSON), with
  `RasterSources` for the standard OpenStreetMap map, OpenTopoMap, CyclOSM,
  the Humanitarian style, Waymarked Trails overlays and Thunderforest. URL
  templates understand `{s}`, `{-y}` and `{r}`.
* Layers are painted in list order: a transparent overlay can lie on a
  vector map, and vector buildings can stand on an image map.
* `HeatmapLayer`: the density of the points of a vector tile layer as
  colors, as MapLibre's heatmap layers draw it.

### Terrain

* `GpuMap.terrain` (`MapTerrain`): real ground heights from elevation tiles
  in Terrarium or Mapbox Terrain-RGB encoding (`ElevationSource`; the
  default, `ElevationSources.terrarium`, covers the world without a key).
  Vector and image layers, buildings, labels and markers follow the ground,
  the camera and the gestures work on it, and the eye of the camera stays
  out of the hills.
* `HillshadeLayer`: light and shadow on the relief, with or without terrain.
* `ContourLayer`: contour lines traced from the elevation data, with an
  interval that follows the zoom from 500 m down to 10 m, major lines, and
  the heights written along the lines.

### 3D Tiles

* `Tiles3DLayer`: OGC 3D Tiles 1.0 and 1.1. Explicit tile trees and implicit
  quadtrees and octrees; `.b3dm`, `.i3dm`, `.pnts` (also Draco-compressed),
  `.cmpt`, `.glb` and `.gltf` content; glTF with Draco, meshopt, KTX2 and
  WebP.
* `Tiles3DLayer.ion` shows Cesium ion assets, `Tiles3DLayer.google` Google's
  Photorealistic 3D Tiles, with sessions that are renewed and the credits of
  the data in view.
* A tileset can be the ground of the map (`isGround`): camera, gestures and
  labels follow its surface.
* A later 3D Tiles layer replaces the earlier ones where it has models
  (`replaceBelow`, `footprint`, `footprintInset`): a survey of one building
  takes the place of that building in the model below.
* `origin`, `originHeight`, `heading` and `scale` place a tileset that has
  no location of its own.
* Hit testing: `Tiles3DLayer.onTap` and `MapController.hitTest` report the
  place on a model and, with `Tiles3DLayer.features`, the feature that was
  hit and its properties, from the batch table of a `.b3dm` or from
  `EXT_mesh_features` and `EXT_structural_metadata`.

### Data of the app

* `MapData` holds points, lines and polygons of the app (from GeoJSON with
  `MapData.geoJson`, or as `MapFeature`s). `DataLayer` draws them with the
  style layers of a vector map; `PolylineLayer` and `PolygonLayer` are the
  short form for a few shapes with their own colors.
* `MarkerLayer`: markers drawn on the GPU (`MapPin` with a `MarkerIcon` and
  a text), as many as there are, with `MapClustering` to gather markers that
  come close together.
* `MapMarker`: Flutter widgets pinned to places of the map.
* Taps: `VectorTileLayer.onTap` (also on the data layers) and
  `MapController.hitTest` report the label, marker, building, road or area
  under a point as a `MapFeatureHit` with its properties.
  `MarkerLayer.onMarkerTap` and `onClusterTap`; `GpuMap.onTap` and
  `onLongPress` report the place.

### Cache and offline use

* `MapCache`: a cache for everything a map downloads (tiles, styles,
  sprites, 3D Tiles), given to the map as `GpuMap.cache`. Policies
  `cacheFirst`, `networkFirst` and `cacheOnly`, `maxAge` with `ETag`
  revalidation, and keys that leave API keys, tokens and sessions out.
* Offline regions: `cache.download(name, MapRegion, layers: ...)` fetches
  what the layers need for an area, with progress, cancel and a request
  limit.
* Stores: files in the app's support folder (`MapCache.open()`),
  `FileCacheStore`, `MemoryCacheStore`, or an own `MapCacheStore`.

### Custom layers

* A `MapLayer` with a `MapLayerRenderer` adds flutter_scene nodes to the
  map. The renderer gets the viewport of every frame (`MapFrame`,
  `MapViewport`), and through its `MapLayerHost` the terrain heights, the
  client of the map's cache and a way to ask for frames.
* A layer can take part in the draw order (`groundRenderOrder`,
  `overlayRenderOrder`), in taps (`hitTest`, `handlesTaps`), in the credit
  line, be the ground of the map (`MapGroundSurface`), and claim areas that
  layers below give way in (`MapCutout`).
* `ImageTileLayer` is the base for layers that paint a picture per tile.
