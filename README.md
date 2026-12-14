# flutter_gpu_map

`flutter_gpu_map` is a map widget for Flutter. It draws all map content on
the GPU with the [flutter_scene](https://github.com/bdero/flutter_scene) 3D
engine. One widget shows vector maps, image maps, 3D buildings, terrain, and
3D Tiles in one scene.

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

- The widget draws OpenStreetMap vector tiles with labels and icons.
- When you tilt the camera, the buildings show their height.
- When you zoom out, the map becomes a globe.
- You can pan, zoom, turn, and tilt the map with gestures or from code.

### Styles and image maps

| MapLibre style | Dark theme | Image map |
| --- | --- | --- |
| ![A map with the OpenFreeMap Liberty style](doc/images/style_liberty.jpg) | ![A dark map of Berlin with 3D buildings](doc/images/theme_dark.jpg) | ![An OpenTopoMap image map of the Zugspitze mountain](doc/images/raster_topo.jpg) |

- You can write a map style in Dart.
- You can load a MapLibre style document, with its icons and patterns.
- A light theme and a dark theme are available. You can change each color.
- A raster layer shows image tiles from OpenStreetMap, OpenTopoMap, CyclOSM,
  or your server.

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

- The widget loads OGC 3D Tiles 1.0 and 1.1, Cesium ion assets, and Google
  Photorealistic 3D Tiles.
- When 3D Tiles layers overlap, the top layer replaces the layers below it.
- The widget shows point clouds, also with Draco compression.

### Cache and offline use

- A cache keeps all map data that the widget downloads.
- You can download a region. Then the map operates without a network
  connection.

## Installation

Flutter 3.47 or a later version is necessary.

1. Add the package to `pubspec.yaml`:

   ```yaml
   dependencies:
     flutter_gpu_map:
       path: ../flutter_gpu_map # or a git reference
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

| Gesture | Effect |
| --- | --- |
| Drag | Pan |
| Pinch, mouse wheel | Zoom |
| Two-finger turn | Turn |
| Two-finger vertical drag | Tilt |
| Right-button drag, or Ctrl + drag | Turn and tilt |
| Double tap | Zoom in |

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

Load a MapLibre style document:

```dart
final style = await MapStyleJson.load(
  'https://tiles.openfreemap.org/styles/liberty',
);

GpuMap(layers: [VectorTileLayer(style: style)])
```

### Terrain, hillshade, and contour lines

```dart
const GpuMap(
  terrain: MapTerrain(),
  maxPitch: 75,
  layers: [VectorTileLayer(), HillshadeLayer(), ContourLayer()],
)
```

### 3D Tiles

```dart
GpuMap(
  maxPitch: 75,
  layers: const [
    Tiles3DLayer.google(apiKey: '...'),
    // This layer replaces the Google model at its location.
    Tiles3DLayer.ion(assetId: 123456, accessToken: '...'),
  ],
)
```

Use `Tiles3DLayer(url: ...)` for a tileset on your server.

### Markers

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

## Attribution and terms of use

- You must show the attribution for OpenStreetMap data. The widget shows the
  attribution of its layers in the bottom right corner.
- If you set `showAttribution: false`, show the attribution in a different
  location.
- Obey the terms of each data service. Many tile servers do not permit bulk
  downloads.
- Do not keep Google 3D Tiles in the cache longer than their headers permit.

## Limits

- We tested the builds for macOS, the web, Android (emulator), and iOS
  (simulator). We did not test the builds for Linux and Windows.
- The map has no sky. Thus the default maximum pitch is 60 degrees.
- Labels use the fonts of the platform, not the glyphs of a style.
- The style reader does not read raster, circle, and heatmap layers.
- Vector layers, raster layers, and terrain do not follow the surface of
  Google 3D Tiles.
- The widget does not read the metadata of 3D Tiles.
- On the web, the default cache keeps its data in memory only.

## Example application

The `example` folder contains an application that shows all capabilities.

```sh
cd example
flutter run -d macos
flutter run -d chrome
```

Refer to [example/README.md](example/README.md) for the start parameters and
the API keys.

## Documentation

- [AGENTS.md](AGENTS.md) gives the full description of the package: all
  parameters, the design, and the development procedures.
- [CHANGELOG.md](CHANGELOG.md) lists the changes.

## License

MIT. Refer to [LICENSE](LICENSE). The package includes a Dart port of
[earcut](https://github.com/mapbox/earcut) (ISC). The point cloud decoder
follows the decoder of [Draco](https://github.com/google/draco) (Apache-2.0).
