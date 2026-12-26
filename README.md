# flutter_gpu_map

[![pub.dev](https://img.shields.io/pub/v/flutter_gpu_map.svg?style=flat-square&logo=dart&logoColor=white)](https://pub.dev/packages/flutter_gpu_map)
[![CI](https://img.shields.io/github/actions/workflow/status/LukasPoque/flutter_gpu_map/ci.yml?branch=main&label=CI&style=flat-square&logo=github&logoColor=white)](https://github.com/LukasPoque/flutter_gpu_map/actions/workflows/ci.yml)
[![Test coverage](https://img.shields.io/endpoint?url=https%3A%2F%2Flukaspoque.github.io%2Fflutter_gpu_map%2Fcoverage.json&style=flat-square)](https://github.com/LukasPoque/flutter_gpu_map/actions/workflows/ci.yml)
[![Live demo](https://img.shields.io/badge/demo-live-2ea44f?style=flat-square&logo=flutter&logoColor=white)](https://lukaspoque.github.io/flutter_gpu_map/)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square)](https://github.com/LukasPoque/flutter_gpu_map/blob/main/LICENSE)

`flutter_gpu_map` is a map widget for Flutter in pure Dart. It does not wrap
a native map SDK. Thus one code base operates on Android, iOS, web, macOS,
Linux, and Windows.

The widget draws all map content on the GPU with the
[flutter_scene](https://github.com/bdero/flutter_scene) 3D engine. One widget
shows vector maps, image maps, 3D buildings, terrain, 3D Tiles, and Gaussian
splats in one scene.

![A bridge as Gaussian splats in 3D Tiles, 200,000 markers, moving markers, terrain with contour lines, a city with 3D buildings, and a globe](doc/images/tour.webp)

Try the [live demo](https://lukaspoque.github.io/flutter_gpu_map/) in your browser.

```dart
import 'package:flutter_gpu_map/flutter_gpu_map.dart';

const GpuMap(
  initialCamera: MapCamera(center: LatLng(52.52, 13.405), zoom: 14),
)
```

This code shows a full interactive map. The map data comes from
[OpenFreeMap](https://openfreemap.org). An API key is not necessary.

## Capabilities

### Maps

| Vector map | 3D buildings | Globe |
| --- | --- | --- |
| ![A flat vector map of Berlin](doc/images/map_2d.jpg) | ![A tilted map of Berlin with 3D buildings](doc/images/map_25d.jpg) | ![The vector map as a globe](doc/images/globe.jpg) |

| Sky | Sky above terrain | Custom sky |
| --- | --- | --- |
| ![A tilted map of Berlin with a sky above the horizon](doc/images/sky.jpg) | ![Mountains with a sky above the horizon](doc/images/sky_terrain.jpg) | ![A map with an evening sky and a low sun](doc/images/sky_custom.jpg) |

- The widget draws OpenStreetMap vector tiles with labels and icons.
- When you tilt the camera, the buildings show their height.
- When you zoom out, the map becomes a globe.
- When you tilt the camera to the horizon, the map shows a sky.
- You can pan, zoom, turn, and tilt the map with gestures or from code.

### Styles and image maps

| MapLibre style | Dark theme | Image map |
| --- | --- | --- |
| ![A map with the OpenFreeMap Liberty style](doc/images/style_liberty.jpg) | ![A dark map of Berlin with 3D buildings](doc/images/theme_dark.jpg) | ![An OpenTopoMap image map of the Zugspitze mountain](doc/images/raster_topo.jpg) |

| Circle layer | Heatmap layer | Style document with all layer types |
| --- | --- | --- |
| ![A map with a red circle on each point of interest](doc/images/circles.jpg) | ![A heatmap of the points of interest in Berlin](doc/images/heatmap.jpg) | ![Terrain with image tiles, hillshade, a heatmap, circles, and labels from one style document](doc/images/style_document.jpg) |

| Values from feature properties | Lines | Image overlay |
| --- | --- | --- |
| ![Buildings near Potsdamer Platz in colors from their height](doc/images/expressions.jpg) | ![Lines with color gradients, offsets, and a pattern of arrows over Berlin](doc/images/lines.jpg) | ![A floor plan on the map at four skewed corners](doc/images/image_overlay.jpg) |

- You can write a map style in Dart.
- You can load a MapLibre style document, with its icons and patterns.
- A style document can contain vector, raster, hillshade, circle, and
  heatmap layers.
- A light theme and a dark theme are available. You can change each color.
- A style value can come from the properties of each feature, for example
  the color of a building from its height (MapLibre expressions).
- Labels can use the fonts of your application.
- A raster layer shows image tiles from OpenStreetMap, OpenTopoMap, CyclOSM,
  or your server.
- A raster layer also shows maps from WMS and WMTS servers in Web Mercator
  (EPSG:3857), satellite images, and traffic.

### Terrain

| Terrain | Hillshade and contour lines | Cycling map |
| --- | --- | --- |
| ![A tilted topographic map with mountains in 3D](doc/images/terrain.jpg) | ![A vector map with hillshade and contour lines with heights](doc/images/contours.jpg) | ![A map of Innsbruck for cycling, with routes and hillshade](doc/images/cycling.jpg) |

- Terrain gives the ground its height. All layers follow the ground.
- The hillshade layer shows the relief.
- The contour layer draws contour lines and writes their height in meters.
- The cycling style shows cycle paths. An overlay adds cycle routes.

### 3D Tiles

| Google Photorealistic 3D Tiles | Tileset on a tileset | Point cloud |
| --- | --- | --- |
| ![Google Photorealistic 3D Tiles of Berlin](doc/images/tiles3d_google.jpg) | ![A blue sample tileset that replaces a part of the white tileset below it](doc/images/tiles3d_replace.jpg) | ![A point cloud of Melbourne on the vector map](doc/images/tiles3d_points.jpg) |

| Names on a 3D model | Names from a large distance | Properties of a feature |
| --- | --- | --- |
| ![Street names and place names on the Google 3D model of Berlin](doc/images/tiles3d_labels.jpg) | ![District names on the Google 3D model of Berlin](doc/images/tiles3d_labels_far.jpg) | ![The position and the properties of a building that the user tapped](doc/images/tiles3d_pick.jpg) |

- The widget loads OGC 3D Tiles 1.0 and 1.1, Cesium ion assets, and Google
  Photorealistic 3D Tiles.
- When 3D Tiles layers overlap, the top layer replaces the layers below it.
- The widget shows point clouds, also with Draco compression.
- Place names and street names can stand on the surface of a 3D model.
- A tap on a 3D model gives the position and the properties of the feature
  at that position.

### Gaussian splats in 3D Tiles

Put a photo-realistic scan of a real place into the 3D model of the world. The
scan replaces the old model at its location.

![The Google 3D model of a bridge changes into a scan of the same bridge, then the camera moves around it](doc/images/splats_replace.webp)

| Google 3D Tiles | The same view with a scan | One scan from a file |
| --- | --- | --- |
| ![The Google 3D model of a bridge, with a crane and work boats](doc/images/splats_before.jpg) | ![A scan of the same bridge as Gaussian splats, without the crane and the boats](doc/images/splats_after.jpg) | ![The scan of a lizard statue as Gaussian splats on the map](doc/images/splats.jpg) |

- Gaussian splats are small, soft, colored shapes. Together they look like a
  photo from each side, also for thin parts such as the beams of a bridge.
- The widget lowers the 3D Tiles below the scan to the ground of the scan. Old
  buildings disappear, and an excavation shows as a hole in the ground.
- The widget streams large scans as 3D Tiles. It downloads only the parts that
  the user sees.
- A model layer shows a small scan from an `.spz`, `.ply`, `.splat`, or glTF
  file.
- [3D Tiles](#3d-tiles-1) shows the code.

The scan of the bridge uses the
[Stillwater Lift Bridge photo set](https://huggingface.co/datasets/Matt1up/stillwater-lift-bridge-photogrammetry)
by Matt1Up ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)). A plain
surface replaces the water in the scan.

The statue is from the [SPZ samples](https://github.com/nianticlabs/spz) of
Niantic (MIT License).

### Captures of a place at different times

Show how a place changes. Move a time slider through point clouds, 3D models,
or Gaussian splats of the same place.

![A landslide on the coast of California in ten captures from 1967 to 2018, on the Google 3D model](doc/images/timeline.webp)

- One layer has all captures. It shows one of them.
- The layer loads the adjacent captures before the user selects them. Then the
  next capture shows in the next frame. The place does not become empty.
- You set the memory limit for the loaded captures.
- [Time slider](#time-slider) shows the code.

The captures show the Mud Creek landslide. The data is from the
[U.S. Geological Survey](https://doi.org/10.5066/P973FQ3M) (public domain).

### Your data

| Lines and areas | Markers and clusters | Tap on a feature |
| --- | --- | --- |
| ![A route line and an area with a hole on the map](doc/images/own_data.jpg) | ![Clusters that show the number of markers](doc/images/markers.jpg) | ![A marker that the user tapped, with its name at the bottom of the map](doc/images/tap.jpg) |

| Widgets as marker icons | Moving markers | 3D models |
| --- | --- | --- |
| ![Rounded badges with a symbol and a number as markers in Berlin](doc/images/widget_icons.jpg) | ![Vehicles as arrows that turn with their heading, and pins in three draw orders](doc/images/moving_markers.jpg) | ![Textured trucks on Pariser Platz in Berlin, one of them in the air](doc/images/models.jpg) |

- The widget draws your GeoJSON data, lines, and areas. Lines keep their
  width at each zoom level.
- A line can change its color along its length or from point to point.
- A line can move to one side, show a pattern, follow the shortest way on
  the globe, or hide the part that the user travelled.
- The widget reads KML, KMZ, GPX, TopoJSON, FlatGeobuf, and shapefiles. It
  does not need a native library for this.
- A marker layer draws thousands of markers. It can collect adjacent
  markers into clusters. A cluster can give totals, for example the sum of
  a value of its markers.
- Markers can turn with their heading, lie on the ground, and glide to a
  new position. A layer of moving vehicles updates only what changed.
- A widget of your app can be the icon of a marker.
- The user can drag markers. A popup shows your widget above a position.
- An image overlay puts one picture on the map at four corners, for example
  a scanned map or a floor plan.
- A model layer shows 3D models from glTF files, for example vehicles or
  drones. It loads each file one time and draws all copies of a model
  together. The user can tap and drag the models.

### Interaction

- A tap gives the feature at that position: a road, a building, a label, a
  marker, or one of your shapes. The mouse pointer gives the feature below
  it.
- Feature state changes the look of one feature, for example when the user
  selects it.
- The widget shows the location of the user. The camera can follow it.
- Your application builds the compass, the scale bar, and the zoom
  buttons. The package gives the logic.
- Padding moves the center of the map away from a panel or a sheet.
- You can keep the camera in an area and select the permitted gestures.
  The user can also move the map with the keyboard.
- Events tell when the map is ready and when a download fails. You can make
  a picture of the map.
- Screen readers can read the map, the markers, and the controls.

### Tile archives

- The widget reads vector tiles and image tiles from PMTiles archives. An
  archive can be on a server, in a file, in an asset, or in memory.
- The widget reads only the parts of an archive on a server that it shows.
  A static file host is sufficient.
- You can read MBTiles files and other tile stores with a function of your
  application.

### Indoor maps

- The indoor layer shows the inside of buildings: rooms, corridors, walls,
  doors, stairs, elevators, shops, and names.
- The data comes from [indoor=](https://indoorequal.org). The indoor=
  server needs a free API key.
- The layer shows one level of the buildings. A floor switcher shows the
  levels in view. Your application builds the look of the switcher.
- Your data can have levels too. A filter selects the features of one
  level.

### Cache and offline use

- A cache keeps all map data that the widget downloads.
- You can download a region. Then the map operates without a network
  connection.

## Installation

Flutter 3.47.6 or a later version is necessary.

1. Add the package to your application:

   ```sh
   flutter pub add flutter_gpu_map
   ```

2. Set the Flutter GPU flag for each platform of your application:

   | Platform | File | Addition |
   | --- | --- | --- |
   | Android | `android/app/src/main/AndroidManifest.xml`, in `<application>` | `<meta-data android:name="io.flutter.embedding.android.EnableFlutterGPU" android:value="true" />` |
   | iOS | `ios/Runner/Info.plist` | `<key>FLTEnableFlutterGPU</key><true/>` |
   | macOS | `macos/Runner/Info.plist` | `<key>FLTEnableFlutterGPU</key><true/>` |
   | Linux | `linux/runner/my_application.cc`, after `fl_dart_project_new()` | `fl_dart_project_set_enable_flutter_gpu(project, TRUE);` |
   | Windows | `windows/runner/main.cpp`, after the `DartProject` line | `project.set_enable_flutter_gpu(true);` |
   | Web | | No addition |

3. Give the application access to the network. Android uses the
   `android.permission.INTERNET` permission. macOS uses the
   `com.apple.security.network.client` entitlement.

4. Optional, for Windows computers with two GPUs: use the fast GPU. Without
   this step, Windows can select the slow GPU in the processor. Add this line
   to `windows/runner/main.cpp`, after `set_enable_flutter_gpu`:

   ```cpp
   project.set_gpu_preference(flutter::GpuPreference::HighPerformancePreference);
   ```

   The fast GPU uses more battery power on a laptop.

5. Optional: make the application smaller, and show the first 3D model
   faster. The 3D engine contains shaders that the map does not use. Create
   the folder `flutter_scene_generated` beside `pubspec.yaml`. Create the file
   `.gitignore` in it, with the two lines `*` and `!.gitignore`. Then add
   these lines to `pubspec.yaml`:

   ```yaml
   flutter:
     assets:
       - flutter_scene_generated/

   hooks:
     user_defines:
       flutter_scene:
         material_features:
           canvas: false
           parallax_occlusion: false
         lighting_features:
           advanced_ambient_occlusion: false
           ambient_occlusion: false
           bilinear_shadows: false
           environment_blending: false
           irradiance_field: false
           parallax_reflection: false
           pcss_shadows: false
           point_shadows: false
           rect_area_lights: false
           shadow_transmission: false
           spot_shadows: false
           variance_shadows: false
   ```

   Do not turn off a function that your application uses in its own
   `flutter_scene` scenes, for example `canvas` for 2D drawings.

A build hook compiles the shaders of the map during the build of your
application. If Flutter GPU is not available, the widget shows its
background color and a short note.

## Use

### Camera

```dart
final controller = MapController();

GpuMap(controller: controller)

controller.flyTo(center: const LatLng(48.8566, 2.3522), zoom: 13);
controller.animateTo(bearing: 0, pitch: 0);
controller.screenToLatLng(const Offset(100, 200));
```

When a sheet or a panel covers a part of the map, set the padding. The
center of the map then moves to the middle of the free part.

```dart
controller.animateTo(padding: const EdgeInsets.only(bottom: 300));
```

| Gesture | Effect |
| --- | --- |
| Drag | Pan |
| Pinch, mouse wheel | Zoom |
| Two-finger turn | Turn |
| Two-finger vertical drag | Tilt |
| Right-button drag, or Ctrl + drag | Turn and tilt |
| Double tap | Zoom in |
| Arrow keys, `+`, `-`, Shift + arrows | Pan, zoom, turn and tilt (after a click with the mouse into the map, or with Tab) |

### Layers

The `layers` list gives the content of the map. The first layer is the
bottom layer.

```dart
GpuMap(
  layers: [
    VectorTileLayer(style: MapStyles.openFreeMap(theme: MapTheme.dark)),
    RasterTileLayer(source: RasterSources.waymarkedTrails(TrailKind.hiking)),
  ],
)
```

The map places the labels of all layers together. The labels of an upper
layer have priority. A label of a lower layer does not show where it
touches a label or a marker of an upper layer. To let the labels of lower
layers show there, set `ignorePlacement: true` on the `SymbolStyle` of the
upper layer.

Load a MapLibre style document:

```dart
final style = await MapStyleJson.load(
  'https://tiles.openfreemap.org/styles/liberty',
);

GpuMap(layers: [VectorTileLayer(style: style)])
```

Load all layers of a style document. This includes the raster, hillshade,
and heatmap layers, the terrain, and the sky:

```dart
final document = await MapStyleJson.loadDocument(url);

GpuMap(
  layers: document.layers,
  terrain: document.terrain,
  sky: document.sky ?? const MapSky(),
  backgroundColor: document.background,
)
```

Use a font of your application for the labels:

```dart
VectorTileLayer(style: MapStyles.openFreeMap(fontFamily: 'Inter'))
```

### WMS and WMTS

A raster layer can show the layers of a WMS server. The layer requests one
image for each tile, in EPSG:3857 (Web Mercator).

```dart
const RasterTileLayer(
  source: RasterTileSource.wms(
    'https://ows.terrestris.de/osm/service',
    layers: ['OSM-WMS'],
    maxZoom: 14, // Free up to a scale of approximately 1:25,000.
    attribution:
        '© OpenStreetMap contributors, © Natural Earth Data, '
        '© GEBCO Bathymetric Compilation Group 2019, © terrestris',
  ),
)
```

A raster layer can also show a WMTS layer. The tile matrix set of the layer
must be Web Mercator (`GoogleMapsCompatible`). Give the RESTful template of
the layer. In the template, `parameters` fill the placeholders with the
same name, for example `{Time}`:

```dart
const RasterTileSource.wmts(
  'https://tiles.example.com/wmts/{Layer}/{Style}/{TileMatrixSet}/'
  '{TileMatrix}/{TileRow}/{TileCol}.png',
  layer: 'roads',
)
```

Or give the address of the service. Then the layer sends GetTile requests
with key-value pairs (KVP):

```dart
const RasterTileSource.wmts(
  'https://tiles.example.com/wmts',
  layer: 'roads',
  tileMatrixSet: 'EPSG:3857',
  tileMatrix: 'EPSG:3857:{z}', // For servers that add a prefix.
)
```

The package does not read GetCapabilities documents. Copy the layer, the
tile matrix set, and the template from the capabilities. Other projections
are not supported.

### Satellite images and traffic

The package has no ready-made sources for satellite images and traffic. Add
them as a raster layer. Obey the terms of each provider. The attribution
line of the map shows only text: if a provider requires a link or a logo,
add it in your application.

EOxCloudless by EOX (Sentinel-2 satellite images, no key):

```dart
const RasterTileLayer(
  source: RasterTileSource.wmts(
    'https://tiles.maps.eox.at/wmts/1.0.0/{Layer}/{Style}/{TileMatrixSet}/'
    '{TileMatrix}/{TileRow}/{TileCol}.jpg',
    layer: 's2cloudless_3857',
    tileMatrixSet: 'g',
    maxZoom: 18,
    attribution:
        'EOxCloudless https://cloudless.eox.at by EOX IT Services GmbH '
        '(Contains modified Copernicus Sentinel data 2016 & 2017)',
  ),
)
```

- The 2016 layer (`s2cloudless_3857`) has the CC BY 4.0 license. EOX
  permits commercial applications if the traffic is reasonable.
- The layers of 2018 to 2025 (`s2cloudless-2018_3857` and later) have the
  CC BY-NC-SA 4.0 license. Do not use them in commercial applications.
- A fair use policy applies. Refer to the
  [license](https://cloudless.eox.at/license-non-commercial) and the
  [FAQ](https://cloudless.eox.at/documentation/faq).

Esri World Imagery:

```dart
const RasterTileSource.xyz(
  // The row comes before the column.
  'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
  maxZoom: 19,
  attribution:
      'Powered by Esri | Source: Esri, Vantor, Earthstar Geographics, '
      'and the GIS User Community',
)
```

- Esri permits this service with Esri software or with an ArcGIS
  subscription. Read the
  [terms of use](https://www.esri.com/content/dam/arcgisonline/docs/tou_summary.pdf)
  before you use it.
- Show "Powered by Esri" and the data attribution of the service. Link
  "Esri" to <https://www.esri.com>.
- Do not download the tiles for offline use.

MapTiler Satellite (API key necessary):

```dart
const RasterTileSource.tileJson(
  'https://api.maptiler.com/tiles/satellite-v2/tiles.json?key=YOUR_KEY',
)
```

- Without `attribution`, the layer shows the attribution of the TileJSON
  document.
- MapTiler requires "© MapTiler" with a link to
  <https://www.maptiler.com/copyright/>. A free account must also show the
  MapTiler logo.

Traffic flow from TomTom (API key necessary):

```dart
RasterTileSource.xyz(
  'https://api.tomtom.com/maps/orbis/traffic/flow/raster/tile/{z}/{x}/{y}'
  '?apiVersion=2&style=light&tileSize=256',
  maxZoom: 22,
  headers: {'TomTom-Api-Key': tomTomKey},
  attribution: '©TomTom',
)
```

- Get the copyright text from the TomTom Copyright API.
- The terms of TomTom permit a cache only as the cache headers of its
  answers specify. Remove the service from the cache with
  `shouldCache: (uri) => uri.host != 'api.tomtom.com'`.

Traffic flow from HERE (API key necessary):

```dart
RasterTileSource.xyz(
  'https://traffic.maps.hereapi.com/v3/flow/mc/{z}/{x}/{y}/png?apiKey=$hereKey',
  tileSize: 512,
  maxZoom: 20,
  attribution: '© 2026 HERE',
)
```

- HERE requires "© <current year> HERE" and a label for the area and the
  zoom level. Refer to the
  [copyright notice](https://docs.here.com/traffic-api/docs/required-copyright-notice).
- HERE permits its traffic over maps of other providers, with the correct
  attribution of each.

The layer does not load a tile again while the tile is visible. Thus the
traffic is the traffic at the time when the tile loaded. Traffic changes
frequently. Do not keep it in the cache.

The error messages of tile requests do not show the query of the address.
The cache does not keep the `key`, `apiKey`, and `token` parameters. It
also does not keep the signatures of presigned addresses
(`X-Amz-Signature`, `X-Goog-Signature`).

### Tile archives: PMTiles and MBTiles

Show a [PMTiles](https://docs.protomaps.com/pmtiles/) archive (version 3):

```dart
const archive = PMTilesArchive.url('https://example.com/planet.pmtiles');

GpuMap(
  layers: [
    VectorTileLayer(
      style: MapStyles.openMapTiles(
        source: const VectorTileSource.pmtiles(archive),
      ),
    ),
  ],
)
```

- The server must answer HTTP range requests. For the web, the server must
  also permit requests from other origins (CORS).
- `PMTilesArchive.file(path)` reads a file on the device. This is not
  available on the web.
- `PMTilesArchive.asset(name)` reads an asset of your application.
  `PMTilesArchive.bytes(bytes)` reads an archive in memory.
- `RasterTileSource.pmtiles(archive)` shows an archive of images.
- The zoom levels and the attribution come from the archive.
- Use an archive with gzip compression or no compression. The widget does
  not read brotli or zstd compression.
- A broken archive gives a `PMTilesException`. The widget does not read a
  directory or metadata that is larger than 16 MiB.
- `PMTilesReader.open(archive)` gives the header and the metadata of an
  archive. Use it to find the type of the tiles and the area of the archive.
- In a MapLibre style document, write the address of an archive as
  `pmtiles://https://example.com/map.pmtiles`.

An MBTiles file is an SQLite database. The package does not include SQLite.
Read the tiles with a function, for example with the
[sqlite3](https://pub.dev/packages/sqlite3) package:

```dart
import 'package:sqlite3/sqlite3.dart';

final database = sqlite3.open(path, mode: OpenMode.readOnly);
final statement = database.prepare(
  'SELECT tile_data FROM tiles '
  'WHERE zoom_level = ? AND tile_column = ? AND tile_row = ?',
);

Future<Uint8List?> readTile(TileId tile) async {
  // MBTiles counts the rows from the south.
  final row = (1 << tile.z) - 1 - tile.y;
  final rows = statement.select([tile.z, tile.x, row]);
  return rows.isEmpty ? null : rows.first['tile_data'] as Uint8List;
}

GpuMap(
  layers: [
    VectorTileLayer(
      style: MapStyles.openMapTiles(
        source: VectorTileSource.memory(readTile, maxZoom: 14),
      ),
    ),
  ],
)
```

- MBTiles files keep vector tiles with gzip compression. The widget
  decompresses them.
- Use `RasterTileSource.memory(readTile)` for an MBTiles file with images.
- Set `maxZoom` to the `maxzoom` value in the `metadata` table of the file.
- Keep the function and the source in a field. Then the map does not load
  the tiles again.

### Sky

The map shows a sky when the pitch is more than approximately 72 degrees.
The default sky agrees with the colors of the map.

```dart
GpuMap(sky: const MapSky(sun: MapSun(azimuth: 135, elevation: 10)))

GpuMap(sky: null, maxPitch: 60) // No sky.
```

### Heatmap

```dart
GpuMap(
  layers: const [
    VectorTileLayer(),
    HeatmapLayer(
      source: VectorTileSource.tileJson('https://tiles.openfreemap.org/planet'),
      sourceLayer: 'poi',
    ),
  ],
)
```

### Terrain, hillshade, and contour lines

```dart
const GpuMap(
  terrain: MapTerrain(),
  layers: [VectorTileLayer(), HillshadeLayer(), ContourLayer()],
)
```

### 3D Tiles

```dart
GpuMap(
  layers: const [
    Tiles3DLayer.google(apiKey: '...'),
    // This layer replaces the Google model at its location.
    Tiles3DLayer.ion(assetId: 123456, accessToken: '...'),
    // This layer puts the names of the vector map on the models.
    VectorTileLayer(labelsOnly: true),
  ],
)
```

Use `Tiles3DLayer(url: ...)` for a tileset on your server.

A tileset can contain Gaussian splats (glTF with `KHR_gaussian_splatting`). The
code above also puts a scan into the Google model. Cesium ion makes such a
tileset from a `.ply` file.

A layer lowers the 3D Tiles below it. To cut a hole into them instead, set
`cutBelow`. To keep them, set `replaceBelow` to false:

```dart
Tiles3DLayer.ion(assetId: 123456, accessToken: '...', cutBelow: true)
```

Get the feature that the user taps, for example an element of a BIM model:

```dart
Tiles3DLayer(
  url: 'https://example.com/building/tileset.json',
  onTap: (hit) {
    print(hit.position);   // Latitude and longitude
    print(hit.altitude);   // Height in meters
    print(hit.properties); // For example {name: Door 12, class: IfcDoor}
  },
)
```

`MapController.hitTest` gives the same data for each point of the screen.

### Time slider

Use `Tiles3DTimelineLayer` for captures of the same place at different times.
Each capture is a `Tiles3DLayer`: a point cloud, a 3D model, or Gaussian
splats. Give the layer a new `index` to show a different capture:

```dart
GpuMap(
  layers: [
    const Tiles3DLayer.google(apiKey: '...'),
    Tiles3DTimelineLayer(
      captures: captures, // Keep this list in a field.
      index: selected,
      onShown: (index) => print('Capture $index is on the screen'),
    ),
  ],
)

Slider(
  max: captures.length - 1,
  divisions: captures.length - 1,
  value: selected.toDouble(),
  onChanged: (value) => setState(() => selected = value.round()),
)
```

- The layer keeps captures in the memory of the GPU. The limit is 1.5 GB on
  desktop computers and 400 MB on phones and on the web. Change it with
  `maxBytes`.
- `preload` is the number of captures that load in advance. Without it, the
  layer loads as many captures as the memory limit permits. To download only
  the selected capture, set `preload: 0`.
- If the selected capture is not loaded, the previous capture stays until the
  new capture covers the view.
- The 3D Tiles below make room one time for all captures. If the captures do
  not cover the same area, set `sharedGround: false`.

One million points use 16 MB of GPU memory. One million Gaussian splats use
70 to 120 MB.

### 3D models

Use `ModelLayer` to show glTF models (`.glb` or `.gltf` files), for example
vehicles, drones, or statues. A model has its real size in meters. When
`heading` is 0, the front of the model (`+z` in glTF) points to the north.

```dart
const truck = ModelSource.url('https://example.com/truck.glb');

ModelLayer(
  models: const [
    MapModel(source: truck, position: LatLng(52.5163, 13.3787), heading: 90),
    MapModel(
      source: truck,
      position: LatLng(52.5165, 13.3790),
      minPixelSize: 30, // The model stays 30 pixels long when you zoom out.
    ),
    MapModel(
      source: truck,
      position: LatLng(52.5170, 13.3800),
      altitude: 120,
      altitudeMode: AltitudeMode.sea, // Height above sea level
      pitch: 10,
      roll: -15,
    ),
  ],
  onModelTap: (model) => print(model.data),
)
```

- The layer loads each file one time. The GPU draws all copies of a model
  together.
- An altitude of 0 puts the model on the ground: on the terrain, on Google
  3D Tiles, or on the flat map.
- The layer downloads the files through the cache of the map. A region
  download also gets the files.
- The layer also shows Gaussian splats from `.spz`, `.ply`, and `.splat`
  files. Use this for one small scan. Use 3D Tiles for a large scan.

To let the user move a model, set `draggable`. Store the new position in
`onModelDragEnd`:

```dart
ModelLayer(
  models: models,
  onModelDragEnd: (model, position) => setState(() {
    models = [
      for (final each in models)
        each == model ? each.copyWith(position: position) : each,
    ];
  }),
)
```

### Lines, areas, and GeoJSON

```dart
GpuMap(
  layers: [
    const VectorTileLayer(),
    PolygonLayer(polygons: [MapPolygon(points: zone)]),
    PolylineLayer(
      polylines: [MapPolyline(points: route, color: Colors.blue, width: 5)],
    ),
  ],
)
```

A `MapPolyline` has more properties:

```dart
MapPolyline(
  points: route,
  gradient: [(0, Colors.green), (1, Colors.red)], // the color along the line
  offset: 4,                                      // 4 pixels to the right
  trim: (0, travelled),                           // hide the travelled part
)
MapPolyline(points: track, pointColors: speedColors) // a color for each point
MapPolyline(points: [berlin, newYork], geodesic: true) // the shortest way
```

Set a new `trim` in each frame to move the start of the visible line. The
map does not cut the line into tiles again.

Draw GeoJSON data with the style layers of a vector map. Keep the `MapData`
object, for example in a field:

```dart
final data = MapData.geoJson(text);

DataLayer(
  data: data,
  styles: const [
    FillStyle(id: 'areas', color: ZoomColor(Color(0x552E7D32))),
    LineStyle(id: 'lines', color: ZoomColor(Color(0xFF2E7D32)), width: ZoomDouble(3)),
    SymbolStyle(id: 'names', textProperties: ['name']),
  ],
)
```

`LineStyle` has the same line properties: `gradient`, `pointColors`,
`offset`, and `trim`. It also has `pattern`, the name of an image in the
sprite sheet. Gradients, colors for each point, and trims need lines of
your own data. Lines from a tile server do not have them.

When you zoom out, the map draws lines and areas with fewer points. No point
moves more than 0.25 pixels. To keep all points, set `tolerance: 0` on the
`MapData` object.

### Image overlay

Put one picture on the map, for example a scanned map or a floor plan. Give
the four positions for the corners of the picture. The picture can turn and
skew. Straight lines in the picture stay straight on the map.

```dart
ImageOverlayLayer(
  image: const AssetImage('assets/plan.png'),
  corners: const ImageCorners(
    topLeft: LatLng(52.5230, 13.3590),
    topRight: LatLng(52.5290, 13.3880),
    bottomRight: LatLng(52.5120, 13.3900),
    bottomLeft: LatLng(52.5095, 13.3700),
  ),
  opacity: 0.8,
)
```

The corners must make a convex shape. For a picture with north at the top,
use `ImageCorners.bounds(bounds)`.

Use `ImageOverlayLayer.url(url, corners: corners)` to download the picture
through the cache of the map. A region download then also saves the
picture. A style document with an `image` source also gives an
`ImageOverlayLayer`.

### Files

`MapData` reads KML, KMZ, GPX, TopoJSON, FlatGeobuf, and shapefiles. Each
format has a constructor:

```dart
final run = MapData.gpx(gpxText);              // text or the bytes of the file
final places = MapData.kml(kmlText);           // MapData.kmz(bytes) for KMZ
final areas = MapData.topoJson(topoJsonText, object: 'districts');
final sites = MapData.flatGeobuf(bytes);
final parks = MapData.shapefile(shp: shpBytes, dbf: dbfBytes, prj: prjText, cpg: cpgText);
```

Draw the data with a `DataLayer`, as GeoJSON data. The features keep the
properties of the file. A GPX track keeps the height and the time of each
point in the properties `elevations` and `times`. A KML placemark keeps its
style in properties, for example `stroke` and `fill`.

FlatGeobuf files and shapefiles must use longitude and latitude (WGS 84).
Convert other data first, for example with `ogr2ogr -t_srs EPSG:4326`. A
file that the reader cannot use causes a `FormatException`.

### Markers

Use `MarkerLayer` for many markers. The GPU draws them.

```dart
MarkerLayer(
  markers: [
    for (final shop in shops)
      MapPin(position: shop.position, label: shop.name, data: shop),
  ],
  cluster: const MapClustering(),
  onMarkerTap: (marker) => print(marker.data),
)
```

A tap on a cluster zooms in until the cluster divides.

A marker can turn, lie on the ground, and be translucent. `rotation` is
the direction in degrees clockwise from north. The icon turns with the
map. `zIndex` sets the draw order: a higher value is in front. With
`cluster`, `zIndex` sets the order only among markers of the same kind
(upright, turned, or flat; pin or dot). A marker with `opacity: 0` does
not show and cannot be tapped.

```dart
MapPin(
  position: bus.position,
  icon: MarkerIcon.image(arrow, size: 24),
  rotation: bus.heading,
  flat: true,         // The icon lies on the ground.
  zIndex: 2,
  opacity: 0.8,
  id: bus.id,         // The marker glides when its position changes.
)
```

Without `cluster`, the layer changes only the markers that changed. Build
the layer again with the new positions, for example every second. Each
marker glides to its new position in `glideDuration`.

A widget can be the icon of a marker. `MarkerIcon.fromWidget` draws the
widget one time. Keep the icon and use it for many markers. Call
`dispose` when you do not use it again.

```dart
final badge = await MarkerIcon.fromWidget(
  const Material(
    type: MaterialType.transparency, // The text style of your theme
    child: Badge(label: Text('12'), child: Icon(Icons.local_cafe, size: 32)),
  ),
  context: context,
  anchor: SymbolAnchor.bottom,
);
```

The icon uses the theme and the text direction of `context`. The map
draws the widget outside of your `Material`. Put Material widgets and
text in `Material(type: MaterialType.transparency)`, or give the text a
style. If you do not, the text has a yellow underline. Widgets that use
`Ink` (`Chip`, `ListTile`) or an `Overlay` (`Tooltip`) cannot be drawn.
Load fonts before you make the icon. The function waits a short time for
images.

Markers always show. The labels of the layers below a marker do not show
at its position. Set `ignorePlacement: true` on the `MarkerLayer` to show
these labels below the markers.

A cluster can give totals of the values of its markers. Put the values in
`properties` of each marker. Then name the totals in `MapClustering`:

```dart
MarkerLayer(
  markers: [
    for (final shop in shops)
      MapPin(position: shop.position, properties: {'seats': shop.seats}),
  ],
  cluster: const MapClustering(
    totals: {
      'seats': ClusterTotal.sum('seats'),
      'most': ClusterTotal.max('seats'),
    },
  ),
  onClusterTap: (cluster) => print(cluster.properties['seats']),
)
```

The totals are `sum`, `min`, `max`, `count`, and `mean`. A total uses only
numbers. If no marker of a cluster has a number, the cluster does not get
that total. If you set `onClusterTap`, the map does not zoom in.

Use `MapMarker` for a small number of markers that are widgets:

```dart
const GpuMap(
  children: [
    MapMarker(
      position: LatLng(52.5163, 13.3777),
      child: Icon(Icons.location_on, color: Colors.red, size: 40),
    ),
  ],
)
```

To let the user move a marker, set `draggable`. Store the new position in
`onDragEnd`:

```dart
MapMarker(
  position: pin,
  draggable: true,
  onDragEnd: (position) => setState(() => pin = position),
  child: const Icon(Icons.location_on),
)
```

`MapPin` has `draggable` too. `MarkerLayer.onMarkerDragEnd` gives the new
position. The map does not move during a drag.

Use `MapPopup` to show a widget above a place, for example the details of a
tap. The popup stays inside the map.

```dart
MapPopup(
  position: hit.position,
  child: Card(child: Text('${hit.properties['name']}')),
)
```

### Taps

```dart
VectorTileLayer(
  onTap: (hit) {
    print(hit.styleLayer.id);     // For example 'poi' or 'building-3d'
    print(hit.properties['name']);
  },
)
```

`PolylineLayer`, `PolygonLayer`, and `DataLayer` have the same `onTap`
parameter. `MapController.hitTest` gives the same data for each point of the
screen.

Use `onHover` to know what the mouse is over. The layer calls it with
`null` when the mouse leaves. A layer with `onTap` shows a hand cursor.

```dart
VectorTileLayer(
  onHover: (hit) => setState(() => hovered = hit?.properties['name']),
  cursor: SystemMouseCursors.click,
)
```

`MapController.renderedFeatures` gives all features in the view, or in an
area of the screen:

```dart
final shops = controller
    .renderedFeatures(area: const Rect.fromLTWH(0, 0, 200, 200))
    .whereType<MapFeatureHit>();
```

### Values from feature properties

An `Expression` calculates a value for each feature. It uses the
properties of the feature, its feature state, and the zoom. The operators
and their rules are those of MapLibre style expressions.

```dart
ExtrusionStyle(
  id: 'buildings',
  sourceLayer: 'building',
  heightProperty: 'render_height',
  color: ZoomColor.expression(
    Expression.interpolate(Expression.get('render_height'), [
      (0, Color(0xFFF3E9D2)),
      (80, Color(0xFF9B1D20)),
    ]),
  ),
)
SymbolStyle(
  id: 'road-names',
  sourceLayer: 'transportation_name',
  placement: SymbolPlacement.line,
  text: Expression.concat([
    Expression.get('name'), ' (', Expression.get('ref'), ')',
  ]),
)
```

`Expression.fromJson` reads the JSON form:
`Expression.fromJson(['*', ['get', 'lanes'], 2])`. A filter can also be
an expression: `Filter.expression(...)`. Style documents use expressions
in the same way. When an expression gives no value for a feature, the
style uses the `fallback`.

### Feature state

Feature state gives one feature values that the style uses, for example
when the user moves the mouse over it or selects it. Add a style layer
with `Filter.state`. Then set the state with the controller:

```dart
DataLayer(
  data: places,
  styles: const [
    CircleStyle(id: 'places'),
    CircleStyle(
      id: 'selected',
      filter: Filter.state('selected'),
      color: ZoomColor(Color(0xFFD81B60)),
    ),
  ],
  onTap: (hit) => controller.setFeatureState(
    hit.layer,
    hit.stateId!,
    {'selected': true},
  ),
)
```

A value of `null` removes a key. The map builds the tiles of the feature
again. It does not download them again. Style documents with
`feature-state` expressions also work.

### Controls

The package gives the logic of a compass, a scale bar, and zoom buttons. You
draw them in the style of your app:

```dart
GpuMap(
  children: [
    MapCompass(
      builder: (context, bearing, resetNorth) => Positioned(
        top: 16,
        right: 16,
        child: IconButton(
          onPressed: resetNorth,
          icon: Transform.rotate(
            angle: -bearing * pi / 180,
            child: const Icon(Icons.navigation),
          ),
        ),
      ),
    ),
    MapScaleBar(
      units: MapScaleUnits.metric,
      builder: (context, scales) => Positioned(
        left: 16,
        bottom: 16,
        child: SizedBox(width: scales.first.width, child: Text(scales.first.label)),
      ),
    ),
    MapZoomButtons(
      builder: (context, zoom) => Positioned(
        right: 16,
        bottom: 48,
        child: Column(children: [
          IconButton(onPressed: zoom.canZoomIn ? zoom.zoomIn : null, icon: const Icon(Icons.add)),
          IconButton(onPressed: zoom.canZoomOut ? zoom.zoomOut : null, icon: const Icon(Icons.remove)),
        ]),
      ),
    ),
  ],
)
```

### Indoor maps

```dart
final floors = MapFloorController();

GpuMap(
  layers: [
    VectorTileLayer(style: MapStyles.openFreeMap(buildings3d: false)),
    IndoorLayer(apiKey: '...', floors: floors),
  ],
  children: [
    MapFloorSwitcher(
      controller: floors,
      builder: (context, levels, level, select) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final each in levels)
            TextButton(onPressed: () => select(each), child: Text(each)),
        ],
      ),
    ),
  ],
)
```

Get the API key at [indoorequal.com](https://indoorequal.com). The layer
shows the rooms from zoom level 17. Use a base map without 3D buildings.

For your data, use `Filter.onLevel('1')` in a style layer. Give the
controller to the layer of your data. The controller then knows the levels
of your data.

### Location of the user

Give the location of the device to `UserLocationLayer`. Use any location
plugin. The package does not ask for permissions.

```dart
GpuMap(
  controller: controller,
  layers: [
    const VectorTileLayer(),
    UserLocationLayer(
      location: MapUserLocation(position: here, accuracy: 12, heading: 80),
    ),
  ],
)
```

The layer shows a dot, a circle for the accuracy, and a cone for the
heading. Set `controller.followMode` to `MapFollowMode.position` to keep the
location in the center. `MapFollowMode.heading` also turns the map to the
heading. A drag of the map stops the follow mode. `MapLocateButton` gives
the logic for a button that changes the mode.

### Snapshot

`MapController.snapshot` gives the map as an image, for example to share
it. Wait for `MapRendered` to get the image with all of the data.

```dart
await controller.events.firstWhere((event) => event is MapRendered);
final image = await controller.snapshot();
```

### Camera limits and events

```dart
GpuMap(
  cameraBounds: const LatLngBounds(
    southwest: LatLng(52.34, 13.09),
    northeast: LatLng(52.68, 13.76),
  ),
  interactions: const MapInteractions(rotate: false, tilt: false),
  onCameraIdle: (camera) => loadDataFor(controller.visibleBounds),
)
```

`cameraBounds` keeps all of the view in the area, also the part that
`padding` covers. If the area is smaller than the view, the map zooms in.
To keep only the center of the camera in the area, set
`cameraBoundsMode: CameraBoundsMode.center`. Then use `minZoom` to stop
the zoom out.

`onCameraIdle` operates when the camera stops after a gesture or an
animation.

The events of the controller tell you what the map loads:

```dart
controller.events.listen((event) {
  switch (event) {
    case MapLayerReady():  // A layer has its source.
    case MapRendered():    // All of the view is on the screen.
    case MapLoadError(:final message, :final uri):
      showError('$message ($uri)');
  }
});
```

A `MapLoadError` does not contain API keys or tokens.

### Cache and offline use

```dart
final cache = await MapCache.open();

GpuMap(cache: cache)

// Download a region.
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
  layers: const [VectorTileLayer()],
);
await download.done;

// Use only the data in the cache.
cache.policy = MapCachePolicy.cacheOnly;
```

For a PMTiles archive on a server, the download gets the parts of the
archive that the region needs. To use all of an archive without a network
connection, download the file and use `PMTilesArchive.file`.

## Attribution and terms of use

- You must show the attribution for OpenStreetMap data. The widget shows the
  attribution of its layers in the bottom right corner. A long attribution
  continues on a second line. On a narrow map, a small button opens the
  attribution.
- To show the attribution in your own style, use `attributionBuilder`.
- If you set `showAttribution: false`, show the attribution in a different
  location.
- Obey the terms of each data service. Many tile servers do not permit bulk
  downloads.
- Do not keep Google 3D Tiles in the cache longer than their headers permit.
- The indoor layer shows the attribution that indoor= requires: indoor=,
  OpenMapTiles, and OpenStreetMap.

## Example application

The `example` folder contains an application that shows all capabilities.
The [live demo](https://lukaspoque.github.io/flutter_gpu_map/) is the web build of this application. It uses no API
keys. Add start parameters to the address to set the view, for example
[terrain with contour lines](https://lukaspoque.github.io/flutter_gpu_map/?demo=buildings&terrain=1&hillshade=1&contours=1&lat=47.42&lng=10.98&zoom=12&pitch=60).

```sh
cd example
flutter run -d macos
flutter run -d chrome
```

Refer to [example/README.md](example/README.md) for the start parameters and
the API keys.

## Performance

The `benchmark` folder contains an application that measures this map and
[flutter_map](https://pub.dev/packages/flutter_map) with the same data and
the same camera path. Refer to [benchmark/README.md](https://github.com/LukasPoque/flutter_gpu_map/blob/main/benchmark/README.md)
for the results. To get the best speed for a flat map:

- Use `MarkerLayer` for many markers, not `MapMarker`.
- Keep the `MapData` object. Do not make it again in each build.
- Give areas an opaque outline of 2 pixels or more. The map then does not
  have to smooth their edges.

To get the best speed for 3D Tiles, point clouds, and Gaussian splats:

- On Windows, use the fast GPU of the computer. Refer to step 4 of the
  [installation](#installation).
- Use one `Tiles3DTimelineLayer` for the captures of a place. Do not change the
  `url` of a `Tiles3DLayer`.
- Keep the list of captures. Do not make it again in each build.

## Documentation

- [AGENTS.md](AGENTS.md) gives the full description of the package: all
  parameters, the design, and the development procedures.
- [CHANGELOG.md](CHANGELOG.md) lists the changes.

## License

MIT. Refer to [LICENSE](LICENSE). The package includes a Dart port of
[earcut](https://github.com/mapbox/earcut) (ISC). The point cloud decoder
follows the decoder of [Draco](https://github.com/google/draco) (Apache-2.0).
