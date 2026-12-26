# AGENTS.md

The guide to this repository for people and coding agents who work on it:
what the project is, how the package is used, how it is built inside, and
how to develop it. The [README](README.md) is the short version for users of
the package; this file is the long one.

Contents:

1. [The project](#1-the-project)
2. [Quick reference](#2-quick-reference)
3. [Repository layout](#3-repository-layout)
4. [Using the package](#4-using-the-package)
5. [How it works](#5-how-it-works)
6. [Developing](#6-developing)
7. [Recipes](#7-recipes)
8. [Limitations and known rough edges](#8-limitations-and-known-rough-edges)

## 1. The project

`flutter_gpu_map` is a Flutter package in pure Dart: one widget, `GpuMap`,
that draws an interactive map with the
[flutter_scene](https://github.com/bdero/flutter_scene) 3D engine on top of
Flutter GPU. It wraps no native map SDK (the parsers, the tile meshing, the
3D Tiles and Draco decoders and the cache are all Dart), so the same code
runs on every platform. The only plugin it depends on is `path_provider`,
for the default folder of the cache. Everything on the map is real 3D
geometry in one scene, which is why a flat street map, extruded buildings, terrain and
streamed 3D models can share one camera and one depth buffer.

It supports all platforms of Flutter:

* Android
* iOS
* Web
* macOS
* Linux
* Windows

What it draws:

| | |
| --- | --- |
| Vector maps | OpenStreetMap vector tiles (OpenMapTiles and Shortbread schemas), styled in Dart or from MapLibre style JSON, with labels, icons, road shields and fill patterns |
| 2.5D | Buildings extruded from the vector data |
| Image maps | XYZ / TMS / TileJSON raster tiles, WMS and WMTS in Web Mercator: OSM, OpenTopoMap, CyclOSM, trail overlays, satellite images, traffic, any server |
| Tile archives | PMTiles archives on a server (read in parts), in a file, an asset or memory; MBTiles and other stores through a function of the app |
| Terrain | Real ground heights from elevation tiles; every layer follows the ground |
| Hillshade, contours | Shaded relief and contour lines with their heights, traced from elevation tiles |
| 3D Tiles | OGC 3D Tiles 1.0 and 1.1, Cesium ion assets, Google's Photorealistic 3D Tiles, point clouds; a later tileset replaces the earlier ones where it stands |
| Gaussian splats | Photo-realistic scans, streamed from 3D Tiles (glTF with `KHR_gaussian_splatting`, plain or as SPZ), or one file as a 3D model (`.spz`, `.ply`, `.splat`, glTF) |
| Captures over time | Many captures of one place (3D Tiles, point clouds, Gaussian splats), one shown at a time, for a time slider: loaded ahead, changed between two frames |
| Globe | Zoomed out, the same map on a sphere |
| Sky | A sky above the horizon of a tilted map: built in, or any sky of flutter_scene |
| Circles, heatmap | Points as circles, and the density of points as a heatmap |
| Own data | GeoJSON, lines and areas of the app, drawn like a vector map; lines with gradients, colors per point, offsets, patterns, trims and great circles; KML, KMZ, GPX, TopoJSON, FlatGeobuf and shapefiles read in Dart |
| Markers | Widgets on the map, or markers on the GPU with clusters and totals, turned to their heading, lying on the ground, gliding to new places, with widgets as their icons; both can be dragged; popups |
| Image overlays | One picture on four corners of the map: a scanned map, a floor plan, a drone photo, turned and skewed in perspective |
| 3D models | glTF models (vehicles, drones, statues) at their real size, turned and lifted, on the ground or above the sea; many copies of a file drawn together; taps, hover and dragging |
| Indoor maps | The floors of buildings from indoor=, one level at a time, with the logic of a floor switcher; levels as a filter for own data too |
| Taps, hover | What a tap or the mouse hits on a vector map, on own data, on markers and on 3D models, with the feature's properties; everything drawn in an area |
| Feature state | Values the app sets per feature (`hover`, `selected`) that the style draws differently, without downloading again |
| Computed values | Style values worked out from the properties of each feature, its state and the zoom: MapLibre's expressions, written in Dart or read from JSON |
| Location | The location of the user as a dot with accuracy and heading; a camera that follows it |
| Controls | The logic of a compass, a scale bar, zoom buttons and a locate button, in the look of the app; a credit line that folds on narrow maps |
| Camera | Padding for panels and sheets, an area the camera stays in, gestures that can be turned off one by one, keyboard control |
| Events, pictures | When layers are ready, when everything in view is drawn, what failed to load; a picture of the map |
| Accessibility | Semantics for the map, markers and controls; less motion when the platform asks for it |
| Cache, offline | A cache for everything the map downloads, and region downloads for offline use |
| Custom layers | Your own flutter_scene nodes on the map |

State: version 0.2.0.

## 2. Quick reference

| | |
| --- | --- |
| Flutter | 3.47.6 or newer (developed on 3.50.1 stable, Dart 3.14) |
| Engine | `flutter_scene` ^0.25.1, and its parts `scene3d` and `scene_core` for what it does not hand on |
| Other dependencies | `http`, `path_provider`, `vector_math`, `hooks` |
| Public API | `lib/flutter_gpu_map.dart` (exports from `lib/src/`) |
| Shaders | `assets/materials/*.fmat`, compiled by `hook/build.dart` at build time |
| Tests | `test/`, 1423 tests, no GPU and no network needed |
| CI, releases | `.github/workflows/`: checks on every push, the web demo, publishing a tag to pub.dev |
| Example app | `example/` |
| Performance | `benchmark/`: the map measured beside flutter_map (6.12) |

```sh
flutter pub get                       # root
flutter analyze                       # root, then again in example/
flutter test                          # root; all tests
flutter test test/globe_test.dart     # one file
dart format lib test example/lib

cd example
flutter pub get
flutter run -d macos                  # or -d chrome, or another device
flutter run -d macos --dart-define='MAP_QUERY=demo=buildings&terrain=1&lat=47.42&lng=10.98&zoom=12&pitch=60'
flutter run -d macos --dart-define-from-file=../.env   # with API keys
flutter build web                     # checks that the web build compiles
```

Rules that matter most (details in [Developing](#6-developing)):

* `flutter analyze` and `flutter test` are clean before a change is done.
* A bug fix starts with a test that fails because of the bug.
* API keys live in `.env` (ignored by git). Never commit, print or log them.
* A visible change is looked at in the running example app; tests cannot
  see pixels.
* A change of the public API or of what the map looks like goes into
  `CHANGELOG.md` under `Unreleased`, the README and this file.

## 3. Repository layout

```
lib/flutter_gpu_map.dart      the public API: export list only
lib/src/
  widgets/                    GpuMap, MapGestures, MapMarker, MapPopup, controls,
                              MapFloorSwitcher, hover tracking, pictures of
                              widgets for marker icons
  camera/                     MapCamera, MapController, MapViewport, MapGlobe,
                              the scene camera with padding, camera bounds
  geo/                        LatLng, LatLngBounds, TileId, WebMercator,
                              ImageCorners
  layers/                     the layer descriptions (MapLayer subclasses) and
                              the base classes MapLayerRenderer, MapLayerHost
  render/                     renderers of vector, raster, contour and marker
                              layers and of 3D models, material loading,
                              isolate worker, globe parameters
  tiles/                      tile sources, fetcher, gunzip, ready-made raster sources,
                              PMTiles reader
  mvt/                        protobuf reader and Mapbox Vector Tile decoder
  style/                      MapStyle, style layers, filters, zoom values,
                              expressions and their evaluator, themes,
                              ready-made styles, MapLibre style JSON, sprites
  geometry/                   tile mesh builder, line mesher, earcut, terrain draping,
                              the perspective map of image overlays, placement
                              and ray tests of 3D models
  labels/                     label atlas, placement, GPU label sets,
                              the markers drawn without tiles and their atlas
  terrain/                    elevation tiles, terrain provider and mesh,
                              hillshade, contour tracing
  splats/                     Gaussian splats: SPZ, PLY and glTF readers, their
                              place on the map, hits, the wait for sorting
  tiles3d/                    3D Tiles: tile tree, implicit tiling, content
                              decoders, Draco point clouds, selection,
                              renderer, footprints and cutouts, ECEF math, ion
  cache/                      MapCache, stores, region downloads
  data/                       own data: MapData, MapFeature, clusters, tiles
                              in memory; formats/: readers of KML, KMZ, GPX,
                              TopoJSON, FlatGeobuf and shapefiles
assets/materials/             the .fmat materials (GLSL inside)
hook/build.dart               build hook that compiles the materials
flutter_scene_generated/      compiled shader bundles; written by the hook,
                              ignored by git except its .gitignore
test/                         unit and widget tests, test/fixtures/ real tiles
tool/                         scripts of the workflows: coverage report, release check
.github/                      workflows (CI, demo, release) and Dependabot settings
example/                      the demo app (lib/main.dart) with all platform folders;
                              integration_test/ runs it on a real GPU
benchmark/                    an app for Windows that measures scenes of this map and
                              of flutter_map; not part of the published package
doc/images/                   images of the README
README.md  CHANGELOG.md  LICENSE  AGENTS.md
```

Where things are, by task:

| Task | Start in |
| --- | --- |
| Widget parameters, scene setup, frame loop, attribution | `lib/src/widgets/gpu_map.dart` |
| Compass, scale bar, zoom buttons, credit line | `lib/src/widgets/map_controls.dart`, `map_attribution.dart` |
| Gestures | `lib/src/widgets/map_gestures.dart` |
| Camera math, hit-testing, tile cover | `lib/src/camera/map_viewport.dart` |
| Animations, `flyTo`, drag and zoom anchors | `lib/src/camera/map_controller.dart` |
| Globe shape and bend | `lib/src/camera/map_globe.dart`, `GlobeBend` in the materials |
| Between the coordinates of the map and the engine's world | `lib/src/render/world_space.dart`, `Mirrored` in the materials |
| Sky and haze | `lib/src/widgets/map_sky.dart`, `_updateSky` in `gpu_map.dart` |
| Heatmap | `lib/src/geometry/heatmap.dart`, `lib/src/layers/heatmap_layer.dart` |
| Style documents as map layers | `readDocument` in `lib/src/style/style_json.dart` |
| Features of 3D models, hit testing | `lib/src/tiles3d/tile_features.dart`, `hitTest` in `tiles3d_renderer.dart` |
| Own data: features, GeoJSON, tiles in memory | `lib/src/data/`, `lib/src/mvt/vector_tile_writer.dart`, `lib/src/layers/data_layer.dart` |
| Files of own data: KML, KMZ, GPX, TopoJSON, FlatGeobuf, shapefiles | `lib/src/data/formats/`, entry points in `map_feature.dart` and `map_data.dart` |
| Markers and clusters | `lib/src/layers/marker_layer.dart`, `lib/src/data/clustering.dart` |
| Widgets as icons of markers | `MarkerIcon.fromWidget` in `lib/src/layers/marker_layer.dart`, `lib/src/widgets/widget_picture.dart` |
| Moving markers, turned and lying icons | `lib/src/render/marker_renderer.dart`, `labels/marker_set.dart`, `labels/marker_atlas.dart`; `LabelIcon` and `iconKindOf` in `labels/label_atlas.dart`, `iconCorners` in `label_placer.dart`, `label.fmat` |
| A picture on four corners | `lib/src/layers/image_overlay_layer.dart`, `render/image_overlay_renderer.dart`, `geometry/image_quad.dart` |
| Indoor maps, levels, floor switcher | `lib/src/layers/indoor_layer.dart`, `style/indoor_style.dart`, `style/levels.dart`, `layers/map_floor_controller.dart`, `widgets/map_floor_switcher.dart` |
| What a tap hits on a vector layer, features in an area | `lib/src/geometry/feature_query.dart`, `hitTest` and `featuresIn` in `vector_tile_renderer.dart` |
| Hover and cursors | `lib/src/widgets/hover_tracker.dart`, `onHover` of the layers |
| Feature state | `setFeatureState` in `map_controller.dart`, `Filter.state`, `_followStates` in `vector_tile_renderer.dart` |
| Camera padding | `lib/src/camera/map_viewport.dart` (`centerOnScreen`, `frustum`), `scene_camera.dart` |
| Events: ready, rendered, load errors | `lib/src/layers/map_event.dart`, `isLoading` of the renderers |
| Location of the user | `lib/src/layers/user_location_layer.dart`, `render/user_location_renderer.dart`, `geometry/puck_mesh.dart` |
| Dragging markers, popups | `MapLayerDrag` in `map_layer.dart`, `marker_layer.dart`, `widgets/map_marker.dart` |
| 3D models: loading, instancing, hits, dragging | `lib/src/layers/model_layer.dart`, `render/model_renderer.dart` |
| 3D models: placement, globe, size on screen, ray tests | `lib/src/geometry/model_placement.dart`, `geometry/model_shape.dart` |
| Keyboard, semantics, snapshots | `map_gestures.dart`, `gpu_map.dart` |
| Gesture switches, camera bounds, idle event | `map_gestures.dart`, `map_controller.dart` (`_clamp`), `camera/camera_bounds.dart`, `_checkIdle` in `gpu_map.dart` |
| Vector tile → triangles | `lib/src/geometry/tile_builder.dart`, `line_mesher.dart` |
| Lines: offsets, patterns, gradients, trims | `line_mesher.dart`, `geometry/line_progress.dart`, `style/line_trims.dart`, `_buildLine` in `tile_builder.dart` |
| Great circles, progress along own lines | `lib/src/data/geodesy.dart`, `data/data_tiles.dart` |
| Vector tile lifecycle on the GPU | `lib/src/render/vector_tile_renderer.dart` |
| Raster and hillshade tiles | `lib/src/render/raster_tile_renderer.dart`, `image_tile_layer.dart` |
| WMS and WMTS requests, error reports of servers | `lib/src/tiles/ogc_services.dart`, `RasterTileSource.wms` / `.wmts` in `tile_source.dart` |
| PMTiles archives | `lib/src/tiles/pmtiles.dart`, `_resolveArchive` in `tile_fetcher.dart` |
| Styles in Dart | `lib/src/style/style_layer.dart`, `map_styles.dart`, `map_theme.dart` |
| MapLibre style JSON | `lib/src/style/style_json.dart` |
| Values from feature properties: expressions | `lib/src/style/expression.dart` (the class, reading, JSON), `expression_eval.dart` (the one evaluator, `FeatureNumber`, `FeatureColor`), their use in `tile_builder.dart`, `feature_query.dart`, `label_atlas.dart` |
| Labels | `lib/src/labels/` |
| Labels of all layers placed together, markers keeping names away | `lib/src/labels/label_placer.dart` (`LabelPlacement`, `LayerLabels`), `_onTick` in `gpu_map.dart` |
| Terrain | `lib/src/terrain/terrain_provider.dart`, `geometry/terrain_drape.dart` |
| Contour lines and their labels | `lib/src/terrain/contours.dart`, `render/contour_renderer.dart` |
| 3D Tiles tree and placement | `lib/src/tiles3d/tileset.dart` |
| 3D Tiles: what to load and draw | `lib/src/tiles3d/tile_selection.dart` |
| 3D Tiles file formats | `lib/src/tiles3d/tile_content.dart`, `draco_points.dart` |
| Gaussian splats: files, glTF extensions | `lib/src/splats/splat_files.dart`, `spz.dart`, `gltf_splats.dart` |
| Gaussian splats: placement, view-dependent color, hits | `lib/src/splats/splat_placement.dart`, `splat_hit.dart` |
| Gaussian splats: their ground, for the layers below | `lib/src/splats/splat_ground.dart` |
| Gaussian splats: what is given to the engine | `lib/src/splats/packed_splats.dart`, `splat_set.dart` |
| Gaussian splats: their order | `lib/src/splats/splat_sorter.dart` |
| 3D Tiles drawing, Google sessions, credits | `lib/src/tiles3d/tiles3d_renderer.dart` |
| Addresses of the files of a tileset or model, which server gets a key | `lib/src/tiles3d/tile_uri.dart` |
| Trying failed downloads again | `lib/src/render/retry.dart` |
| Keys and tokens kept out of messages and the cache | `lib/src/tiles/url_privacy.dart`, `cache/cache_control.dart` |
| Multisampling on or off | `lib/src/widgets/edge_smoothing.dart`, `style/hard_edges.dart`, and while the map moves `widgets/motion_smoothing.dart` |
| Fewer points of own data when zoomed out | `weighPoints` and `ProjectedFeature.simplified` in `lib/src/data/data_tiles.dart` |
| Tileset replacing tilesets below | `lib/src/tiles3d/surface.dart`, `cutout.dart`, `trim.dart` |
| Captures of a place over time | `lib/src/layers/tiles3d_timeline_layer.dart`, `tiles3d/timeline_renderer.dart`, `tiles3d/timeline_plan.dart` |
| Work on 3D tiles off the UI thread | `lib/src/tiles3d/tile_reading.dart`, `mesh_work.dart`, the queue in `render/background.dart` |
| Point clouds on the GPU | `lib/src/tiles3d/point_geometry.dart`, `points.fmat` |
| Cache and offline | `lib/src/cache/` |

## 4. Using the package

### 4.1 Setup

Requires Flutter 3.47.6 or newer.

```sh
flutter pub add flutter_gpu_map
```

flutter_scene renders through Flutter GPU, which is switched on once per
native platform. The web needs nothing.

| Platform | File | Add |
| --- | --- | --- |
| Android | `android/app/src/main/AndroidManifest.xml`, inside `<application>` | `<meta-data android:name="io.flutter.embedding.android.EnableFlutterGPU" android:value="true" />` |
| iOS | `ios/Runner/Info.plist` | `<key>FLTEnableFlutterGPU</key><true/>` |
| macOS | `macos/Runner/Info.plist` | `<key>FLTEnableFlutterGPU</key><true/>` |
| Linux | `linux/runner/my_application.cc`, after `fl_dart_project_new()` | `fl_dart_project_set_enable_flutter_gpu(project, TRUE);` |
| Windows | `windows/runner/main.cpp`, after the `DartProject` is created | `project.set_enable_flutter_gpu(true);` |
| Web | | nothing |

Map data comes from the network: the `android.permission.INTERNET`
permission on Android, the `com.apple.security.network.client` entitlement
on macOS.

The shaders are compiled by a build hook when the app is built; there is
nothing to configure.

A Windows computer with two graphics chips gives an app the slower one, the
one in the processor. To take the graphics card, as the example does, add
`project.set_gpu_preference(flutter::GpuPreference::HighPerformancePreference);`
after `set_enable_flutter_gpu` in `windows/runner/main.cpp`. It uses more of
the battery of a laptop.

**Smaller shaders.** The engine brings shaders for much that the map does not
do: shadows, global illumination, 2D drawing. An app can leave them out in its
`pubspec.yaml`, as the example does:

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

* `flutter_scene_generated/` is a folder of the app that has to exist, with a
  `.gitignore` that keeps all but itself out of git. A profile or release build
  puts lit shaders made for the app there. The map declares that it has
  a sun and no shadows or further lights (`_sceneFeatures` in `gpu_map.dart`),
  so they are small: the first lit 3D model or tile holds the map up for 0.27
  instead of 0.42 seconds on Windows, on both graphics chips of a laptop. The
  number of pictures a second stays the same.
* `material_features` and `lighting_features` take the unused ones out of the
  engine's own shaders: the app for Windows is 15 MB smaller (unpacked).

A layer of the app's own that adds lights or shadows is still drawn right, with
the engine's general shaders, as long as their feature is not turned off here.
`dart run flutter_scene:shaders` lists what the last build made.
A profile build prints once that it could not make a shader for everything the
app draws: it cannot know the models an app loads at run time.

Where Flutter GPU is not available, `GpuMap` does not throw. It shows its
background color, its `children` and a short note, and the controller and
gestures keep working. That is the case in `flutter test`, so screens that
contain a map can be widget-tested as usual, and it is what shows when a
platform flag from the table is missing.

### 4.2 The widget

```dart
import 'package:flutter_gpu_map/flutter_gpu_map.dart';

const GpuMap(
  initialCamera: MapCamera(center: LatLng(52.52, 13.405), zoom: 14),
)
```

That is a complete map: OpenStreetMap data from
[OpenFreeMap](https://openfreemap.org) (no key), labels, 3D buildings when
tilted, gestures, the attribution line, and a globe when zoomed out.

| Parameter | Default | |
| --- | --- | --- |
| `initialCamera` | the controller's camera | Where the map looks at first. Later changes are ignored. |
| `controller` | own | A `MapController` to move the map from code. |
| `layers` | `[VectorTileLayer()]` | What to draw, bottom layer first. |
| `terrain` | null | A `MapTerrain`: real ground heights. |
| `cache` | null | A `MapCache` for every download of the map. |
| `projection` | `MapProjection.globe` | `mercator` keeps the map flat at every zoom. |
| `interactive` | true | Gestures on or off. |
| `interactions` | `MapInteractions.all` | Which gestures move the camera: `drag`, `pinchZoom`, `scrollZoom`, `doubleTapZoom`, `rotate`, `tilt`, `keyboard`. |
| `semanticsLabel` | "Map" | What a screen reader calls the map. |
| `cameraBounds` | null | A `LatLngBounds` the camera is kept in, by gestures and from code. |
| `cameraBoundsMode` | `view` | What of the camera stays in `cameraBounds`: `CameraBoundsMode.view` the whole view (the part under `padding` too), zooming in where the area is smaller; `center` only the camera center. |
| `padding` | null | The part of the map the app covers (a sheet, a panel); the camera center is drawn in the middle of the rest. Sets `MapController.padding`. |
| `minZoom`, `maxZoom` | 0, 22 | Limits of the camera zoom. |
| `maxPitch` | 80, or 60 without a sky | Steepest tilt in degrees. From about 72° the horizon is in view. |
| `sky` | `MapSky()` | The sky above the horizon; null for none. See 4.13. |
| `backgroundColor` | from the first layer | Color behind the map. |
| `spaceColor` | `0xFF0B1220` | Color around the globe. |
| `showAttribution` | true | The credit line in the bottom right corner; a button that opens it on narrow maps. |
| `attributionBuilder` | null | Draws the credits instead, given their list. |
| `onTap`, `onLongPress` | | Report the place (`LatLng?`, null above the horizon). Layers have an `onTap` of their own that reports what was hit (4.16, 4.19). |
| `onCameraChanged` | | Called on every camera move. |
| `onCameraIdle` | | Called when the camera has come to rest: the gesture, its momentum or the animation is over. The moment to load data for `controller.visibleBounds`. |
| `children` | `[]` | Widgets over the map, in a `Stack`: `MapMarker`s, buttons. |

`GpuMap.controllerOf(context)` gives the controller to any widget below the
map: zoom buttons, a compass, a scale bar.

### 4.3 Camera and controller

`MapCamera` is a center, a zoom level, a bearing (degrees clockwise from
north) and a pitch (degrees of tilt).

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

The controller is a `ChangeNotifier`.

**Padding.** A sheet over the lower part of the map, or a panel at its
side, covers part of the view. `controller.padding` says which part; the
camera center is then drawn in the middle of what is left free:

```dart
controller.padding = const EdgeInsets.only(left: 320);      // at once
controller.animateTo(padding: const EdgeInsets.only(bottom: 300)); // with a sheet
controller.flyTo(center: place, zoom: 15, padding: sheetOpen);
```

`fitBounds` fits into what the padding leaves free (its own `padding` is a
margin inside that), zooming without a focal point (buttons, keyboard)
zooms around the padded center, and a fling coasts from there. Tiles,
labels and hit testing still cover the whole widget, and so do the limits
of the camera: `cameraBounds` and the edges of the world keep the whole
widget in, the covered part too. `GpuMap.padding` sets a fixed value from
the widget.

**Camera bounds.** `GpuMap.cameraBounds` keeps the camera in an area:

```dart
GpuMap(
  cameraBounds: const LatLngBounds(
    southwest: LatLng(52.34, 13.09),
    northeast: LatLng(52.68, 13.76),
  ),
)
```

With `cameraBoundsMode: CameraBoundsMode.view` (the default) the whole
view stays in it: the widget as it shows the map looking straight down,
turned with the bearing, also the part under the padding. No place outside
the area shows; where the area is smaller than the view at the zoom asked
for, the zoom rises until the view fits (as MapLibre's `maxBounds` does),
and the view lies in the middle of an area that is too small even at
`maxZoom`. Tilting does not zoom in: a tilted view reaches past the area in
the distance, where it fades into the haze. Turning a view that just fits
zooms in a little, because the turned widget needs more room; turning back
does not zoom out again. A drag stops at the edge, a fling ends there,
pinch and wheel stop zooming out at the limit (`MapZoomButtons` then says
`canZoomOut: false`), and `animateTo`, `flyTo`, `fitBounds`, `jumpTo` and
the keyboard end inside. A new area, mode, size or padding moves the camera
back in. An area across the antimeridian (`170` to `-170`, or `170` to
`190`) is kept in longitude too; one of 360° keeps the latitude only.
`CameraBoundsMode.center` keeps only the camera center in the area, as
the map did before (an area across the antimeridian now in longitude
too): the edges of the view show the map around it, and
`minZoom` keeps the user from zooming out of it. `controller.bounds` and
`controller.boundsMode` tell both.

Gestures:

| Gesture | Effect |
| --- | --- |
| Drag | Pan, with a fling |
| Pinch, mouse wheel, trackpad pinch | Zoom around the pointer |
| Two-finger twist | Rotate |
| Two-finger vertical drag | Tilt |
| Right-button drag, or Ctrl + drag | Rotate and tilt |
| Double tap | Zoom in |
| Arrow keys / `+` `-` / Shift + arrows | Pan 100 px / zoom one level / turn 15° and tilt 10°, while the map has the focus |

**Keyboard.** The map takes the focus when it is clicked with a mouse or
reached with Tab (`MapGestures` holds a `Focus`); only then do keys move
it, so keys typed into a text field never do. A finger on the map does not
take the focus, which would close the soft keyboard of a text field.
`MapInteractions(keyboard: false)` turns it off, and the map is then no
stop of Tab either.

**Accessibility.** The map is one semantics region: its label is
`GpuMap.semanticsLabel` ("Map" by default), its value the place and zoom,
and the increase and decrease actions zoom it. A `MapMarker` with a
`semanticsLabel` is read with that label, as a button when it has an
`onTap`. `MapScaleBar` reads "Scale: 200 m". When the platform asks for
less motion (`MediaQuery.disableAnimations`), `animateTo`, `flyTo`,
`fitBounds`, the zoom buttons and the scroll wheel jump to their end.
Markers of a `MarkerLayer` are not read.

`GpuMap.interactions` turns single gestures off:
`const MapInteractions(rotate: false, tilt: false)` for a map that stays
north up and flat. Without `doubleTapZoom` a single tap is reported at
once instead of after the wait for a second tap. `controller.isMoving`
says whether a gesture, momentum or an animation is under way.

**Snapshot.** `controller.snapshot({withChildren, pixelRatio})` gives a
`ui.Image` of the map as it is on the screen now, at the screen's pixel
ratio by default: the scene with its labels, and the credit line painted
in the bottom right corner (data licenses ask for it on every picture);
with `withChildren` the widgets of `GpuMap.children` too, exactly as on the
screen (so on a map 640 pixels wide or narrower the credits are behind
the "i" button, and an `attributionBuilder` draws them as it does on the
screen). Overlays of layers (the dot that `UserLocationLayer.dotBuilder`
builds) are in the picture with `withChildren` only. The map is drawn
inside two `RepaintBoundary`s, one around the
scene and one around everything, and `toImage` reads them. Wait for a
`MapRendered` first for a picture with everything loaded. Throws a
`StateError` while the map is not on the screen.

**Events.** `controller.events` is a broadcast stream of what happens
while the map loads (camera moves stay with `onCameraChanged` and
`onCameraIdle`):

| Event | When |
| --- | --- |
| `MapLayerReady(layer)` | A layer has what it needs before it can draw: its tile source, its style's sprite sheet, the root of its tileset. Again after its source or style changed. |
| `MapRendered(camera)` | Everything in view is drawn: no layer and no terrain waits for data or is still fading it in, and the camera rests. Once each time the map gets there, after the frame that shows it. |
| `MapLoadError` | A download or a decoding failed: `message`, `layer` (null for the terrain), `uri` without its query, `statusCode`. Once per tile, source or file until it loads again; network failures are retried with a growing delay. |

```dart
await controller.events.firstWhere((event) => event is MapRendered);
```

A failed tile does not hold `MapRendered` back. Nothing in an event holds a
key or a token: addresses lose their query, fragment and user part, and
messages are cut at the query of any address in them.

On Windows a trackpad reports how the content has changed, as a scale about
its top left corner and a shift, so a zoom about the pointer comes with a
shift that no finger made. `MapGestures` leaves that out: from the first
change of the scale to the end of the gesture it zooms about the pointer and
does not pan, as browsers do.

In a browser, the right button and (on macOS) Ctrl + click open the
context menu, which would take the gesture that turns the map. While the
mouse is over a map that can be turned or tilted, `MapGestures` switches
that menu off (`BrowserContextMenu`) and gives it back when the mouse
leaves. It also forgets a mouse press whose release never arrived: the web
engine reports such a mouse as hovering without lifting the pointer, and
the gesture recognizers would take every later drag for a pinch.

### 4.4 Globe

Below zoom 5 the map is a sphere in space, from zoom 6.5 up it is the flat
map, and in between it changes smoothly from one into the other. It is the
same map on another shape: vector and image maps, labels, markers, gestures
(the place you grab stays under the pointer), `screenToLatLng`, tile choice,
caching and Google's 3D Tiles all follow it.

```dart
const GpuMap(
  projection: MapProjection.mercator, // flat at every zoom
  spaceColor: Color(0xFF0B1220),
)
```

For custom layers: scene positions stay those of the flat map, and
`MapViewport.globe` (a `MapGlobe`) says how they are bent.
`viewport.transformAt` and `latLngToScreen` take it into account. A material
that draws on the ground has to bend its vertices itself, like the package's
own do; `setGlobe(material, globe)` sets the parameters.

### 4.5 Vector maps and styles

```dart
GpuMap(
  layers: [VectorTileLayer(style: MapStyles.openFreeMap(theme: MapTheme.dark))],
)

MapStyles.openFreeMap(buildings3d: false, language: 'en')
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
| `MapStyles.cycling()` | Cycle ways in blue, ways open to bicycles dashed, car roads in quiet greys. |

A source is a TileJSON URL or a URL template:

```dart
const VectorTileSource.tileJson(
  'https://tiles.example.com/planet.json',
  headers: {'Authorization': 'Bearer ...'},
)

const VectorTileSource.xyz(
  'https://tiles.example.com/{z}/{x}/{y}.mvt',
  maxZoom: 14,
  attribution: '© OpenStreetMap contributors',
)
```

A `MapStyle` is a list of `FillStyle`, `LineStyle`, `ExtrusionStyle` and
`SymbolStyle` layers over the source layers of a tile schema:

```dart
const MapStyle(
  source: VectorTileSource.tileJson('https://tiles.openfreemap.org/planet'),
  background: Color(0xFFF8F4F0),
  sprite: 'https://tiles.openfreemap.org/sprites/ofm_f384/ofm',
  layers: [
    FillStyle(
      id: 'water',
      sourceLayer: 'water',
      color: ZoomColor(Color(0xFFAAD3DF)),
    ),
    FillStyle(id: 'wetland', sourceLayer: 'landcover', pattern: 'wetland_bg_11'),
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
      iconTextFit: true,              // the icon wraps the text
      placement: SymbolPlacement.line,
      upright: true,                  // along the road, facing the reader
    ),
  ],
)
```

`sprite` names a sprite sheet in the MapLibre format (`sprite.json` and
`sprite.png`, with `@2x` variants) for icons and fill patterns.

**Lines.** A `LineStyle` can move its lines aside (`offset`: logical pixels
to the right of the line, to the left when negative), draw them with an
image of the sprite sheet (`pattern`: as high as the line is wide, its top
on the left, repeated along the line at its own proportions; no dashes),
color them along their length (`gradient`: `(progress, color)` pairs, from
0 at the start of the line to 1 at its end; `pointColors`: the colors given
for the points of a line of the app) and leave a range of them out
(`trim`). Gradients, colors per point and trims need the progress along the
line, which only lines whose whole length is known have: lines of data of
the app (4.17). Lines of a tile server are cut at the edges of their tiles
and keep their `color`; MapLibre likewise allows `line-gradient` only on
GeoJSON sources with `lineMetrics`.

```dart
const LineStyle(
  id: 'bus-lane',
  sourceLayer: 'transportation',
  color: ZoomColor(Color(0xFFD32F2F)),
  width: ZoomDouble(2),
  offset: ZoomDouble.stops([(14, 3), (18, 14)]),   // beside the road
)
const LineStyle(
  id: 'rail',
  sourceLayer: 'transportation',
  color: ZoomColor(Color(0xFF000000)),
  width: ZoomDouble(6),
  pattern: 'railway',                              // the sleepers, repeated
)
```

**MapLibre style JSON.** `MapStyleJson` reads MapLibre / Mapbox GL style
documents: OpenFreeMap's Liberty, Bright and Positron, MapTiler's styles,
styles from the [Maputnik](https://maputnik.github.io) editor.

```dart
final style = await MapStyleJson.load(
  'https://tiles.openfreemap.org/styles/liberty',
  language: 'en',
  onWarning: debugPrint,
);

// Keep the style object; layers compare styles by identity.
GpuMap(layers: [VectorTileLayer(style: style)])
```

`MapStyleJson.parse` converts a document that is already in memory. Read:

* the background and the `fill`, `line`, `fill-extrusion` and `symbol`
  (text) layers of one vector source, with zoom ranges and visibility;
* filters in the old syntax and as expressions (`==`, `!=`, comparisons,
  `in`, `has`, `!`, `all`, `any`, `none`, `match`, `geometry-type`);
* colors, widths, opacities, gaps, offsets, dashes, caps and joins, text
  size, color and halo, icon size, rotation and opacity, font weight and
  style, as constants, zoom functions, or expressions;
* numbers, colors, label texts (`text-field`), icon names (`icon-image`),
  sort keys, building heights and bases computed from feature properties,
  as expressions (4.24): `["*", ["get", "lanes"], 2]`, `["concat", ...]`,
  `interpolate` over a property, functions of the old syntax (identity,
  categorical, interval, exponential, of zoom and property). They are
  worked out for each feature;
* values that cannot differ from feature to feature within one layer here
  (`line-cap`, `line-join`, `line-dasharray`, `line-pattern`,
  `fill-pattern`, fonts, `text-transform`, placement, alignments, anchors)
  and depend on the feature through `match`, `case` or a categorical
  function: the layer is drawn once per case;
* filters in the old syntax as before; filters written as expressions
  (told apart as MapLibre's `isExpressionFilter` does) as the filters of
  the package where those decide exactly as MapLibre does (a property
  compared with a text, number or boolean, `has`, `in` and `match` over
  literal lists, `all`, `any`, `!`), and as a `Filter.expression`
  otherwise: filters that compute (`["==", ["get", "a"], ["get", "b"]]`,
  `to-number`, `typeof`, arithmetic, `slice`, ...), and those where a part
  that fails must leave the feature out (`["!", ["<", ["get", "x"], 5]]`
  where `x` is no number);
* the style's sprite sheet: icons, road shields, one-way arrows, patterns;
* `line-offset` and `line-pattern`; `line-gradient` (an `interpolate` or
  `step` over `line-progress`) and `line-trim-offset` only for layers of a
  GeoJSON source with `lineMetrics` (4.15), and reported to `onWarning`
  elsewhere;
* `icon-rotation-alignment` and `icon-pitch-alignment` of icons on
  points: icons that turn with the map, or lie on it (4.24);
* `text-allow-overlap`, `icon-allow-overlap`, `text-ignore-placement`,
  `icon-ignore-placement`, and the newer `text-overlap` and `icon-overlap`
  (which come first; `cooperative` is read as `never`). A label here is
  its icon and its text in one: it gets `allowOverlap` when each part the
  layer has may overlap, and `ignorePlacement` when each part ignores
  placement. So the place names of OpenFreeMap's styles (dots that may
  overlap, names that may not) show only where there is room.

`MapStyleJson.load` gives the `MapStyle` of one vector source, with its
`fill`, `line`, `circle`, `fill-extrusion` and `symbol` layers.
`MapStyleJson.loadDocument` (4.15) reads the whole document: `raster`,
`hillshade` and `heatmap` layers, further vector sources, terrain and sky.
Not read, and reported to `onWarning`: the operators `collator`,
`within`, `distance` and those of other kinds of layers; a value that uses
them takes its default, a filter that uses them leaves its layer out.
Text is drawn with Flutter's fonts (4.14), not with the style's glyphs.

### 4.6 Image maps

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
| `RasterTileSource.wms('https://.../wms', layers: [...])` | A WMS server, one GetMap image per tile in EPSG:3857. |
| `RasterTileSource.wmts('https://.../wmts', layer: '...')` | A WMTS layer on the Web Mercator tile matrix set. |

Layers draw in list order, bottom first. An overlay goes after the map it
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
use only, and a `User-Agent` that names the app. The package sends
`flutter_gpu_map` unless another is set, which an app should do before it
ships:

```dart
RasterSources.osm.copyWith(headers: {'User-Agent': 'com.example.myapp'})
```

URL templates understand `{z}`, `{x}`, `{y}`, `{-y}` (TMS rows), `{s}`
(`subdomains`) and `{r}` (`@2x` on dense screens). `tileSize` is 256 for
classic tiles and 512 for tiles cut on the vector grid.

`{bbox-epsg-3857}` is the bounding box of the tile in Web Mercator meters,
`minx,miny,maxx,maxy`, as MapLibre has it for WMS servers. It works in
every template, also in the raster sources of a style document.

**WMS.** `RasterTileSource.wms` asks a WMS server for one GetMap image per
map tile, in EPSG:3857, with the bounding box of the tile:

```dart
const RasterTileSource.wms(
  'https://ows.terrestris.de/osm/service',
  layers: ['OSM-WMS'],
  maxZoom: 14, // Free up to a scale of about 1:25 000.
  attribution:
      '© OpenStreetMap contributors, © Natural Earth Data, '
      '© GEBCO Bathymetric Compilation Group 2019, © terrestris',
)
```

| Parameter | Default | |
| --- | --- | --- |
| `layers` | | The layers, drawn in this order. |
| `styles` | `[]` | One style per layer; empty for the default styles. |
| `format` | `image/png` | `image/jpeg` for photos. |
| `transparent` | true | Transparent where there is no data, to lie on another map. |
| `version` | `1.3.0` | `1.1.1` names the projection with `SRS` instead of `CRS`. EPSG:3857 has its axes east, north in both, so the box is the same. |
| `parameters` | `{}` | More query parameters (`TIME`, `DPI`, a vendor parameter). One with the name of a parameter the source sets (in any case) replaces it, which is also the way out for a server that knows Web Mercator only as `EPSG:900913`. |
| `tileSize` | 256 | The side of a tile in logical pixels, and `WIDTH` and `HEIGHT` of the images. |
| `minZoom`, `maxZoom` | 0, 19 | A WMS draws any scale; raise `maxZoom` for sharp images closer in. |

The query of the address is kept (a `map` parameter, a key), except for
the parameters the source sets itself, so the address of a GetCapabilities
or GetMap request can be pasted as it is.

**WMTS.** `RasterTileSource.wmts` takes tiles of a WMTS layer whose tile
matrix set is Web Mercator: `GoogleMapsCompatible` or another name for the
same grid (`EPSG:3857`, `WebMercatorQuad`, `PM`), in which tile matrix `z`
has `2^z` × `2^z` tiles, row 0 in the north. An address with
`{TileMatrix}`, `{TileRow}` or `{TileCol}` is a RESTful template (the
`ResourceURL` of the capabilities, placeholders in any case); `{Style}`,
`{TileMatrixSet}` and `{Layer}` in it are filled in too. Any other address
gets GetTile requests in key-value pairs (KVP).

```dart
// RESTful: EOxCloudless, Sentinel-2 images of 2016 (see 4.20).
const RasterTileSource.wmts(
  'https://tiles.maps.eox.at/wmts/1.0.0/{Layer}/{Style}/{TileMatrixSet}/'
  '{TileMatrix}/{TileRow}/{TileCol}.jpg',
  layer: 's2cloudless_3857',
  tileMatrixSet: 'g',
  maxZoom: 18,
)

// KVP, with tile matrices named after their set.
const RasterTileSource.wmts(
  'https://tiles.example.com/wmts',
  layer: 'roads',
  tileMatrixSet: 'EPSG:3857',
  tileMatrix: 'EPSG:3857:{z}',
  format: 'image/jpeg',
)
```

| Parameter | Default | |
| --- | --- | --- |
| `layer` | | The identifier of the layer. |
| `style` | `default` | The identifier of the style. |
| `tileMatrixSet` | `GoogleMapsCompatible` | The identifier of the tile matrix set. |
| `tileMatrix` | `{z}` | The identifier of the tile matrix of a zoom level, `{z}` for the zoom: `EPSG:3857:{z}` where the server puts the set before it. |
| `format` | `image/png` | The image format of KVP requests; a RESTful template has it in its address. |
| `parameters` | `{}` | More query parameters, a dimension such as `TIME` for example. In a RESTful template a parameter fills the placeholder of its name instead (`{Time}`, the name in any case), encoded for a path. |
| `tileSize` | 256 | 512 for a set of 512 pixel tiles. |
| `minZoom`, `maxZoom` | 0, 19 | The tile matrices the server has. |

A tile outside the area of the layer, which a WMTS server answers with the
exception `TileOutOfRange`, is a tile with nothing in it. The cache keeps
it as a tile that is not there (an empty `404` entry), so it is a tile
with nothing in it offline too.

The package reads no GetCapabilities document: the layer, the set and the
template are copied from it. Other projections than Web Mercator cannot be
shown (see 8).

**Errors of servers.** WMS servers report errors in an XML document, often
with the status 200. A tile request that gets a text instead of a tile
fails with the code of the report, which the map prints once per tile:
`flutter_gpu_map: TileFetchException: the server reports LayerNotDefined
(https://example.com/wms)`. Only the code is shown; the text of a report
may repeat the request with its key. The address in such messages is
always shown without its query.

Text in image tiles is part of the picture: it turns with the map and is
sharp only at whole zoom levels.

### 4.7 Terrain, hillshade and contour lines

```dart
const GpuMap(
  terrain: MapTerrain(),
  maxPitch: 75,
  initialCamera: MapCamera(
    center: LatLng(47.4211, 10.9853), // Zugspitze
    zoom: 12.3,
    pitch: 62,
  ),
  layers: [VectorTileLayer(), HillshadeLayer(), ContourLayer()],
)
```

**Terrain.** `MapTerrain()` uses the Mapzen terrain tiles hosted by AWS (the
whole world, no key). Other elevation data goes in as an `ElevationSource`,
in Terrarium or Mapbox Terrain-RGB encoding:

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

With terrain, vector and image layers, buildings, labels and markers follow
the ground, the camera turns around the ground it looks at,
`screenToLatLng` and the gestures hit the terrain, `MapMarker` and
`MapViewport.transformAt` measure altitude from the ground, and labels
behind a mountain are hidden. A custom layer asks for heights through
`host.terrain?.elevationAt(latLng)`.

**Hillshade.** `HillshadeLayer` shades the relief: slopes that face the
light get lighter, the others darker. `shadowColor`, `highlightColor` (their
alpha is the strength), `lightDirection` and `exaggeration` tune it.

**Contour lines.** `ContourLayer` draws lines of equal height, traced from
the elevation data and sharp at any zoom. `interval` is the height between
two lines in meters; left out, it follows the zoom, from 500 m on a map of a
mountain range to 20 m on a hiking map and 10 m from zoom 15 on. Every
`majorEvery`-th line is drawn in `majorColor` and `majorWidth`. The layer
hides below `minZoom` (9).

The major lines carry their height in meters above sea level, written along
the line the way a printed map has it: the numbers follow the line, keep to
its straighter stretches, interrupt it under them and make room for each
other. `labels: false` turns them off; `labelSize` (11), `labelColor` and
`labelHaloColor` (best close to the color of the map) style them. Without
major lines (`majorEvery: 0`) every line is labeled. From zoom 16 on
(`labelAllFromZoom`) every line is labeled anyway, because a close view
shows few major lines or none; the major ones keep the first claim on the
room. The heights give way to the labels of every other layer, wherever
the contour layer is in the list (5.5): its lines lie over the map below,
but on a printed map the names win over the heights.

The lines are those of the layer's own elevation data, traced at the zoom
of the view. They do not lie exactly where the lines printed in an image
map (OpenTopoMap, say) lie: that map was made from other elevation data,
with other heights between the lines, and smoothed. The default data
(`ElevationSources.terrarium`) ends at zoom 13, about 13 m per pixel in the
Alps, so closer views show the same heights in more detail, not more
measured detail.

Hillshade and contours work with or without terrain. Together they turn the
vector map into a topographic one.

### 4.8 3D Tiles

`Tiles3DLayer` streams an [OGC 3D Tiles](https://www.ogc.org/standards/3dtiles/)
tileset: photogrammetry, city models, BIM, point clouds, anything exported
to `tileset.json`. Put it on top of a vector map, or use it alone.

```dart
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

| Parameter | |
| --- | --- |
| `maximumScreenSpaceError` | Trades detail for speed. |
| `heightOffset` | Lifts or lowers a tileset that does not sit on the map's ground (the flat map is at ellipsoid height 0). |
| `headers`, `httpClient` | API keys; a client of your own. |
| `pointSize` | Size of the points of a point cloud. |
| `attribution` | A credit line for the tileset. |
| `onLoaded` | Reports where the tileset is (`Tileset3DInfo`). |
| `moveCameraOnLoad` | Flies the camera to the tileset. |
| `maxLoadedTiles` | How many tiles are kept in memory. |
| `isGround` | The tileset is the ground of the map (see Google below). |
| `replaceBelow` | Default true: the 3D Tiles layers before this one give way where this one has models. |
| `cutBelow` | With `replaceBelow`: cuts a hole into the layers below instead of lowering them. |
| `footprint`, `footprintInset` | The outline used for replacing, or meters to draw the automatic one in. |
| `origin`, `originHeight`, `heading`, `scale` | Place for a tileset in its own coordinates. |

Keys and session tokens in the tileset's address, and the `headers`, are
passed on to every request to the server of the tileset and never printed
in error messages. Files on another server get neither: name them with the
key that server wants, or add it with an `httpClient`. A tile that is
missing on the server (404, 410) or cannot be read is reported once and not
asked for again until the layer is made anew.

What is read of 3D Tiles 1.0 and 1.1:

| | |
| --- | --- |
| Tile trees | explicit, nested tilesets, and implicit quadtrees and octrees with `.subtree` files |
| Content | `.b3dm`, `.i3dm` (instanced models), `.pnts` (point clouds, also Draco-compressed as Cesium ion writes them), `.cmpt`, `.glb`, `.gltf`; several contents per tile |
| glTF | Draco and meshopt compression, KTX2 / Basis textures, WebP, quantized meshes, unlit materials, `CESIUM_RTC`, models placed in Earth coordinates (kept exact to the millimeter) |
| Gaussian splats | glTF with `KHR_gaussian_splatting`: plain attributes, or compressed with `KHR_gaussian_splatting_compression_spz_2` (SPZ versions 1 to 3), beside or without meshes |
| Bounding volumes | box, region, sphere; viewer request volumes |
| Refinement | `ADD` and `REPLACE`, by screen space error |

**Cesium ion.** An asset of an ion account, or one from the asset depot:

```dart
const Tiles3DLayer.ion(assetId: 96188, accessToken: '...')
```

**Gaussian splats.** A scan made of soft, colored ellipsoids that look like
a photograph from every side. Splats in 3D Tiles are streamed like every
other tileset, by level of detail and only where the user looks, so this is
the way to show a large scan. Cesium ion makes such tilesets. Nothing has to
be set:

```dart
Tiles3DLayer(url: 'https://example.com/scan/tileset.json', onTap: print)
```

To make such a tileset with the REST API of ion, upload a `.ply` file as an
asset of `type` `3DTILES` with the `options` `sourceType: 'POINT_CLOUD'`,
`gaussianSplats: true` and `position: [longitude, latitude, height]`. The file
is in meters with `x` east, `y` north and `z` up; the height is above the
ellipsoid, as `Tiles3DHit.altitude` tells it for a point of Google's model.
Leave `geometryCompression` out: the tiles are SPZ anyway, and with
`geometryCompression: 'SPZ'` the tiling ended in an error (December 2026).

A scan replaces what is under it as a mesh does (see below): Google's ground
is lowered to just under the ground of the scan, also into a pit that was dug
since. Things that stand on the ground of the scan do not hold it up, since
one can look through the sides of splats. Where a scan is thin, the picture on
the lowered ground still shows through.

One small scan in a file of its own is shown with a `ModelLayer` (4.25). A
tap hits a splat where it is mostly opaque.

**Google's Photorealistic 3D Tiles.** Needs a Google Maps Platform key with
the [Map Tiles API](https://developers.google.com/maps/documentation/tile/3d-tiles)
enabled:

```dart
GpuMap(
  maxPitch: 75,
  layers: const [Tiles3DLayer.google(apiKey: '...')],
)
```

It is the ground of the map (`isGround`): the camera stands on the model and
turns around the point of it in the middle of the view, and gestures and
`screenToLatLng` work on its surface. The credit line names Google and the
data providers in view, as Google's terms ask. Sessions that run out after
some hours are renewed. Show it without a vector or raster map underneath:
those layers do not lie on the model.

Cesium ion hands out the same model as asset 2275207, to accounts that have
it among their assets. It then needs a token of ion and no key of
Google. Say that it is the ground, and keep as many tiles as the layer above
does:

```dart
const Tiles3DLayer.ion(
  assetId: 2275207,
  accessToken: '...',
  isGround: true,
  maxLoadedTiles: 400,
  features: false,
)
```

**A later tileset replaces the earlier ones.** Layers are ordered. Where a
3D Tiles layer has models, the 3D Tiles layers before it give way: a survey
of one house replaces that house in the model of the city or of the world
under it.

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
to just under them. An older, taller version of a building disappears, a pit
that the survey dug shows as a pit, and there is no hole to look into where
the two do not meet at the same height. What already lies lower stays as it
is and shows through holes in the survey. The outline and the heights are
read from the upper tileset's coarsest tiles as soon as they are loaded.
Point clouds and instanced models never press anything down. Of Gaussian
splats the dense ones do; stray ones do not count.

`replaceBelow: false` leaves the layers below as they are: for a tree or a
crane that was added. `cutBelow: true` cuts a hole instead of lowering them.
That is for a pit whose survey has gaps (where nothing was surveyed the old
ground stays, and would lie over the pit); through the gaps the background of
the map shows then. With a `footprint` around all of the pit nothing of the old
ground is left in it.

**Captures over time.** `Tiles3DTimelineLayer` has many captures of one place
and shows one of them: a building site every month, a slope before and after a
landslide. Every capture is a `Tiles3DLayer`, so models, point clouds and
Gaussian splats can be mixed.

```dart
GpuMap(
  layers: [
    const Tiles3DLayer.google(apiKey: '...'),
    Tiles3DTimelineLayer(
      captures: captures,        // kept in a field: compared by identity first
      index: selected,           // null shows none
      onShown: (index) => ...,   // when that capture is on the screen
    ),
  ],
)
```

| Parameter | Default | |
| --- | --- | --- |
| `captures` | | The captures, in the order of the timeline. A new list keeps the loaded tiles of captures with the same address. |
| `index` | | Which one to show. |
| `preload` | null | How many captures to load ahead, the nearest in the timeline first, those in the direction it last moved before those behind; null for as many as fit into `maxBytes`, 0 for none. |
| `maxBytes` | `defaultMaxBytes` | About how much memory the captures take on the graphics card: 1.5 GB on desktops, 400 MB on phones and in browsers. The one shown is kept whatever it takes. |
| `sharedGround` | true | The layers below make room once for all captures, down to the lowest, and stay so while the timeline moves. False: for the capture shown, some moments after each change; for captures that do not cover the same ground. |
| `onShown` | | Another capture is on the screen. |

A loaded capture is shown in the next frame. One that is not appears as soon as
there is something of it for all of the view (a quarter of a second is waited
for its finer tiles); until then the last one stays, so the place is never
empty. Captures load only when the one asked for is there. The camera moves as
always: all loaded captures follow the view. Taps, hover and credits are those
of the capture on the screen. With `moveCameraOnLoad` the camera moves once, to
the first capture that is shown; `onLoaded` is called once for every capture. A
region download (4.9) takes all captures along, which can be much.

A layer whose `url` changes would show the same, but it starts from nothing at
every change.

**Models without a place on the globe.** A tileset in its own coordinates
(x east, y north, z up):

```dart
const Tiles3DLayer(
  url: 'https://example.com/model/tileset.json',
  origin: LatLng(40.0425, -75.6125),
  scale: 10,
)
```

### 4.9 Cache and offline use

A `MapCache` keeps everything the map downloads: vector, raster and
elevation tiles, styles, sprites and 3D Tiles.

```dart
final cache = await MapCache.open(); // in the app's support folder

GpuMap(
  cache: cache,
  terrain: const MapTerrain(),
  layers: const [VectorTileLayer()],
)
```

`cache.client` is an `http.Client` for everything else that should be
cached: `MapStyleJson.load(url, httpClient: cache.client)`, a single layer's
`httpClient`, requests of the app.

| | |
| --- | --- |
| `policy` | `cacheFirst` (default: the store first, the network for what is missing or too old), `networkFirst` (the store only when the network fails), `cacheOnly` (offline: never the network). Can change at any time. |
| `maxAge` | How old an entry may be before the network is asked again. An old entry is still used when the network does not answer. Unchanged data is confirmed with an `ETag`. |
| `honorServerExpiry` | Keep to the `Cache-Control` of the servers: `max-age` and `no-store`. |
| `shouldCache` | Leave services out, for example by host. |
| `keyOf` | The name an answer is stored under. By default the address without keys, tokens, sessions and the signatures of presigned addresses (`X-Amz-…`, `X-Goog-…`, CloudFront's), and without a user name and password: tiles are found again after a token was renewed, and no secret is written to disk. |
| `stats` | Counts of hits, downloads, downloaded bytes and failures. |

An old entry is used where the server answers with an error of its own
(5xx), with 429, with an exception report, or with a web page in the place
of a file, as the login page of a hotel's network is. Such a page is never
stored. Answers 401 and 403 are given on as they are.

**Offline regions.** `download` fetches everything the given layers need
for an area and keeps it until the region is removed:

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

cache.policy = MapCachePolicy.cacheOnly; // the map now works offline
await cache.regions();                   // names and sizes
await cache.removeRegion('innsbruck');
```

Tiles are counted in the zoom levels of the camera and fetched in the levels
each source has. For vector layers the sprites come along; `sources` and
`urls` add tile sets and single files. A download stops adding requests at
`limit` (100 000 by default). The picture of an `ImageOverlayLayer.url`
that lies on the region comes along too, and the files of a `ModelLayer`
that come from an address (wherever its models stand, since they can
move; a `.gltf` file with the files it names). An area across the antimeridian
has its west edge east of its east edge (170 to -170) or an east edge past
180 (170 to 190); -180 to 180 is all around the world.

**Stores.** `MapCache.open()` keeps files in the app's support folder (via
`path_provider`). `MapCache(store: FileCacheStore(path))` puts them
elsewhere, `MemoryCacheStore` keeps them in memory. Implement
`MapCacheStore` (read, write, regions) for a database, an archive shipped
with the app, or the browser's storage.

Check the terms of the services that are cached. Many tile servers, the
OpenStreetMap Foundation's among them, do not allow bulk downloads. Google
does not allow keeping its 3D Tiles beyond what their headers say: leave it
out with `shouldCache`, or set `honorServerExpiry`.

**PMTiles archives.** An archive on a server (4.21) is read in parts, with
a `Range` header. The cache keeps each part as an entry of its own: the
range follows the address in its key, after a `#`
(`https://example.com/map.pmtiles#bytes=0-16383`), so no part answers for
another one or for the whole file, and the reader is answered offline as
it was online. A region download opens the archive through the region and
fetches, for every tile of the region in the zoom levels and bounds of the
archive, the leaf directories and the bytes of the tile: the same parts
the map asks for later. An archive in a file, an asset or memory needs no
download. To have all of an archive offline, download the file with the
app and show it with `PMTilesArchive.file`.

### 4.10 Markers and custom layers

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

glTF models have a layer of their own, `ModelLayer` (4.25). For anything
else there are custom layers.

A custom layer is a `MapLayer` that creates a `MapLayerRenderer`. The
renderer owns a flutter_scene `Node` and gets a callback before every frame.
This one puts a node of the app's own on the map (the app adds
`flutter_scene` to its own dependencies for `Node`):

```dart
class NodeLayer extends MapLayer {
  const NodeLayer(this.position, this.model);

  final LatLng position;
  final Node model; // for example a mesh built with flutter_scene

  @override
  MapLayerRenderer createRenderer() => _NodeRenderer(this);
}

class _NodeRenderer extends MapLayerRenderer<NodeLayer> {
  _NodeRenderer(super.layer) {
    node.add(layer.model);
  }

  @override
  void frame(MapFrame frame) {
    // The scene's origin follows the camera, so place the model every frame.
    node.localTransform = frame.viewport.transformAt(layer.position);
  }
}
```

`transformAt` puts a model made for flutter_scene on the map: a mesh, or an
imported glTF file, with `+x` east, `+y` up and `+z` south at heading 0. The
positions a renderer gives its nodes itself are those of the map's scene,
where `+z` is north (5.1); a mesh made in them (corners from
`latLngToScene`) needs no more than a position.

What a renderer can use:

| | |
| --- | --- |
| `host.scene`, `host.controller` | The scene and the camera controller. |
| `host.terrain` | Ground heights, or null without terrain. |
| `host.httpClient` | The client of the map's cache; use it for downloads, do not close it. |
| `host.requestFrame()` | Ask for another frame. The map stops drawing when nothing changes. |
| `isLoading`, `host.report(event)` | Whether the layer still waits for data of the view (the map's `MapRendered` waits for it), and reporting `MapLayerReady` and `MapLoadError` to `controller.events`. |
| `host.layerMetadataChanged()` | Tell the map that `attribution` or `background` changed. |
| `hasHardEdges` | Whether edges of triangles show in what the layer draws (true by default). A layer of pictures, or one whose material fades its edges out, answers false: a flat map on which no layer needs it is drawn without multisampling, which is much faster on a graphics chip in the processor. |
| `order`, `groundRenderOrder`, `overlayRenderOrder` | The layer's place in the list, and the `Node.renderOrder` for content on the ground and for content over everything. |
| `attribution`, `background` | Credit line and background color the layer asks for. |
| `surface` | A `MapGroundSurface`, when the layer is the ground. |
| `cutouts`, `honorsCutouts`, `host.cutoutsAbove`, `host.hasCuttableBelow` | Areas a layer claims, and whether a layer gives way inside the areas of later layers. |

### 4.11 Attribution and controls

OpenStreetMap data must be credited. `GpuMap` shows the attribution of its
layers in the bottom right corner; credits that are wider than the map go on
in a further line (`widgets/map_attribution.dart`). On a map 640 pixels wide
or narrower (`MapAttribution.compactWidth`) the line is a small round "i"
button that opens and closes the credits, as MapLibre does. With
`showAttribution: false` the app has to show it elsewhere;
`attributionBuilder` gets the list of credits and draws them its own way.

**Controls.** The package does not draw controls of its own look. It gives the logic and
the app builds every visual, in Material, Cupertino or anything else
(`widgets/map_controls.dart`):

| Widget | The builder gets |
| --- | --- |
| `MapCompass` | `bearing` (degrees clockwise from north) and `resetNorth` (animates to north, keeps the tilt). `hideWhenNorth` draws nothing while north is up. |
| `MapScaleBar` | A list of `MapScale` (`width` in pixels, `meters`, `label`): a round distance (1, 2 or 5 times a power of ten) no longer than `maxWidth`, at the middle of the view. `units`: `MapScaleUnits.metric` (default), `imperial`, `nautical`, `both` (two bars). |
| `MapZoomButtons` | `MapZoomActions`: `zoomIn`, `zoomOut` (one level, smoothly, around the middle of the view or of the padding; quick presses add up), `canZoomIn`, `canZoomOut` (at the lowest zoom that still fills the view), `zoom`. |

Each rebuilds when the camera changes. Put them in `GpuMap.children`
(returning a `Positioned`) or anywhere below the map: they find the
controller with `GpuMap.controllerOf`.

### 4.12 Location of the user

`UserLocationLayer(location: MapUserLocation(position:, accuracy:,
heading:))` shows where the user is. The app gives the locations, from
`geolocator`, `location` or a recorded track; the package asks for no
permission and has no plugin for it. Null draws nothing.

* A dot (`UserLocationStyle`: color, rim, size), a circle as large as the
  accuracy in meters (left out when it is smaller than the dot) and a cone
  toward the heading. They are a mesh of `puck.fmat` built again each frame
  around the place (`buildPuckMesh` in `geometry/puck_mesh.dart`), each
  corner at the height of the ground there, so they lie on terrain and in
  tilted views; they bend with the globe and are hidden behind hills and
  buildings.
* The dot glides to a new location (and the cone turns) instead of
  jumping; a location more than 2 km away is a jump.
* `dotBuilder` puts a widget of the app's own in place of the dot, centered
  on the gliding location (through `MapLayerRenderer.overlay`).

**Following.** `controller.followMode`: `MapFollowMode.none`, `position`
(the location stays in the middle of the view, or of the padding) or
`heading` (also turned so that the heading points up). A drag of the map
ends it, and so does a camera move from code to another place (`flyTo`,
`animateTo(center:)`, `fitBounds`, `jumpTo`): the app asked for that view.
Pinch zoom keeps it and zooms around the location, also when one finger
lifts before the other; turning the map, by hand or from code, leaves
`heading` for `position`. `MapLocateButton(builder:)` gives the
mode and a press that goes none → position → heading → position.

### 4.13 Sky

Tilted past about 72°, the camera sees the horizon. Above it the map draws
a sky; toward it the map fades into the haze of that sky.

```dart
GpuMap(sky: const MapSky())                                  // the default
GpuMap(sky: const MapSky(sun: MapSun(azimuth: 135, elevation: 10)))
GpuMap(
  sky: const MapSky(
    zenithColor: Color(0xFF1B3A6B),
    horizonColor: Color(0xFFF4D9B0),
  ),
)
GpuMap(sky: null, maxPitch: 60)                              // no sky
```

The default sky goes with the map: a day sky over a light map, a night sky
over a dark one, with a horizon that takes some of the color of the land.
`MapSun` adds a sun at a compass direction and a height above the horizon.
Zoomed out, where the map is a globe, the sky gives way to `spaceColor`.

`MapSky.custom` shows any `SkySource` of flutter_scene instead: an
`EnvironmentSkySource` for an environment image, a `ShaderSkySource` for a
shader of your own, or one of its built-in skies with other settings. The
builder gets the map's `Scene` and runs once; keep the `MapSky` object.
Under such a sky the map draws its ground out to the horizon in
`hazeColor`, which should be the color that sky has at the horizon.

```dart
static SkySource _evening(Scene scene) => GradientSkySource(
  zenithColor: Vector3(0.04, 0.07, 0.22),   // linear RGB
  horizonColor: Vector3(0.95, 0.42, 0.16),
);

GpuMap(sky: const MapSky.custom(_evening, hazeColor: Color(0xFFE7B291)))
```

A custom layer that fades toward the horizon reads the color to fade into
from `MapFrame.haze` (null on a map without a sky).

**Haze.** In a view that shows the horizon the map fades into the sky
between two distances from the camera, and ends at the second one.
`hazeStart` and `hazeEnd` of a `MapSky` set them, as multiples of the
distance from the camera to the middle of the view; the defaults are 5 and
9.

```dart
GpuMap(sky: const MapSky(hazeStart: 10, hazeEnd: 25))   // see further
```

A larger `hazeEnd` shows more of the distance and costs more: more tiles
are loaded and drawn. A layer draws at most 96 tiles at once (192 image
tiles), the nearest first; that limit grows with `hazeEnd`, up to four
times at 36 and beyond. Labels are shown up to `hazeStart`.

### 4.14 Fonts, circles and heatmaps

**Fonts.** Labels are drawn by Flutter's text engine, in the platform's
font unless a style names another: a font family the app declares in its
`pubspec.yaml`, or one of the system.

```dart
MapStyles.openFreeMap(fontFamily: 'Inter')
MapStyle(source: ..., layers: ..., fontFamily: 'Inter', fontFamilyFallback: ['Noto Sans'])
SymbolStyle(id: 'places', ..., fontFamily: 'Merriweather')   // one layer
ContourLayer(labelFontFamily: 'Inter')

// The fonts a style document names: by full name or by family. A font
// that is not in the map is looked for under its own family name
// ("Noto Sans Regular" -> the family "Noto Sans").
MapStyleJson.load(url, fonts: {'Noto Sans': 'Inter', 'Open Sans Bold': 'Inter'})
MapStyleJson.load(url, fonts: const {})   // the style's own families
```

Without `fonts`, labels of a style document use the platform's font. Weight
and slant always come from the style's font names.

**Circles.** `CircleStyle` draws a circle on every point of a source layer
(and on every corner of lines and polygons), with a radius in pixels and an
optional outline. The circles lie on the ground.

```dart
const CircleStyle(
  id: 'stops',
  sourceLayer: 'poi',
  filter: Filter.eq('class', 'bus'),
  radius: ZoomDouble.stops([(12, 2), (16, 6)]),
  color: ZoomColor(Color(0xFFD7301F)),
  strokeWidth: ZoomDouble(1.5),
  strokeColor: ZoomColor(Color(0xFFFFFFFF)),
)
```

**Heatmap.** `HeatmapLayer` is a map layer of its own: it shows how dense
the points of a vector tile layer lie.

```dart
const HeatmapLayer(
  source: VectorTileSource.tileJson('https://tiles.example.com/quakes.json'),
  sourceLayer: 'earthquakes',
  radius: ZoomDouble.stops([(0, 4), (9, 30)]),   // pixels
  intensity: ZoomDouble(1),
  weightProperty: 'mag',                         // heavier points count more
  weightStops: [(0, 0), (6, 1)],
  colors: HeatmapLayer.defaultColors,            // heat 0..1 to color
  heatOpacity: ZoomDouble(0.8),
  maxZoom: 9,
)
```

Every point spreads its weight as a bell that has faded out `radius` pixels
away; where the bells add up to 1 the last color shows. Raise `intensity`
where points are few.

### 4.15 Style documents as a whole

`MapStyleJson.loadDocument` (and `parseDocument`) turn a MapLibre style into
map layers, in the order the style draws them:

| In the style | Becomes |
| --- | --- |
| The layers of a vector source, as long as no layer of another kind comes in between | One `VectorTileLayer` with a `MapStyle` |
| The layers of a `geojson` source, likewise | One `DataLayer`; GeoJSON at an address is downloaded by `loadDocument` only |
| A `raster` layer | A `RasterTileLayer` (source, tile size, `raster-opacity`) |
| A `hillshade` layer | A `HillshadeLayer` (colors, strength, light direction) |
| A `heatmap` layer | A `HeatmapLayer` |
| A `raster` layer on an `image` source | An `ImageOverlayLayer.url` (the source's `url` and four `coordinates`, `raster-opacity`, attribution) |
| `terrain` | `MapStyleDocument.terrain` |
| `sky` (`sky-color`, `horizon-color`) | `MapStyleDocument.sky` |
| `center`, `zoom`, `bearing`, `pitch` | `MapStyleDocument.camera` |
| The `background` layer | `MapStyleDocument.background` |

```dart
final document = await MapStyleJson.loadDocument(url, onWarning: debugPrint);

GpuMap(
  layers: document.layers,          // keep the document: layers compare by identity
  terrain: document.terrain,
  sky: document.sky ?? const MapSky(),
  backgroundColor: document.background,
  initialCamera: document.camera,
)
```

### 4.16 Names on a 3D model, and what a tap hits

**Names.** `VectorTileLayer(labelsOnly: true)` draws only the labels and
icons of its style: for names over image tiles or over a 3D model. Over a
3D Tiles layer that is the ground of the map (`isGround`, as Google's
tiles are) the labels stand on the surface of the model, and labels behind
a building or a hill are hidden.

```dart
GpuMap(
  layers: const [
    Tiles3DLayer.google(apiKey: '...'),
    VectorTileLayer(labelsOnly: true),
  ],
)
```

**Hits.** A tap on a model of a `Tiles3DLayer` is reported to its `onTap`,
and `MapController.hitTest(point)` answers the same question for any point
of the screen:

```dart
Tiles3DLayer(
  url: 'https://example.com/building/tileset.json',
  onTap: (Tiles3DHit hit) {
    hit.position;      // LatLng of the point on the model
    hit.altitude;      // meters above the ellipsoid
    hit.distance;      // meters from the camera
    hit.featureId;     // the element that was hit, or null
    hit.featureClass;  // its class in the tileset's schema
    hit.properties;    // {'name': 'Door 12', 'IfcClass': 'IfcDoor', ...}
    hit.content;       // the tile file, without keys
  },
)

final hit = controller.hitTest(const Offset(200, 300));
if (hit is Tiles3DHit) { ... }
```

The nearest model under the point wins, whichever layer it is in.
`GpuMap.onTap` is still called for every tap, with the place on the model
when one was hit.

Features (the elements of a BIM model, the buildings of a city model) and
their properties are read when `Tiles3DLayer.features` is on, which it is
by default for a layer with `onTap`. They come from the batch table of a
`.b3dm` (`_BATCHID`), or from `EXT_mesh_features` and
`EXT_structural_metadata` of a glTF, also when the model is
Draco-compressed. Property values are numbers, strings, booleans, or lists
of them. Set `features: false` for a model that has none (Google's), to
save the work.

**BIM / IFC.** An IFC file is not a tileset. Convert it to 3D Tiles (Cesium
ion does, and keeps the properties of the elements); the result is shown
and hit like any other tileset.

Custom layers take part by overriding `MapLayerRenderer.hitTest`, which
returns a `MapHit` (layer, position, altitude, distance).

### 4.17 Data of your own: GeoJSON, lines, areas

`MapData` holds features of the app: points, lines and polygons with
properties. The map cuts them into vector tiles in memory and draws them
with the pipeline of the vector map, so lines keep their width in pixels,
everything lies on the terrain, bends with the globe and can carry labels.

```dart
final data = MapData.geoJson(text);              // text or decoded JSON
final same = MapData([
  MapFeature.point(position, properties: {'name': 'Gate'}),
  MapFeature.line(route, id: 'route-7'),
  MapFeature.polygon(outline, holes: [courtyard], properties: {'kind': 'park'}),
]);

GpuMap(
  layers: [
    const VectorTileLayer(),
    DataLayer(
      data: data,                                 // keep it: the same data is cut once
      styles: const [
        FillStyle(id: 'parks', filter: Filter.eq('kind', 'park'), color: ZoomColor(Color(0x552E7D32))),
        LineStyle(id: 'lines', filter: Filter.geometry(GeometryType.lineString), color: ZoomColor(Color(0xFF1565C0)), width: ZoomDouble(4)),
        CircleStyle(id: 'points', filter: Filter.geometry(GeometryType.point)),
        SymbolStyle(id: 'names', textProperties: ['name']),
      ],
      onTap: (hit) => print(hit.feature?.id),
    ),
  ],
)
```

The style layers are those of a vector map (4.5) and need no
`sourceLayer`. Style layers, zoom values and filters compare by value, so
a `DataLayer` that is built again with equal styles keeps its tiles;
`data` is compared by identity. Zoomed out, lines and areas are drawn with
fewer points: none lies more than `tolerance` (0.25) logical pixels from
where it is, and at `maxZoom` every point is kept. `tolerance: 0` keeps
them all at every zoom, which a `CircleStyle` on the points of a line
needs. `data.bounds` is the area of the features
(for `controller.fitBounds`), `data.source` is the data as a
`VectorTileSource` (for a `HeatmapLayer` of own points, or a `MapStyle`).
`images` takes a `SpriteSheet` made in the app (`SpriteSheet.fromImages`,
`SpriteSheet.paint`) for icons and patterns.

For a few shapes, each with its own look, there is a short form:

```dart
PolylineLayer(
  polylines: [
    MapPolyline(points: route, color: Colors.blue, width: 5, borderWidth: 1.5),
    MapPolyline(points: detour, color: Colors.grey, dash: [2, 1.5]),
  ],
  onTap: (hit) => print(layer.polylineOf(hit)),
)
PolygonLayer(
  polygons: [
    MapPolygon(points: zone, holes: [lake], color: Color(0x5543A047), borderWidth: 2),
  ],
)
```

These compare their shapes by value (points included), so building them
inline is fine; a changed list is cut into tiles again, and what was on
screen stays until the new tiles are there.

**Lines of your own.** The lines of a `MapData` are known as a whole, so
they can be colored along their length and trimmed:

```dart
MapData([
  MapFeature.line(track, pointColors: speedColors),    // a color per point
  MapFeature.line([berlin, newYork], geodesic: true),  // a great circle
])

PolylineLayer(
  polylines: [
    MapPolyline(points: route, gradient: [(0, Colors.green), (1, Colors.red)]),
    MapPolyline(points: track, pointColors: speedColors),
    MapPolyline(points: lane, offset: 4),               // 4 pixels to the right
    MapPolyline(points: [tokyo, sanFrancisco], geodesic: true),
    MapPolyline(points: route, trim: (0, travelled)),   // the travelled part hidden
  ],
)
```

The progress along a line is its share of the line's length on the ground
(great-circle distances between its points), from 0 at the first point to
1 at the last; every line of a `MapFeature.lines` has its own. A `LineStyle`
with `gradient` colors by it, one with `pointColors: true` takes the colors
of the points (one per point, mixed in between; others are drawn in
`gradient` or `color`). `trim: (start, end)` leaves that range of progress
out: `(0, travelled)` for a navigation app, which can change it every
frame. A `PolylineLayer` built again with lines that differ only in their
trims keeps its data and its tiles, and a `DataLayer` or `VectorTileLayer`
whose style differs only in its trims keeps its tiles: the ranges are
parameters of the material. A map layer has eight trims; every trimmed
`MapPolyline` has a look of its own, and one with a border takes two.

`geodesic: true` follows the great circle from each point to the next. Such
a line crosses the antimeridian the short way: its longitudes run on past
±180. Every shape of a `MapData` whose longitudes run past ±180 is drawn on
both sides of the antimeridian, so a straight line across it is given as
`[170, 190]` rather than `[170, -170]`, which goes the long way around.

**Files.** `MapData` reads the files of GIS tools and GPS devices, in Dart
on every platform (the web too) and without a native library:

```dart
MapData.kml(text)                             // or the bytes of a .kml file
MapData.kmz(bytes)                            // a zip archive with KML
MapData.gpx(text)                             // or the bytes of a .gpx file
MapData.topoJson(text, object: 'districts')   // text or decoded; one object, or all
MapData.flatGeobuf(bytes)
MapData.shapefile(shp: shp, dbf: dbf, prj: prjText, cpg: cpgText)
```

`MapFeature.fromKml`, `fromKmz`, `fromGpx`, `fromTopoJson`,
`fromFlatGeobuf` and `fromShapefile` give the features alone, for example
to put several files into one `MapData`. A reader is in an app only when
the app calls it. Input that is not the format throws a `FormatException`
with what is wrong; broken features in a file that is otherwise sound are
left out. A large file can be read in an isolate:
`MapData(await compute(MapFeature.fromGpx, text))`.

| Format | Features | Properties |
| --- | --- | --- |
| KML | Placemarks in documents and folders at any depth: points, lines, linear rings (as lines), polygons with holes, multi-geometries, `gx:Track` and `gx:MultiTrack`. A placemark of several kinds of geometry becomes a feature of each kind. Its `id` is the feature's id. | `name`, `description`; the `ExtendedData` (`Data` as text, `SchemaData` typed by its schema); the style, shared (`styleUrl`, style maps) or the placemark's own: `stroke`, `stroke-opacity`, `stroke-width`, `fill`, `fill-opacity`, `icon`, `icon-color`, `icon-scale`. Colors are `#rrggbb`, opacities 0 to 1. |
| KMZ | The KML of the archive: `doc.kml`, else the first `.kml` file. | As KML. |
| GPX 1.0, 1.1 | Waypoints as points, routes as lines, a track as one feature with a line per segment. | `kind` (`waypoint`, `route` or `track`), `name`, `cmt`, `desc`, `src`, `sym`, `type`, `link`, `number`; of a waypoint `ele` (meters) and `time` (`DateTime`). |
| TopoJSON | Every geometry of every object, or of the object named `object`; quantized and delta-encoded arcs. The members of a `GeometryCollection` are features of their own. | The geometry's `properties` (members without any take the collection's); its `id` is the feature's id. |
| FlatGeobuf | Every feature: points, lines, polygons, their multi kinds and collections. | The columns: whole numbers as `int`, other numbers as `double`, `Json` decoded, `DateTime` as `DateTime`, `Binary` as bytes. |
| Shapefile | Every record: points, multipoints, polylines, polygons, and their Z and M kinds. Clockwise rings are outlines, the others holes of the outline they lie in. | The fields of the record's row in the `.dbf`: `C` as text, `N` and `F` as numbers, `L` as booleans, `D` as `DateTime`s. Texts in the code page of the `.cpg` (UTF-8, ISO-8859-1, Windows-1252), else ISO-8859-1. Empty values, and rows marked as deleted, are left out. |

Lines whose points have heights or times (GPX routes and tracks, KML lines
with altitudes, `gx:Track`) have the properties `elevations` (meters) and
`times` (`DateTime`s): a list for each line, in the order of
`feature.paths`, with a value or null for each point. Lists and dates stay
with the feature for the app (`hit.feature`) and are not written into
tiles, so style layers filter by texts, numbers and booleans only. The
style of a KML file is used through filters, a style layer per color:

```dart
LineStyle(
  id: 'red',
  filter: Filter.eq('stroke', '#ff0000'),
  color: ZoomColor(Color(0xFFFF0000)),
)
```

FlatGeobuf files and shapefiles are read in longitude and latitude only:
WGS 84, or a geographic system that agrees with it to a meter or two
(ETRS89, NAD83 and the like), which is taken as WGS 84. A projected or
geocentric system (a `.prj` with `PROJCS`, a FlatGeobuf file in
`EPSG:3857`) is refused with a `FormatException` that names it and says
how to convert the data (`ogr2ogr -t_srs EPSG:4326`). Without a declared
system, a file whose bounds go beyond ±180° or ±90° is refused as
projected.

### 4.18 Markers and clusters

`MapMarker` (4.10) is a widget: right for a few markers with gestures or
animations of their own. `MarkerLayer` draws markers on the GPU, as many
as there are:

```dart
MarkerLayer(
  markers: [
    for (final shop in shops)
      MapPin(
        position: shop.position,
        icon: const MarkerIcon.pin(color: Color(0xFFD32F2F)),   // or .dot, .image
        label: shop.name,
        data: shop,
      ),
  ],
  cluster: const MapClustering(radius: 50, maxZoom: 14, minPoints: 2),
  onMarkerTap: (marker) => open(marker.data as Shop),
  onClusterTap: (cluster) => print(cluster.pointCount),      // default: zoom in
)
```

Every marker shows, also where markers cover each other; markers further
south are drawn in front. With `cluster`, markers within `radius` pixels of
each other are shown as one bubble with their count, up to `maxZoom`; a
tap on a bubble zooms in to where it falls apart, unless `onClusterTap`
takes it.

**Turned, lying, ordered, translucent.** A `MapPin` has more than a place:

```dart
MapPin(
  position: bus.position,
  icon: MarkerIcon.image(arrow, size: 24),
  rotation: bus.heading,   // degrees clockwise from north; null: upright
  flat: true,              // lies on the ground
  zIndex: 2,               // higher in front
  opacity: 0.8,            // the icon and the label
  id: bus.id,              // the same marker when the list is built again
)
```

| | |
| --- | --- |
| `rotation` | The direction the icon points, clockwise from north. The icon turns with the map: on the screen it is turned by `rotation - bearing` (at a tilt, as the direction on the map is seen). A pin turns about its tip. Null (the default) keeps it upright on the screen. |
| `flat` | The icon lies on the ground, sized like the map at the middle of the view and seen in perspective as the map tilts, turned by `rotation` or pointing north. The label still faces the screen, under the anchor. |
| `zIndex` | Draw order: higher values in front; of one value, those further south in front. With `cluster`, among markers of one kind only (upright, turned or lying; pin or dot): each kind is a symbol layer of its own (see 8). |
| `opacity` | 0 to 1, for the icon and its label. A marker of opacity 0 is left out: not drawn, not hit, keeps no label away, and with `cluster` not counted in clusters. |
| `id` | Tells markers apart when the list is built again (see below). Without one, markers are matched by their place in the list. |

A tap, the cursor and `renderedFeatures` find a turned or lying marker by
its shape on the screen, not by the box around it, and so does the
placement of the labels under it (by that box).

**Moving markers.** Without `cluster`, the layer draws its markers as one
set that is updated in place (5.15): no tiles, no `MapData`. Build it
again with markers that moved (vehicles, once a second) and only what
changed is sent to the GPU: positions and turns, opacities, the draw
order; the picture of the icons and texts is made again only for an icon
or a text it does not hold. A marker that moved glides to its new place in
`MarkerLayer.glideDuration` (300 ms, ease out) and turns the short way
(350° to 10° by north). It jumps instead with `glideDuration:
Duration.zero`, when the platform asks for less motion
(`MapController.reduceMotion`), when the move is longer than the view is
wide, and when the user just dropped it after a drag. New markers fade in;
markers that are gone are gone at once. A list changed in place (as in the
example of `onMarkerDragEnd`) is seen as well as a new one: the layer
compares it with a copy of the list it last drew. A gliding marker is
placed again with the labels as it goes (5.5), so that it shows once it
is in view and keeps the labels away where it is.

```dart
Timer.periodic(const Duration(seconds: 1), (_) => setState(() {
  pins = [
    for (final bus in buses)
      MapPin(id: bus.id, position: bus.position, rotation: bus.heading),
  ];
}));
```

With `cluster` the layer is drawn from tiles of its `MapData` as before,
and `rotation`, `flat`, `zIndex` and `opacity` go into the style layers it
makes (`iconRotate`, `iconRotationAlignment`, `iconPitchAlignment`,
`iconOpacity`, the sort of the labels); markers do not glide there.

**Widgets as icons.** `MarkerIcon.fromWidget` draws a widget of the app
once, off screen, and gives a `MarkerIcon.image` of that picture, for as
many markers as there are:

```dart
final badge = await MarkerIcon.fromWidget(
  SeatsBadge(seats: 12),                        // any widget of the app
  context: context,                             // theme, text direction, screen
  anchor: SymbolAnchor.bottom,                  // the point on the place
);
MarkerLayer(markers: [for (final cafe in cafes) MapPin(position: cafe, icon: badge)]);
badge.dispose();                                // when no layer shows it any more
```

| Parameter | Default | |
| --- | --- | --- |
| `context` | | Where the widget would stand: its themes (`InheritedTheme.captureAll`: `Theme`, `IconTheme`, `DefaultTextStyle`, ...), text direction, media query, localizations and asset bundle are given to it. |
| `size` | the widget's own | The size in logical pixels. Without it the widget gets loose constraints up to `maxSize`; a widget that fills what it gets fills `maxSize`. |
| `pixelRatio` | the screen's | Pixels per logical pixel: at the screen's ratio the icon is as sharp as the rest of the map. |
| `anchor` | `SymbolAnchor.center` | The point of the picture on the place. |
| `maxSize` | 256 × 256 | The largest picture. |
| `imageTimeout` | 3 s | How long images in the widget are waited for. |

The icon compares by its picture: make it once and keep it, not in every
build. Images in the widget (`Image.asset`, `Image.network`), and
localizations whose delegates load asynchronously, are waited for, frame
after frame, until none is missing or `imageTimeout` has passed;
`precacheImage` before makes sure of images. Fonts are not waited for:
fonts the app loads at run time must be there first. A widget that fails
to build, lay out or paint throws a `FlutterError` with its error, one
without room or whose localizations did not load in time a `StateError`.
The picture is still: a widget that changes needs a new icon.

The widget is drawn in a tree of its own, outside the app's `Material`.
Under a `MaterialApp`, a `Text` there gets Flutter's fallback style (48
pixels, red, with a yellow double underline), whatever context is given:
the context of a page's `State` is above the `Scaffold` it builds, and a
`Material` is never captured. Material widgets look for their `Material`
too. Put such widgets in `Material(type: MaterialType.transparency)`,
which gives them the text style of the theme, or give the text a style of
its own:

```dart
final badge = await MarkerIcon.fromWidget(
  const Material(
    type: MaterialType.transparency,
    child: Badge(label: Text('12'), child: Icon(Icons.local_cafe, size: 32)),
  ),
  context: context,
);
```

Widgets that find their parts through a `GlobalKey` cannot be drawn: a
`GlobalKey` is looked up in the app's `BuildOwner`, not in the picture's
own. That is Material's `Ink`, and so `Chip`, `ActionChip`, `FilterChip`
and `ListTile`; widgets that need an `Overlay` (`Tooltip`) cannot either.
`Badge`, `Card`, `CircleAvatar`, `Icon`, `IconButton`, buttons and plain
`DecoratedBox`es can.

Markers and bubbles keep the labels of the layers under them away, as
MapLibre's symbols with `icon-allow-overlap` do: a street name of the base
map does not show under a pin (5.5). `MarkerLayer(ignorePlacement: true)`
leaves those labels alone; they then show under the markers.

Clusters are a feature of `MapData` (`MapData(features, cluster: ...)`),
so a `DataLayer` can have them with a style of its own: a cluster is a
point with the properties `cluster` (true), `point_count`,
`point_count_abbreviated` and `cluster_id`. `data.clusterExpansionZoom(id)`
and `data.clusterFeaturesOf(id)` tell more about one. A `SymbolStyle`
shows all its labels with `allowOverlap`, keeps no other label away with
`ignorePlacement`, and stands an icon on its lower edge with
`iconAnchor: SymbolAnchor.bottom`.

**Dragging.** `MapMarker(draggable: true)` follows the finger (its whole
box takes the drag) and reports `onDragStart`, `onDrag` and `onDragEnd`;
when the finger lifts it goes back to its `position` unless the app sets
the new one. A `MapPin(draggable: true)` of a `MarkerLayer` with
`onMarkerDragStart` / `onMarkerDrag` / `onMarkerDragEnd`: the finger holds
the pin where it took it, a picture of the pin follows the finger, and the
pin itself stays until the app gives the layer the pin at its new place.
The map does not pan during either drag. How: `MapGestures` asks the map
(`dragAt`) when a one-finger drag starts; the map hit-tests the layers
with `handlesDrags`, and the layer that was hit returns a `MapLayerDrag`
(`dragFor`) whose `update` and `end` get the finger's point and whose
`preview` is drawn over the map meanwhile. Custom layers can do the same.

**Popups.** `MapPopup(position:, child:)` stands above a place
(`alignment` bottom center, moved by `offset`) and keeps `margin` from the
edges of the map, leaving its place if it has to; while the place is out
of view it is hidden (`Offstage`), and its content keeps its state. Its
look, pointer tail included, is the app's.

**Totals.** `MapClustering.totals` gives every cluster totals of a
property of its points, as further properties under the names given:

```dart
MarkerLayer(
  markers: [
    for (final shop in shops)
      MapPin(position: shop.position, properties: {'seats': shop.seats}),
  ],
  cluster: const MapClustering(
    totals: {
      'seats': ClusterTotal.sum('seats'),     // also .min, .max, .count, .mean
      'worst': ClusterTotal.max('severity'),
    },
  ),
  onClusterTap: (cluster) => print(cluster.properties['seats']),
)

// Own data: label the bubbles with the total, pick their look by it.
SymbolStyle(id: 'busy', filter: Filter.gte('seats', 500), textProperties: ['seats'])
```

Only numbers count: a point without the property, or with a text, a flag,
NaN or infinity in it, is left out of the totals of that property, and a
cluster where no point has a number for it gets no such property (test it
with `Filter.has`). `count` is how many points have a number there, the
points a `sum` or `mean` of that property is made of. A `sum` of whole
numbers is whole, `min` and `max` are the values as given, `mean` is a
fraction: the mean of all the points of the cluster, also when it was made
of smaller clusters. Points shown alone keep their own properties and get
no totals. A total cannot take the name of a property every cluster has
(`cluster`, `point_count`, ...); those win. `MapPin.properties` are the
properties of a marker's feature, without the names its layer uses
(`icon`, `anchor`, `label`, `sort`, `rotation`, `turn`, `opacity`);
`MapClustering` and `MapPin` compare them by value.

### 4.19 What a tap hits on the map

Vector layers report what was tapped, like 3D Tiles layers do (4.16):

```dart
VectorTileLayer(
  onTap: (MapFeatureHit hit) {
    hit.styleLayer.id;       // 'poi', 'building-3d', 'highway-primary', ...
    hit.styleLayer.sourceLayer;
    hit.geometryType;        // point, lineString, polygon
    hit.properties;          // {'name': 'Reichstag', 'class': 'town_hall', ...}
    hit.position;            // LatLng; on a building: where it was hit
    hit.altitude;            // meters; on a building: how high
    hit.feature;             // for own data: the MapFeature as it was given
    hit.isCluster; hit.pointCount; hit.clusterId;
  },
)

final hit = controller.hitTest(point);   // MapFeatureHit, Tiles3DHit or null
```

What is found, in this order: the label, icon or marker that shows at the
point; the building that the line of sight meets first (so a tap on a wall
is that building, not the street behind it); the topmost fill, line or
circle on the ground there, lines and circles with the reach of a finger.
Between layers, what is drawn over everything (labels, markers) comes
first, then what is nearest to the camera, then the later layer.
`GpuMap.onTap` is called as before, with the place on a building when one
was hit.

**Hover.** `onHover` (on `VectorTileLayer` and the layers made from it,
and on `Tiles3DLayer`) is called while the mouse moves over what the layer
draws, with the same kind of hit as a tap, and once with null when it
leaves. Each layer hears of its own features, whatever lies above them:
a route of the app under a label of the base map still reports the
route. The map hit-tests the layers that want hover at most once per frame
and again when the camera moves under a resting mouse. `cursor` is the
mouse cursor over the layer; a layer with `onTap` shows
`SystemMouseCursors.click` by default.

**Everything in an area.** `controller.renderedFeatures({Rect? area})`
lists what the layers draw there (the whole view without an area): the
features of vector layers that lie on the ground under the area (an area
that overlaps, a line that crosses it, a point in it, a building by its
footprint) and the labels and markers that show in it. A feature with an
id (and every feature of the app's data) comes once per style layer that
draws it, also when it is cut into several tiles; one without an id once
per tile it lies in, as MapLibre lists them. 3D Tiles models are not
listed. `position` is a place of the
feature in the area.

**Feature state.** Values that the app gives one feature, and that the
style draws differently: a highlight under the mouse, a selection, a
status. A style layer reads them with `Filter.state(key, [value])` (true
by default); the controller keeps them:

```dart
const FillStyle(id: 'parks-hover', sourceLayer: 'park',
    filter: Filter.state('hover'), color: ZoomColor(Color(0xFF66BB6A)))

controller.setFeatureState(layer, id, {'hover': true});   // merged
controller.setFeatureState(layer, id, {'hover': null});   // key removed
controller.featureState(layer, id);                       // {'selected': true}
controller.removeFeatureState(layer, id: id);             // all of it
controller.removeFeatureState(layer);                     // of every feature
```

A feature is named by its id in the tiles; `MapFeatureHit.stateId` is
that id, or for data of the app its place in the `MapData`. A state
belongs to the tile source of the layer, so layers of one source share
it; `sourceLayer:` keeps it to the features of one layer of the tiles.
Values are numbers, texts and booleans. Style documents read
`["feature-state", key]` in filters (as `Filter.state`, also inside
`boolean` and compared with `==` or `!=`) and in any value as an
expression (4.24): `["case", ["boolean", ["feature-state", "hover"],
false], "#f00", "#0a0"]` is one style layer whose color reads the state.
In Dart, `Expression.featureState('hover')` does the same.

A change builds again only the tiles that hold the feature, from the bytes
the layer keeps; until a tile is ready its old mesh stays on screen, its
buildings keep standing, and its labels are kept when no symbol layer
reads a state. Taps, hover and `renderedFeatures` see the states as the
tiles draw them: a layer shown only for `selected` reports what it
shows.

A custom layer takes part through `MapLayer.handlesTaps` /
`MapLayer.handleTap` and `MapLayerRenderer.hitTest`, in hover through
`MapLayer.handlesHover`, `handleHover` and `hoverCursor`, and in
`renderedFeatures` through `MapLayerRenderer.featuresIn`.

### 4.20 Satellite images and traffic

There are no ready-made sources for satellite images and traffic: their
providers need keys or have terms an app has to agree to. They are added as
a `RasterTileLayer` with one of the sources of 4.6. The credit line of the
map is plain text; a link or a logo that a provider asks for is the app's
to show. Keys in the `key`, `apiKey` or `token` query parameter, and the
signatures of presigned addresses, are not written to the cache (`MapCache.defaultKey`), and no error message shows a
query. A key can also go in `headers`.

**EOxCloudless (Sentinel-2) by EOX**, without a key, as WMTS:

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

* `s2cloudless_3857` is the mosaic of 2016, under CC BY 4.0. EOX's FAQ:
  "Commercial apps may access the free 2016 endpoint under CC BY 4.0,
  provided traffic is reasonable."
* The mosaics of 2018 to 2025 (`s2cloudless-2018_3857` to
  `s2cloudless-2025_3857`) are under CC BY-NC-SA 4.0: "Using the public
  WMS/WMTS endpoints for commercial production apps is strictly
  prohibited." Their credit line names the year: `(Contains modified
  Copernicus Sentinel data 2025)`.
* A fair use policy applies, without published limits. The tiles are JPEG,
  256 pixels, in the sets `g` and `GoogleMapsCompatible`; the server
  answers up to zoom 18.
* Sources: <https://cloudless.eox.at/license-non-commercial>,
  <https://cloudless.eox.at/documentation/faq>, the capabilities at
  <https://tiles.maps.eox.at/wmts/1.0.0/WMTSCapabilities.xml>.

**Esri World Imagery**, an XYZ service whose rows come before the columns:

```dart
const RasterTileSource.xyz(
  'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
  maxZoom: 19,
  attribution:
      'Powered by Esri | Source: Esri, Vantor, Earthstar Geographics, '
      'and the GIS User Community',
)
```

* It answers without a token (levels 0 to 23, 256 pixel JPEG), but it is
  licensed under the Esri Master License Agreement. The summary of the
  terms: "Use with Esri software and comply with its terms of use. If you do
  not have Esri software, you must purchase an ArcGIS Online subscription."
  Esri's keyed static basemap tiles service is for ArcGIS Location
  Platform: "You need ArcGIS Location Platform to use this service."
  (<https://developers.arcgis.com/documentation/mapping-and-location-services/mapping/basemaps/introduction-static-basemap-tiles-service/>)
* The credit: "Powered by Esri" with "Esri" linked to
  <https://www.esri.com>, and the data attribution of the service (its
  `copyrightText`, as above).
* Not for offline use: "This layer is not intended to be used to export
  tiles for offline", and the terms forbid harvesting tiles. Leave it out
  of region downloads.
* Sources: <https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer>,
  <https://www.arcgis.com/home/item.html?id=10df2279f9684e4a9f6a7f08febac2a9>,
  <https://www.esri.com/content/dam/arcgisonline/docs/tou_summary.pdf>,
  <https://developers.arcgis.com/documentation/esri-and-data-attribution/>.

**MapTiler Satellite**, with a key, through MapTiler's TileJSON (which
MapTiler recommends over the tile address):

```dart
const RasterTileSource.tileJson(
  'https://api.maptiler.com/tiles/satellite-v2/tiles.json?key=YOUR_KEY',
)
```

* Without `attribution` the credit line of the TileJSON document is shown.
* MapTiler's terms ask for "© MapTiler" linked to
  <https://www.maptiler.com/copyright/>, and on a free account for the
  MapTiler logo as well.
* Sources: <https://docs.maptiler.com/schema-raster/satellite/>,
  <https://docs.maptiler.com/cloud/api/tiles/>,
  <https://www.maptiler.com/terms/>.

**Traffic from TomTom**, with a key. TomTom recommends its Orbis APIs for
new work, and the key in a header rather than in the address:

```dart
RasterTileLayer(
  source: RasterTileSource.xyz(
    'https://api.tomtom.com/maps/orbis/traffic/flow/raster/tile/{z}/{x}/{y}'
    '?apiVersion=2&style=light&tileSize=256',
    maxZoom: 22,
    headers: {'TomTom-Api-Key': tomTomKey},
    attribution: '©TomTom',
  ),
)
```

* `style` is `light` or `dark`. The older Traffic API v1 has
  `https://api.tomtom.com/traffic/map/4/tile/flow/{style}/{z}/{x}/{y}.png?key=...`
  with the styles `absolute`, `relative`, `relative0`, `relative0-dark`,
  `relative-delay` and `reduced-sensitivity`.
* The terms ask for the copyright text of TomTom's Copyright API
  (`©TomTom`). Results may only be cached as their cache headers say, and
  flow tiles say `no-store`: leave TomTom out of the cache
  (`shouldCache: (uri) => uri.host != 'api.tomtom.com'`) or set
  `honorServerExpiry`.
* Sources: <https://docs.tomtom.com/traffic-api/documentation/tomtom-orbis-maps/v2/traffic-flow/raster-flow-tiles>,
  <https://docs.tomtom.com/traffic-api/documentation/tomtom-maps/v1/traffic-flow/raster-flow-tiles>,
  <https://docs.tomtom.com/legal/terms-and-conditions>.

**Traffic from HERE**, with a key, from the Traffic Raster Tile API v3:

```dart
RasterTileLayer(
  source: RasterTileSource.xyz(
    'https://traffic.maps.hereapi.com/v3/flow/mc/{z}/{x}/{y}/png?apiKey=$hereKey',
    tileSize: 512,
    maxZoom: 20,
    attribution: '© 2026 HERE',
  ),
)
```

* The images are 512 pixels unless `size=256` is asked for (then
  `tileSize: 256`). `style` is `explore.day` (the default), `explore.night`
  or `explore.satellite.day`.
* HERE asks for `© <year> HERE, <label>`, the label depending on the zoom
  and the area: see the copyright page. HERE's platform terms allow its
  content to be layered with that of others: "correct attribution of the
  HERE Content and non-HERE content must be provided".
* Sources: <https://docs.here.com/traffic-api/reference/here-traffic-raster-tile-api-v3-gettile>,
  <https://docs.here.com/traffic-api/docs/traffic-flow>,
  <https://docs.here.com/traffic-api/docs/required-copyright-notice>,
  <https://www.here.com/en-gb/terms/here-platform-terms>.

A raster layer does not load a tile again while it is in view: traffic
shows the state of the moment its tiles were loaded. Traffic does not
belong in the cache.

### 4.21 Tile archives: PMTiles and MBTiles

[PMTiles](https://docs.protomaps.com/pmtiles/) is one file that holds a
whole tile set. A map reads only the parts it shows, with HTTP range
requests, so a file host or a cloud bucket is the whole server.

```dart
const archive = PMTilesArchive.url('https://example.com/planet.pmtiles');

GpuMap(
  layers: [
    VectorTileLayer(
      style: MapStyles.openMapTiles(source: const VectorTileSource.pmtiles(archive)),
    ),
    RasterTileLayer(
      source: RasterTileSource.pmtiles(PMTilesArchive.asset('assets/relief.pmtiles')),
      opacity: 0.5,
    ),
  ],
)
```

| Archive | |
| --- | --- |
| `PMTilesArchive.url(url, headers: ...)` | On a server that answers range requests (and, for the web, allows other origins). Requests go through the map's client, so the map's cache keeps them (4.9). |
| `PMTilesArchive.file(path)` | A file on the device, read in parts. Not on the web. |
| `PMTilesArchive.asset(name)` | An asset of the app, read into memory as a whole. |
| `PMTilesArchive.bytes(bytes)` | An archive in memory. Compared by identity. |

The zoom levels of the source come from the archive's header, the credit
line from its metadata (`attribution`) unless the source has one. Tiles
outside the archive's bounds and zoom levels are not looked up.
`RasterTileSource.pmtiles` takes a `tileSize`, which an archive does not
state (256 unless given). A style document names an archive as MapLibre's
PMTiles protocol does: `"url": "pmtiles://https://example.com/map.pmtiles"`,
for vector and raster sources.

`PMTilesReader.open(archive)` opens an archive to see what it holds before
it is shown: `header` (tile type, compression, zoom levels, bounds,
center) and `metadata` (`name`, `attribution`, `vector_layers`, ...).

Archives version 3, with directories and tiles compressed with gzip or not
at all, are read. One with brotli or zstd compression, or with tiles that
do not fit the source (images for a `VectorTileSource`), shows nothing and
says why once in the log; `pmtiles convert` writes such an archive again
with gzip.

A broken archive gives a `PMTilesException`: numbers of 2^53 or more in
its header or directories, a directory or metadata longer than 16 MiB (not
read), data that cannot be unpacked. An archive that changes on its server
while it is read is read anew once; when it changes again, that is a
`PMTilesException` too.

**MBTiles and other stores.** An MBTiles file is an SQLite database, and
the package has no SQLite in it. `VectorTileSource.memory` and
`RasterTileSource.memory` take a function that reads a tile; the README
shows one for MBTiles with the `sqlite3` package. The function returns the
bytes of the tile or null; gzipped tiles (as MBTiles keeps vector tiles)
are unpacked by the map. MBTiles counts rows from the south: the row of
`TileId(z, x, y)` is `2^z - 1 - y`.

### 4.22 A picture on four corners

`ImageOverlayLayer` lays one picture on the map: a scanned historic map, a
floor plan, a drone photo, a weather chart. Its corners go on four places,
from the top left one clockwise, as the `coordinates` of an `image` source
of a MapLibre style:

```dart
GpuMap(
  layers: [
    const VectorTileLayer(),
    ImageOverlayLayer(
      image: const AssetImage('assets/plan.png'),   // any ImageProvider
      corners: const ImageCorners(
        topLeft: LatLng(52.5230, 13.3590),
        topRight: LatLng(52.5290, 13.3880),
        bottomRight: LatLng(52.5120, 13.3900),
        bottomLeft: LatLng(52.5095, 13.3700),
      ),
      opacity: 0.8,
    ),
  ],
)

// North up, on a rectangle:
ImageOverlayLayer(image: plan, corners: ImageCorners.bounds(bounds))

// Downloaded through the map's HTTP client: cached, and saved by
// MapCache.download when it lies on the region.
ImageOverlayLayer.url(
  'https://example.com/plan.png',
  corners: corners,
  headers: {'Authorization': '...'},
  attribution: 'City archive',
)
```

Any four places that make a convex shape will do: the picture can be
turned, stretched, mirrored and skewed. It is mapped with a perspective
transform (a homography), so straight lines of the picture stay straight on
the map, as on a photograph of a sheet lying on the ground; two flat
triangles would bend it along their diagonal. Corners that do not make a
convex shape (one inside the others, crossing edges, three in a line) are
reported once with `debugPrint` and nothing is drawn. Corners on both
sides of the antimeridian are joined the short way.

The picture lies on the ground like an image tile: on the terrain, bent
with the globe, fading into the haze of the sky, and in the order of the
layer list: over the ground of the layers before it, under that of the
layers after it, and under all labels. `maxSize` (4096) is the longest side
a picture is kept at; a larger one is scaled down when it is read, since a
GPU texture has a limit and a picture of 4096 by 4096 pixels already takes
about 90 MB. Of an animated picture the first frame is shown. A new
picture fades in over a quarter second; a changed picture replaces the old
one when it is there.

### 4.23 Indoor maps and floors

`IndoorLayer` shows the inside of buildings from
[indoor=](https://indoorequal.org): OpenStreetMap data of rooms,
corridors, platforms, columns, walls, doors, steps, escalators, elevators,
toilets, shops and their names, one level at a time. indoor='s server
needs a free API key from [indoorequal.com](https://indoorequal.com); a
server of your own, run with indoor='s open source backend
([indoorequal/indoorequal](https://github.com/indoorequal/indoorequal)),
needs none.

```dart
final floors = MapFloorController();   // shows level '0' first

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

IndoorLayer(url: 'https://indoor.example.com/')   // a server of your own
floors.select('-1');                                // from code
```

| Parameter | |
| --- | --- |
| `apiKey` | The key for `tiles.indoorequal.org`, sent as `key` with every request. |
| `url` | The TileJSON of another server with indoor='s schema. |
| `floors` | A `MapFloorController`: the level shown, and the levels in view. |
| `level` | The level shown without a controller; `'0'` by default. |
| `language`, `fontFamily` | Names in a language (`name:de`), and their font. |
| `onTap` | What was tapped: a room, a shop, a name (4.19). |

Levels are written as OpenStreetMap writes them: `'0'` is the ground floor,
`'1'` the one above, `'-1'` the one below, `'0.5'` a mezzanine. indoor= has
rooms in its tiles from zoom 17 on; the layer draws nothing before that and
downloads no tiles there. Put it on a map without 3D buildings: a building
of the map below stands over its floors. The credit line names indoor=,
OpenMapTiles and OpenStreetMap, as indoor= asks. A region download (4.9)
takes the layer like any vector layer; check indoor='s terms first.

**Floors.** `MapFloorController` is a `ChangeNotifier` with the level
shown (`level`, `select`) and the levels in view (`levels`, the top floor
first). The layers that have it tell it the levels of the features in
their tiles in view. Another level is drawn from the tiles that are
loaded; nothing is downloaded again. When the levels in view change and
the level shown is not among them, the controller shows the ground floor,
or the level nearest to it; while nothing is in view (zoomed out) it keeps
its level.

`MapFloorSwitcher` is the logic of a floor switcher, and the app builds
its look: the builder gets the levels in view, the level shown and a
function that shows another one, and runs again when they change. While no
level is in view the list is empty. The package builds it from
widgets of `package:flutter/widgets.dart`, without Material or
Cupertino.

**Levels of your own data.** `Filter.onLevel(level)` filters by level in
any style layer: a feature on several levels (`level=0;1`, or the range
`-1-2`) shows on each of them, and levels compare as numbers (`1.0` is
`1`). `key` reads another property than `level`. A `VectorTileLayer` or
`DataLayer` with `floors` tells the controller its levels; the app builds
the layer again with the new level:

```dart
ListenableBuilder(
  listenable: floors,
  builder: (context, _) => GpuMap(
    layers: [
      const VectorTileLayer(),
      DataLayer(
        data: building,             // GeoJSON whose features have "level"
        floors: floors,
        styles: [
          FillStyle(id: 'rooms', filter: Filter.onLevel(floors.level), color: const ZoomColor(Color(0xFFFBF0D9))),
          SymbolStyle(id: 'names', filter: Filter.onLevel(floors.level), textProperties: const ['name']),
        ],
      ),
    ],
  ),
)
```

`MapFloorController.levelsOf('0;2-3')` reads a level value the same way:
`['0', '2', '3']`.

### 4.24 Values from feature properties

An `Expression` works a value out for each feature: from its properties,
its id, its geometry type, its feature state and the zoom. The operators
and their rules are those of MapLibre's style expressions, so a value
from a style document and one written in Dart mean the same.

```dart
GpuMap(
  layers: [
    VectorTileLayer(
      style: MapStyle(
        source: const VectorTileSource.tileJson(
          'https://tiles.openfreemap.org/planet',
        ),
        layers: [
          ExtrusionStyle(
            id: 'buildings',
            sourceLayer: 'building',
            heightProperty: 'render_height',
            // Low houses pale, towers red.
            color: ZoomColor.expression(
              Expression.interpolate(Expression.get('render_height'), [
                (0, Color(0xFFF3E9D2)),
                (80, Color(0xFF9B1D20)),
              ]),
            ),
          ),
          LineStyle(
            id: 'lanes',
            sourceLayer: 'transportation',
            color: const ZoomColor(Color(0xFF888888)),
            // Two pixels per lane; roads without lanes are one pixel wide.
            width: ZoomDouble.expression(
              Expression.get('lanes') * 2,
              fallback: 1,
            ),
          ),
          SymbolStyle(
            id: 'road-names',
            sourceLayer: 'transportation_name',
            placement: SymbolPlacement.line,
            text: Expression.cases([
              (Expression.has('ref'), Expression.concat([
                Expression.get('name'), ' (', Expression.get('ref'), ')',
              ])),
            ], Expression.get('name')),
          ),
        ],
      ),
    ),
  ],
)
```

The same in the JSON of a style document, which `Expression.fromJson`
reads too:

```json
"fill-extrusion-color": ["interpolate", ["linear"], ["get", "render_height"],
                         0, "#f3e9d2", 80, "#9b1d20"],
"line-width": ["*", ["get", "lanes"], 2],
"text-field": ["case", ["has", "ref"],
               ["concat", ["get", "name"], " (", ["get", "ref"], ")"],
               ["get", "name"]]
```

| Where | Value |
| --- | --- |
| `ZoomDouble.expression(e, fallback:)` | Any number of a style layer: widths, opacities, gaps, offsets, radii, text and icon sizes, halo widths, `iconRotate`, `iconOpacity`, `sortKey`, `ExtrusionStyle.height` and `base`. |
| `ZoomColor.expression(e, fallback:)` | Any color: a `Color`, or a CSS color as a text. |
| `SymbolStyle.text`, `SymbolStyle.icon` | The text of a label, the name of an icon. `textProperties` and `iconImage` stay for the simple cases. |
| `Filter.expression(e)` | A filter: features for which it is `true`. |

Constructors: `Expression.literal`, `get`, `has`, `featureState`,
`concat`, `coalesce`, `match`, `cases` (MapLibre's `case`), `step`,
`interpolate` (`Interpolation.linear`, `exponential`, `cubicBezier`),
`all`, `any`, `not`, and the constants `Expression.zoom`, `id`,
`geometryType`, `properties`; the operators `+ - * / %` and unary `-`,
and `equalTo`, `notEqualTo`, `lessThan`, `lessThanOrEqual`,
`greaterThan`, `greaterThanOrEqual`. Any other operator by its name:
`Expression('sqrt', [Expression.get('area')])`. Arguments are
expressions or plain values; a list or map is a literal value.

The operators: `literal`, `get` (also from an object), `has`, `id`,
`geometry-type`, `properties`, `feature-state`, `zoom`, `coalesce`,
`case`, `match`, `step`, `interpolate` (also `-hcl`, `-lab`, which mix
like `interpolate`), `==`, `!=`, `<`, `<=`, `>`, `>=`, `all`, `any`, `!`,
`in`, `index-of`, `slice`, `at`, `length`, `+`, `-`, `*`, `/`, `%`, `^`,
`sqrt`, `abs`, `ceil`, `floor`, `round`, `min`, `max`, `ln`, `log10`,
`log2`, `sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `e`, `pi`, `ln2`,
`to-number`, `to-string`, `to-boolean`, `to-color`, `number`, `string`,
`boolean`, `object`, `array`, `typeof`, `concat`, `upcase`, `downcase`,
`number-format`, `rgb`, `rgba`, `to-rgba`, `let`, `var`, `format` (its
sections as plain text) and `image` (the name of the image).

Rules, as MapLibre has them:

* `["get", "lanes"]` of a feature without the property is null; `["*",
  null, 2]` is an error, and so are a text where a number is needed, a
  comparison of a number with a text, an index out of range. A value
  whose expression fails, or gives no number (no color), is its
  `fallback` for that feature alone: `ZoomDouble.expression` defaults to
  0, `ZoomColor.expression` to black. Style documents take the default of
  the style specification (`line-width` 1, `text-size` 16, ...), and
  report a value that fails for every feature to `onWarning`. A filter
  that fails leaves the feature out, also where the failing part is under
  `any` or `!`.
* Numbers are JavaScript's: whole numbers are worked out as doubles, so
  they do not wrap around (`["^", 10, 20]` is 1e20), `["%", 5, 0]` is NaN
  (which makes the value its fallback), and `10` and `10.0` give the same
  results.
* `==` compares type and value (`"1"` is not `1`); `match` matches labels
  of the input's type; `to-number` reads texts as JavaScript does
  (`"0x10"` is 16) and null as 0; `to-string` writes `3`, not `3.0`;
  `to-boolean` is JavaScript's truth; `in` and `index-of` look for a
  number, boolean or null in a text as JavaScript writes it (`null`).
* `coalesce` passes over an `image` that the sprite sheet does not have
  and takes the next value: `["coalesce", ["image", ["get", "maki"]],
  ["image", "marker"]]` falls back to the marker. When the last one is
  such an image too, the first name asked for is the value. `evaluate`
  takes the names with `availableImages`; without them every image counts
  as there. An empty name is no image.
* `number-format` writes numbers as in English (`1,234.5`) whatever the
  `locale`; a `currency` comes before the number with its symbol (`€`,
  `$`, `£`, `¥`) or its code. The digits after the point are chosen as
  `Intl.NumberFormat` chooses them: a `max-fraction-digits` below the
  currency's digits lowers the minimum (`€1,235` for 0), a minimum above
  the maximum is an error.
* `interpolate` with one stop is its output, whatever its input.
* `Expression(...)` and `Expression.fromJson` throw an `ArgumentError`
  for an operator that is not known (`collator`, `within`, `distance`,
  `heatmap-density`, `line-progress`, `accumulated` are not read) or a
  wrong number of arguments, and nothing else: a part that fails while it
  is read fails when the value is worked out. `evaluate` throws an
  `ExpressionException`, and nothing else, where the value cannot be
  worked out.

The zoom in an expression is that of the tile: a width or an offset is
worked out at the zoom of the tile and one closer and the map goes
smoothly from one to the other, as for zoom stops; colors, opacities and
heights take the zoom of the tile, filters too; the look of labels the
middle between the tile's zoom and the next.

Expressions compare by value: a style built again with equal expressions
keeps its tiles. `expression.dependsOnFeature`, `readsState` and
`readsZoom` say what they read; a style layer whose values read the
feature state is built again when a state changes (4.19). A value that
does not depend on the feature is worked out once per tile, as a value of
the zoom alone.

`SymbolStyle.iconRotate` turns the icon clockwise (a pin about its tip
with `iconAnchor: SymbolAnchor.bottom`), `iconOpacity` makes it
translucent; the text keeps its own. On points, as MapLibre has them:

| `iconRotationAlignment` | `iconPitchAlignment` | The icon |
| --- | --- | --- |
| `viewport`, `auto` | `viewport`, `auto` | stands facing the screen, turned on the screen by `iconRotate` |
| `map` | `viewport` | stands facing the screen; `iconRotate` is a direction on the map, from north, and the icon turns with the map |
| `map` | `map`, `auto` | lies on the ground, pointing `iconRotate` from north |
| `viewport`, `auto` | `map` | lies on the ground, its top pointing away from the viewer, turned by `iconRotate` |

The label material turns such an icon (5.5): all its turns and opacities
share one picture. Icons along lines follow their line and keep their
turn and opacity in the picture; so does an icon stretched around its
text (`iconTextFit`).

### 4.25 3D models

`ModelLayer` puts glTF models on the map: vehicles, drones, statues,
furniture, anything made in meters. A model is a `MapModel`: one copy of
the model of a `ModelSource`, at a place.

```dart
const truck = ModelSource.url('https://example.com/truck.glb');
const drone = ModelSource.asset('assets/drone.glb');

ModelLayer(
  models: [
    for (final car in fleet)
      MapModel(
        source: truck,
        position: car.position,
        heading: car.heading,       // degrees clockwise from north
        minPixelSize: 24,           // never smaller on the screen
        data: car,
      ),
    MapModel(
      source: drone,
      position: const LatLng(52.517, 13.38),
      altitude: 120,
      altitudeMode: AltitudeMode.sea,
      pitch: -5,                    // nose down
      roll: 15,                     // leaning into a right turn
    ),
  ],
  onModelTap: (model) => print(model.data),
  attribution: 'Truck: © Someone, CC BY 4.0',
)
```

| `MapModel` | Default | |
| --- | --- | --- |
| `source` | | The file: `ModelSource.url(url, headers:)`, `.asset(name, bundle:)` or `.bytes(bytes)` (compared by identity). A `.glb` file, or a `.gltf` file and the files it names: next to it (on the server, among the assets), or at an absolute address (the source's `headers` go to the model's own server only). Or a file of Gaussian splats: `.spz`, `.ply`, `.splat` (see below). |
| `position` | | Where the origin of the model stands. |
| `altitude`, `altitudeMode` | 0, `ground` | Meters above the ground (terrain, a 3D Tiles ground such as Google's, or the flat map), or with `AltitudeMode.sea` above sea level (on a 3D Tiles ground: above the ellipsoid, which its heights are). Exaggerated with `MapTerrain.exaggeration`, as the terrain is. |
| `heading` | 0 | The direction its front faces, degrees clockwise from north. The front is glTF's `+z`; a model made facing another way needs that turn added. |
| `pitch`, `roll` | 0 | Degrees its front is raised; degrees it leans to its right. Turned in the model's own axes: roll, then pitch, then heading. |
| `scale` | 1 | Times its real size: a glTF unit is a meter. |
| `minPixelSize` | null | The longest side of its box is at least this many logical pixels on the screen: zoomed out it is drawn larger, as maps show vehicles. |
| `draggable` | false | The user can drag it (see below). |
| `data` | null | Anything of the app's; a tap gives the model back. |

`MapModel` compares by value and has `copyWith` (which cannot set
`minPixelSize` or `data` back to null: make a new `MapModel` for that);
equal lists of models are nothing new to the layer. Give the layer a new
list when the models change. A list changed in place is noticed too: the
layer keeps a copy and compares it with the list in every frame, model by
model, which for models that are the same objects costs a look at each.

| `ModelLayer` | |
| --- | --- |
| `onModelTap`, `onTap` | A tap on a model: the model, or the `ModelHit` (the model, its `index` in `models`, the `position` and `altitude` of the point hit, its `distance` from the camera). The altitude is that of the model's origin (its ground and `altitude`, without the exaggeration of the terrain) plus the height of the point above the origin as the model is drawn (with `scale` and `minPixelSize`). The nearest thing under the finger gets the tap, whichever layer it is in. |
| `onHover`, `cursor` | The mouse over a model, and null when it leaves; the cursor (a hand for a layer with taps). |
| `onModelDragStart`, `onModelDrag`, `onModelDragEnd` | Dragging a `draggable` model. |
| `attribution` | The credit line; left out, the `asset.copyright` of the files. |
| `httpClient` | A client for the files; left out, the map's cache. |

**Loading.** Each source is loaded once, however many models show it, and
all its copies are drawn with one instanced draw per mesh. Files come
through the map's cache (`GpuMap.cache`), so they are there offline, and
region downloads take them along (4.9). While a file loads the layer is
loading (the map's `MapRendered` waits); `MapLayerReady` comes when every
file in use is there, again after the sources changed; a file that fails
is a `MapLoadError` once, and a download that failed is tried again with a
growing delay. A file that a `.gltf` file names and that cannot be read
fails the model the same way, also a picture, for which the importer would
draw a placeholder. A file no model uses any more is kept for a while,
four of them, for models that come back.

**Gaussian splats.** A source can be a scan as Gaussian splats:

```dart
MapModel(
  source: const ModelSource.url('https://example.com/statue.spz'),
  position: const LatLng(52.4750, 13.4030),
  altitude: 6,      // the origin of a scan often lies above its ground
  scale: 6,         // and its unit is often no meter
)
```

The bytes tell the kind of the file: `.spz` (versions 1 to 3), the `.ply`
that 3D Gaussian Splatting writes, or glTF with `KHR_gaussian_splatting`.
A `.splat` file has no mark, so its address or asset name has to end in
`.splat`. `.spz` files are read with `y` up, `.ply` and `.splat` files with
`y` down, as their tools write them; `pitch` and `roll` correct a scan that
lies otherwise. The whole file is loaded and drawn, the surroundings that a
scan caught too. Taps, dragging, `minPixelSize`, the cache and region
downloads work as for other models. The copies of a scan share its data, but
every copy is sorted and drawn by itself. A large scan is better streamed as
3D Tiles (4.8).

**Where they show.** Models stand on the terrain and on a 3D Tiles layer
that is the ground of the map. They are lit by the map's light (an even
light and a sun), are hidden behind buildings, hills and 3D models by
depth, and are drawn on the globe too: moved to where their place is
drawn and turned to its up. Models on the far side of the globe, and
further away than the map is drawn (toward the horizon), are left out.
They are drawn after the ground of every layer and before the labels, so
glass and other translucent parts show the ground behind them.

**Hits.** A tap, `MapController.hitTest` and hover cast the line of sight
through the triangles of the models as they are drawn (also on the globe).
`renderedFeatures` lists the models whose origin is in the area, with the
place and height of the origin.

**Dragging.** Like a draggable `MapPin`: a drag that starts on a
`draggable` model of a layer with drag callbacks moves the model, not the
map. The finger holds the model where it took it, and the model itself
follows: over the ground, or at its height when it is above the ground.
`onModelDragEnd` gives the new place; the app gives the layer the model
there, or the model goes back.

```dart
onModelDragEnd: (model, position) => setState(() {
  models = [
    for (final each in models)
      each == model ? each.copyWith(position: position) : each,
  ];
}),
```

The dragged model is held by its value, not by its place in the list:
models before it may come and go while the finger moves. When the app
changes it during the drag (moves it along in `onModelDrag`), it is found
by its value but its position. A model that leaves the list is let go.
The callbacks get the model as the layer has it at the time.

## 5. How it works

### 5.1 Coordinates

* **Geographic:** `LatLng` in degrees.
* **Web Mercator:** meters, `WebMercator.project`. Tiles are `TileId(z, x, y)`.
* **Scene space:** what is drawn. Mercator meters relative to the camera's
  center point, `+x` east, `+y` up, `+z` north. The center is always at the
  origin (a floating origin), which keeps coordinates small enough for
  32-bit floats at any zoom. Because the origin moves with the camera, every
  renderer sets the position of its nodes again in `frame`.
* **The engine's world:** right-handed since flutter_scene 0.25, while scene
  space is left-handed: north is `-z` there. All layers are under one node
  that mirrors `z` (`mapRoot` in `render/world_space.dart`), so nothing in the
  package but these has to know: the camera (`sceneCameraOf`), the sun, the
  sky (`Scene.environmentTransform`), the line of sight cast through models
  (`Tiles3DRenderer.hitTest`), the view-dependent colors of splats
  (`placeSplats`) and the materials (6.7).
* **Mercator stretch:** one scene unit is one Mercator meter, which is
  `1 / cos(latitude)` real meters. Heights and models built in real meters
  are scaled accordingly (`MapViewport.transformAt` does it).
* **ECEF:** 3D Tiles are in Earth-centered coordinates. `tiles3d/ecef.dart`
  (`Wgs84`, `Mat4d`) does that math in 64-bit, and only the last step goes
  to 32-bit floats relative to the scene origin.

### 5.2 Frame loop

`_GpuMapState` in `gpu_map.dart` owns the flutter_scene `Scene`, the camera
and one `MapLayerRenderer` per layer, matched to the widget's `layers` list
the way Flutter matches elements to widgets (`canUpdate`, `updateLayer`,
`didUpdateLayer`). Each frame it builds a `MapViewport` from the controller's
camera and the widget size, calls `frame(MapFrame)` on every renderer, and
draws the scene. The map draws only while something changes: camera moves,
animations, or a renderer that called `host.requestFrame()`.

The camera's near plane is 2 % of its distance, the far plane half again
the far end of the view. The scene's `fitNearPlane` is off: flutter_scene
would raise the near plane to the nearest node bounds, but the materials
move their vertices beyond those bounds (the globe's bend, line widths,
labels), and the engine kept a near plane fitted while flying over the
globe even when it ended up beyond the far plane. A debug build of the
engine says once that the near plane could be fitted; that is expected.

After the renderers come the labels of all layers together (5.5): the map
empties each renderer's `layerLabels` before its `frame`, the renderer adds
the labels it draws, and `LabelPlacement.frame` then decides which of them
show and fades them.

Then it asks whether anything still loads: each renderer's
`isLoading` (tiles of the view not there yet, a source or sprite sheet on
its way, content fading in; failed downloads do not count), the terrain's
`isLoading`, labels that fade or wait to be placed again,
`controller.isMoving`, and whether a layer moved the camera
during the frame (following the location of the user). `RenderTracker`
(`layers/map_event.dart`) turns that into one `MapRendered` per change of
the view, sent after the frame that shows it. A change is a camera move,
the end of a gesture (`gestureActive` notifies), or a layer that is not
the same object as before; a rebuild of the widget with the same layer
objects is none. Renderers report
`MapLayerReady` and `MapLoadError` through `host.report` where they
already print their failures.

Failed downloads wait by a `RetryClock` (`render/retry.dart`): it goes on
with the frames and, while the map stands still, with a timer that asks for
a frame when the time of a retry has come. So the map draws nothing just to
wait. `RetryingLoad` is what a renderer needs once (a tile source, a sprite
sheet, a tileset), with the same retries.

**Multisampling.** `EdgeSmoothing` (`widgets/edge_smoothing.dart`) decides
in every frame whether the scene is drawn with it, the most costly part of
a flat map on a graphics chip without memory of its own. It is on with
terrain, on the globe, with the horizon in view, and when a renderer
`hasHardEdges`; it goes off after half a second without a need. Image
tiles, lines, circles, labels and markers do without, since their materials
fade them out over their last pixel. A vector layer needs it for buildings
and for fills, except fills under an opaque outline of 2 pixels or more
with the same filter (`showHardEdges` in `style/hard_edges.dart`).

`MotionSmoothing` (`widgets/motion_smoothing.dart`) goes without it in a motion
as well when the graphics chip is too slow: when the median time from one new
picture to the next is above 21 ms over a quarter of a second, it tries, keeps
that when it saves 15 % of the time, and otherwise goes back. It remembers the
answer for the next motions and looks again after 10 seconds of motion, later
after up to 160. Lines and labels, which fade out by themselves, are not
affected; edges of models are rough while the camera moves. 0.3 seconds after
the last change the map is drawn in full quality again, and `MapRendered` waits
for that. A layer that changes with the camera at rest, as a time slider does,
counts as moving (`MapLayerRenderer.isPlaying`, internal). A lower resolution
in motion was measured too: with Gaussian splats and point clouds it saves
little beside this, since their vertices are the limit.

**Shaders on their first use.** The engine links a shader when it is first
drawn with, on the UI thread: about 0.6 seconds for the first picture of a map
on Windows, and once more for the first lit model (4.1 makes that shorter).
`Scene.prepare` does not help there: it was measured, and links the same shader
for as long, only between two frames.

**Frames in flight.** While the graphics card is `Scene.maxGpuFramesInFlight`
frames behind, flutter_scene shows the last picture again. The map sets 2 on
Windows, where the engine has 1: with 1 the card waits for work after every
picture, which cost a third of the pictures. `Scene.pacedFrameCount` counts
these repeated frames; a count of frames that ignores them looks better than
what is on the screen.

`MapViewport` is immutable and holds the geometry of one camera pose:
eye position, conversions between screen, map and scene, the list of tiles
in view (`coverTiles`), visible bounds, far plane. The far end of the view
(`farDistance`) is where the furthest corner of the screen meets the
ground: on level ground a matter of the tilt (and of the padding), on terrain found by following the line of
sight through the upper part of the screen down to the ground, which from
a summit lies far below and far away. With terrain or a ground
layer it works on the real surface (`ViewportTerrain`, `MapGroundSurface`),
with the globe on the sphere.

With padding (`MapController.padding`), the camera center is drawn off
the middle of the widget: the viewport keeps the eye and the scale, and
shifts the picture. Every conversion between screen and scene goes through
`centerOnScreen`, the edges of the view are four separate tangents
(`frustum`), and the scene is drawn through flutter_scene's
`OffAxisProjection` (`sceneCameraOf` in `camera/scene_camera.dart`).

`MapController` holds the camera, runs animations (`flyTo`, `animateTo`,
flings) and implements the anchored gestures: the point under the pointer
stays there while dragging and zooming, as far as the limits allow.
Zooming and turning around a point (`_around`) take the zoom, bearing and
tilt within their limits, move the center by the anchor from where it
was, and keep the center in the area and the world once, at the end: at
an edge the view stays on the edge instead of moving away from it.
Before every frame it keeps the eye
out of the ground (`keepAboveGround`): where the eye of a far tilted camera
would be inside a slope (`MapViewport.eyeClearance`), the tilt is lowered
until it is clear by 7 % of the distance to the center, and it eases back
to the tilt that was asked for when the ground allows it.

Every camera the controller takes goes through `_clamp`: the zoom, tilt and
bearing limits, then the area of `cameraBounds`, then the world.
`camera/camera_bounds.dart` holds the geometry of the bounds, pure and
tested without a GPU: `ViewReach` is how far the widget reaches west, east,
north and south of the camera center at pitch 0, turned with the bearing,
from `middleOf(size, padding)`, the same point `MapViewport.centerOnScreen`
is; `CameraArea` is the area in normalized Mercator, its east edge
unwrapped past 1 across the antimeridian, with `fitZoom` (the lowest zoom
at which the reach fits) and `keep` (the center moved as little as it
takes, in the copy of the world nearest to the area). A turned rectangle
lies in an axis-aligned one when its box does, so the box of the four
corners is all that is compared. The area lies in the world, so in `view`
mode the world needs no rule of its own. In `center` mode the latitude is
clamped in degrees, and the longitude in the copy of it, a turn east or
west, nearest to the area (`_keepLongitude`), so an area across the
antimeridian keeps the center in longitude too. Without an area in `view`
mode, the world keeps half the height of the widget north and south of
the middle of the widget, which with padding is not the camera center. `effectiveMinZoom` adds the
area's `fitZoom` at the current bearing, which the scroll wheel and the
zoom buttons stop at. A center that needs no move is kept exactly as
given, so clamping twice changes nothing. On the globe (below zoom 6.5)
the rule is that of the flat map: the bent map shows a little more around
the edges, and the space around the globe at the lowest zooms. An area
narrower than a view at zoom 6.5 (about 6° of longitude for a widget 800
pixels wide) keeps the map flat anyway.

### 5.3 Draw order

flutter_scene sorts opaque draws by `Node.renderOrder` first. Ground content
uses `groundRenderOrder` (`order * 10`, with nine values above it for a
layer's own sub-layers), so layers paint in list order without fighting over
depth. Labels and other overlays use `overlayRenderOrder`
(`100000 + order * 10`).

### 5.4 Vector tiles

1. `TileFetcher` resolves the source (TileJSON or template) and downloads
   tiles; `gunzip` unpacks them (dart:io, the browser's
   `DecompressionStream` on the web).
2. `mvt/` decodes the protobuf into layers and features.
3. `buildTileMesh` (`geometry/tile_builder.dart`) applies the style and
   builds, per tile: one mesh for all fills and lines (`FlatMeshData`), one
   for buildings (`ExtrusionMeshData`) and a list of `LabelCandidate`s.
   Polygons go through `earcut`, lines through `LineMesher`. This runs off
   the UI thread: `compute` (an isolate) on native platforms, time slices on
   the web (`render/mesh_worker.dart`).
4. `VectorTileRenderer` keeps one scene node per visible tile, up to 8
   downloads and 3 builds at a time, and a bounded cache of meshes (by their
   number, and 128 MB for those that are not drawn). While a
   tile loads, its parent or children stand in, clipped to the tile's
   rectangle (the `clip` material parameter).

Meshes are built for an integer "style zoom". Line widths between two zoom
levels, the rise of buildings and the label billboards are computed in the
vertex shader (`zoom_t`, `units_per_pixel`), so zooming between levels needs
no new geometry.

Lines carry more than a width. A line with an offset carries the direction
its middle moves in (`offsetLine`), the same for every vertex of a corner,
so that the joins are those of the moved line; the shader scales it by the
offset in pixels. A patterned line carries its rectangle in the sprite
sheet instead of a color, and the fragment shader repeats the picture along
the line at its proportions (`sprite_size`). A gradient is a color per
vertex: the line gets a corner at every stop, and between stops wherever
the color changes by more than an eighth of a channel, so that the colors,
mixed as light from corner to corner, look as the style mixes them
(`ColorStops.breaks` in `geometry/line_progress.dart`). A trimmed line
carries its trim slot and the progress of every vertex; the ranges of the
slots are the `trims` parameter of `flat.fmat`, set every frame from the
style (`style/line_trims.dart`). A style that differs from the last one
only in its trims keeps the tiles (`onlyTrimsDiffer`).

Round corners and ends get as many vertices as their width needs to look
round, and a round corner whose tip would stand out by less than a quarter
of a pixel is a mitered one. A circle is one square (`circleKind`,
`LineMesher.addCircle`): the fragment shader cuts it round and softens its
edge. A closed line has a join at its first point like at any other. At a
sudden change of color a gradient has two corners in one place.

Every tile on screen has its own material instance, because parameters such
as the clip rectangle differ per tile. `FmatTemplate` loads a compiled
material once and creates instances without waiting.

### 5.5 Labels

Labels are laid out by Flutter's text engine. `LabelAtlas` paints the labels
of one tile into one picture and cuts sprites from it; `LabelSet` uploads it
and holds one quad per label (one quad per letter for text that bends along
a line) and each label's fade state; `LabelPlacer` chooses which labels show
so that none overlap, the most important first. `label.fmat` draws them as
screen-aligned or line-aligned quads. Contour labels reuse the same three
classes. The letters of a name along a bend are quads of the kind `ground`
(`bentLetterKind`), turned by the path alone, so that none of them stands
upside down by itself. When the labels of a tile do not fit into one
picture, the most important ones that fit are drawn.

**Icons of their own.** A label on a point whose icon is turned
(`iconRotate`), translucent, turns with the map or lies on the ground
(`iconKindOf`, `_iconApart` in `label_atlas.dart`) is two quads: the icon
and the text. The atlas draws the icon upright and opaque at the top of
the label's cell and the text under it, whatever its place on the screen
(under the icon, or on its middle with `textOverIcon`); the `LabelSprite`
then describes the text alone (an empty rectangle without text,
`hasBody`) and its `LabelIcon` the icon: its rectangle in the atlas, its
anchor (its middle, or its tip), its `LabelQuadKind`, `rotate` and
`opacity`. Labels that differ only in turn or opacity share the cell
(`_withoutIconTurn` in the key of shared cells). Icons along lines and
icons stretched around their text keep their turn and opacity in the
picture, as before.

The kinds are the `kind` of the vertices of `label.fmat` (see its comment):
`screen` (0: facing the screen, turned on it), `line` (1: along a line on
the ground, never upside down), `ground` (2: on the ground, turned with
the map), `screenTurnedWithMap` (3: facing the screen, its top where a
direction on the map points on the screen, worked out per vertex from
`camera_right` and `camera_up`) and `groundTurnedWithScreen` (4: on the
ground, turned from the direction away from the viewer). The `tangent`
holds where the top of the quad points: (right, up) on the screen for 0
and 4, (east, north) on the map for 2 and 3, the line for 1. `color.r` is
the quad's own opacity, `color.a` the fade. Lying quads are sized in
pixels at the middle of the view (`units_per_pixel`) and need no flip:
an arrow may point down the screen. `LabelQuads` (`label_set.dart`) writes
these streams for `LabelSet` and for markers alike.

`LabelPlacer.measure` matches the material: for a label with an icon of
its own it returns the text's rectangle and the box around the turned or
projected icon (the four corners of a lying icon go through
`sceneToScreen`), and the corners themselves (`iconCorners`).
`LabelPlacer.covers` is what a tap hits: the text's rectangle, or the
turned shape of the icon; areas (`renderedFeatures`) and the placement go
by the boxes.

**One placement for all layers.** The map places the labels of all its
layers together, once per frame, as MapLibre does
(`labels/label_placer.dart`):

* A renderer with labels returns a `LayerLabels` from
  `MapLayerRenderer.layerLabels` (`@internal`; null by default, so layers
  without labels cost nothing). The map empties it before the renderer's
  `frame`; the renderer `add`s each group of labels it draws (a
  `PlaceableLabels`: a `LabelSet`, with the scene position of its tile)
  and calls `changed()` when labels it handed in moved in place (heights
  on a 3D model). A frame that updates nothing (a vector layer waiting for
  its new source or sprite sheet) still hands in the labels it leaves on
  screen. A renderer that keeps one group of labels and updates it
  in place (markers drawn without tiles) hands it in the same way, every
  frame, and calls `changed()` after each update and while its markers
  glide.
* After the frames of all layers, `LabelPlacement.frame` in `_onTick`
  places again when a group came or went (it compares the groups by
  identity with those of the last placement), a layer called `changed()`,
  the layers came, went or changed places, or the view changed, then at
  most every 0.08 s. It returns whether labels still fade or wait for that,
  which keeps the map drawing and holds `MapRendered` back.
* `LabelPlacer.place` takes the layers from the top of the list down, so
  the labels of an upper layer claim their room first, on one grid of
  40-pixel cells for the whole screen. Layers whose labels give way
  (`LayerLabels.givesWay`, the heights of a `ContourLayer`) come after all
  others: their lines must lie over the map under them, but on a printed
  map its names win over the heights. Within a layer the order is the one
  of before: rank (later style layers first, then `sortProperty` or
  `sortKey`), then text.
* A label with `allowOverlap` (a marker) shows wherever it is, and still
  puts its rectangles into the grid, so that the labels after it (of its
  own layer and of the layers under it) keep away. It does so only when
  labels after it have to find room at all: markers over an image map cost
  nothing more than before. A label with `ignorePlacement` puts nothing
  into the grid; one without `allowOverlap` still has to find room.
* A group of labels that all overlap freely
  (`PlaceableLabels.overlapsFreely`), with nothing after them that has to
  find room and no ground that may hide them, is not measured at all: all
  its labels are shown (`placeFreely`), also those out of view. That is
  what makes 100 000 markers over an image map possible.
* The same name close by (a street crossing a tile edge) is left out
  within one layer only: a street name of the base map does not hide the
  same name in the app's data.
* `LabelPlacer.measure` is shared with hit testing and
  `renderedFeatures`, which read the `shown` flags the placement set.
  Labels of a tile that stands in for others, labels hidden by terrain or
  by a 3D model, and fading work as before; the fade (`advance`) runs
  after the placement, once per group, also for a group drawn in two
  copies of the world.

### 5.6 Image tiles, hillshade, contours

`ImageTileLayer` is the base of `RasterTileLayer` and `HillshadeLayer`;
`RasterTileRenderer` draws both with `raster.fmat`. A raster tile is a
decoded image on a quad (a 16×16 grid, so it can bend with the globe and
drape on terrain). A hillshade tile is an image computed from an elevation
tile (`terrain/hillshade.dart`).

**WMS and WMTS sources** are URL templates like any other, made when they
are asked for. `RasterTileSource.wms` and `.wmts` are const redirecting
factories to two private subclasses in `tile_source.dart`, whose
`urlTemplate` getter builds the template with `wmsTemplate` /
`wmtsTemplate` (`tiles/ogc_services.dart`): a const constructor cannot
join a list or a map into a string. The template holds every parameter, so
equality and hashing come from `TileSource`, and the fetcher, the cache and
region downloads need nothing of their own. A WMS template has the request
in its query and `BBOX={bbox-epsg-3857}`, which `ResolvedTileSource.urlFor`
fills with `bboxEpsg3857`: the edges are computed as `(x / 2^z - 0.5) ×
worldSize`, so neighbors share their numbers exactly and the middle of the
world is 0, and whole numbers are written without `.0` on every platform.
A RESTful WMTS template has `{TileMatrix}` → `tileMatrix` (with `{z}`),
`{TileRow}` → `{y}` and `{TileCol}` → `{x}`; a KVP one the same values in
its query. A RESTful template takes the `parameters` whose names are
placeholders of it (`{Time}`), encoded with `Uri.encodeComponent` (`:` and
`,` kept), before the source fills its own; those parameters are left out
of the query. Names of the source's own placeholders are not taken from
`parameters`.

An exception report where a tile should be is found by its first bytes
(`isMarkup`: after a byte order mark and white space, a `<`) and its code
by a regular expression over its first 4 KiB (`exceptionCode`): no XML
parser, and only a code of up to 64 plain characters gets into a message.
`TileFetcher.fetch` makes it a `TileFetchException`, or no tile for
`TileOutOfRange`; `MapCache` does not store a report (`isExceptionReport`)
and prefers an old entry to it, except `TileOutOfRange`, which it stores
as an empty `404` entry, so the tile is nothing there offline too; region
downloads count other reports as failed.

An image overlay (`ImageOverlayLayer`) is drawn by
`ImageOverlayRenderer` with `raster.fmat` too, on the tiles of the view
that the picture lies on: the 16×16 quad of the raster tiles
(`groundQuadMesh`), or on terrain the terrain's own cover and its grids, so
that the picture lies on the triangles of the ground. `ImageQuad`
(`geometry/image_quad.dart`, pure and tested without a GPU) projects the
corners to Mercator, joins them the short way across the antimeridian,
checks that they are convex, and works out the `Homography` from the
picture to the map on corners scaled to size 1 (a room and a country give
numbers of one size). For each tile it finds whether the picture lies on
it (in which copy of the world; the boxes, then the edges of the picture
as separating lines) and the perspective map from the tile's uv to the
picture: the inverse homography times the tile's place, scaled so that its
largest number is 1, which keeps it exact in 32-bit floats down to zoom 24
(a test checks it). `raster.fmat` takes the three rows of that matrix
(`image_u`, `image_v`, `image_w`; the identity for image tiles), carries
`(X, Y, W)` as a varying, which is linear across every triangle, and
divides per pixel. The varying holds `(X, Y, W)` less that of the middle
of the tile, which the fragment stage adds back in `highp`: fragment
stages work in half floats on Mali, Adreno and the web (flutter_scene
declares `precision mediump float`), and small numbers keep their
precision there. `flat.fmat` passes the trim the same way: the distances
of the progress to the two ends of the hidden range, small near a cut. With `clip_image` it discards what lies beyond the
picture or where `W` is not positive.

`ContourRenderer` downloads elevation tiles, traces the lines
(`traceContours` in `terrain/contours.dart`), builds a line mesh for
`flat.fmat` and label candidates (`placeContourLabels`). Lines are traced
per map tile up to zoom 19, each from the elevation tile one zoom up (at
most the deepest the source has), on a grid of 128 squares. Tiles of the
zoom of the view are what keeps the labels evenly spaced on the screen:
candidates are placed every 240 pixels of a tile at its own zoom.

### 5.7 Terrain

`TerrainProvider` downloads elevation tiles and decodes them (Terrarium or
Mapbox encoding) into `ElevationTile`s. Every tile the camera needs owns a
`TerrainGrid` sampled from them; `terrain.fmat` draws the bare ground. A
layer tile inside a terrain tile gets the matching part of that grid, and
`TerrainDraper` (`geometry/terrain_drape.dart`) splits the flat meshes along
the grid and lifts them, so what layers put on the ground lies exactly on
it. The provider is also the map's `MapGroundSurface`: camera, hit-testing
and label hiding use it.

An elevation tile holds heights at the centers of its pixels, so the ground
of the half pixel along its edge lies between its own last height and the
first one of the tile beside it. `ElevationTile.sample` reads both when it
is given the neighbors; `elevationNeighbors` lists the ones a map tile
needs. Two grids that each stopped at their own last pixel would stand
apart by what the ground gains over one pixel, ten meters and more on a
steep slope. So the grids on both sides of such an edge get the same
heights there (`_sampleBesideOthers`):

* while the elevation tile across the edge is on its way, a grid stays
  provisional, and layers wait for it as they do for the tile's own data;
* a grid that is made beside a final one takes the edge of that one. A
  final grid is never replaced, because layers have built on it;
* at the rim of the view, where no tile is drawn across the edge, a grid
  ends at its own last pixel. No elevation tile is downloaded only for an
  edge.

The contour renderer does the same for the heights it traces its lines on,
and traces a tile again when elevation it had to do without arrives.

### 5.8 Globe

`MapGlobe` (`camera/map_globe.dart`) describes the shape for one camera:
`mix` is 0 on the flat map (zoom ≥ 6.5) and 1 on the full globe (zoom ≤ 5).
The scene stays in flat-map coordinates. Positions are bent onto a sphere
that touches the flat map at the camera's center, with a radius that keeps
the scale at the center unchanged. The same bend exists twice and must stay
in step:

* in Dart: `MapGlobe.bend`, `onSphere`, `hit`, `isHidden`, used by the
  viewport for hit-testing, tile cover, bounds and the far plane;
* in GLSL: `GlobeBend` in `flat.fmat`, `raster.fmat`, `label.fmat`,
  `terrain.fmat`, `tiles3d.fmat`, `globe.fmat` and `puck.fmat`, fed by
  `setGlobe(material, globe)`. `materials_test.dart` checks that the copies
  are the same.

The fragment shaders discard the far side of the globe and the repeats of
the world. Low-zoom tiles are subdivided so that their straight edges follow
the sphere (`globeTileCells`: 32 cells per side up to zoom 2, 16 at 3–4, 8
at 5–6). `globe.fmat` draws an opaque body just under the map, which hides
what is behind the globe; it is left out when a ground layer (Google's
tiles) is the body. Frustum culling is off for bent nodes, because their
bounds are those of the flat map.

### 5.9 3D Tiles

* `tileset.dart`: the tile tree (`Tile3D`), bounding volumes
  (`BoxVolume`, `RegionVolume`, `SphereVolume`, with `distanceTo` in ECEF),
  transforms, and how a tile is put on the map.
* `implicit_tiling.dart`: implicit quadtrees and octrees, `.subtree` files.
* `tile_content.dart`: `decodeTile` reads `.b3dm`, `.i3dm`, `.pnts`, `.cmpt`
  and glTF into `TileContents` (models, instanced models, point clouds).
  `prepareGlb` rewrites a glb for the importer: it lifts a far root-node
  translation out of the file (`TileModel.gltfOffset`) so that 32-bit floats
  do not lose it, applies `CESIUM_RTC`, and reads the `copyright`.
* `draco_points.dart`: a Dart decoder for Draco point clouds (k-d tree
  encoding). It follows Draco's reference decoder (Apache-2.0), which is
  credited in `LICENSE`; code taken or ported from another project always
  gets such a credit. Draco *meshes* are decoded by flutter_scene's importer.
* `tile_selection.dart`: `TileSelection` walks the tree for one view and
  chooses the tiles to draw and to download, by screen space error, with
  stand-ins while finer tiles load and requests sorted coarse to fine.
* `tiles3d_renderer.dart`: `Tiles3DRenderer` runs the selection, downloads,
  builds nodes, evicts, handles Google sessions and credits, and is the
  ground surface when `isGround`.
  A session that ran out is renewed by loading the root anew, past the
  cache (`reloadHeader` in `cache/cache_control.dart`). Nested tilesets out
  of use are dropped beyond 256.
* `tile_uri.dart`: resolves the files a tileset or a `.gltf` file names,
  and passes the query of the base on to the same server only.
* `surface.dart`, `cutout.dart`, `trim.dart`: footprints and floors for
  replacing layers, and the work on the triangles inside them.
* `tile_reading.dart`, `mesh_work.dart`, `tile_meshes.dart`: what is done with a
  tile off the UI thread, see below.
* `timeline_renderer.dart`, `timeline_plan.dart`: many captures of a place, see
  below.
* Gaussian splats of a tile (`separateSplats` in `tile_content.dart`) take a
  way of their own, see 5.23.

**Off the UI thread.** The UI thread asks for files, hands bytes to isolates
and gives what comes back to the GPU. `Background.shared`
(`render/background.dart`) runs four pieces of work at a time; the areas a layer
clears and the trimming of tiles on the screen go before the reading of new ones.
On the web, which has no isolates, it runs them between two events.
`readTile` decodes a file and lays out its points and splats, `workOnMeshes`
does the rest with the triangles: projecting the vertices of a large tile,
trimming it for the layers above, and noting its heights for the ground. Such
functions are top-level and take plain numbers (`WorkMesh`, `MeshJob`). Only the
import of a glTF file by flutter_scene and the upload stay on the UI thread. A
trimmed tile replaces the untrimmed one when it is ready, so
the layers below follow a new cutout some frames late.

**Points.** `PackedPoints` lays a point out in 16 bytes: three floats for its
place in the frame of the tile and a float that holds a color of 24 bits.
`PointGeometry` draws them as instances of one square. (Four vertices of the
engine's layout and six indices took 312 bytes.)

**Captures over time.** `Tiles3DTimelineRenderer` has a `Tiles3DRenderer` for
every capture that is loaded or loading and is the `MapLayerHost` between it and
the map (`_Capture`). Only the node of one of them is visible. In every frame:

1. The capture that is asked for looks at the view. It is shown when it is
   complete, or covers the view and has waited for 0.25 s; otherwise the one on
   the screen goes on.
2. When it is there, the others load, in the order of `captureOrder` and as many
   as `capturesThatFit` in the memory: first something of every one, then all of
   any. Two of them look at the view in a frame, with six files on their way.
3. What is new of the hidden ones is drawn once, behind the camera and a few
   megabytes in a frame: the driver takes in a texture when it is first drawn,
   and would do that in the frame in which the capture is shown.
4. Captures beyond the budget are dropped, the farthest in the timeline first.
   What to load and what to drop go by the same order and the same sizes: a
   capture counts for at least what it takes now (`CaptureSize`), also after it
   was dropped. Otherwise one would be loaded and dropped in turns.

With `sharedGround`, `joinCutouts` makes one outline and one floor of those of
all captures, in an isolate, and the layers below are trimmed once. A capture
that is dropped keeps its outline, and one that is loaded again and has the same
(`sameCutouts`) changes nothing. The layers below read the cutouts before the
timeline draws its frame, so it `isLoading` for the frame that changes them.

**Placing a round-Earth model on a flat map.** A tile up to 2.5 km in
radius is placed as a rigid model: rotated to the local east-north-up frame
and scaled, with separate scales to the east and to the north, because Web
Mercator stretches the ellipsoid slightly differently in the two
directions (without it, tiles of a survey stand up to 0.7 % apart). A larger
tile is re-projected vertex by vertex (`isProjected`, `projectLocal`) and
baked into a new mesh; when the bake mirrors the mesh, its triangle indices
are reversed, because the engine decides facing by the determinant of the
transform. Unlit materials of projected tiles are swapped for `tiles3d.fmat`,
which can bend with the globe.

**Selection on a flat map.** Large tiles are culled by distance in ECEF, not
by their flat-map bounds, which are meaningless for a tile the size of a
continent. `TileSelection.probe` finds the height of the ground straight
under the middle of the view, so the camera finds the ground also when it
starts inside a mountain. It follows the tiles that the vertical line at that
place goes through (`TileVolume.isAt`), not a point at some height: a box is
flat, and the ground at the corner of a wide tile lies far below its middle.

**While a tile is missing.** A small move of the camera brings a tile into view
that is not there yet. What stands in for it is the nearest tile above it that
is loaded, which is much coarser: levels of the tree are skipped. For the ground
of the map (`isGround`) the loaded finer tiles are drawn as well and the coarse
one behind them (`TileSelection.behind`): its node is moved away from the eye and
enlarged by the same factor (`movedBehind`, 1.15 to 1.45 times the distance,
the coarser the further), so it looks the same and loses every depth test
against them. It shows in the gap only. In other tilesets, on the globe and for
splats the coarse tile replaces the finer ones until all are there: moved back,
it would vanish behind the map below. In a scripted walk with 24 small moves over
Google's tiles the background fell back to a few coarse tiles 10 to 13 times
before this, for 1 to 3 seconds in total, and not once since.

**Replacing layers below.** The outline of a tileset is the ground its
coarsest tiles cover: their triangles are rasterized into an occupancy grid
(256 cells across), which becomes rings with holes (`footprintOutlines`) and
a grid of floor heights (`FloorGrid`). A layer below that honors cutouts
runs its meshes through `pressMesh`: vertices inside the outline that stand
above the floor are lowered to just under it. Triangles are divided as finely as
the outline and the floor need it, so a divided one lies beside one that is
not; the new vertices on the side between them go down with that side
(`_DividedMesh.drops`), or the ground would tear there. `cutMesh`, which removes
triangles inside an outline (classified by their centroid), is used when a
cutout has no floor (`cutBelow`, or a model that cannot be read back).
Splats have no triangles: `splatGround` (`splats/splat_ground.dart`) makes a
mesh of level squares from those of all the coarsest tiles together, which then
goes the same way. A square lies where its splats, from the lowest one up,
keep half the light back; then things narrower than two fifths of the scan are
taken off the ground (a morphological opening).

### 5.10 Cache

`MapCache.client` is a caching `http.Client`; every fetcher in the package
takes a client, so caching needs no special code path. The key of an entry
is the URL without volatile parameters (`key`, `token`, `session`, the
signatures of presigned addresses, ...: `secretParameters` in
`tiles/url_privacy.dart`) and without its user part; a name that cannot be
decoded (`%FF`) is compared as written. Session tokens inside the answers of
Cesium ion are left out of the store. A request with `reloadHeader`
(`cache/cache_control.dart`) asks the server however fresh the entry is;
the cache takes that header off. An answer that cannot be written (a full
disk) is still given to the map. Region downloads note their errors with
addresses cut at their query.
`MapCacheStore` is the storage interface; entries can belong to named
regions, which protects them from eviction. `cache.download` works out the
URLs a list of layers needs for a `MapRegion` (tile pyramids per source,
sprites, elevation, a walk of 3D tilesets down to `detail`) and fetches them
through a client that tags the region. On the web the built-in file store is
a stub; the default is memory.

A request with a `Range` header (a part of a PMTiles archive) is stored
under its key with the range after a `#`, and its answer `206 Partial
Content` is kept like a `200`; `content-range` is among the kept headers.

### 5.11 Sky

`_updateSky` in `gpu_map.dart` runs every frame. The built-in sky is
flutter_scene's `GradientSkySource` behind the scene (`Scene.skybox`); its
colors come from `SkyColors` (`widgets/map_sky.dart`): zenith and horizon
from the `MapSky` or from the brightness of the land color, the lower half
in the land color, all of them blended into `spaceColor` by the globe's
`mix`. The same class works out the haze: the color the sky has in the
direction where the map ends (`viewport.horizonDistance` away). That color
goes to the layers as `MapFrame.haze` and into the fog of `flat.fmat`,
`extrusion.fmat` and `terrain.fmat`, so tiles fade into the sky they stand
in front of; image tiles fade out and uncover it.

A `MapSky.custom` sky has a lower half of its own. To hide it, the body of
the globe (`globe.fmat`, the flat world in the land color) is shown on the
flat map too, with fog toward `hazeColor`, and the far plane is pushed out
to 80 camera distances. While the map turns into a globe the gradient sky
takes over from the custom one.

The scene's tone mapping is linear, so sky colors come out as given.
Sky sources that expect a tone mapper (`PhysicalSkySource`) look flat.

### 5.12 Heatmap

A `HeatmapLayer` is an `ImageTileLayer`: `RasterTileRenderer` downloads its
vector tiles and asks the layer for a picture per tile. Because the heat of
a point reaches into the tiles around its own, the layer declares
`neighborhood: 1`, and the renderer hands `pictureWith` the bytes of the
nine tiles around each tile (downloaded once each, kept in a small cache).

`geometry/heatmap.dart` does the rest off the UI thread: it puts the weight
of every point into a grid of the tile plus a margin as wide as the radius
(a point in the margin of a tile's own data is skipped: it belongs to the
neighbor, which is there too), spreads the weights with a bell curve along
the rows and then along the columns, and maps the sum through a 256-color
ramp. The bell and its height are MapLibre's, so `heatmap-*` values of a
style mean the same here.

### 5.13 Features of 3D models and hit testing

The line of sight through a point of the screen (`MapViewport.rayThrough`)
is cast through the nodes of a 3D Tiles layer with flutter_scene's
`raycastNode`, which tests the triangles as drawn and returns the node, the
mesh and the triangle that was hit. `Tiles3DRenderer.hitTest` turns that
into a `Tiles3DHit`: the place and height from the hit point, the tile
from the node (`Expando`s map holder nodes to tiles and model nodes to
their file).

To name the feature, `tile_features.dart` reads, when a tile loads and the
layer keeps features:

* which feature every corner of every mesh belongs to: the `_BATCHID`
  attribute of a batched model, or the attribute an `EXT_mesh_features`
  set names (read from the accessor, or for a Draco-compressed mesh with
  the decoder of flutter_scene's importer, see `draco_mesh_ids.dart`);
* the property tables: the batch table of a `.b3dm` (JSON arrays and
  binary columns), or the tables of `EXT_structural_metadata` (numbers,
  vectors, strings, booleans, enums, arrays, with normalization, offset
  and scale, `noData` and `default`, and a schema in a file of its own,
  `schemaUri`).

The importer keeps no custom attributes, so ids and drawn meshes are
matched by order: the meshes of the file, node by node as the scene lists
them, against the meshes of the imported node tree. Before an id is used
the count of meshes and of the hit mesh's corners is compared; a mesh that
was re-projected or cut open no longer matches and tells no feature.

### 5.14 Own data as tiles

`MapData` projects its features once (`ProjectedFeature`: Mercator from 0
to 1) and is a `VectorTileSource.memory`: a source whose tiles come from a
function instead of a server (`TileSource.provider`; `TileFetcher` calls
it where it would download). For each tile that is asked for,
`sliceFeatures` (`data/data_tiles.dart`) cuts the features to the tile and
a buffer of 128 units around it (lines with Liang-Barsky, rings with
Sutherland-Hodgman), snaps them to the tile's grid of 4096, puts outlines
and holes the way the format wants them, and `encodeVectorTile`
(`mvt/vector_tile_writer.dart`) writes Mapbox Vector Tile bytes with one
unnamed layer. Every feature carries its place in the data as the property
`$index`, which is how a hit finds the `MapFeature` again. From there on
nothing knows that the tile was not downloaded: meshing in the isolate,
terrain draping, the globe, labels, stand-ins while zooming.

The features lie in runs with their bounds side by side
(`ProjectedFeatures`), so that those of a tile are found quickly, and a tile
is cut in turns of two milliseconds, between which frames are drawn.

Zoomed out, a tile is cut from features with fewer points. The first time a
line or a ring is simplified, `weighPoints` gives each of its points a
weight, once for all zoom levels (Douglas-Peucker, with the weight of a
point no greater than that of the one that split its stretch, so that the
error stays within the tolerance). A zoom level keeps the points that weigh
enough for `MapData.tolerance`; `maxZoom` keeps them all.

A `DataLayer` is a `VectorTileLayer` whose style is made from its data and
its style layers and kept (per data, by value of the style layers), since
the renderer tells styles apart by identity. `PolylineLayer`,
`PolygonLayer` and `MarkerLayer` make their features and style layers from
their shapes, one style layer per distinct look with a filter on a `look`
property, and keep the result (`ShapeMemo` in `layers/shape_memo.dart`) for
the last few lists of shapes and for as long as a map shows them.

Only the layers of a style go to the build isolate (`MapStyle.layersOnly`,
applied by `TileBuildJob`): a sprite sheet is a `ui.Image` and cannot be
sent, and a source in memory would drag the whole data along.

Lines are known as a whole here, which a tile server cannot offer. For every
point of a line `ProjectedFeature.of` notes how far along the line it is
(on the ground, `lineProgressOf` in `data/geodesy.dart`), after a
`geodesic` line was cut into steps of at most 0.25° along its great circles
(`greatCircleLine`, with longitudes that run on past ±180). `sliceFeatures`
makes every piece of such a line a feature of its own, with `$start` and
`$end`, the progress where the piece begins and ends (`clipLineAlong`);
within the piece the tile builder goes by the distance on the flat map,
unless points were left out of it: then `$along` holds the progress of each
point that is left, in base64.
Colors given per point travel as `$colors`: the stops of the piece in
base64, where of points closer together than a unit of the tile the first
is kept. A shape that reaches past the east or west edge of the world is
cut a second time, shifted by the width of the world, so that it shows on
the other side of the antimeridian as well.

Tiles carry the texts, numbers and booleans of the properties only
(`ProjectedFeature.of`). Lists and dates, such as the heights and times of
each point of a GPX track, are for the app: in tiles they would be written
again into every tile the feature crosses, and a `DateTime` cannot be
written at all.

**Readers of files** (`data/formats/`) turn a file into `MapFeature`s and
nothing more; from there on the data is like GeoJSON. They are written in
Dart from the specifications and use no package:

* `xml.dart`: a small XML reader for KML and GPX (elements, attributes,
  namespaces, text, character and entity references, CDATA; it skips
  comments, processing instructions and the document type, and does not
  validate). `decodeXmlBytes` decodes a file by its byte order mark or the
  encoding its declaration names. The readers match elements by their
  local name, so KML 2.0 to 2.3 and GPX 1.0 and 1.1 read alike.
* `zip.dart` and `inflate.dart`: the central directory of a zip archive,
  and a DEFLATE decoder (RFC 1951) for KMZ. The platforms' own decoders
  are `dart:io` on one side and an asynchronous stream of the browser on
  the other; this one is synchronous and the same everywhere.
* `flatgeobuf.dart`: reads the FlatBuffers tables of the header and the
  features itself (`_Table`), steps over the spatial index, and reads
  64-bit numbers in two halves, which also works on the web.
* `shapefile.dart`: records of the `.shp`, rows of the `.dbf`; rings are
  sorted into outlines and holes by their signed area and a
  point-in-polygon test.
* A read past the end of a buffer is a `RangeError` on native platforms
  and an `ArgumentError` on the web (the browser's error); the readers
  catch `ArgumentError`, of which `RangeError` is a kind, to leave a
  broken record out. `flatgeobuf.dart` checks a vector's length against
  the buffer before it makes the list. `inflate` makes room for the size a
  zip archive claims only up to what the data can make (1032 bytes of one)
  and 64 MiB, and grows from there.
* `crs.dart`: whether WKT (version 1 or 2) or an EPSG code describes
  longitude and latitude.
* `feature_parts.dart`: `FeatureParts` gathers the geometry of one feature
  of a file by kind (a `MapFeature` has one kind) and makes the lists of
  `elevations` and `times`.

Each reader is reached only from its `MapFeature.from...` and `MapData...`
entry points, so tree shaking leaves out the readers an app does not call.

### 5.15 Clusters and markers

`ClusterIndex` (`data/clustering.dart`) clusters the points of a `MapData`
the way Mapbox's supercluster does: from the deepest zoom up, every point
or cluster that is not taken yet takes all others within the radius (a
grid finds them), and becomes a cluster at their weighted center when they
are enough. Each zoom keeps its list of nodes; a cluster keeps its
children, from which the expansion zoom and the leaves follow. Tiles of
zoom z are cut from the nodes of zoom z, beyond the last cluster zoom from
the points themselves.

For `MapClustering.totals`, `MapData` hands the index the properties of
each point, and every cluster keeps one `ClusterStats` per property the
totals read: how many points have a number there, their sum, the least and
the greatest. A cluster made of clusters adds up the stats of its parts
and the values of the points that join it, so every total is that of the
points (a mean is the sum over the count, never a mean of means), and the
work is done once per cluster, not once per point and zoom.
`ClusterIndex.totalsOf` turns the stats into the totals, which
`clusterFeatures` writes before the properties every cluster has.

Markers are labels. `MarkerLayer` paints its distinct icons and three
sizes of cluster bubbles into a sprite sheet (`SpriteSheet.paint`,
synchronously) and makes symbol layers with `allowOverlap`. The label
pipeline (5.5) does the rest, with three changes that markers needed:
labels of one tile that look the same share one cell of the atlas (a tile
may hold thousands of pins and one picture of a pin); a layer with
`allowOverlap` is shown without asking whether there is room, and a tile
may have up to 8192 such labels (`buildLabelAtlas(maxOverlapping:)`),
beside the usual limit for the labels that must find room; `iconAnchor`
puts the anchor on the lower edge of the icon. Markers keep the labels of
the layers under them away through the shared placement (5.5), unless
`MarkerLayer.ignorePlacement` puts `ignorePlacement` on its symbol layers.

That is the way of a `MarkerLayer` with clusters (`VectorTileRenderer`).
Markers of opacity 0 are left out of its data. Its features carry `turn`
(`none`, `map`, `flat`), `rotation`, `opacity` (when below 1) and `sort`
(`zIndex × 200 − latitude`, the z order within ±40 000), and the layer
makes a symbol layer per anchor and turn that there is (`markers-bottom`, `markers-bottom-map`, `markers-center-flat`,
...), with `iconRotate` from `rotation`, the alignments of the turn, and
an `iconOpacity` and text colors that read `opacity`. Lying markers come
last in the style and so are drawn first, under the standing ones.

**Without clusters** (`MarkerLayer.createRenderer` gives a
`MarkerRenderer`, `render/marker_renderer.dart`; each renderer's
`canUpdate` refuses the other kind) the markers are one set of quads
that is updated in place:

* `MarkerSet` (`labels/marker_set.dart`, pure and tested without a GPU)
  keeps one entry per marker, in the order of the list: the pin, where it
  is drawn and where it glides from and to (normalized Mercator; across
  the antimeridian the short way, x may run past 0 or 1), its turn from
  and to, the glide's progress, the height of the ground, its fade, and a
  `LabelSprite` with a `LabelIcon` for the placement and hit tests. While
  no marker has a text, quad `i` is the icon of marker `i`; otherwise quad
  `2 i` is the icon and quad `2 i + 1` the text (empty when it has none).
  So a marker keeps its place in the streams (`LabelQuads`);
  the draw order is the order of the indices: by `zIndex`, then by where
  the marker goes (south in front: a glide does not change the order),
  then by place in the list, sorted with a radix sort (`sortedByKey`).
* `update` matches the new list to the entries by `MapPin.id`, else by
  place (an entry with an id is never taken by place), and writes only the
  markers that differ from their pin of before. Flags tell the renderer
  what to send: `rebuildNeeded` (a marker came or went, or the draw order
  changed: `MeshGeometry.rebuild`), else `positionsDirty`, `shapesDirty`,
  `directionsDirty`, `colorsDirty` (`update*` of one stream).
  `advanceGlides` moves gliding markers every frame (ease out over
  `glideSeconds`), their quads and their sprites, and sets
  `placementChanged`; `advance` (the placement's fade) writes `color.a`
  and uploads at once through `onColorsChanged`. A marker whose icon has
  no cell in the picture is left out: its quads are empty and its sprite
  has nothing to measure, so it is never shown, hit or in the way.
* Positions are scene units relative to an origin (`originX`, `originY`)
  that the renderer moves to the camera center (`rebase`) when the camera
  is further from it than 2^20 pixels or an eighth of the world: 32-bit
  floats then keep markers exact to a fraction of a pixel at any zoom. The
  node of the set stands at the origin's place in the scene, in the copy
  of the world nearest the camera.
* `MarkerAtlas` (`labels/marker_atlas.dart`) is the one picture of the
  icons (painted with `MarkerIcon.painter`) and the texts (the layer's
  label look, `MarkerTextStyle`) at the screen's pixel ratio, shelf-packed
  in the order icons (as they first come in the list), texts, up to 4096
  pixels a side; what does not fit is left out (`leftOut`), but counts as
  held, so that the same markers ask for no new picture (fewer icons, of
  which one was left out, do: they may all fit). The renderer says
  once per cause which markers it left out: those whose icon does not fit
  (not drawn), and those drawn without their text. It makes a new picture
  only when the markers need an icon, a text, a look or a pixel ratio it
  was not made for (`holds`), and gives the set the new markers once it
  is there: until then the set shows the markers as they were. A picture
  that fails is reported and not asked for again for the same icons,
  texts, look and ratio (`_failed`); other markers are tried. Its texture
  is made when the set is drawn, and then the picture lets go of its
  pixels (`releasePixels`).
* Every frame the renderer glides the markers, puts them on the ground
  (moving ones every frame; all of them when the ground is another one,
  and at most every 0.4 s while the view moves, the terrain loads or a 3D
  model's ground changes), sends what changed, sets the parameters of
  `label.fmat` as the vector layers do, and hands the set to the
  placement (`LayerLabels.add`), calling `changed()` after an update and
  a move of the origin at once, and at most every 0.08 s while markers
  glide and once more when they stop. `hitTest` and `featuresIn` measure
  the markers that the placement shows (`shown`), from the top of the
  draw order down; a hit's `feature` is a `MapFeature.point` whose id is
  the marker's place in the list the set draws, and whose pin
  `MarkerLayer.drawnPins` (an `Expando`) holds: `MarkerLayer.markerOf` and
  `dragFor` give that pin, also while the set still waits for the picture
  of a newer list. `didUpdateLayer` compares the list with a copy of the
  one the set took, so that a list changed in place is taken too.
  `isLoading` holds while the material loads, the set waits for its
  picture (not after it failed), or a marker glides; `MapLayerReady`
  comes when the set first shows markers, and again after the look of the
  labels changed.
* A drag that ends puts the dropped pin into `MarkerLayer.dropped` (an
  `Expando`): the pin the app gives in its place jumps there instead of
  gliding.

**Widgets as icons.** `pictureOfWidget` (`widgets/widget_picture.dart`)
draws a widget off screen with its own pipeline: a `RenderView` of the
view of the context (not composited into it) holds a
`RenderPositionedBox` (top left, loose constraints up to the size) and a
`RenderRepaintBoundary`; a `BuildOwner` of its own mounts the widget there
through a `RenderObjectToWidgetAdapter`. The widget is wrapped in what it
would inherit at the context (`InheritedTheme.captureAll`, `Directionality`,
`MediaQuery` with the picture's pixel ratio, `Localizations.override`,
`DefaultAssetBundle`), and in a `SizedBox` of `size` when one is given.
Each pass builds what is dirty, lays out and paints; while a `RawImage`
without an image is in the tree (an `Image` whose picture has not arrived:
its state rebuilds in this `BuildOwner` when it does), or the
`Localizations` has not built its child yet (it builds nothing until its
delegates have loaded, which some do asynchronously; a `Builder` under it
tells), it passes again every 16 ms, up to the timeout. A `GlobalKey` in
the tree is not found by `currentContext`, which looks in the app's
`BuildOwner`: widgets that rely on it (`Ink`) cannot be drawn (4.18). Errors that the widgets report while that
runs are kept (`FlutterError.onError` is swapped for the synchronous
passes only) and thrown, rather than drawn as an error widget. The
picture is `RenderRepaintBoundary.toImage` at the pixel ratio; then the
widget tree is unmounted (its states disposed), the render objects, the
pipeline owner and the focus manager are disposed. `MarkerIcon.fromWidget`
gives the picture as a `MarkerIcon.image` whose width is that of the whole
picture (its pixels over the ratio), so that it is drawn at its own
pixels. The paths that draw an icon (the sprite sheet of a layer with
clusters at 3 pixels per logical pixel, the picture of markers without
clusters and the atlas of labels at the screen's ratio, the picture under
the finger in a drag) draw it into its size in logical pixels on a canvas
scaled to their ratio, so a picture made at 2 or 3 pixels per logical
pixel keeps them.

### 5.16 What a tap hits on a vector layer

`VectorTileRenderer.hitTest` first looks at the labels on screen: for
every label that shows, `LabelPlacer.measure` gives the rectangles it
covers (the same arithmetic that places labels), and the last one drawn
that contains the point wins. The label's feature is found in the tile by
the label's style layer and its anchor (`findLabelFeature`), or by its
text for labels of lines and areas.

Otherwise the ground point under the tap (`screenToScene`, on terrain and
globe alike) selects the tile that is drawn there, the tile's bytes are
decoded again (the last eight decoded tiles are kept), and
`findFeatureAt` (`geometry/feature_query.dart`, pure and tested without a
GPU) goes through the style: buildings first, by cutting the footprint
with the piece of the line of sight between roof height and base height
(first crossing wins, nearest building wins); then the style layers from
the top down, fills by point in polygon, lines by distance against half
their width, circles against their radius, the latter two widened by five
pixels at the depth of the point. A line with an offset is tested where it
is drawn (`offsetLine`).

### 5.17 Materials

A `.fmat` file (`assets/materials/`) is a material description with GLSL
vertex and fragment blocks. `hook/build.dart` calls flutter_scene's
`buildMaterials`, which compiles them for the engine of the app that is
being built and writes the bundles to `flutter_scene_generated/`. A shader
bundle is only valid for the engine that built it, so nothing there is
committed or published.

| Material | Draws |
| --- | --- |
| `flat.fmat` | Fills and lines of a vector tile, contour lines |
| `extrusion.fmat` | Buildings |
| `label.fmat` | Labels, icons and markers: facing the screen, along lines, or lying on the ground, turned on the screen or with the map (5.5) |
| `raster.fmat` | Image tiles, hillshade, image overlays |
| `terrain.fmat` | The bare ground of a map with terrain |
| `points.fmat` | Point clouds (one instance of a square per point) |
| `tiles3d.fmat` | Unlit textured 3D Tiles that bend with the globe (sRGB to linear in the shader) |
| `globe.fmat` | The opaque body of the globe |
| `puck.fmat` | The location of the user (dot, accuracy circle, heading cone) |

Each file starts with a comment that lists its vertex streams. The builders
in `geometry/` and the materials share that layout; change both together.

`flat.fmat` has more to carry than its streams have room for, so some hold
two values (see its comment and the `pack*` functions of
`geometry/line_mesher.dart`): the dash and the gap in one number, the
offsets at two zooms in one, the trim slot and the progress in one. `uv1`
holds the slope beside a stroke on terrain, or the direction of a line's
offset; a patterned line carries its sprite rectangle in `color` and its
opacity where other lines carry their dashes. The material has seven
varyings of its own besides the seven of the engine; GLES 3 guarantees
fifteen.

### 5.18 PMTiles archives

`tiles/pmtiles.dart` reads version 3 of the
[specification](https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md),
written from it, not ported:

* `PMTilesHeader.parse` reads the 127 bytes of the header. Numbers of 64
  bits are put together from two 32-bit halves with `+` and `*`, because
  on the web an int is a double (exact to 2^53) and `<<` and `|` work on 32
  bits. Varints are read the same way. Values of 2^53 and more are refused
  (a `PMTilesException`), as are offsets and lengths of 2^53 and more in a
  directory. Directories and the metadata are read up to 16 MiB; a longer
  one is refused before it is requested. Errors of gzip (a
  `FormatException` of `dart:io`, an error of the browser) become a
  `PMTilesException`. `PMTilesFile.read` reads no further than the end of
  the file.
* `pmtilesTileId` gives a tile's id: the tiles of all zoom levels above,
  then its place on the Hilbert curve of its level. Up to zoom 26, where
  ids still fit 53 bits.
* `PMTilesDirectory.decode` reads a directory (count, delta-coded ids, run
  lengths, lengths, offsets with 0 for "right after the one before"), and
  `find` gives the entry of a tile: the last one with an id not above it,
  if its run covers the tile or it points to a leaf directory.
* `PMTilesReader` opens an archive with one read of its first 16 KiB
  (header, root directory, and the metadata when it lies there too), then
  walks from the root through up to three levels of leaf directories to the
  tile. Leaf directories are kept, 64 at most, the least recently used
  going first; a read of a directory or a tile that is under way is shared,
  so the tiles of a run and a tile asked for twice cost one request.
* The bytes come from `_HttpRanges` (range requests, with `Accept-Encoding:
  identity` on native platforms: some servers, GitHub Pages among them,
  send a part of the gzipped file otherwise, which cannot be unpacked
  alone; browsers do this by themselves), `_MemoryRanges` (bytes and
  assets) or `_FileRanges` (`pmtiles_file_io.dart`, one read at a time; a
  stub on the web). A server that ignores ranges and sends the whole file is
  asked nothing more. An `ETag` that changes between the parts means the
  file was replaced: the reader reads the new header and directories and
  asks again; when it changes again on that try, the read fails with a
  `PMTilesException` that says so.

`TileFetcher.resolve` opens the archive of a source with its own client
(the map's cache when there is one), checks that it fits the source
(`pmtilesProblem`) and resolves to a `ResolvedTileSource` with the archive;
`fetch` reads tiles from the open reader. An archive that cannot be shown
resolves to a source without tiles and is reported once.

### 5.19 Levels and floors

`style/levels.dart` reads level values (`levelsOf`): numbers, lists
separated by `;`, ranges of whole levels, each level once and in one form
(`1.0` and `01` are `1`), with a small cache because a tile repeats the
same few values. `Filter.onLevel` matches with it.

When a vector layer has `floors`, the build of each tile also lists the
levels of all features of the tile (`TileBuildJob.levelKey`,
`TileMeshData.levels`), off the UI thread like the meshes.
`VectorTileRenderer` keeps them per tile, and at the end of every frame
gives the levels of the tiles of the cover to the controller
(`reportFloorLevels`), which merges the layers and tells its listeners
only when something changed. The renderer listens to the controller: when
the level changes it takes `layer.effectiveStyle` again. `IndoorLayer`
makes a style per level (`style/indoor_style.dart`), kept per address,
level, language and font so that a level is always the same object. A new
style is a new generation of meshes, built from the downloaded bytes, with
the old ones as stand-ins until then (5.4).

indoor='s backend writes one feature per level: it splits lists, ranges
and `repeat_on` before it writes a tile, and the `level` of a feature is a
text such as `"0"`. For its tiles the filter compares one text; lists and
ranges are for data of your own. A vector layer whose style layers all
hide at the zoom of the view (indoor= before 17) downloads and draws no
tiles.

### 5.20 Feature state

`MapController` keeps the states per `TileSource` (equal sources share
them), keyed by source layer (null for all) and id, with a version and a
log of the ids that changed (`_FeatureStates`; the log keeps the last
4096 changes, beyond them every tile counts as changed). A style reads
states when a layer does (`StyleLayer.readsState`): its filter
(`Filter.readsState`, through `all`, `any` and `not`, or an expression
filter), or an expression of one of its values (`feature-state` in
`Expression.readsState`).

A tile of such a style is built with the states of its source
(`TileBuildJob.states`): `buildTileMesh` gives every decoded feature its
state (`MvtFeature.state`, by its id or `$index`) before the filters run,
and lists in `TileMeshData.stateIds` the features of the source layers
that state filters look at. Each mesh keeps the state version it was
built with. Every frame `_followStates` (`vector_tile_renderer.dart`)
compares it with the controller: a mesh whose features changed is taken
out of `_meshes` and kept in `_restated` as the stand-in of its key, so
the next frame builds the key again and draws the old mesh until then; a
mesh whose features did not change takes the new version. A mesh still
being built is looked at once it is ready, since its states may be older
than the change. `featureStatesChanged` on the controller asks the map
for that frame.

### 5.21 Expressions

`Expression` (`style/expression.dart`) is a sealed class of plain data:
the named constructors are `const` and redirect to small private classes
(`_Get`, `_Match`, ...), the generic one and `fromJson` make a `_Call` of
a name and arguments. Every kind answers `name` and `arguments`, the JSON
form after the operator, and equality and hashing work on those, with
literals written one way (a literal expression of a plain value is the
value, a color is `["rgba", r, g, b, a]`): `Expression.get('a') * 2`
equals `Expression.fromJson(['*', ['get', 'a'], 2])`. In the arguments a
plain list or map is a literal value; `match` labels, `step` and
`interpolate` stops, `let` names and the options of `format` and
`number-format` are kept as they are written. Being plain data, a style
with expressions goes to the build isolate as it is.

There is one evaluator (`style/expression_eval.dart`).
`compiledExpression` turns an expression once (cached in an `Expando`)
into a tree of closures over an `ExpressionScope` (the feature, or the
properties of one, its id, type and state, the zoom); compiling checks
the names and the numbers of arguments, which is how `Expression(...)`
and `fromJson` throw their `ArgumentError`, and notes whether the
expression reads the feature, the state or the zoom. Parts that read
neither the feature nor the zoom (nor which images there are, for a
`coalesce` of images) are worked out while compiling. Errors do not
throw, neither while compiling nor while a tile is built (a tile may have
thousands of features without the property a value reads): a closure
that fails returns a private sentinel and notes why in the scope;
`evaluate` turns that into an `ExpressionException`, the style values
into their fallback for that feature, filters into false. The closures
are written not to throw (numbers as doubles, messages that write NaN as
JavaScript's `JSON.stringify` does), and `_guarded` turns anything they
throw all the same into such a failure, so that one feature never breaks
its tile. The conversions are MapLibre's: `typeNameOf`, `stringOf`
(JavaScript's numbers), `colorOf` (colors, CSS texts, `[r, g, b, a]`).

An expression of a color is compiled once more, by
`compiledColorExpression` (`ZoomColor`, `FeatureColor`): there CSS color
texts among the outputs (of `case`, `match`, `step`, `coalesce`, `let`,
the expression itself) are read while compiling, as MapLibre reads them
for a color property, so `"hsl(35, 8%, 85%)"` costs no more per feature
than a `Color`. The outputs of `interpolate`, which can only be numbers or
colors, are read so in every expression. Elsewhere (texts, icon names,
`evaluate`) a text stays a text.

The tile builder resolves every value of a style layer once per tile:
`FeatureNumber(value, zoom)` and `FeatureColor(value, zoom)` are a
constant when the value does not depend on the feature, and otherwise
compile the expression; the loop over the features asks them only for the
features its filter lets through, and only when one of the layer's values
is per feature does it work out a look per feature (`_LineLook`,
`_CircleLook`, the color of a fill or a building). Widths, gaps, offsets
and radii are worked out at the style zoom and one closer (`w0`, `w1`),
as for zoom stops. Labels carry what differs per feature in a
`LabelLook` (size, colors, halo, icon size, rotation and opacity); the
atlas takes the layer's value where it is null, and labels of one look
share a cell as before. A turned icon takes the box around it in the
atlas and is drawn turned about its middle, or its tip for a bottom
anchor. The same values decide what taps and `renderedFeatures` find
(`feature_query.dart`: the width of each line, the height of each
building, `extrusionHeightsOf`) and which feature a label belongs to
(`labelTextOf` with the zoom of the tile).

`MapStyleJson` reads a value as before where it can (a constant, zoom
stops), and as an expression otherwise (`_expression`): functions of the
old syntax are turned into expressions first (`_legacyFunction`),
`{tokens}` of texts into `concat`. A value that depends on the feature is
allowed where the property can differ within a layer (`_perLayer` lists
those that cannot: those still split a layer into one per case, 4.5),
with the default of the specification as its fallback. Text fields that
show the first property a feature has (`{name}`, `["get", ...]`, a
`coalesce` of them) stay `textProperties`; others become
`SymbolStyle.text`, wrapped in a `coalesce` with `name:<language>` when a
language is asked for and they read a name. Icon names that are a token
template stay `iconImage`. Building heights that are a property, or one
that grows with the zoom, stay `heightProperty` (buildings rise here by
themselves); computed ones become `ExtrusionStyle.height`. A value that
is the same for every feature and zoom and fails is reported and takes
its default. A filter in the old syntax is read as before
(`_nativeFilter`); one written as an expression (MapLibre's
`isExpressionFilter` tells them apart) becomes the filters of the package
only where they decide exactly as MapLibre does (`_exactFilter`), and a
`Filter.expression` otherwise. Exact are comparisons of `["get", key]`,
`["geometry-type"]` or `["feature-state", key]` with a literal text,
number or boolean, `has`, `in` and `match` over literal lists, and `all`,
`any` and `!` of them. An expression that fails leaves the feature out
where a filter of the package would only be false, so comparisons that
can fail (`<` of a property that is no number) are exact only at the top
and inside `all`, not under `any` or `!`; `geometry-type` is `Point`,
`LineString` or `Polygon`, never `Multi...`, as MapLibre names the
features of vector tiles.

### 5.22 3D models

`ModelRenderer` (`render/model_renderer.dart`) keeps one entry per
`ModelSource` in use: the file is read (`readModelFile`: the asset, the
bytes, or a download with the layer's client, else the map's), a `.glb`
goes through `prepareGlb` of the 3D Tiles code (old materials, the
copyright) and `Node.fromGlbBytes`, a `.gltf` through `Node.fromGltfBytes`
with its files read by `GltfResources` (`readModelResource`): a name the
importer hands over (its percent-encoding undone) is a path next to the
`.gltf` file, or, with a scheme or a leading `//`, an address of its own
(`resolveModelResource`, which region downloads use too); the source's
headers go to the model's own server only (`modelResourceHeaders`). The
importer replaces a picture it cannot read with a placeholder and goes
on; `GltfResources` keeps the first failure and throws it after the
import, so the model fails as a whole: reported once, and tried again
with the growing delay when it was a download (an `http.ClientException`).
The importer's warnings are not printed once a file failed.
`LoadedModel.of` walks the node tree the importer made, from its root,
and takes for every mesh primitive its geometry, its material and its
transform in the model, and the corners and triangles of its geometry for
hits (`ModelShape`, `geometry/model_shape.dart`). A metal material (a
`metallicFactor` above 0, as glTF has by default) gets flutter_scene's
studio environment to reflect, because the map's even light has nothing
to mirror and would leave metal black.

All copies of a file are one `_Group`: an `InstancedMesh` per primitive
under a node with an `InstancedMeshComponent`, each with one instance per
copy. A model with a skinned or morphing mesh cannot be drawn instanced;
its group holds a clone of the imported node per copy. Every frame (the
scene's origin follows the camera) each copy is placed again and its
instance transforms are written in place
(`updateInstanceTransforms`): the placement times the primitive's
transform, multiplied in 64 bits and stored in 32. A copy that is not
drawn gets a matrix of zeros. Every node of a group has the render order
`ModelRenderer.renderOrder` (99999; `Node.renderOrder` is not inherited,
so the clones are walked): above the ground of every layer (`order * 10`
and the nine values above it) and under the overlays (from 100000). The
opaque parts of models are sorted by depth with the rest of the opaque
geometry all the same; their translucent parts, which write no depth,
are drawn after the translucent ground behind them (vector fills and
lines, image tiles) instead of under it, and before the labels. All model
layers share the value, so the translucent parts of all models are drawn
back to front together.

The renderer keeps a copy of `ModelLayer.models` and compares the list
with it in `didUpdateLayer` and at the start of every `frame`, `hitTest`,
`featuresIn` and drag (`_followModels`): models that are the same objects
are told apart with `identical`, others with `==`. So a list the app
changed in place is noticed too: the sources in use, the groups and their
copies follow it, and the renderer reads its copy from then on.

`placeModel` (`geometry/model_placement.dart`, pure and tested without a
GPU) does the placing: the place in the scene (`latLngToScene`), the
height of the ground there (`sceneHeightAt`, terrain or a 3D Tiles
ground; 0 for `AltitudeMode.sea`) plus the altitude times the
exaggeration, in scene units (`1 / metersPerUnit`), and the turn
(`modelOrientation`): mirrored in `x` first, since glTF is right-handed and
the scene is not, which leaves the front (`+z`) in the north, then roll about
the front, pitch about the right side and heading about the vertical. The scale is the
Mercator stretch times `scale`; with `minPixelSize` it grows until the
model's longest side covers that many pixels at the depth of its origin
(units per pixel grow with depth: `depth × unitsPerPixel / distance`). On
the globe the origin is bent with `MapGlobe.bend`, and the derivative of
the bend there (central differences) turns and sizes the model with the
ground around it, so it stands on the sphere at its true size.
`ModelPlacement.flatOf` takes a point of the drawn model back to the flat
map, for the place and height of a hit.

`hitTest` places every copy for the viewport it is given, casts the ray
of `rayThrough` into each copy's own coordinates (the inverse of its
placement), tests the box of the model, then the box and the triangles of
each part (Möller-Trumbore, both faces), and keeps the nearest. The
renderer that made a hit is kept in an `Expando`, so that
`ModelLayer.dragFor` reaches it: the drag holds the dragged copy at the
finger's place (`_Held`) until the app gives the layer new models after
the finger lifted, or for a few frames. The held model is found again in
new models by its value (at its old index first), else by its value but
its position, which the app may change during the drag; one that is not
found is let go, and the drag then changes nothing more.

The altitude of a hit is the height of the model's origin (scene height
over the exaggeration: the ground and the `altitude`, as exaggerated as
the terrain) plus the height of the point above the origin in scene
units, which the exaggeration does not stretch.

### 5.23 Gaussian splats

flutter_scene draws the splats (`SplatGeometry`, `SplatMaterial`): it projects
each to an ellipse on the screen and blends them after the opaque geometry, with
the depth test against it. The code in `lib/src/splats/` gets files into it, puts
them on the map and sorts them from back to front:

* `gltf_splats.dart` reads the splats of a glTF file. The importer of the
  engine does not know the extension and would draw them as points, so
  `separateSplats` and `importModel` take the splat primitives out of the
  file and give the rest to the importer. `GltfSplats` holds positions,
  scales, rotations, opacities, colors and spherical harmonics in the
  coordinates of the file, with the transforms of its nodes applied.
* `spz.dart` decodes SPZ, versions 1 to 3, from the format's reference
  implementation (MIT, credited in `LICENSE`). `splat_files.dart` tells the
  kinds of files apart (`SplatFile.of`) and reads them in an isolate;
  `.ply` and `.splat` files go through the parsers of the engine.
* `splat_placement.dart` (`placeSplats`) puts the splats of a tile on the
  flat map. A splat is an ellipsoid, not a corner of a triangle: its center
  is projected like a vertex, and its axes are turned and stretched by the
  linear part of the projection there. Its colors that depend on the
  direction of the view (`splatHarmonics`) are turned with it.
* `packed_splats.dart` packs the numbers for the GPU, drops splats that are NaN
  or infinite, and cuts the harmonics to what a texture holds, at most degree 2.
  It, `splat_set.dart` and `splat_sorter.dart` are the only files here that use
  internals of the engine.
* `splat_ground.dart` (`splatGround`) finds the ground of a scan, for the layers
  below it (5.9).
* `splat_hit.dart` (`hitSplats`) casts a line of sight through the
  ellipsoids and adds up their opacity from the front; the hit is where it
  is mostly opaque.
* `splat_sorter.dart` (`SplatSorter`) sorts. Two isolates serve all splats of the
  app and keep their places, so a sort sends a direction one way and the order
  the other way. (The engine starts an isolate per set and sends all places
  again each time.) On the web, which has no isolates, it sorts where it is
  called.
* `splat_set.dart`: a `SplatSet` is the splats of a tile or a model, on the GPU
  once for all copies. `OrderedSplats` draws them in the order of one view: the
  renderer tells it the direction in every frame (`lookAlong`), and it asks for
  a new order when that turned by about a degree. It draws nothing before the
  first order is there, and calls `onOrdered` when a new one is, which asks the
  map for a frame. A renderer whose splats wait for an order is `isLoading`, so
  a map at rest shows the last order and `MapRendered` waits for it. The same
  goes for splats that are still on their way to the GPU (`SplatSet.isOnGpu`):
  the engine draws none of them before their textures have landed.

In a tileset the splats of a tile are one node each, under the selection,
stand-ins and eviction of 5.9; tiles out of view are dropped earlier when
they hold more than 2 000 000 splats together. A model layer has a node per
copy, which share one `SplatSet`. Models turn, and the engine does not
turn the harmonics with a node, so their splats are read without them
(degree 0).

## 6. Developing

### 6.1 Setup

Install Flutter 3.47.6 or newer (stable works), then:

```sh
flutter pub get
cd example && flutter pub get
```

No code generation. The first `flutter run` or `flutter build` compiles the
materials through the build hook.

### 6.2 Checks

```sh
flutter analyze            # root
cd example && flutter analyze
flutter test               # root
cd example && flutter build web
```

All four are clean on `main`. On a computer with a GPU,
`cd example && flutter test integration_test -d windows` runs the example's
map in a window with simulated input (fingers, mouse, wheel); it needs the
network and is not part of CI. Lints are `flutter_lints`. Format with
`dart format`.

**CI.** `.github/workflows/ci.yml` runs on every push to `main`, on every
pull request and once a week (a new Flutter or a new version of a
dependency can break the package without a commit):

| Job | Checks |
| --- | --- |
| Test | Format, analysis and tests, on the newest stable Flutter and on the oldest one the pubspec allows. Reports the test coverage in the summary of the run and fails below 68 % (`dart tool/coverage.dart`, after `flutter test --coverage`). |
| Dependencies | Analysis and tests with the oldest versions of the direct dependencies that `pubspec.yaml` allows, and with the newest of all. `flutter pub publish --dry-run`. The points pub.dev will give (`pana`). |
| Build | Builds the example for the web, Android, Linux, Windows, macOS and iOS, which also compiles the materials with the shader compiler of each platform. |

`.github/dependabot.yml` asks for updates of the dependencies and of the
actions. `.github/workflows/demo.yml` puts the example on GitHub Pages
(<https://lukaspoque.github.io/flutter_gpu_map/>) after a push to `main`
that changes the package, the example or the tests (Pages is set to
"GitHub Actions" in the settings of the repository). It also puts
`coverage.json` there, written by `dart tool/coverage.dart --badge`: the
number that the coverage badge of the README shows.

### 6.3 Tests

Tests are in `test/`, one file per area. They test the logic that does not
need a GPU: camera and viewport math (padding included), globe math, tile
building from real tiles (`test/fixtures/`), style JSON, sprites, raster
sources, WMS and WMTS requests and their error reports, terrain grids,
hillshade, contours and their labels, 3D Tiles (tree, implicit tiling,
formats, selection, placement, footprints, pressing), Draco point clouds
(with an encoder in the test), the cache and downloads (with fake HTTP
clients), sky colors, fonts, circles, heatmaps (with a small vector tile
writer in the test), style documents, the features and property tables of
3D models (with glTF and b3dm files built in the test), and the widget's
fallback without Flutter GPU. Further: own data (GeoJSON, tile writer,
slicing, the layers made from shapes), lines (offsets, patterns,
gradients, colors per point, trims, great circles, GeoJSON sources of style
documents; `lines_test.dart`), clusters, their totals and markers, the
feature query, taps, hover and features in an area, feature states,
dragging markers and popups, gesture switches, a trackpad as Windows reports
it (`trackpad_test.dart`), the keyboard and semantics,
camera bounds (the whole view kept in at every bearing, with padding,
across the antimeridian and on the globe, against drags, flings, pinches,
the wheel, the keyboard and animations; `camera_bounds_test.dart`), the
world kept in view with padding, the idle event and the map's events,
controls, the location of the user, snapshots, PMTiles archives (with an
archive writer in
`pmtiles_test.dart`, written from the specification, and a server of
ranges), image overlays (the perspective map, its corners, the tiles a
picture lies on, its precision in 32-bit floats), the readers of files
(KML, KMZ, GPX, TopoJSON, FlatGeobuf, shapefiles; the zip archives,
FlatGeobuf files and shapefiles are written by small writers in the tests,
the DEFLATE data by `dart:io`) and indoor maps (levels, the level filter,
the floor controller and switcher, the indoor style, with tiles built in
the test), expressions (every operator with its conversions, missing
values and errors, `fromJson` and the constructors equal, `toJson` read
back; `expression_test.dart`; and what tiles, the label atlas, taps and
feature states make of them, with tiles built in the test;
`expression_tiles_test.dart`), the placement of the labels of all
layers together (`label_placement_test.dart`: upper layers first, markers
and `ignorePlacement`, contour heights giving way, when it places again,
with groups of labels that need no GPU), the markers that are updated in
place (`marker_set_test.dart`: only what changed is written, gliding and
the short way of a turn, jumps, ids, the draw order, opacity and fades,
a new origin, heights; the boxes and the shapes of turned and lying icons
as `measure` and `covers` see them; the picture of icons and texts at the
pixel ratio, and texts that do not fit) and moving markers on the map
(`moving_markers_test.dart`: `MapPin` by value, which renderer a layer
gets, a layer with clusters that turns, lays down and orders its markers
in tiles, taps, areas, gliding, a new picture and less motion through a
`MarkerRenderer` with a map of its own that needs no GPU, dropped pins),
widgets as icons (`widget_icon_test.dart`: the size and the pixel
ratio of the picture, the theme, text direction and localizations of the
context, waiting for an asset image and giving up on one that never
comes, errors, the widget unmounted, the picture sharp in the pictures of
markers), and 3D models (placement, the turn, sizes on the screen, the
globe, ray tests on shapes built in the test, loading once with a fake
loader, events, dragging, region downloads; `model_layer_test.dart`), and
Gaussian splats (SPZ, PLY and glTF files built in the test, files changed at
random, their place on the map, harmonics that turn with them, hits, and the
two layers with fake servers; `splats_test.dart`; the ground of a scan with a
block, a pit, a slope, stray splats and gaps; `splat_ground_test.dart`).
`tooling_test.dart` tests the scripts in `tool/`.

Also: retries (`retry_test.dart`), what the renderers load and when they try
again, with a fake server (`renderer_loading_test.dart`,
`terrain_loading_test.dart`, `tiles3d_loading_test.dart`), addresses and the
server a key goes to (`tile_uri_test.dart`), rules that hold for all
materials (`materials_test.dart`), the mirror between the map and the engine
(`world_space_test.dart`), the points left out of own data and their
error (`simplified_data_test.dart`) and when the map is drawn with
multisampling (`edge_smoothing_test.dart`, `motion_smoothing_test.dart`). The
work on 3D tiles in isolates (`mesh_work_test.dart`), the layout of points
(`packed_points_test.dart`) and captures over time: their order and budget, what
is shown while one loads, the joined ground, with a fake server
(`tiles3d_timeline_test.dart`).

The readers of files, the DEFLATE decoder and the PMTiles reader are also
fed bytes changed at random (seeded `Random`), and may throw only their
own exception (`FormatException`, `PMTilesException`). The test files
without `dart:io` (file readers, `wms_wmts_test.dart`,
`expression_test.dart`) also run in a browser:
`flutter test --platform chrome <file>`.

Practice:

* **Bug fix:** write the test that reproduces the bug first, see it fail,
  then fix.
* **New logic:** put it where it can be tested without a GPU (a pure
  function or class in `geometry/`, `terrain/`, `tiles3d/`, `camera/`), and
  keep the renderer thin.
* **Network:** tests never use the network. Pass a fake `http.Client`.
* After a change, list the edge cases it has and cover them.

What tests cannot see: shaders, draw order, anything on screen. See 6.5.

### 6.4 The example app

`example/lib/main.dart` is one screen with buttons for 2D, 2.5D and 3D
Tiles (the camera stays on the place), base maps, trail overlays, terrain,
hillshade, contours, dark theme, sample tilesets, and cache and offline
actions. Start parameters set the view. On the web they come from the URL;
elsewhere pass the same string as `--dart-define=MAP_QUERY=...`. On
Windows, from PowerShell or the Command Prompt, the string has to come from
a file (see below): `flutter.bat` runs through `cmd.exe`, which cuts the
command line at every `&`.

| Parameter | Values |
| --- | --- |
| `demo` | `flat`, `buildings`, `tiles3d` |
| `sky` | `0` none, `sun` with a sun, `sunset` a custom sky; see it with `pitch=80` |
| `haze` | `10,25`: where the map fades into the sky and where it ends, in camera distances |
| `font` | A font family for the labels, such as `Georgia` |
| `circles`, `heat` | `1`: dots on, or a heatmap of, the points of interest |
| `expressions` | `1`: values from feature properties on the vector map: buildings colored by their height (with `demo=buildings`), the names of major roads with their numbers ("Straße des 17. Juni (B 2)"), names of places sized by their rank |
| `document` | `demo`, or the URL of a style to read as a whole |
| `labels` | `0`: no names on Google's 3D Tiles |
| `shapes` | `1`: a route, an area with a hole and named places of the app's own |
| `lines` | `1`: lines of every kind over Berlin: a gradient, colors per point, two routes side by side (offsets), arrows (a pattern), a trim that moves, and flights along great circles (zoom out) |
| `file` | `kml`, `kmz`, `gpx`, `topojson`, `fgb`, `shp`: a small file of that format, made up for the example, read into `MapData` (places, paths and areas in the Tiergarten in Berlin); the camera fits it unless `lat` and `lng` are given |
| `image` | `1`: a plan painted by the app, on four skewed corners around the place the map starts at |
| `markers` | A number: that many markers on the GPU over Berlin; `cluster=0` shows them all, drawn without tiles. Every place has seats; a tap on a cluster shows their sum and the most in one place (`ClusterTotal`), then zooms in. The markers keep the names of the base map away (5.5) |
| `dots` | A number: that many small markers in made-up places around the cities of Europe, drawn without tiles and colored by how far from the city they are; see it with `demo=flat&theme=dark&lat=49&lng=7&zoom=4.4` |
| `badges` | `1`: 40 markers over Berlin whose icons are widgets: rounded badges with a symbol and a number on a short tail, each drawn once (`MarkerIcon.fromWidget`). A tap shows which |
| `vehicles` | A number: that many vehicles that drive along streets and around loops in Berlin, a `MarkerLayer` without clusters built again every second; they glide to each new place. Every fifth is a flat arrow on the street, two of five are upright arrows turned to their heading (the larger ones in front), one is a pin in one of three z orders (red over orange over grey; some with a label "Bus n"), one a half transparent green dot. A tap shows the vehicle's id |
| `ignore` | `1`: the markers of `markers` and the names of `shapes` leave the names of the base map under them alone (`ignorePlacement`) |
| `indoor` | `1`: the floors of Berlin's main station from indoor=, with a floor switcher; needs `INDOOREQUAL_API_KEY` |
| `bounds` | `1`: keeps the whole view over Berlin; `center`: only the center of the camera (`CameraBoundsMode.center`) |
| `padding` | `left,top,right,bottom` in pixels, e.g. `0,0,0,300`: a panel covers that part, the camera center moves to the middle of the rest |
| `gestures` | `flat`: no turning and tilting |
| `events` | `1`: prints when the camera comes to rest, and every map event (`controller.events`) |
| `probe` | `1`: prints what lies under the middle of the screen (hit test); `probe=x,y` asks about that point |
| `hover` | `1`: shows what the mouse is over in the line at the bottom (`onHover`) |
| `state` | `1`: the named places of `shapes` light up under the mouse and stay marked once tapped (feature state) |
| `drag` | `1`: the red widget marker and, with `markers`, the violet GPU marker on the Brandenburg Gate can be dragged |
| `popup` | `1`: a tap on the vector map opens a popup with what was tapped (`MapPopup`) |
| `models` | `1`: the Cesium Milk Truck (glTF sample model, © Cesium, CC BY 4.0) six times on Pariser Platz: facing different ways, one 25 m up leaning into a turn, one twice as large 60 m above sea level; the one in front of the Brandenburg Gate can be dragged; a tap prints the hit. The camera goes there without `lat` and `lng` |
| `splats` | `1`: a scan of a statue as Gaussian splats (18 MB, a sample of the SPZ format, © Niantic, MIT) on the field of Berlin's old airport; it can be dragged |
| `model` | Addresses of 3D models or splat files, separated by commas, shown side by side where the map starts; `up` lifts them (meters), `scale` sizes them |
| `location` | `1`: a made-up walk around the Tiergarten as the location of the user, with a locate button |
| `snapshot` | `1`: prints the size of a picture of the first view that is completely drawn |
| `features` | `1`: prints how many features of each style layer are drawn, whenever a view is drawn (`renderedFeatures`) |
| `ui` | `0`: the map without the buttons, for recordings |
| `lat`, `lng`, `zoom`, `pitch`, `bearing` | The camera |
| `base` | `vector`, `cyclingVector`, `osm`, `topo`, `cycle`, `humanitarian`, `wms` (the OpenStreetMap WMS of terrestris, `RasterTileSource.wms`) |
| `trails` | `hiking`, `cycling`, `mtb`, `riding`, `skating`, `slopes` |
| `theme` | `dark` |
| `terrain`, `hillshade`, `contours` | `1` |
| `style` | URL of a MapLibre style document |
| `tiles` | `google`, `city`, `dragon`, `trees`, `quadtree`, `octree`, `contents`, `splats` (a radio mast as Gaussian splats, a test file of CesiumJS, Apache 2.0) |
| `tileset` | With `demo=tiles3d`: the address of the `tileset.json` of another tileset |
| `timeline` | With `demo=tiles3d`: addresses of tilesets of one place at different times, separated by commas, the oldest first, with a slider to go through them (`Tiles3DTimelineLayer`) |
| `overlay` | A second sample tileset on top, same names |
| `google` | `key`: Google's tiles from Google's own server; with a token of ion they come through ion otherwise |
| `asset` | A Cesium ion asset id, put on top |
| `cut` | Meters: with `asset`, cuts a hole of that radius into the layers below, around the middle of the asset, instead of lowering them; `0` for a hole along the outline of the asset |
| `replace` | `0`: tilesets on top do not replace what is under them |
| `flat` | `1`: no globe |
| `download` | `1`: save the first view for offline use |
| `offline` | `1`: start with saved data only |
| `pmtiles` | `demo`: Florence from the Protomaps basemap, the sample archive of the PMTiles specification (ODbL); or the URL of an archive. Shown instead of the base map; the camera goes to it without `lat` and `lng` |

```sh
cd example
flutter run -d macos --dart-define='MAP_QUERY=demo=flat&hillshade=1&contours=1&lat=47.42&lng=10.98&zoom=13.5'
flutter run -d macos --dart-define-from-file=../.env \
  --dart-define='MAP_QUERY=demo=tiles3d&tiles=google&lat=52.5163&lng=13.3777&zoom=16.5&pitch=60'
```

On Windows put the string in a JSON file and pass it with
`--dart-define-from-file`, which can be repeated:

```powershell
'{"MAP_QUERY": "demo=flat&hillshade=1&contours=1&lat=47.42&lng=10.98&zoom=13.5"}' |
  Set-Content query.json
flutter run -d windows --dart-define-from-file=query.json --dart-define-from-file=../.env
```

### 6.5 Looking at a change

Anything that changes pixels has to be looked at in the running example:

1. Start the example with a `MAP_QUERY` that shows the change.
2. Wait for the data to load (seconds; Google's tiles up to ten).
3. Look at the window, or take a screenshot of it.
4. Read the log: the package reports failed requests with
   `debugPrint('flutter_gpu_map: ...')`.

Views worth checking after a change to shared code (viewport, materials,
tile cover): flat city at zoom 14, tilted city at zoom 16, globe at zoom 2
and in the transition (zoom 5–6.5), terrain with contours in the mountains,
Google's tiles at street level and at zoom 3, a tileset on top of another,
a view at pitch 80 for the sky and the haze, `document=demo` for every kind
of style layer at once.

Taps cannot be sent to the macOS window from a script; `probe=1` runs the
hit test under the middle of the screen and prints the result. On the
Android emulator `adb shell input tap x y` is a real tap.

A script can set the camera of the running example, to step through a
camera path and take a picture at every step:

* A debug build registers the extension `ext.gpuMap.camera` with the Dart
  VM service. `flutter run` prints the address of the service; call
  `<address>getVM` for the id of the isolate, then
  `<address>ext.gpuMap.camera?isolateId=<id>&lat=..&lng=..&zoom=..&pitch=..&bearing=..`.
* The web build has the JavaScript function
  `gpuMapCamera(lat, lng, zoom, pitch, bearing)`.

### 6.6 API keys

Google's Photorealistic 3D Tiles need a Google Maps Platform key with the
Map Tiles API; Cesium ion assets need an ion access token; indoor maps from
indoor='s server need its free API key. All are optional and only used by
the example.

```
# .env in the repository root; ignored by git
GOOGLE_MAPS_API_KEY=...
CESIUM_ION_TOKEN=...
INDOOREQUAL_API_KEY=...
```

Pass the file with `--dart-define-from-file=../.env`. Rules:

* Never commit a key, and never put one in a test, a comment or a document.
* Never print a key. The package drops the query of every URL it puts in
  an error or a log line: use `shownUri` for an address and
  `withoutSecrets` for a text (`tiles/url_privacy.dart`). Remove `key`,
  `session` and `access_token` values when copying logs.
* The cache never stores keys (see `MapCache.defaultKey`). Keep it so.

### 6.7 Working on materials

* Edit the `.fmat` file and run the example. Compile errors show in the
  output of `flutter run` / `flutter build`, not in `flutter test`.
* A vertex stage may rewrite `vertex.world_position`; that is how lines get
  their width, labels face the screen and the globe bends. It gets the corner
  and `vertex.camera_position` in the engine's world, where north is `-z`.
  `Mirrored` takes them to the coordinates of the map and the result back; the
  parameters are in those of the map. `materials_test.dart` checks it.
* `depth_test` is a setting of the translucent pass only. An opaque material
  with it is rejected at build time.
* Opaque draws are sorted by `Node.renderOrder`, translucent ones are drawn
  after all opaque ones. A translucent mesh cannot be put under an opaque
  one.
* The engine flips triangle winding when a node's transform has a negative
  determinant. A mesh baked through a mirroring transform needs its indices
  reversed.
* Colors in vertex streams are linear RGB (`render/color_space.dart`).
* A new ground material needs the `globe` and `globe_center` parameters and
  the `GlobeBend` block, or it will not follow the globe. Copy them from
  `raster.fmat` and call `setGlobe` every frame.
* A blended material writes `min(alpha, 0.9999)`, never an alpha of exactly 1:
  an Intel UHD chip draws such pixels at less than half the speed (6.12).
  `materials_test.dart` checks it.
* A new parameter has to be declared in the `parameters` list of the
  material and set through the material instance; each tile has its own
  instance.

### 6.8 Code conventions

* The public API is what `lib/flutter_gpu_map.dart` exports. Export a new
  public type there, with `show` when the file also holds internals.
* Every public class and member has a `///` comment that says what it is
  for, in plain words. Comments in code explain why, not what.
* Layer descriptions (`MapLayer` subclasses) are immutable and `const`
  where possible, like widgets. State lives in the renderer.
* Platform differences go through conditional imports with `_io`, `_web`
  and `_stub` files (`tiles/gunzip*.dart`, `cache/file_cache_store*.dart`).
  The package must compile for the web: no `dart:io` outside `_io` files.
* Heavy work (meshing, decoding) stays off the UI thread or is sliced.
* Errors from the network are reported once with `debugPrint`, retried with
  a delay, and never crash the map.
* A breaking change is marked `**Breaking:**` in `CHANGELOG.md` with the way
  back to the old behavior.

### 6.9 Documentation

| File | For | Style |
| --- | --- | --- |
| `README.md` | Users of the package | Short. Written in Simplified Technical English (ASD-STE100): short sentences, active voice, simple tenses, one instruction per sentence, one word for one meaning. Images in `doc/images/`. |
| `AGENTS.md` | Contributors | Complete. Sections 4 and 8 describe the package as it is; keep them in step with the code. |
| `CHANGELOG.md` | Users | One entry per change under `Unreleased`. |
| `example/README.md` | Users of the example | Buttons, start parameters, keys. |

The animation at the top of the README (`doc/images/tour.webp`) is an
animated WebP of 640 × 480 pixels; a GIF of the same frames is five times
as large. Its frames are pictures of the example with `ui=0`, taken one
by one while a script moves the camera (6.5), so every frame shows a map
that has loaded; its motion says nothing about the speed. The speeds in its
captions are measured on an RTX 3070 of a laptop, in new pictures (5.2):
200 000 markers with `benchmark/` (6.12), the bridge in the example itself, in a
profile build, a window of 1920 × 1080 pixels, while the camera turns around the
bridge with its tiles loaded. The bridge is the Stillwater Lift Bridge in Minnesota:
Gaussian splats trained from the photo set of Matt1Up (CC BY 4.0, credited in
the README and in the picture), without its water and haze, moved by 2 m to
Google's model, tiled by Cesium ion and shown on top of Google's 3D Tiles. The
scene before it is the same place without the scan.
`doc/images/splats_replace.webp` has the frames of these two scenes alone, for
the section about splats. `doc/images/timeline.webp` has ten pictures of the
Mud Creek landslide (USGS, public domain, cut into 3D Tiles for this) on top of
Google's 3D Tiles, one for each capture, taken with `look:` of
`benchmark/tool/run3d.dart`; the date, the slider and the credits are drawn on
them. `doc/social_preview.png` (1280 × 640) is the picture of the
repository in link previews: it is uploaded by hand in the settings of the
repository on GitHub.

The badges under the title of the README are drawn by shields.io, all in
its `flat-square` style: the newest version on pub.dev, the state of CI on `main`, the test
coverage (from `coverage.json` on GitHub Pages, see 6.2), the live demo and
the license.

README images are screenshots of the example app on macOS without the
title bar, 720 × 540 pixels (4:3), JPEG. Take a new one when the look of a feature
changes. Use public data only: no private captures or assets.

### 6.10 Git

* Branch from `main` for a feature (`feature/<name>`); merge when the checks
  pass.
* One commit per feature or fix. The subject is a sentence in the
  imperative that says what the commit does to the package, for example
  `Show the map as a globe when zoomed out`. Documentation changes that
  belong to several commits go in their own commit.
* Do not commit `.env`, `flutter_scene_generated/` contents or `build/`.
* `.pubignore` says what is left out of the package on pub.dev (the images
  of the README). pub reads it instead of the `.gitignore` beside it, so a
  new rule of `.gitignore` goes into both files; a test checks it.

### 6.11 Releases

A tag `v<version>` publishes that version: `.github/workflows/release.yml`
checks it, publishes the package to pub.dev and makes the release on
GitHub with the notes from the changelog.

1. Set `version` in `pubspec.yaml`.
2. In `CHANGELOG.md`, put the entries of `## Unreleased` under a new
   heading `## <version>` and leave `## Unreleased` empty.
3. Commit, and wait for CI on `main`.
4. `git tag v<version> && git push origin v<version>`.

`dart tool/release.dart check v<version>` tells beforehand whether the
tag, the pubspec and the changelog fit; the workflow refuses a tag that
does not. A version with a suffix (`1.0.0-beta.1`) becomes a pre-release
on GitHub.

Set up once:

* The first version of a package cannot be published by a workflow:
  publish it by hand with `flutter pub publish`.
* On pub.dev, on the Admin page of the package, switch on automated
  publishing from GitHub Actions for this repository with the tag pattern
  `v{{version}}`. pub.dev then trusts the workflow run of such a tag; no
  password or token is stored anywhere.
* Optional: in the settings of the repository, give the environment
  `pub.dev` required reviewers (and require that environment on pub.dev),
  so that every release waits for an approval.

A version that is published cannot be taken back, only retracted or
followed by a new one.

### 6.12 Performance

`benchmark/` is an app that shows one scene in this map or in
[flutter_map](https://pub.dev/packages/flutter_map), moves the camera along
the same path and writes how long the frames took. Its README says how to
run it and has the results. `tool/run.dart` runs all scenes in both maps,
each in a process of its own, `tool/run3d.dart` the scenes of 3D Tiles (a
flight over a city, captures on top of it, a time slider through twelve of
them) from a server with the speed of a real one, `tool/profile.dart` lists
the functions that take the time of the UI thread. Measure profile builds
only, on mains power, with nothing else running.

What to know before changing something for speed:

* Count new pictures, not frames (5.2, frames in flight). The benchmark does,
  and its times are those from one new picture to the next.
* A graphics card with little to do clocks itself down: the same scene ran at 85
  or at 156 pictures a second on the RTX card. Compare two builds in turns, not
  one after the other.
* Compare a picture before trusting a number. What is not drawn is fast.
* On a graphics chip in the processor the GPU is the limit: the pixels
  first (multisampling, 5.2), then the vertices. Count vertices before
  tuning Dart code.
* What a pixel costs can depend on its value. An Intel UHD chip takes more than
  twice as long to blend an alpha of exactly 1 than one of 0.9999, whatever the
  shader does otherwise: 10 000 lines went from 30 to 74 pictures a second, 50 000
  markers from 37 to 85. The reason is in the chip or its driver and not known;
  it was found by changing one line of a material at a time. The RTX card draws
  both alike.
* A static layer costs the UI thread next to nothing. Keep it so: compare
  by identity first, write only what changed, upload only the streams that
  changed.
* Garbage of large lists shows as single long frames. Reuse typed lists.

## 7. Recipes

**Add a ready-made raster source.** Add a constant or a factory to
`RasterSources` (`lib/src/tiles/raster_sources.dart`) with URL template,
`maxZoom`, `tileSize` and attribution. Add a case to
`test/raster_tiles_test.dart`. Mention the server's usage policy in the doc
comment.

**Add a style property.** Add the field to the style layer class
(`style/style_layer.dart`), use it in `geometry/tile_builder.dart` (and in
the material, when it is evaluated per frame), read it in
`style/style_json.dart` when MapLibre has the same property, and test both
(`tile_builder_test.dart`, `style_json_test.dart`).

**Add a layer type.** Create the description in `lib/src/layers/` (extends
`MapLayer`, immutable) and its renderer in `lib/src/render/` (extends
`MapLayerRenderer`). In the renderer: create nodes under `node`, set their
positions in `frame`, use `host.httpClient` for downloads, call
`host.requestFrame()` when new content arrives, return `attribution`, and
release everything in `dispose`. Set `Node.renderOrder` from
`groundRenderOrder` or `overlayRenderOrder`. For offline regions, teach
`cache/map_download.dart` which URLs the layer needs. Export the layer.

**Add a 3D Tiles content type or glTF extension.** Decode in
`tiles3d/tile_content.dart` (`decodeTile` dispatches on the magic bytes)
into `TileContents`. When the importer of flutter_scene does not know an
extension, rewrite the glb in `prepareGlb`. Test with a file built in the
test (`test/tiles3d_formats_test.dart` has helpers that build tile files).

**Change the globe.** Change `MapGlobe` and `GlobeBend` in all seven
materials that have it together, then run `test/globe_test.dart` and
`test/materials_test.dart` (which compares the copies) and look at zoom 2,
zoom 5.8 and a tilted view at zoom 4, with a vector map, an image map and
Google's tiles.

**Add a kind of shape layer.** Follow `PolylineLayer` in
`layers/data_layer.dart`: turn the shapes into `MapFeature`s with a `look`
property, make one style layer per look, and return both through
`_Shapes.of` (the layer comes first) so that equal lists are not cut again. Give the shape class
`==` and `hashCode` by value.

**Add a cache store.** Implement `MapCacheStore`
(`cache/map_cache_store.dart`); `MemoryCacheStore` in the same file is the
shortest complete example, and the store tests in
`test/map_cache_test.dart` show what a store has to do.

## 8. Limitations and known rough edges

* **Sky:** the built-in sky is a gradient with an optional sun; no clouds,
  stars or atmosphere around the globe. `PhysicalSkySource` of flutter_scene
  is made for a tone-mapped scene and looks flat grey in the map's linear
  one. Between zoom 5 and 6.5, tilted far, the land without tiles shows as
  a bright band under the limb of the half-formed globe.
* **Labels:** laid out by Flutter's text engine with fonts of the app or
  the platform; a style's glyph files are not used. Labels along streets
  lie level rather than on the slope of terrain. The labels of all layers
  are placed together, but by layer first: every label of an upper map
  layer comes before every label of a lower one, whatever their ranks,
  and the same name close by is left out within one layer only. An icon
  and its text are one label with one rectangle: MapLibre tests the two
  apart and can show the icon without its text (`text-optional`), which
  is not read. A label that ignores placement keeps none of its room,
  icon and text alike. The heights of contour lines always give way, even
  where the contour layer is the upper one. Custom layers cannot take part
  (`MapLayerRenderer.layerLabels` is internal): what they draw as labels
  is neither kept away nor keeps others away.
* **Style JSON:** a value that cannot differ within one layer here
  (caps, joins, dashes, patterns, fonts, placement, alignments, anchors)
  and depends on the feature is drawn as one layer per case, up to 48
  cases; beyond them some of its values take their default. A source whose
  layers a style draws in several goes becomes several map layers; their
  labels make room for each other by the order of the map layers, which
  is the order of the style. `text-overlap: cooperative` is read as
  `never`.
* **Expressions:** `collator`, `within`, `distance`, `accumulated`,
  `heatmap-density`, `line-progress` (outside `line-gradient`),
  `resolved-locale`, `is-supported-script`, `global-state` and `config`
  are not read. `number-format` ignores its `locale` (English). `format`
  is plain text: the fonts, sizes, colors and pictures of its sections are
  not drawn. `interpolate-hcl` and `-lab` mix colors like `interpolate`,
  and colors mix with straight alpha, not premultiplied. Expressions are
  not type-checked when they are read, only when they are worked out: a
  value that MapLibre refuses when it reads the style may work here. The
  zoom of an expression is that of the tile, with widths, offsets and
  radii going smoothly to the next zoom; a color that depends on the zoom
  in the middle of a feature expression changes at whole zoom levels.
  Text fields that work out several properties do not prefer the
  language asked for over the whole text: they show the name in that
  language alone where there is one. A heatmap's weight from an
  expression is not read. Which images there are is known to a
  `coalesce` of images in the icon names of tiles (`SymbolStyle.icon`)
  and to `evaluate(availableImages:)`; elsewhere every image counts as
  there. `icon-rotation-alignment` and
  `icon-pitch-alignment` are read for icons on points; icons along lines
  follow their line, and the text always faces the screen
  (`text-pitch-alignment`, `text-rotation-alignment` of points are not
  read). An icon on its line that turns (`icon-rotate`) or is translucent
  is drawn so into the picture of its label, with its text.
* **Circles** lie on the ground (MapLibre's face the screen). An outline is
  a second circle under the fill, so it shows through a translucent fill.
* **Heatmap:** painted per tile on the CPU. Beyond the deepest zoom of its
  tiles the heat is magnified with the map; its radius on screen changes by
  up to a factor of 1.4 between two zoom levels.
* **Terrain:** off by default. 3D Tiles are placed by ellipsoid height and
  do not follow it. Where layers of very different tile sizes meet, hairline
  gaps can show the background color, and so where tiles of two zoom levels
  meet in a tilted view: their ground comes from elevation tiles of
  different detail. A hillshade tile is shaded from its own elevation tile
  alone: its outermost pixels measure the slope toward the inside only.
  Terrain, hillshade and contours each keep their own copy of the elevation
  tiles.
* **3D Tiles features:** properties can be read (batch tables,
  `EXT_structural_metadata` property tables), not styled: a single feature
  cannot be colored or hidden. Not read: the batch table hierarchy, feature
  ids in textures, property textures and attributes, the older
  `EXT_feature_metadata`, feature ids in meshopt-compressed buffers, and
  the features of instanced models and point clouds. A model that was cut
  open by a layer above it, or re-projected (tiles wider than 5 km), is hit
  but tells no feature. The ids of Draco-compressed models are read with
  the decoder inside flutter_scene, which is not its public API
  (`tiles3d/draco_mesh_ids.dart`). No hit testing on the globe (below zoom
  6.5). IFC files have to be converted to 3D Tiles first.
* **3D Tiles:** Of Draco-compressed point clouds the k-d tree encoding is read
  (what tilers write), not the sequential encoding. A point takes 16 bytes on
  the GPU and is a square of four corners there, which a graphics chip in the
  processor feels from about a million points in view. A model that refers to
  other files (external `.gltf` buffers) is not followed by region downloads.
  In a tileset that is not the ground of the map, one missing tile makes the
  sharp ones beside it give way to a coarse one for a moment (5.9).
* **Replacing layers** works from above only, on a grid (a 256th of the
  tileset's width) read from its coarsest tiles: the layers below are
  lowered in steps of about a quarter of a meter along the outline, and by
  up to 3 m more than needed where coarse and fine tiles differ. Every tile is
  lowered by itself, so small cracks can show where two tiles meet. Their
  shading is not redone. Vector buildings and terrain are left as they are.
* **Google's 3D Tiles:** under Google's terms for the European Economic
  Area (in force since 8 July 2025), the Map Tiles API does not serve
  Photorealistic 3D Tiles to projects whose billing account has an address
  in the EEA: the request is answered with HTTP 403. See
  <https://developers.google.com/maps/comms/eea/map-tiles>.
  Of a vector layer only the labels stand on the
  model (`labelsOnly`); fills, lines, raster layers and terrain do not lie
  on it. A label takes the height of the model at its anchor, so a street
  name under trees stands on the tree tops. Far from the equator
  and zoomed far out, the model shows the stretch of the map projection
  until the globe takes over. Session renewal has not been observed in a
  long run.
* **Globe:** the caps beyond 85° north and south, where the tiles of the
  flat map end, are filled with the background color. Buildings, terrain
  relief, point clouds and lit 3D models are not bent; none of them shows at
  the zooms where the map is round. Some labels at the limb of the globe
  reach over space. No atmosphere or stars, only `spaceColor`.
* **Own data:** cut into tiles on the UI thread, in turns of two
  milliseconds: a million points of lines work, with a pause while the data
  is taken in. Many areas take much memory: 10 000 polygons about 1.3 GB,
  since each keeps its triangles for every tile that is loaded. A change of the data
  cuts everything again. A shape crosses the antimeridian only when its
  longitudes run on past ±180 (lines with `geodesic` do so by themselves);
  from 170 to -170 it goes the long way around the world, and one that
  runs more than once around it is drawn once more only.
  `PolylineLayer` and `PolygonLayer` compare all their points on
  every rebuild. Per-shape looks become one style layer each; shapes of one
  look are drawn together, not in list order across looks.
* **Lines:** offsets reach 127 pixels, and a line moved further than the
  buffer of its tiles reaches (16 pixels for data of the app) is cut at
  tile edges; on a turn sharper than about 140° the moved line takes a
  short cut, and on the inside of a tight bend a large offset folds over.
  On terrain a line with an offset lies level across its width, at the
  height of the ground where it is drawn at the zoom of its tile. A
  pattern is one picture per style layer, without dashes or gradients, and
  not mipmapped. Gradients and colors per point mix as light between
  corners at most an eighth of a channel apart, which is close to the mix
  of the style; `interpolate-hcl` and `interpolate-lab` mix like
  `interpolate`. Within the piece of a line in one tile that kept
  all its points the progress goes by the distance on the flat map, not on
  the ground: zoomed far out, a
  color or the end of a trim can sit a little off along the line. Eight
  trims per map layer (a `MapPolyline` with a border takes two); a tap
  still finds the hidden part of a trimmed line. A great-circle line over a
  pole stops where the map ends (85°), and between two points on opposite
  sides of the Earth the line stays straight.
* **Files:** read whole and at once, on the thread that calls the reader
  (`compute` moves a large file off the UI thread). Coordinates are taken
  as longitude and latitude; nothing is projected or converted between
  datums, so projected FlatGeobuf files and shapefiles are refused. Z and
  M values, and the altitude modes of KML, are not kept: everything lies
  on the ground. KML: no overlays, models, network links or regions; of a
  style only `LineStyle`, `PolyStyle` and `IconStyle` of the normal state,
  from the same document; icons stay addresses (the pictures in a KMZ are
  not read); entities that a document declares are not expanded;
  `gx:SimpleArrayData` is not read. KMZ: only stored and DEFLATE entries,
  no ZIP64 or encrypted archives. GPX: extensions (heart rate, colors) are
  not read. FlatGeobuf: the spatial index is not used, so a part of a file
  cannot be read over HTTP; curves, surfaces and triangles are left out.
  Shapefile: no MultiPatch; memo and binary fields of the `.dbf` are not
  read; code pages other than UTF-8, ISO-8859-1 and Windows-1252 are
  refused, and the code page mark inside the `.dbf` is not used. Feature
  ids come only from KML and TopoJSON.
* **Markers:** they always show and keep the labels of the layers under
  them away, but do not give way to the labels of the layers over them:
  those are drawn over the markers. A turned or lying marker keeps the
  box around its shape away, not its shape. A lying marker is sized in
  pixels at the middle of the view: further away it is smaller, closer
  larger, as the map is; its label stands under its anchor as if it stood
  upright. In a layer with clusters, markers do not glide, and `zIndex`
  orders the markers of one kind and anchor only: lying markers are drawn
  under standing ones, turned ones under those that are not turned, and
  pins (anchored at their tip) under dots, as each kind is a symbol layer
  of its own (anchor and alignments belong to a symbol layer, and a sort
  key orders within one layer, as in MapLibre). Without clusters, one
  picture holds the icons and texts of all markers, up to 4096 pixels a
  side: with thousands of different long labels some are drawn without
  their text, and with hundreds of different large icons (photos of 64
  pixels at 3 pixels per logical pixel: 400) the markers whose icons do
  not fit are left out; both are said once in the log. Matching by place in the list (markers
  without `MapPin.id`) makes a marker removed from the middle of the list
  let the ones after it glide to their neighbors' places. The picture of a
  dragged marker under the finger is turned as the marker is on the
  screen, but not laid on the ground. An icon made of a widget
  (`MarkerIcon.fromWidget`) is a still picture: it does not take taps of
  its own, animate or change with the theme; fonts loaded at run time are
  not waited for, and images and localizations only up to
  `imageTimeout`. It is drawn outside the app's `Material` (text needs
  `Material(type: MaterialType.transparency)` or a style of its own), and
  widgets that find their parts through a `GlobalKey` (`Ink`, so chips and
  `ListTile`) or need an `Overlay` (`Tooltip`) cannot be drawn.
  `MapMarker` widgets take no part in the placement: labels show under
  them. The clusters of a `MapData` are computed when its first tile is
  asked for. Totals of clusters are sums, minimums, maximums, counts and
  means of one property; MapLibre's `clusterProperties` can compute with
  expressions. A label shows a total as it is, a mean with all its digits.
  `MapStyleJson` reads GeoJSON sources without their `cluster` and
  `clusterProperties`.
* **Taps on vector layers:** a label of a line or an area is matched to its
  feature by its text and, among several of one name, by which of them lies
  under it. Buildings are flat-roofed prisms on a flat ground; on
  terrain with steep slopes a tap near a building's foot can miss it. No
  buildings are hit while the map is a globe. Circles are tested where
  they lie on the ground.
* **3D models:** no animations: a model is drawn at rest, skinned meshes
  in their bind pose. A model with a skinned or morphing mesh is drawn as
  a copy of its nodes per model instead of instanced. Every copy is placed
  again in every frame the map draws, on the UI thread: fine for some
  thousands of copies. A model stands on the ground at its origin only;
  it does not tilt with a slope. Models do not fade into the haze toward
  the horizon; they end where the map ends. Lights, cameras and the
  image-based light of a glTF file are left out; of
  `KHR_materials_variants` the default materials are shown. Metal reflects
  flutter_scene's studio environment, not the sky of the map. A tap tests
  the triangles at rest, also of a skinned mesh. Sea level on terrain is
  the zero of the elevation data; on a 3D Tiles ground it is the
  ellipsoid. A region download takes every file of a layer that comes
  from an address, whether or not a model stands in the region.
* **Gaussian splats:** a file or a tile holds at most 4 194 304 splats (one
  texture of the engine); a larger one fails with a `MapLoadError`. Flutter
  GPU has no compute shaders up to Flutter 3.50, so splats are sorted on the CPU, and their order
  follows a turning view some frames late. SPZ version 4, compressed `.ply` files (of
  PlayCanvas), `.sog`, `.ksplat` and splat extensions of glTF other than the
  two in 4.8 are not read. `KHR_gaussian_splatting_compression_spz_2` is a
  draft and may change. Colors depend on the direction of the view up to
  degree 2 (3 in the file) in 3D Tiles, and not at all in a `ModelLayer`.
  The engine blends splats as light, not in sRGB as the tools that train
  them do: thin splats look brighter in front of a bright map. Splats are
  sorted within a tile or a copy; tiles and copies among each other by their
  distance as a whole, so where two overlap the order can be wrong. They
  write no depth: labels and other translucent things do not hide behind
  them. They are not cut or lowered by the tilesets above them, are no
  ground for `isGround`, do not fade into
  the haze and do not bend with the globe. On the web they are decoded and
  sorted on the main thread, which stutters with large scans. On the web and
  on other platforms than Windows they have not been looked at. An Intel UHD
  chip draws half a million splats in view at 53 pictures a second and a
  million at 36; an RTX 3070 of a laptop draws two million at 146 and four
  million at 85, with about 1 GB of memory (`benchmark/`).
* **Image overlays:** one picture per layer, held whole in GPU memory up
  to `maxSize`, not cut into a pyramid of tiles: a scan larger than that is
  scaled down. Its edges are not smoothed. The corners must make a convex
  shape. Taps do not report the picture. Of a style document's sources,
  `image` is read; `video` and `canvas` are not.
* **Indoor maps:** one level at a time, flat on the ground: no floors
  stacked in 3D, and the 3D buildings of a map below stand over them. The
  built-in style marks places with dots and names, without icons (indoor='s
  sprite is not used), and leaves out indoor='s `heat` layer, which shows
  where indoor data is at lower zooms. The levels in view are those of the
  tiles in view, which reach beyond the screen (a tile of zoom 17 is some
  hundred meters wide); when they change and lack the level shown, the
  controller changes the level. `Filter.onLevel` reads one property: for
  `repeat_on` in data of your own add a second filter (`Filter.any`).
  Levels that are not numbers (`level=G`) are not read.
* **Camera bounds** keep the view in the area as it is looking straight
  down: a tilted view reaches past the area in the distance. Turning a
  view at the limit zooms in a little, and turning it back does not zoom
  out again. On the globe (below zoom 6.5) the view of the flat map is
  kept in: the bent map shows a little more around the edges, and space
  around the globe. `CameraBoundsMode.center` keeps the center inside
  only, and the edges of the view show the map around the area; use
  `minZoom` there against zooming out of it. Without bounds in `view`
  mode the edges of the world are kept out of view by the height of the
  widget along the screen, also when the map is turned: turned by 90°, a
  map wider than tall shows a little past the north or south edge of the
  flat world.
* **Padding:** with top padding the horizon comes into view at a lower
  tilt than about 72°, so `maxPitch` 60 without a sky no longer keeps it
  out. Dragging a `MapMarker` with an `altitude` in a tilted view, or on
  a map that is scaled by a transform, moves it a little away from the
  finger.
* **WMS and WMTS:** only Web Mercator (EPSG:3857, the
  `GoogleMapsCompatible` grid); custom projections are not supported yet.
  No GetCapabilities document is read. A WMS image has `tileSize` pixels
  also on dense screens (no `@2x`), and labels that the server draws are
  cut or repeated at the edges of the tiles, since every tile is a request
  of its own. A WMS error report shows only its code. A raster layer does
  not load a tile again while it is in view, so traffic overlays show the
  state of when their tiles were loaded.
* **Cache:** a key that a server writes into a TileJSON or tileset
  document is stored as part of that document. An answer 401 or 403 is not
  replaced by an old entry. Files on every platform but the web, where the built-in cache
  is in memory and gone with the page. A region download reads the layers
  the package knows; for custom layers pass their URLs.
* **PMTiles:** version 3 only; brotli and zstd compression and MapLibre
  Vector Tiles (MLT) are not read. Elevation (`ElevationSource`, terrain,
  hillshade, contours) cannot come from an archive. An asset is read into
  memory as a whole, and each layer opens its archive for itself. An
  archive replaced at the same address while parts of the old one are in
  the map's cache gives errors for the parts that are not (the cache
  answers with the old header): give a new version a new address, or set
  `maxAge`. The tile size of a raster archive is not read from its
  metadata. Tiles have no size limit: a broken tile length in a directory
  makes a range request for it (only directories and metadata are limited,
  to 16 MiB). Metadata larger than 16 MiB makes the archive unreadable.
* **Speed:** measured on Windows only (6.12). A vector map with fills that
  have no outline, buildings, terrain and the globe are drawn with
  multisampling, which a graphics chip in the processor feels. The first
  frame takes about 0.6 seconds on Windows, while the engine links its
  shaders (5.2). The map takes about 90 MB more memory than flutter_map.
* **Buildings:** `ExtrusionStyle.opacity` only shows (above 0) or hides
  them. **Point clouds** are not cut by the tilesets above them.
* **Not verified by hand:** pinch, twist and two-finger tilt with real
  fingers (the integration test simulates them on a real GPU), live drag on
  the globe, indoor maps from indoor='s server on screen.
