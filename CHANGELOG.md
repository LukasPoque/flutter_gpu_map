## Unreleased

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
