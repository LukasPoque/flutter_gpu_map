# flutter_gpu_map

A map widget for Flutter that draws everything with the
[flutter_scene](https://github.com/bdero/flutter_scene) 3D engine:
OpenStreetMap vector maps, image maps (standard OSM, topo, cycling), 2.5D maps
with extruded buildings, and OGC 3D Tiles.

| 2D vector map | 2.5D buildings | 3D Tiles |
| --- | --- | --- |
| ![A flat OpenStreetMap vector map of Berlin](doc/images/map_2d.jpg) | ![A tilted map of Berlin with extruded buildings](doc/images/map_25d.jpg) | ![A 3D Tiles tileset on top of the vector map](doc/images/map_3d_tiles.jpg) |

```dart
import 'package:flutter_gpu_map/flutter_gpu_map.dart';

const GpuMap(
  initialCamera: MapCamera(center: LatLng(52.52, 13.405), zoom: 14),
)
```

That is a complete, interactive map: OpenStreetMap data from
[OpenFreeMap](https://openfreemap.org) (no API key), labels, 3D buildings when
tilted, pan / pinch / rotate / tilt gestures, and the attribution line.

## Status

Version 0.1.0, a first working version. The macOS build is the one that has
been exercised most; the web build was run for the first version. Android, iOS, Linux and Windows run the
same Dart code on flutter_scene's native backend, and the example carries the
setup for each of them, but those builds have not been run yet. See
[Limitations](#limitations).

## Setup

Requires Flutter 3.47 or newer.

```yaml
dependencies:
  flutter_gpu_map:
    path: ../flutter_gpu_map # or a git reference
```

flutter_scene renders through Flutter GPU, which has to be switched on once
per native platform. The web needs nothing.

| Platform | File | Add |
| --- | --- | --- |
| Android | `android/app/src/main/AndroidManifest.xml`, inside `<application>` | `<meta-data android:name="io.flutter.embedding.android.EnableFlutterGPU" android:value="true" />` |
| iOS | `ios/Runner/Info.plist` | `<key>FLTEnableFlutterGPU</key><true/>` |
| macOS | `macos/Runner/Info.plist` | `<key>FLTEnableFlutterGPU</key><true/>` |
| Linux | `linux/runner/my_application.cc`, after `fl_dart_project_new()` | `fl_dart_project_set_enable_flutter_gpu(project, TRUE);` |
| Windows | `windows/runner/main.cpp`, after the `DartProject` is created | `project.set_enable_flutter_gpu(true);` |
| Web | | nothing |

Map tiles come from the network, so the usual permissions apply: the
`android.permission.INTERNET` permission on Android, and the
`com.apple.security.network.client` entitlement on macOS.

The map's shaders are compiled by a build hook when your app is built. There
is nothing to configure for that.

Where Flutter GPU is not available, `GpuMap` does not throw: it shows its
background color, its `children` and a short note, and the controller and
gestures keep working. That is the case in `flutter test`, so screens that
contain a map can be widget-tested as usual, and it is what you see if a
platform flag from the table above is missing.

## Using it

### Camera

`MapCamera` is where the map looks: a center, a zoom level, a bearing
(degrees clockwise from north) and a pitch (degrees of tilt).

```dart
const GpuMap(
  initialCamera: MapCamera(
    center: LatLng(40.7128, -74.006),
    zoom: 15.5,
    pitch: 55,
    bearing: 30,
  ),
)
```

To move the map from code, give it a `MapController`:

```dart
final controller = MapController();

GpuMap(controller: controller)

controller.flyTo(center: const LatLng(48.8566, 2.3522), zoom: 13);
controller.animateTo(bearing: 0, pitch: 0);
controller.fitBounds(
  const LatLngBounds(
    southwest: LatLng(47.3, 5.9),
    northeast: LatLng(55.1, 15.0),
  ),
);
controller.zoomBy(1);

controller.camera;                        // the current camera
controller.screenToLatLng(const Offset(100, 200));
controller.latLngToScreen(const LatLng(52.52, 13.405));
controller.visibleBounds;
```

The controller is a `ChangeNotifier`; `GpuMap.onCameraChanged` reports the
same changes as a callback. `onTap` and `onLongPress` report the tapped place.

### Globe

Zoomed out, the map is a globe: below zoom 5 a sphere in space, from zoom
6.5 up the flat map, and in between it changes smoothly from one into the
other while you zoom. It is the same map on another shape, so everything
works as before: vector and image maps, labels, markers, gestures (the place
you grab stays under the pointer), `screenToLatLng`, tile caching, and
Google's 3D Tiles, which are a model of the round Earth to begin with.

```dart
const GpuMap(
  projection: MapProjection.mercator, // the flat map at every zoom instead
  spaceColor: Color(0xFF0B1220),      // what is around the globe
)
```

For layers of your own: scene positions stay those of the flat map, and
`MapViewport.globe` says how they are bent. `viewport.transformAt` and
`latLngToScreen` take it into account; a material that draws on the ground
has to bend its vertices itself, like the package's own do (see
`assets/materials/` and `setGlobe`).

### Styles and themes

```dart
// Dark map.
GpuMap(
  layers: [VectorTileLayer(style: MapStyles.openFreeMap(theme: MapTheme.dark))],
)

// Flat map with English labels.
GpuMap(
  layers: [
    VectorTileLayer(
      style: MapStyles.openFreeMap(buildings3d: false, language: 'en'),
    ),
  ],
)

// Your own colors.
MapStyles.openFreeMap(
  theme: MapTheme.light.copyWith(water: const Color(0xFF7FC8F8)),
)
```

| Style | Tiles |
| --- | --- |
| `MapStyles.openFreeMap()` | OpenFreeMap's public server (OpenMapTiles schema, with building heights). The default. |
| `MapStyles.osm()` | The OpenStreetMap Foundation's `vector.openstreetmap.org` (Shortbread schema). Mind its [usage policy](https://operations.osmfoundation.org/policies/vector/). |
| `MapStyles.openMapTiles(source: ...)` | Any OpenMapTiles-schema server: MapTiler, self-hosted Planetiler, ... |
| `MapStyles.shortbread(source: ...)` | Any Shortbread-schema server: VersaTiles, Geofabrik, ... |

A source is a TileJSON URL or a URL template:

```dart
MapStyles.openMapTiles(
  source: const VectorTileSource.tileJson(
    'https://tiles.example.com/planet.json',
    headers: {'Authorization': 'Bearer ...'},
  ),
)

MapStyles.shortbread(
  source: const VectorTileSource.xyz(
    'https://tiles.example.com/{z}/{x}/{y}.mvt',
    maxZoom: 14,
    attribution: '© OpenStreetMap contributors',
  ),
)
```

A `MapStyle` is a list of `FillStyle`, `LineStyle`, `ExtrusionStyle` and
`SymbolStyle` layers over the source layers of a tile schema, so a style for
another schema, or a completely different look, is plain Dart:

```dart
const MapStyle(
  source: VectorTileSource.tileJson('https://tiles.openfreemap.org/planet'),
  background: Color(0xFFF8F4F0),
  layers: [
    FillStyle(
      id: 'water',
      sourceLayer: 'water',
      color: ZoomColor(Color(0xFFAAD3DF)),
    ),
    LineStyle(
      id: 'roads',
      sourceLayer: 'transportation',
      filter: Filter.isIn('class', ['motorway', 'trunk', 'primary']),
      color: ZoomColor(Color(0xFFFFFFFF)),
      width: ZoomDouble.stops([(8, 1), (16, 10)], base: 1.4),
    ),
    ExtrusionStyle(
      id: 'buildings',
      sourceLayer: 'building',
      minZoom: 14,
      color: ZoomColor(Color(0xFFD9D0C9)),
      heightProperty: 'render_height',
      baseProperty: 'render_min_height',
    ),
  ],
)
```

### MapLibre styles

`MapStyleJson` reads MapLibre / Mapbox GL style documents, so the map can
wear the styles made for those renderers: OpenFreeMap's Liberty, Bright and
Positron, MapTiler's styles, or your own from the
[Maputnik](https://maputnik.github.io) editor.

```dart
final style = await MapStyleJson.load(
  'https://tiles.openfreemap.org/styles/liberty',
  language: 'en',
  onWarning: debugPrint,
);

// Keep the style object; layers compare styles by identity.
GpuMap(layers: [VectorTileLayer(style: style)])
```

`MapStyleJson.parse` converts a document you already have. What is read:

* the background and the `fill`, `line`, `fill-extrusion` and `symbol`
  (text) layers of one vector source, with zoom ranges and visibility;
* filters in the old syntax and as expressions (`==`, `!=`, comparisons,
  `in`, `has`, `!`, `all`, `any`, `none`, `match`, `geometry-type`);
* colors, widths, opacities, gaps, dashes, caps and joins, text size, color,
  halo, font weight and style, as constants, zoom functions, or
  `interpolate` / `step` expressions over the zoom;
* values that depend on the feature through `match`, `case` or a categorical
  property function: the layer is drawn once per case;
* building heights and colors read from feature properties;
* the style's sprite sheet: icons of points of interest, road shields,
  one-way arrows and fill patterns.

Not read yet, and reported to `onWarning`: `raster`, `hillshade`, `circle`
and `heatmap` layers, a second vector source, and expressions that compute
with feature properties. Text is drawn with Flutter's fonts, not with the
style's glyphs.

### Icons and patterns

A style of your own gets icons and patterns the same way: name a sprite
sheet in the MapLibre format (`sprite.json` and `sprite.png`, with `@2x`
variants) and refer to its images.

```dart
const MapStyle(
  source: VectorTileSource.tileJson('https://tiles.openfreemap.org/planet'),
  sprite: 'https://tiles.openfreemap.org/sprites/ofm_f384/ofm',
  layers: [
    FillStyle(id: 'wetland', sourceLayer: 'landcover', pattern: 'wetland_bg_11'),
    SymbolStyle(
      id: 'poi',
      sourceLayer: 'poi',
      textProperties: ['name'],
      iconImage: '{class}_11', // the feature's class picks the icon
    ),
    SymbolStyle(
      id: 'shields',
      sourceLayer: 'transportation_name',
      textProperties: ['ref'],
      iconImage: 'road_{ref_length}',
      iconTextFit: true, // the icon wraps the text
      placement: SymbolPlacement.line,
      upright: true, // along the road, facing the reader
    ),
  ],
)
```

### A map for cycling

`MapStyles.cycling()` is the vector map with cycle ways in blue, ways open
to bicycles dashed, and the roads for cars in quiet greys. Signposted routes
and hills come from the layers above:

```dart
GpuMap(
  layers: [
    VectorTileLayer(style: MapStyles.cycling()),
    const HillshadeLayer(),
    RasterTileLayer(source: RasterSources.waymarkedTrails(TrailKind.cycling)),
  ],
)
```

### Image maps: OpenStreetMap, topo, cycling

`RasterTileLayer` draws a map from image tiles. The pictures lie on the
ground, so the map still rotates and tilts.

```dart
const GpuMap(layers: [RasterTileLayer(source: RasterSources.openTopoMap)])
```

| Source | Map |
| --- | --- |
| `RasterSources.osm` | The standard OpenStreetMap map. The default. |
| `RasterSources.openTopoMap` | OpenTopoMap: contour lines, hill shading, hiking paths. |
| `RasterSources.cyclOsm` | CyclOSM: cycle ways, routes, bike parking. |
| `RasterSources.cyclOsmLite` | Only the cycling infrastructure, transparent, for on top of another map. |
| `RasterSources.osmHumanitarian` | The Humanitarian OpenStreetMap Team style. |
| `RasterSources.waymarkedTrails(TrailKind.hiking)` | Signposted routes, transparent: `hiking`, `cycling`, `mtb`, `riding`, `skating`, `slopes`. |
| `RasterSources.thunderforest(apiKey: ...)` | OpenCycleMap, Outdoors, Transport and more. Needs a key. |
| `RasterTileSource.xyz('https://.../{z}/{x}/{y}.png')` | Any XYZ or TMS server; also `RasterTileSource.tileJson`. |

Layers draw in list order, bottom first, so an overlay goes after the map it
belongs on, and vector buildings can stand on an image map:

```dart
GpuMap(
  layers: [
    const VectorTileLayer(),
    RasterTileLayer(
      source: RasterSources.waymarkedTrails(TrailKind.hiking),
      opacity: 0.8,
    ),
  ],
)
```

The ready-made sources are free community servers with usage policies: light
use only, and a `User-Agent` that names your app. The package sends
`flutter_gpu_map` unless you set your own, which you should before shipping:

```dart
RasterSources.osm.copyWith(headers: {'User-Agent': 'com.example.myapp'})
```

URL templates understand `{z}`, `{x}`, `{y}`, `{-y}` (TMS rows), `{s}`
(`subdomains`) and `{r}` (`@2x` on dense screens). `tileSize` is 256 for
classic tiles and 512 for tiles cut on the vector grid.

Text in image tiles is part of the picture: it turns with the map and is
sharp only at whole zoom levels. Use a vector layer where that matters.

### 2.5D

The default style already extrudes buildings from zoom 14. Tilt the camera
(two-finger vertical drag, or right-button / Ctrl drag with a mouse) or start
tilted with `MapCamera(pitch: 55)`. `GpuMap.maxPitch` limits the tilt
(60° by default).

### Terrain

`GpuMap.terrain` gives the ground real heights. Tilt the camera and the
mountains rise; vector and image layers, buildings, labels and markers all
follow the ground.

```dart
const GpuMap(
  terrain: MapTerrain(),
  maxPitch: 75,
  initialCamera: MapCamera(
    center: LatLng(47.4211, 10.9853), // Zugspitze
    zoom: 12.3,
    pitch: 62,
  ),
  layers: [RasterTileLayer(source: RasterSources.openTopoMap)],
)
```

`MapTerrain()` uses the Mapzen terrain tiles hosted by AWS (the whole world,
no key). Other elevation data goes in as an `ElevationSource`, in Terrarium
or Mapbox Terrain-RGB encoding:

```dart
MapTerrain(
  source: const ElevationSource.xyz(
    'https://tiles.example.com/dem/{z}/{x}/{y}.png?key=...',
    encoding: ElevationEncoding.mapbox,
    maxZoom: 12,
  ),
  exaggeration: 1.5,
)
```

`exaggeration` draws the terrain taller than life. `minElevation` (0 by
default) keeps the sea flat where the data also holds the sea floor.

With terrain, the camera turns around the ground it looks at,
`MapController.screenToLatLng` and the gestures hit the terrain, `MapMarker`
and `MapViewport.transformAt` measure their altitude from the ground, and
labels behind a mountain are hidden. A custom layer asks for heights through
`host.terrain?.elevationAt(latLng)`.

### Hillshade and contour lines

`HillshadeLayer` shades the relief from the same kind of elevation data:
slopes facing the light get lighter, the others darker. `ContourLayer` draws
lines of equal height, traced from the elevation data and sharp at any zoom.
Both go on top of the map they belong on and work with or without terrain;
together they turn the vector map into a topographic one.

```dart
const GpuMap(
  terrain: MapTerrain(),
  layers: [VectorTileLayer(), HillshadeLayer(), ContourLayer()],
)
```

`HillshadeLayer`: `shadowColor`, `highlightColor` (their alpha is the
strength), `lightDirection` and `exaggeration` tune the look.

`ContourLayer`: `interval` is the height between two lines in meters; left
out, it follows the zoom, from 500 m on a map of a mountain range to 20 m on
a hiking map. Every `majorEvery`-th line is drawn in `majorColor` and
`majorWidth`. The layer hides below `minZoom` (9).

The major lines carry their height in meters above sea level, written along
the line the way a printed map has it: the numbers follow the line, keep to
its straighter stretches, interrupt it under them and make room for each
other. `labels: false` turns them off; `labelSize`, `labelColor` and
`labelHaloColor` (best close to the color of the map) style them. Without
major lines (`majorEvery: 0`) every line is labeled.

### 3D Tiles

`Tiles3DLayer` streams an [OGC 3D Tiles](https://www.ogc.org/standards/3dtiles/)
tileset: photogrammetry, city models, BIM, anything exported to `tileset.json`.
Put it on top of a vector map, or use it alone.

```dart
final controller = MapController();

GpuMap(
  controller: controller,
  layers: [
    const VectorTileLayer(),
    Tiles3DLayer(
      url: 'https://example.com/city/tileset.json',
      moveCameraOnLoad: true,
    ),
  ],
)
```

`maximumScreenSpaceError` trades detail for speed, `heightOffset` lifts or
lowers a tileset that does not sit on the map's ground (the map is flat, at
ellipsoid height 0), `headers` carries API keys, and `onLoaded` tells you where
the tileset is. Keys and session tokens in the tileset's address are passed
on to every tile and never printed in error messages.

What is read of 3D Tiles 1.0 and 1.1:

| | |
| --- | --- |
| Tile trees | explicit, nested tilesets, and implicit quadtrees and octrees with `.subtree` files |
| Content | `.b3dm`, `.i3dm` (instanced models), `.pnts` (point clouds, also Draco-compressed as Cesium ion writes them), `.cmpt`, `.glb`, `.gltf`; several contents per tile |
| glTF | Draco and meshopt compression, KTX2 / Basis textures, WebP, quantized meshes, unlit materials, `CESIUM_RTC`, models placed in Earth coordinates (kept exact to the millimeter) |
| Bounding volumes | box, region, sphere; viewer request volumes |
| Refinement | `ADD` and `REPLACE`, by screen space error |

**Cesium ion.** `Tiles3DLayer.ion` streams an asset of your ion account, or
one from its asset depot:

```dart
const Tiles3DLayer.ion(assetId: 96188, accessToken: '...')
```

**Google's Photorealistic 3D Tiles.** `Tiles3DLayer.google` shows Google's
textured 3D model of the Earth, with a Google Maps Platform key that has the
[Map Tiles API](https://developers.google.com/maps/documentation/tile/3d-tiles)
enabled:

```dart
GpuMap(
  maxPitch: 75,
  layers: const [Tiles3DLayer.google(apiKey: '...')],
)
```

It is the ground of the map (`isGround`): the camera stands on the model and
turns around the point of it in the middle of the view, on a plain as on a
mountain, and gestures and `screenToLatLng` work on its surface. The model is
made for a globe; the map is flat. Tiles up to a few kilometers across are
put on the map as they are, larger ones are re-projected corner by corner, so
the model fits the map from street level out to the whole world. The height
of the ground is looked up straight under the middle of the view, so the
camera finds it also when it starts inside a mountain. The credit line names
Google and the data providers in view, as Google's terms ask. Sessions that
run out after some hours are renewed.

**Several tilesets, a later one replacing the earlier ones.** Layers are
ordered. Where a 3D Tiles layer has models, the 3D Tiles layers before it
give way: a survey of one house replaces that house in the model of the city
or of the world under it, instead of the two showing through each other.

```dart
GpuMap(
  layers: const [
    Tiles3DLayer.google(apiKey: '...'),
    // A drone capture of a building, uploaded to Cesium ion.
    Tiles3DLayer.ion(assetId: 123456, accessToken: '...'),
  ],
)
```

The lower layers are not cut open but pressed down: inside the outline of
the upper tileset, whatever of them would stick out of its models is lowered
to just under them. So an older, taller version of a building disappears, a
pit that the survey dug shows as a pit, and nowhere is there a hole to look
into, also not from the side where the two do not meet at the same height.
What already lies lower stays as it is, and shows through holes in the
survey.

The outline and the heights are read from the upper tileset's coarsest
tiles as soon as they are loaded; nothing changes before that. Gaps of a
cell or two in the outline are closed, and it is drawn in a little so the
layers below still reach under the frayed rim of the upper one. To tune it:

| | |
| --- | --- |
| `footprint` | the outline, as a list of `LatLng`, instead of the automatic one |
| `footprintInset` | meters to draw the automatic outline in (negative: let it out) |
| `replaceBelow: false` | change nothing below: for tilesets that add to what is under them, like trees |
| `heightOffset` | meters to raise or lower a tileset whose heights do not match the one below |

Point clouds and instanced models never press anything down: they stand on
the ground.

**Models without a place on the globe.** `origin`, `originHeight`, `heading`
and `scale` put a tileset that is in its own coordinates (x east, y north,
z up) somewhere:

```dart
const Tiles3DLayer(
  url: 'https://example.com/model/tileset.json',
  origin: LatLng(40.0425, -75.6125),
  scale: 10,
)
```

### Caching and offline use

A `MapCache` keeps everything the map downloads: vector, raster and
elevation tiles, styles, sprites and 3D Tiles. Give it to the map and every
layer and the terrain go through it, so what was seen once is there at once
the next time, and still there without a connection.

```dart
final cache = await MapCache.open(); // in the app's own folder

GpuMap(
  cache: cache,
  terrain: const MapTerrain(),
  layers: const [VectorTileLayer()],
)
```

`cache.client` is an `http.Client` for everything else that should be
cached: `MapStyleJson.load(url, httpClient: cache.client)`, a single layer's
`httpClient`, requests of your own.

| | |
| --- | --- |
| `policy` | `cacheFirst` (the default: the store first, the network for what is missing or too old), `networkFirst` (the store only when the network fails), `cacheOnly` (offline: never the network). Change it at any time. |
| `maxAge` | How old an entry may be before the network is asked again; an old entry is still used when the network does not answer. Unchanged data is confirmed with an `ETag` instead of downloaded again. |
| `honorServerExpiry` | Keep to the `Cache-Control` of the servers: their `max-age`, and `no-store`. |
| `shouldCache` | Leave services out, for example by host. |
| `keyOf` | The name an answer is stored under. By default the address without keys, tokens and sessions, so tiles are found again after a token was renewed and no secret is written to disk. |

**Offline regions.** `download` fetches everything the given layers need for
an area and keeps it until the region is removed, however full the cache
gets:

```dart
final download = cache.download(
  'innsbruck',
  MapRegion(
    bounds: LatLngBounds(
      southwest: LatLng(47.23, 11.33),
      northeast: LatLng(47.30, 11.46),
    ),
    minZoom: 10,
    maxZoom: 16,
  ),
  layers: const [VectorTileLayer(), Tiles3DLayer(url: '...')],
  terrain: const MapTerrain(),
  detail: 1, // 3D Tiles: how fine, as their error in meters
);
download.progress.listen((p) => print('${p.done} of ${p.total}'));
final result = await download.done; // or download.cancel()

cache.policy = MapCachePolicy.cacheOnly; // now the map works offline
await cache.regions();                   // names and sizes
await cache.removeRegion('innsbruck');
```

Tiles are counted in the zoom levels of the camera and fetched in the levels
each source has (a vector source that ends at zoom 14 serves a map zoomed to
18). For vector layers the sprites come along; `sources` and `urls` add tile
sets and single files of your own. A download stops adding requests at
`limit` (100 000 by default): large areas at high zoom are millions of
tiles.

**Stores.** `MapCache.open()` keeps files in the app's support folder (via
`path_provider`); `MapCache(store: FileCacheStore(path))` puts them where
you say, `MemoryCacheStore` keeps them in memory. Implement `MapCacheStore`
(read, write, regions) for anything else: a database, an archive shipped
with the app, the browser's storage.

Check the terms of the services you cache. Many tile servers, the
OpenStreetMap Foundation's among them, do not allow bulk downloads, and
Google does not allow keeping its 3D Tiles beyond what their headers say:
leave it out with `shouldCache`, or set `honorServerExpiry`.

### Markers and overlays

`GpuMap.children` are ordinary widgets on top of the map. `MapMarker` pins
one to a place:

```dart
const GpuMap(
  children: [
    MapMarker(
      position: LatLng(52.5163, 13.3777),
      alignment: Alignment.bottomCenter,
      child: Icon(Icons.location_on, color: Colors.red, size: 40),
    ),
  ],
)
```

Any widget below a `GpuMap` can reach the controller with
`GpuMap.controllerOf(context)`, which is how to build zoom buttons, a
compass or a scale bar.

### Your own 3D content

A layer is a `MapLayer` that creates a `MapLayerRenderer`, which owns a
flutter_scene `Node` and gets a callback before every frame. This one puts a
glTF model on the map (add `flutter_scene` to your own dependencies for
`Node`):

```dart
class ModelLayer extends MapLayer {
  const ModelLayer(this.position, this.model);

  final LatLng position;
  final Node model; // for example from Node.fromGlbBytes

  @override
  MapLayerRenderer createRenderer() => _ModelRenderer(this);
}

class _ModelRenderer extends MapLayerRenderer<ModelLayer> {
  _ModelRenderer(super.layer) {
    node.add(layer.model);
  }

  @override
  void frame(MapFrame frame) {
    // The scene's origin follows the camera, so place the model every frame.
    node.localTransform = frame.viewport.transformAt(layer.position);
  }
}
```

Scene units are Web Mercator meters with x east, y up and z north, relative
to the camera center. `MapViewport.transformAt` hides that for models built
in meters; `MapViewport.latLngToScene` gives raw coordinates.

A renderer knows its place among the map's layers (`order`). Content that
lies flat on the ground should set `Node.renderOrder` to `groundRenderOrder`
so that it is painted in layer order; `overlayRenderOrder` is for content
drawn over every layer, like labels.

## Gestures

| Gesture | Effect |
| --- | --- |
| Drag | Pan, with a fling |
| Pinch, mouse wheel, trackpad pinch | Zoom around the pointer |
| Two-finger twist | Rotate |
| Two-finger vertical drag | Tilt |
| Right-button drag, or Ctrl + drag | Rotate and tilt |
| Double tap | Zoom in |

`GpuMap(interactive: false)` turns them off.

## Attribution

OpenStreetMap data must be credited. `GpuMap` shows the attribution of its
layers in the bottom right corner. If you set `showAttribution: false`, show
it yourself.

## Limitations

* **Android, iOS, Linux and Windows are untested.** Only the web and macOS
  builds have been run so far.
* **3D Tiles:** no metadata (properties of features cannot be read or
  styled). Of Draco-compressed point clouds the k-d tree encoding is read,
  which is what tilers write; every point is drawn as a square of four
  corners, so clouds of many millions of points in view take much memory.
  A layer that replaces the
  ones below works from above only, on a grid (a 256th of its width) read
  from its coarsest tiles: the layers below are lowered in steps of about a
  quarter of a meter along its outline, and by up to 3 m more than needed
  where its coarse and fine tiles differ. Their shading is not redone, and
  vector buildings and terrain are left as they are. Tested with the sample
  tilesets of the 3D Tiles repository, Google's Photorealistic 3D Tiles and
  photogrammetry and point clouds hosted on Cesium ion.
* **Google's 3D Tiles** are the ground only for the camera: vector and
  raster layers, labels and terrain do not lie on them, so show them
  without a vector or raster map underneath. Far from the equator and
  zoomed far out the model shows the stretch of the map projection.
* **Contour lines** carry no height labels yet. Terrain, hillshade and
  contours each download their own copy of the elevation tiles.
* **Terrain:** off by default. 3D Tiles are placed by ellipsoid height and
  do not follow it. Labels along streets lie level rather than on the slope.
  Where layers of very different tile sizes meet, hairline gaps can show the
  background color.
* **Labels:** laid out by Flutter's text engine, with the fonts of the
  platform; a style's glyphs are not used.
* **Style JSON** is read in part: no raster, circle or heatmap layers. See
  [MapLibre styles](#maplibre-styles).
* **Cache:** files on every platform but the web, where the built-in
  cache is in memory and gone with the page; plug in a `MapCacheStore` of
  your own for browser storage. A region download reads the layers the
  package knows; for custom layers pass their addresses yourself. Models
  that a 3D tile refers to in other files (external `.gltf` buffers,
  instanced models kept apart) are not followed.
* **Globe:** the caps beyond 85° north and south, where the tiles of the
  flat map end, are filled with the map's background color. Buildings,
  terrain relief, point clouds and lit 3D models are not bent with the
  globe; none of them shows at the zooms where the map is round. There is no
  atmosphere or star field, just `spaceColor`.
* **No sky.** Above the horizon the background color shows, which is why the
  default `maxPitch` is 60°.

## How it works

Vector tiles are downloaded, decoded and turned into triangle meshes off the
UI thread (an isolate on native platforms, time-sliced on the web). Each tile
is one mesh for its flat layers, one for its buildings and one for its labels,
drawn by three small materials that ship with the package. Line widths, the
building rise animation and label billboarding happen in the vertex shader, so
zooming between integer zoom levels costs no new geometry. The scene uses a
floating origin at the camera center to stay precise at street level. The map
only renders while something is changing.

## Example

`example/` is a small app with the three modes shown above and a menu of
base maps and trail overlays. It caches what it downloads, can save the
view for offline use and switch to offline, and with keys shows Google's 3D
Tiles and Cesium ion assets (see its README).

```sh
cd example
flutter run -d chrome
flutter run -d macos --dart-define='MAP_QUERY=base=topo&lat=47.42&lng=10.98&zoom=12'
```

## License

MIT, see [LICENSE](LICENSE). Includes a Dart port of
[earcut](https://github.com/mapbox/earcut) (ISC).
