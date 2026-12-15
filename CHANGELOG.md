## Unreleased

* The credit line of the map no longer loses its beginning: credits that
  are wider than the map go on in a further line. Before, a long line (an
  image map with terrain, or any map on a phone) ran out of the map on the
  left, so the first credits did not show.
* The ground of a map with terrain, and contour lines, no longer break
  along the edges of the elevation tiles. The ground of the half pixel
  along such an edge lies between the last height of one elevation tile and
  the first of the next, and is now read from both. Before, each side
  stopped at its own last height: on a steep slope the ground of two
  neighboring tiles stood ten meters and more apart, which showed as a band
  in the color of the land across a tilted map, and contour lines did not
  meet there.
* Hillshade tiles no longer have a faint frame: the outermost pixels of a
  tile were shaded as if the slope there were half as steep.
* `MapSky.hazeStart` and `MapSky.hazeEnd`: how far from the camera the map
  starts to fade into the haze of the sky and where it ends, as multiples
  of the distance from the camera to the middle of the view. The defaults,
  5 and 9, are what the map did before. A larger `hazeEnd` shows more of
  the distance in a view of the horizon, and loads more tiles for it: the
  number of tiles a layer draws at once grows with it, up to four times.
* On a map with terrain (or with a 3D model as its ground) the eye of the
  camera no longer ends up inside a hill. A camera that is tilted far
  stands low and well behind the place it looks at; where a slope rises
  there, the tilt is lowered just enough to lift the eye over it, and it
  eases back to the tilt that was asked for when the ground allows it.
* Fixed: on a map with terrain, a tilted view from high ground onto much
  lower ground (from a summit into the valley behind it) showed the
  background color where the valley should be. The map was drawn only as
  far as the line of sight reaches at the height of the ground in the
  middle of the view; it now follows the line of sight down to the ground
  it meets.
* Contour lines follow the zoom further in. From zoom 15 on the lines are
  10 m apart (20 m before), and they are traced for the zoom of the view up
  to zoom 19 instead of 14, so the heights on them stay as close together
  on the screen as on a wider view. From zoom 16 on every line carries its
  height, not only the major ones (`ContourLayer.labelAllFromZoom`): a
  close view shows few major lines. A fixed `interval` is kept as it is.
* Fixed: in a browser on macOS, after Ctrl + click or a press of the right
  button every later drag zoomed and turned the map instead of moving it.
  The context menu of the browser took the release of the button away,
  and the map counted the press as a finger that never lifted. A press
  whose release got lost is now forgotten.
* On the web, the context menu of the browser no longer opens while the
  mouse is over a map that the right button turns or tilts, so that
  dragging with the right button (or with Ctrl) works there. An app that
  has turned the menu off itself is left alone; with
  `MapInteractions(rotate: false, tilt: false)` the menu stays.
* Data of the app's own: `MapData` (from GeoJSON with `MapData.geoJson`, or
  from `MapFeature`s) is cut into vector tiles in memory and drawn by
  `DataLayer` with the style layers of a vector map. `PolylineLayer` and
  `PolygonLayer` are the short form for a few lines and areas with their
  own colors. `VectorTileSource.memory` takes any function that makes
  tiles.
* `MarkerLayer`: markers drawn on the GPU (`MapPin` with a `MarkerIcon`:
  pin, dot or a picture, and a text), with `MapClustering` to gather
  markers that come close together. `MapData` clusters points for any
  layer. `SymbolStyle.allowOverlap` and `iconAnchor`, `MapStyle.images` /
  `DataLayer.images` with `SpriteSheet.fromImages` and `SpriteSheet.paint`
  for pictures made in the app.
* Taps on vector layers: `VectorTileLayer.onTap` (also on `DataLayer`,
  `PolylineLayer`, `PolygonLayer`) and `MapController.hitTest` report the
  label, marker, building, road or area under a point as a
  `MapFeatureHit` with its properties. `MarkerLayer.onMarkerTap` and
  `onClusterTap`; a tapped cluster zooms in by default. Layers handle taps
  through `MapLayer.handlesTaps` / `handleTap`.
* Camera: `GpuMap.cameraBounds` keeps the center in an area,
  `GpuMap.interactions` (`MapInteractions`) turns gestures off one by one,
  `GpuMap.onCameraIdle` reports when the camera has come to rest, and
  `MapController.isMoving` says whether it is moving.
* Style layers, `ZoomDouble`, `ZoomColor` and `Filter` compare by value,
  and style layers need no `sourceLayer` (for layers over own data).
* Fixed: from a map at rest, one step of the scroll wheel or a double tap
  did not zoom.
* **Changed:** `GpuMap.onTap` reports the place on a building when the tap
  hit one, rather than the ground behind it.

* A sky above the horizon (`GpuMap.sky`, `MapSky`): by default one that
  goes with the map, a day sky over a light map and a night sky over a dark
  one, optionally with a sun (`MapSun`). The map fades into the haze of the
  sky toward the horizon, and the sky gives way to space as the map turns
  into a globe. `MapSky.custom` takes any sky source of flutter_scene.
  **Breaking:** on a map with a sky the camera tilts to 80° instead of 60°
  (`GpuMap.maxPitch` is now nullable; pass `maxPitch: 60` or `sky: null`
  for the old behavior). `MapFrame.haze` gives custom layers the color to
  fade into.
* Fonts for labels: `MapStyle.fontFamily` and `SymbolStyle.fontFamily`
  (with fallbacks), a `fontFamily` argument on the ready-made styles,
  `ContourLayer.labelFontFamily`, and `MapStyleJson.load(fonts: ...)`,
  which maps the font names of a style to font families of the app.
* `CircleStyle`: circles on points, with an outline; read from `circle`
  layers of a style document.
* `MapStyleJson.loadDocument` / `parseDocument` read a style as a whole
  into a `MapStyleDocument`: the layers of every vector source, `raster`,
  `hillshade` and `heatmap` layers as map layers in drawing order, and the
  terrain, sky and camera the style names.
* `HeatmapLayer`: the density of the points of a vector tile layer as
  colors, as MapLibre's heatmap layers draw it. Image tile layers can be
  made from the tiles around each tile (`ImageTileLayer.neighborhood`,
  `pictureWith`).
* `VectorTileLayer(labelsOnly: true)` draws only the labels of a style, for
  names over image tiles or a 3D model. Over a 3D Tiles layer that is the
  ground of the map (Google's Photorealistic 3D Tiles) the labels stand on
  the surface of the model, and those behind a building are hidden.
* Hit testing: `MapController.hitTest(point)` and `Tiles3DLayer.onTap`
  report what a point of the screen hits on a 3D model: the place, its
  height, and with `Tiles3DLayer.features` the feature of the model and its
  properties, from the batch table of a `.b3dm` or the
  `EXT_mesh_features` / `EXT_structural_metadata` extensions of a glTF
  (also Draco-compressed). `GpuMap.onTap` now reports the place on a model
  that was tapped rather than the ground behind it. Custom layers answer
  through `MapLayerRenderer.hitTest`.

* Fixed: a `MapMarker`, or any child that places itself with the
  controller, did not show before the camera first moved when the map got
  its size after the first frame, as it does on Android. Children are now
  rebuilt when the size of the map changes.

* The map is a globe when zoomed out (`MapProjection.globe`, the default):
  round below zoom 5, flat from 6.5, changing smoothly in between. Vector
  and image tiles, labels, markers, gestures, hit-testing, tile choice and
  Google's 3D Tiles follow it. `GpuMap.projection` selects the flat map
  instead, `GpuMap.spaceColor` what is around the globe; `MapViewport.globe`
  (`MapGlobe`) and `setGlobe` are there for custom layers. **Breaking:**
  maps zoomed out below 6.5 look different; pass
  `projection: MapProjection.mercator` for the old look.
* `ContourLayer` writes the heights of its major lines on them, in meters:
  `labels`, `labelSize`, `labelColor`, `labelHaloColor`.

* `MapCache`: a cache for everything a map downloads (vector, raster and
  elevation tiles, styles, sprites, 3D Tiles), given to the map as
  `GpuMap.cache` or used as `cache.client` wherever an `http.Client` is
  taken. Policies `cacheFirst`, `networkFirst` and `cacheOnly` (offline),
  `maxAge` with `ETag` revalidation, `honorServerExpiry`, `shouldCache`,
  and keys that leave API keys, tokens and sessions out.
* Offline regions: `cache.download(name, MapRegion, layers: ...)` fetches
  what the layers need for an area (tiles in the zoom levels of each
  source, sprites, elevation, 3D tilesets down to a `detail`) with
  progress, cancel and a request limit; regions are kept until
  `removeRegion`.
* Stores: `MapCacheStore` to implement, `FileCacheStore`,
  `MemoryCacheStore`, and `MapCache.open()` for the app's support folder
  (adds the `path_provider` dependency). `MapLayerHost.httpClient` gives
  custom layers the map's cache.
* Draco-compressed point clouds (`3DTILES_draco_point_compression`, k-d
  tree encoding), which is how Cesium ion stores every point cloud. A
  compressed tile that cannot be read no longer shows garbage.

* `Tiles3DLayer.google`: Google's Photorealistic 3D Tiles, from street level
  to the whole Earth. Tiles too large for a flat map are re-projected corner
  by corner; keys and sessions are passed on to every request, renewed when
  they run out, and kept out of error messages; the credit line follows the
  data in view.
* `Tiles3DLayer.isGround` makes a tileset the ground of the map: the camera,
  gestures and `screenToLatLng` follow its surface. Custom layers can do the
  same through `MapLayerRenderer.surface` (`MapGroundSurface`).
* A 3D Tiles layer now replaces the 3D Tiles layers before it by default
  (`replaceBelow` is true). Its outline is the ground its own models cover
  instead of its bounding volume, with holes left open, and the layers
  below are pressed down under its models rather than cut away, so there is
  no hole to look into where the two meet at different heights.
  `footprintInset` tunes the outline, `footprint` still overrides it.
  **Breaking:** pass `replaceBelow: false` for a tileset that should leave
  the ones below alone.
* 3D Tiles models that state their place on the globe in a glTF node are
  placed in full precision (they were off by up to half a meter). Tiles are
  stretched towards north and east the way Web Mercator stretches the
  ellipsoid (they stood up to 0.7 % apart: hairline gaps between the tiles
  of a survey). Tiles load coarse to fine with fewer in-between levels
  downloaded.
* `MapCutout.holes`: places inside a cutout that are left as they are.
  `MapCutout.floor` (`MapCutoutFloor`): how low the layers below have to
  lie; without it they are cut away as before.
* `MapLayerHost.hasCuttableBelow` and `MapLayerRenderer.honorsCutouts` let a
  layer skip working out cutouts that no layer would use.

* Sprites: `MapStyle.sprite` names a MapLibre sprite sheet.
  `SymbolStyle.iconImage` draws icons with or instead of text (points of
  interest, one-way arrows), `iconTextFit` wraps them around the text and
  `upright` keeps labels along a line facing the reader (road shields);
  `FillStyle.pattern` tiles polygons with an image. `MapStyleJson` reads
  all of these.
* Street names bend with their roads, letter by letter, and turn around
  rather than read upside down.
* `MapStyles.cycling()`: the vector map for cyclists.
* 3D Tiles: implicit tiling (quadtrees and octrees, `.subtree` files),
  instanced models (`.i3dm`), point clouds (`.pnts`), viewer request
  volumes, and `Tiles3DLayer.ion` for Cesium ion assets.
* Several 3D Tiles layers can share a map: one with `replaceBelow` cuts the
  layers before it away where it stands (`footprint`). Custom layers take
  part through `MapLayerRenderer.cutouts` and `MapLayerHost.cutoutsAbove`.
* `Tiles3DLayer.origin`, `originHeight`, `heading` and `scale` place a
  tileset that has no location of its own.

* Terrain: `GpuMap.terrain` (`MapTerrain`, `ElevationSource`,
  `ElevationSources.terrarium`) gives the ground real heights from elevation
  tiles in Terrarium or Mapbox Terrain-RGB encoding. Vector and raster
  layers, buildings, labels and markers follow the ground; the camera,
  gestures and `screenToLatLng` work on it. `MapLayerHost.terrain` gives
  custom layers the heights.
* `HillshadeLayer`: light and shadow on the relief, computed from elevation
  tiles, for flat maps and maps with terrain.
* `ContourLayer`: contour lines traced from elevation tiles, with major
  lines and an interval that follows the zoom.
* `MapStyleJson`: reads MapLibre / Mapbox GL style documents into
  `MapStyle`s: layers, filters (old and expression syntax), zoom functions
  and `interpolate` / `step` expressions, and feature-dependent values by
  splitting layers. `parseCssColor` reads any CSS color.
* `MapViewport.screenToScene` returns the height of the hit as `y` and takes
  a `planeY`; `MapViewport.sceneHeightAt` and `isHiddenByTerrain` are new.
* `RasterTileLayer`: maps from image tiles (XYZ, TMS, TileJSON), with
  `RasterSources` for the standard OpenStreetMap map, OpenTopoMap, CyclOSM,
  the Humanitarian style, Waymarked Trails overlays and Thunderforest.
* Layers are painted in list order: a transparent raster overlay can sit on a
  vector map, and vector buildings on a raster map. Custom layers get
  `MapLayerRenderer.order`, `groundRenderOrder` and `overlayRenderOrder`.
* `TileSource` is the common base of `VectorTileSource` and the new
  `RasterTileSource`. URL templates understand `{s}` (`subdomains`), `{-y}`
  and `{r}`.
* Tile requests send a `User-Agent` (`flutter_gpu_map`) unless the source's
  headers set one.
* `MapViewport.coverTiles` takes a `zoomOffset` for tile grids that are not
  512 pixels.

## 0.1.0

First version.

* `GpuMap`: a map widget rendered entirely with `flutter_scene`.
* `VectorTileLayer`: OpenStreetMap vector tiles (OpenMapTiles and Shortbread
  schemas) with fills, lines, labels, light and dark themes, and extruded
  buildings for 2.5D maps.
* `Tiles3DLayer`: OGC 3D Tiles 1.0/1.1 tilesets with explicit tiling
  (`b3dm`, `glb`, `gltf`, `cmpt` content).
* `MapController`: jump, animate, fly, fit bounds, and screen ↔ geographic
  conversion.
* `MapMarker`: Flutter widgets pinned to geographic positions.
* `MapLayer` / `MapLayerRenderer`: custom layers that add `flutter_scene`
  nodes to the map.
