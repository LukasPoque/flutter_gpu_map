## Unreleased

* **Breaking:** the package uses `flutter_scene` 0.25 and needs Flutter 3.47.6.
  An application with `flutter_scene` in its own dependencies needs `^0.25.1`.
  The world of `flutter_scene` is right-handed now. The map takes care of that:
  the positions that a custom layer gives its nodes stay as they were, with
  `+z` north. These change for custom layers:
  * `MapViewport.transformAt` has `+z` in the south, as `flutter_scene` and glTF
    have it. An imported model looks as before. A mesh that you made with `+z`
    in the north has to change the sign of its `z`, or multiply the transform
    with `Matrix4.diagonal3Values(1, 1, -1)`.
  * Nodes that you add to `host.scene` yourself, not under the node of the
    layer, are in the world of `flutter_scene`: `-z` is north.
  * A material of your own that moves its vertices gets `world_position` and
    `camera_position` in that world.
* New: an application can leave out the shaders of `flutter_scene` that the map
  does not use, and get smaller ones for lit 3D models. The application for
  Windows is 15 MB smaller, and the first lit model appears without a third of
  the wait. See "Installation" in the README.
* New: Gaussian splats. A `Tiles3DLayer` streams them from 3D Tiles whose glTF
  files use `KHR_gaussian_splatting`, also compressed as SPZ
  (`KHR_gaussian_splatting_compression_spz_2`), as Cesium ion makes them. A
  `ModelLayer` shows a single scan from an `.spz`, `.ply`, `.splat` or glTF
  file. Both can be tapped. Splats in 3D Tiles replace the 3D Tiles layers
  below them as meshes do: these are lowered to just under the ground of the
  scan, into a pit as well.
* New: `Tiles3DLayer.cutBelow` cuts a hole into the 3D Tiles layers below
  instead of lowering them.
* New: `Tiles3DTimelineLayer` shows one of several captures of a place, for a
  time slider: models, point clouds or Gaussian splats of every month. The
  captures around the one shown are loaded ahead, as many as fit into a memory
  budget, and another one is shown from one frame to the next. One that is not
  loaded yet replaces the last one only when there is something of it for all
  of the view.
* 3D Tiles are read, put in place and trimmed for the layers above off the UI
  thread, and trimming takes a twentieth of the time. A map with a second
  tileset on top of a city no longer stutters while either of them loads.
* A point of a point cloud takes 16 bytes on the GPU instead of 312.
* Gaussian splats show once they are sorted, not in the wrong order for a
  moment, and two isolates sort all of them instead of one for each tile.
* On Windows the graphics card gets the next picture before it is done with the
  last one, so it draws up to half as many pictures again.
* Lines, circles, markers and labels are drawn up to two and a half times as fast
  on graphics chips from Intel.
* While the map moves, it is drawn without multisampling where the graphics chip
  is too slow for it and where that helps: a chip in the processor draws Gaussian
  splats three times as fast. A map at rest is drawn in full quality as before.
* Fixed: Google's 3D Tiles stayed empty in some places when the map started
  close to the ground there or jumped to it.
* Fixed: a tile of a tileset was taken away before finer ones could be shown
  in its place, where those hang under a tile that has no models and refines
  with `ADD`.
* Fixed: on Windows a zoom with two fingers on a trackpad moved the map towards
  its lower right corner. It zooms about the mouse pointer.
* Fixed: Google's 3D Tiles became a blur for a moment when the camera moved a
  little. While a tile at the edge of the view loaded, a coarse one took the
  place of all the sharp ones around it; now it fills the gap only.
* Fixed: 3D Tiles that make room for a tileset above them had cracks along the
  outline of it, through which the background showed.
* Fixed: credits that Cesium ion sends as pictures (its own and Google's) were
  missing in the credit line. A credit that several layers share is shown once,
  and `attributionBuilder` gets the credits one by one.
* Fixed: `MapController.fitBounds` threw an error on a map with a `minZoom`
  above 18, and so did a map whose `maxZoom` is below the zoom at which the
  world fills its height.
* Fixed: connection errors of PMTiles archives and sprite sheets showed the
  whole address, with its key or signature.
* Fixed: a TileJSON document with `"scheme": "tms"` was drawn upside down.
* Fixed: a PMTiles archive that was replaced on its server while it was read
  could give wrong tiles.
* Fixed: a download was lost when the cache could not be read or written. A
  cache folder that could not be opened is tried again. In a region download
  an answer that cannot be saved counts as a failure.
* Fixed: the login page of a network could be kept in the cache in place of a
  tile. Pages that are already there are asked for again.
* An old entry of the cache is used when a server answers 429.
* The cache keeps no answers with an access token in them (Cesium ion), and
  its keys leave out user names, passwords, signatures of CloudFront,
  `subscription-key` and `appid`.
* Fixed: region downloads fetch the sprites of a style with their key and
  headers and report a missing sheet. Regions of small PMTiles archives no
  longer freeze the app and can be cancelled.
* Fixed: points at longitude 180 were not drawn. Points without a place (NaN,
  empty points of FlatGeobuf files) are left out.
* Fixed: a hole that touches its outline in a shapefile was not cut out.
* Fixed: maps with more than six line, area or marker layers drew all their
  tiles again on every rebuild.
* Fixed: new and dropped markers stood at sea level on terrain until the
  camera moved.
* Fixed: single letters of a name along a bent street could stand upside down.
* Fixed: a tile with more labels than fit into one picture showed none; the
  most important ones that fit are drawn now.
* Fixed: closed outlines had a gap at their first corner with mitered joins.
* Fixed: lines with an offset bent away at repeated points.
* Fixed: a sudden change of color in a gradient was blurred where the line has
  a corner.
* Fixed: labels whose feature has no value for `sortProperty` or `sortKey` come
  last, also with `sortDescending`, and large sort values keep their order.
* Fixed: vector sources of a style document with `"scheme": "tms"`, zoom
  functions with `cubic-bezier`, layer ids with a `#`, and texts in the
  conditions of color expressions were not read right.
* Fixed: taps found invisible circles and lines and missed icons without text.
  Of two streets of one name, the one under the label is reported.
* Dashes and patterns of long lines stay exact on GPUs with half floats.
* Failed downloads are tried again on time also while the map stands still,
  without drawing frames meanwhile.
* **Breaking:** the headers of a `Tiles3DLayer` and the key in its address go
  to the server of the tileset only, no longer to other servers its files
  are on. A tileset with files on another server that wants a key needs the
  key in those addresses, or an `httpClient` that adds it. Subtree files and
  external models get the key now.
* Fixed: a tile of a tileset that is missing on the server (404, 410) or
  cannot be read was downloaded over and over and kept the tiles beside it
  from showing in detail. It is reported once.
* Fixed: sessions of Google's 3D Tiles that ran out while the map was idle, or
  that were in the cache, are renewed without moving the camera again.
* Fixed: models that a layer above has cut open can be tapped, and outlines
  across the antimeridian cut the layers below.
* Credits and exact placement work for glTF files with a large description, for
  `.gltf` files and for instanced models. The features of 3D models read
  `noData`, `default` and `schemaUri`.
* Fixed: a change of `MapTerrain.exaggeration` threw away elevation tiles that
  were on their way, and elevation tiles that failed were not tried again.
* Fixed: contour lines vanished for a moment while newer ones were traced.
* Fixed: an error of the tile source was not reported after one of the sprite
  sheet, and a late sprite sheet could replace a newer one.
* Data of your own is cut into tiles faster (long tracks by a factor of 10 and
  more) and in turns of two milliseconds, so that frames are not held up while
  tiles are made.
* Fixed: two fingers side by side that moved up or down turned the map
  instead of tilting it when the left finger was down first.
* Markers without clusters are drawn faster: a layer of markers without texts
  takes half the vertices, markers that did not change cost nothing when the
  layer is built again, and markers over an image map are placed without
  measuring each one.
* Lines and areas of the app's own data are drawn with fewer points when the
  map is zoomed out, at most a quarter of a pixel from where they are.
  `MapData.tolerance` sets that distance; 0 keeps every point, which a
  `CircleStyle` on the points of a line needs.
* Circles are one square each, cut round by the graphics chip, and round
  corners of thin lines take fewer triangles.
* Flat maps of image tiles, lines, circles and markers are drawn without
  multisampling, which they do not need. Maps with buildings, terrain, the
  globe, the horizon or areas without an outline still use it. A custom layer
  that does not need it says so with `MapLayerRenderer.hasHardEdges`.
* The map keeps at most 128 MB of tiles that are not in view.

## 0.2.0

More of what apps need around a map: markers that move, turn and come
from widgets, 3D models, popups, the location of the user, controls,
events and feature state; style values calculated from feature
properties; one label placement for all layers; and new sources and file
formats. Four changes break existing code or change what a map shows;
each says how to get the old behavior back.

### Breaking changes

* `GpuMap.cameraBounds` keeps the whole view in the area, not only the
  camera center, as MapLibre's `maxBounds` does. The view counts as it is
  when it looks straight down, turned with the bearing, and the part under
  `padding` is included; the map zooms in where the area is smaller than
  the view. `GpuMap.cameraBoundsMode` (`CameraBoundsMode`) chooses, and
  `MapController.boundsMode` tells. The way back:
  `cameraBoundsMode: CameraBoundsMode.center`.
* The labels of all layers are placed together, from the top layer of
  `GpuMap.layers` down, as MapLibre places them. The labels of lower
  layers now hide under the labels and markers of upper layers; markers
  still always show, and contour heights give way to all other labels.
  The way back: `ignorePlacement: true` on the `MarkerLayer`, or on the
  `SymbolStyle`s of the upper layer.
* `SymbolStyle.haloColor` is a `ZoomColor` and `SymbolStyle.haloWidth` a
  `ZoomDouble`, so they can change with the zoom and the feature. The way
  back: `haloColor: ZoomColor(color)`, `haloWidth: ZoomDouble(width)`.
  `SymbolStyle.textProperties` is no longer required.
* Properties of a `MapData` that are not texts, numbers or booleans
  (lists, maps, dates) are no longer written into its tiles. Before, lists
  and maps went in as JSON text and a `DateTime` stopped the tile from
  being made. `MapFeatureHit.feature` still has every property as given.
  The way back: read such values from `hit.feature!.properties`, or put
  the text into the properties yourself
  (`{...properties, 'tags': jsonEncode(properties['tags'])}`).

### Camera

* Padding: `MapController.padding` and `GpuMap.padding` name the part of
  the map that a sheet or a panel covers. The camera center is drawn in
  the middle of the rest, and camera moves, `fitBounds`, zooming without a
  focal point and flings work there. `animateTo` and `flyTo` take a
  `padding` to move along with the camera.
* `MapController.events`: `MapLayerReady` when a layer has its source,
  sprite sheet or tileset; `MapRendered` once everything in view is drawn
  and the camera rests; `MapLoadError` for every download or decoding that
  fails, with the layer, the address without its query and the HTTP
  status. Custom layers take part through `MapLayerRenderer.isLoading` and
  `MapLayerHost.report`.
* `MapController.snapshot` takes a picture of the map with its labels and
  credit line, and with `withChildren` also of the widgets over it.
* Keyboard: while the map has the focus, the arrows pan, `+` and `-` zoom,
  and Shift with the arrows turns and tilts. `MapInteractions.keyboard`
  turns it off. Keys typed into text fields are left alone.
* Accessibility: a screen reader reads the map as one region with its
  place and zoom (`GpuMap.semanticsLabel`) and zooms it with the increase
  and decrease actions; `MapMarker.semanticsLabel` and the distance of the
  scale bar are read; camera moves jump when the platform asks for less
  motion.

### Location and controls

* `UserLocationLayer` draws the location that the app gives
  (`MapUserLocation`): a dot, an accuracy circle and a heading cone that
  lie on the ground and on terrain and glide to a new location
  (`UserLocationStyle`, `dotBuilder`). The package asks for no permission.
  `MapController.followMode` (`MapFollowMode.position`, `heading`) keeps
  the location in the middle; a drag of the map ends it.
* Controls that the app draws in its own look: `MapCompass`,
  `MapScaleBar` (`MapScaleUnits.metric`, `imperial`, `nautical`, `both`),
  `MapZoomButtons` and `MapLocateButton`.
* The credit line becomes a small round button on maps 640 pixels wide or
  narrower. `GpuMap.attributionBuilder` draws the credits in the app's own
  way.

### Markers and popups

* `MapPin.rotation` (degrees clockwise from north; the icon turns with the
  map), `flat` (the icon lies on the ground), `zIndex` (higher in front)
  and `opacity`. With clusters, `zIndex` orders the markers of one kind
  only. A marker of opacity 0 is not drawn and not hit.
* A `MarkerLayer` without clusters draws its markers as one set that is
  updated in place: build it again with markers that moved, and only what
  changed goes to the GPU. A moved marker glides to its new place
  (`MarkerLayer.glideDuration`) and turns the short way. `MapPin.id` keeps
  markers apart when the list changes.
* `MarkerIcon.fromWidget` makes the icon of GPU markers from a widget of
  the app, drawn once at the screen's pixel ratio with the theme, text
  direction and localizations of a context. Put Material widgets and text
  in `Material(type: MaterialType.transparency)`.
* Dragging: `MapMarker(draggable: true)` and `MapPin(draggable: true)`
  report the start, the moves and the end of a drag; the map does not pan
  meanwhile. Custom layers take part through `MapLayer.handlesDrags` and
  `dragFor`.
* `MapPopup`: a widget that stands above a place and points at it, kept
  inside the map.
* Cluster totals: `MapClustering(totals: {'seats':
  ClusterTotal.sum('seats')})`, with `sum`, `min`, `max`, `count` and
  `mean` of a property of the points. `MapPin.properties` gives markers
  their values.
* `SymbolStyle.ignorePlacement` and `MarkerLayer.ignorePlacement`: labels
  and markers that keep no other label away.

### Taps, hover and feature state

* `onHover` and `cursor` on vector layers, own data, markers and 3D Tiles
  tell what the mouse is over; a layer with `onTap` shows a hand.
* `MapController.renderedFeatures` lists the features, labels and markers
  drawn in an area of the screen or in the whole view.
* Feature state: `MapController.setFeatureState(layer, id, {'hover':
  true})` gives a feature values that a style reads with
  `Filter.state('hover')`; `featureState` and `removeFeatureState` read and
  remove them, and `MapFeatureHit.stateId` names a hit feature. Only the
  tiles that hold the feature are built again, without a download.

### Styles

* `Expression`: style values calculated for each feature from its
  properties, its feature state and the zoom, with the operators and the
  rules of MapLibre's style expressions.
  `ZoomDouble.expression(Expression.get('lanes') * 2)`,
  `ZoomColor.expression`, `Filter.expression`, `SymbolStyle.text`, `icon`
  and `sortKey`, `ExtrusionStyle.height` and `base`.
  `Expression.fromJson` reads MapLibre's JSON form. A value that fails for
  a feature gives only that feature its fallback.
* Icons: `SymbolStyle.iconRotate`, `iconOpacity`, `iconRotationAlignment`
  and `iconPitchAlignment` (`SymbolAlignment`).
* Lines: `LineStyle.offset` moves a line beside its geometry,
  `LineStyle.pattern` repeats a picture of the sprite sheet along it,
  `LineStyle.gradient` and colors per point color it along its length, and
  `LineStyle.trim` hides a range of it (the travelled part of a route)
  without new tiles. `MapPolyline` takes the same. Gradients, colors per
  point and trims need lines of the app's own data.
  `MapFeature.line(geodesic: true)` and `MapPolyline.geodesic` follow great
  circles.
* Style documents (`MapStyleJson`) read values, label texts, icons, sort
  keys and filters that are calculated from feature properties, and old
  syntax functions; a `match` or `case` is worked out for each feature
  instead of drawing the layer once per case. They also read `line-offset`,
  `line-pattern`, `line-gradient` and `line-trim-offset` (on GeoJSON
  sources with `lineMetrics`), `icon-rotate`, `icon-opacity`, the icon
  alignments, `*-allow-overlap`, `*-overlap` and `*-ignore-placement`,
  `feature-state`, `geojson` sources (as `DataLayer`s) and `image` sources
  (as `ImageOverlayLayer`s).
* Style documents show the label texts that MapLibre shows. With
  OpenFreeMap's Liberty, Bright and Positron, features with an English name
  (`name_en`) now show it, unless `MapStyleJson` gets a `language`.

### Sources and data

* 3D models: `ModelLayer` shows glTF models (`.glb`, or `.gltf` with its
  files) from `ModelSource.url`, `asset` or `bytes`. A `MapModel` has its
  real size in meters times `scale`, a `heading`, `pitch` and `roll`, and
  an altitude above the ground or the sea (`AltitudeMode`); `minPixelSize`
  keeps it visible when zoomed out. Each file is loaded once, and all
  copies of it are drawn together. Models take part in taps, hover,
  `hitTest` and `renderedFeatures` (`ModelHit`) and can be dragged.
* WMS and WMTS: `RasterTileSource.wms` and `RasterTileSource.wmts` show
  layers of WMS and WMTS servers in Web Mercator. Tile addresses
  understand `{bbox-epsg-3857}`. The exception report of a server fails
  the tile with the code of the report.
* PMTiles: `VectorTileSource.pmtiles` and `RasterTileSource.pmtiles` read
  tiles from a PMTiles archive (version 3) on a server, in a file, an
  asset or memory (`PMTilesArchive`); style documents name an archive as
  `pmtiles://<url>`. `RasterTileSource.memory` takes a function that reads
  image tiles, for MBTiles for example.
* `ImageOverlayLayer` lays one picture on the map by its four corners
  (`ImageCorners`): a scanned map, a floor plan, a drone photo. It lies on
  terrain and bends with the globe.
* Files of the app's own data: `MapData.kml`, `kmz`, `gpx`, `topoJson`,
  `flatGeobuf` and `shapefile`, in Dart on every platform, and the
  `MapFeature.from...` functions for the features alone.
* Indoor maps: `IndoorLayer` shows the floors of buildings from
  [indoor=](https://indoorequal.org), one level at a time.
  `MapFloorController` and `MapFloorSwitcher` give the logic of a floor
  switcher, and `Filter.onLevel` filters data of the app by level.

### Cache and offline

* `MapCache` keeps a part of a file asked for with a `Range` header as an
  entry of its own, and region downloads fetch the parts of a PMTiles
  archive that a region needs. They also take WMS and WMTS layers, image
  overlays and 3D models.
* `MapCache.defaultKey` leaves out the signatures of presigned addresses
  (Amazon S3, Google Cloud Storage), so they are not stored and a file is
  found again after its address was signed anew.
* No error message and no error of a region download shows the query of
  an address, where keys are.

### Fixes

* After a long flight over the globe the map could draw nothing or
  flicker.
* The tiles of a view now reach every corner of the screen.
* With `padding`, a map at a low zoom could show past the north or south
  edge of the world.
* Zooming or turning around a point at a limit of the camera moved the
  view twice as far as the limit asked.
* With `CameraBoundsMode.center`, an area across the antimeridian kept the
  center in latitude only.
* A region download of an area all around the world fetched only the
  first column of tiles.
* `MapCache.defaultKey` threw for a query parameter whose name was not
  UTF-8 (`%FF`).
* Style documents: filters that convert or test types decided otherwise
  than MapLibre, old syntax zoom functions of the type `interval` were
  interpolated, and numbers in label texts were written as `2962.0`.
* One layer of markers in a style let the other labels of its tiles grow
  to 8192 per tile.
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
