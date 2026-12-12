## 0.1.0

First version.

* `SceneMap`: a map widget rendered entirely with `flutter_scene`.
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
