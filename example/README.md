# flutter_gpu_map example

One screen with the three kinds of map the package draws: a flat vector map,
a 2.5D map with extruded buildings, and 3D Tiles. The buttons at the top
switch between them without leaving the place: the camera keeps looking at
the same point and only tilts as far as the new kind needs (with a Google
key the 3D mode shows Google's model of that place; without one it flies to
the sample tilesets). Zoomed out, the map is a globe; `flat=1` keeps it
flat.

The layers button switches the ground between the vector map and image maps
(OpenStreetMap, OpenTopoMap, CyclOSM, Humanitarian, OpenStreetMap from a
WMS) and adds a hiking or
cycling route overlay. The mountain button turns terrain on, the sun button
hillshade, the waves button contour lines. In the 3D Tiles mode a menu
offers the free sample tilesets of the 3D Tiles repository: levels of detail,
instanced trees, a point cloud, implicit quadtree and octree, and a second
tileset that replaces the first where it stands. With keys (see below) it
also offers Google's Photorealistic 3D Tiles and any Cesium ion asset on top
of them, replacing them where it stands.

```sh
flutter run -d chrome   # or any other device
```

The web build of this example, without keys, is online at
<https://lukaspoque.github.io/flutter_gpu_map/>.

On the web the view can be set from the URL, for example
`?demo=buildings&lat=40.7128&lng=-74.006&zoom=15.5&pitch=55&theme=dark` or
`?terrain=1&hillshade=1&contours=1&lat=47.42&lng=10.98&zoom=12&pitch=60`,
or `?style=https://tiles.openfreemap.org/styles/liberty` for a MapLibre
style. On other platforms
pass the same string at build time:

```sh
flutter run -d macos --dart-define='MAP_QUERY=base=topo&lat=47.42&lng=10.98&zoom=12'
```

On Windows that does not work from PowerShell or the Command Prompt:
`flutter` runs as `flutter.bat` through `cmd.exe`, which takes `&` for the
end of a command, so the app gets only the first parameter. Put the string
in a JSON file instead, for example `query.json`:

```json
{"MAP_QUERY": "base=topo&lat=47.42&lng=10.98&zoom=12"}
```

and pass the file:

```sh
flutter run -d windows --dart-define-from-file=query.json
```

`--dart-define-from-file` can be given more than once, for example for this
file and for the keys in `.env` (see below).

More start parameters:

| Parameter | Shows |
| --- | --- |
| `pitch=80` | The sky above the horizon. `sky=sun` adds a sun, `sky=sunset` is a sky of the app's own, `sky=0` none. |
| `font=Georgia` | The labels in a font of the app or the system. |
| `circles=1` | A dot on every point of interest (`CircleStyle`). |
| `expressions=1` | Values from feature properties (`Expression`): buildings colored by their height (with `demo=buildings`), the names of major roads with their numbers, names of places sized by their rank. |
| `heat=1` | A heatmap of the points of interest (`HeatmapLayer`). |
| `document=demo` | A style document read as a whole: image tiles, hillshade, heatmap, circles, labels, terrain and sky. `document=<url>` reads a style from the network. |
| `labels=0` | Google's 3D Tiles without the names of the vector map on them. |
| `shapes=1` | Data of the app's own: a route (`PolylineLayer`), an area with a hole (`PolygonLayer`) and named places from GeoJSON (`DataLayer`). |
| `lines=1` | Lines of every kind over Berlin: a boulevard from green to red (`gradient`), a ride colored by its speed (`pointColors`), two routes side by side on one street (`offset`), a street of arrows (`pattern`), a tour whose travelled part disappears behind a dot (`trim`), and flights along great circles (`geodesic`; zoom out). |
| `file=gpx` | A small file read into `MapData` and drawn with a `DataLayer`: `kml`, `kmz`, `gpx`, `topojson`, `fgb` (FlatGeobuf) or `shp` (a shapefile). The files are made up for the example and lie in the Tiergarten in Berlin. The KML file draws its lines and areas in its own colors; for the GPX file the bottom line shows the length, time and climb of the track. |
| `indoor=1` | The floors of Berlin's main station from indoor= (`IndoorLayer`), with a floor switcher on the right (`MapFloorSwitcher`). Needs a key, see below; without one the app says so. |
| `image=1` | A floor plan the app paints, laid on four skewed corners around the place the map starts at (`ImageOverlayLayer`). With `terrain=1` it lies on the mountains. |
| `markers=5000` | That many markers on the GPU over Berlin (`MarkerLayer`), in clusters; `cluster=0` shows every one. Every place has a number of seats; a tap on a cluster shows their sum and the most in one place (`ClusterTotal`). The markers keep the names of the map under them away. |
| `vehicles=200` | That many vehicles that drive through Berlin: a `MarkerLayer` without clusters that the app builds again every second. The vehicles glide to each new place. Flat arrows lie on the street, upright arrows turn to their heading, pins have three z orders (red over orange over grey), green dots are half transparent. A tap shows the vehicle's id. |
| `dots=200000` | That many small markers in made-up places around the cities of Europe, all drawn at once. The color tells how far a place is from the city. See it with `demo=flat&theme=dark&lat=49&lng=7&zoom=4.4`. |
| `badges=1` | Markers whose icons are widgets of the app: rounded badges with a symbol and a number on a short tail, each drawn once into a picture (`MarkerIcon.fromWidget`). |
| `ignore=1` | The markers of `markers=` and the names of `shapes=1` leave the names of the map under them alone (`ignorePlacement`): those names show under them again. |
| `bounds=1` | The whole view stays over Berlin (`cameraBounds`): the map shows nothing outside, and it zooms in where the area is smaller than the window. `bounds=center` keeps only the center of the camera over Berlin (`CameraBoundsMode.center`). |
| `padding=0,0,0,300` | A panel covers the lower 300 pixels; the camera center is in the middle of the rest (`GpuMap.padding`). Left, top, right, bottom. |
| `gestures=flat` | No turning and tilting (`MapInteractions`). |
| `events=1` | Prints when the camera comes to rest (`onCameraIdle`), and what the map loads: layers that are ready, views that are drawn, failed downloads (`controller.events`). |
| `probe=1` | Prints what lies under the middle of the screen, as a tap there would; `probe=x,y` asks about that point. |
| `hover=1` | Shows what the mouse is over in the line at the bottom (`onHover`). |
| `state=1` | The named places of `shapes=1` light up under the mouse and stay marked once tapped (`setFeatureState`, `Filter.state`). |
| `drag=1` | The red marker (a widget) and, with `markers=`, the violet marker on the Brandenburg Gate (on the GPU) can be dragged. |
| `popup=1` | A tap on the vector map opens a popup with what was tapped (`MapPopup`). |
| `models=1` | Six 3D models of a truck on Pariser Platz (`ModelLayer`), from one glTF file: the Cesium Milk Truck of the glTF sample models, © Cesium, CC BY 4.0. They face different ways; one stands 25 m up and leans into a turn; one is twice as large, 60 m above sea level. Drag the truck in front of the Brandenburg Gate. A tap shows what was hit. |
| `splats=1` | A scan of a statue as Gaussian splats on the field of Berlin's old airport (`ModelLayer` with an `.spz` file of 18 MB): the horned lizard of the [SPZ](https://github.com/nianticlabs/spz) samples, © Niantic, MIT. It can be dragged. |
| `tiles=splats` | With `demo=tiles3d`: a radio mast as Gaussian splats from 3D Tiles, a test file of CesiumJS (Apache 2.0). |
| `tileset=<url>` | With `demo=tiles3d`: the 3D Tiles tileset at that address of a `tileset.json`. |
| `timeline=<url>,<url>` | With `demo=tiles3d`: tilesets of the same place at different times on top of it, the oldest first, with a slider to go through them. |
| `model=<url>,<url>` | 3D models or files of Gaussian splats (`.glb`, `.gltf`, `.spz`, `.ply`, `.splat`), side by side where the map starts; `up=6` lifts them by 6 m, `scale=2` makes them twice as large. |
| `snapshot=1` | Prints the size of a picture of the first view that is completely drawn (`MapController.snapshot`). |
| `location=1` | A made-up walk around the Tiergarten as the location of the user (`UserLocationLayer`), with a button that makes the camera follow it. |
| `features=1` | Prints how many features of each style layer are drawn, whenever a view is drawn (`renderedFeatures`). |
| `ui=0` | Shows the map without the buttons, for recordings. |
| `haze=10,25` | Where the map fades into the sky and where it ends, in camera distances (5 and 9 without it). |
| `base=wms` | The ground from a WMS server: the free OpenStreetMap WMS of [terrestris](https://terrestris.de/en/products/free-osm-wms/), one GetMap image per tile in EPSG:3857 (`RasterTileSource.wms`). It is free up to a scale of about 1:25 000, so the app asks for zoom 14 at most and enlarges it closer in. |
| `pmtiles=demo` | A PMTiles archive instead of the base map: Florence from the Protomaps basemap, the sample archive of the PMTiles specification (ODbL, © OpenStreetMap contributors). `pmtiles=<url>` shows another archive: its header tells images from vector tiles, and the layers it lists pick the style. The camera goes to the archive unless `lat` and `lng` are given. |

A tap shows what was hit: on the vector map the style layer and the name
of the road, building or place; on the app's own data the line, area or
marker; in the 3D Tiles mode where a model was hit and, when the model
tells its features apart, the properties of the feature. A tap on a
cluster zooms in; on a cluster of markers it first shows how many places
and seats the cluster holds.

## Keys

Google's Photorealistic 3D Tiles need a Google Maps Platform key with the
Map Tiles API enabled or an ion access token (which comes first when there
are both; `google=key` turns that around), Cesium ion assets an ion access token, indoor maps a
free key of [indoor=](https://indoorequal.com). Put them in a file that
stays out of version control (the repository ignores `.env`):

```
GOOGLE_MAPS_API_KEY=...
CESIUM_ION_TOKEN=...
INDOOREQUAL_API_KEY=...
```

and hand it to the build:

```sh
flutter run -d macos --dart-define-from-file=../.env \
  --dart-define='MAP_QUERY=demo=tiles3d&tiles=google&lat=52.5163&lng=13.3777&zoom=16.5&pitch=60'
```

`tiles=google` starts on Google's tiles, `asset=<id>` puts a Cesium ion
asset on top (a mesh, a point cloud or Gaussian splats), `cut=<meters>` cuts
a hole of that radius into what is under it instead of lowering it, and `replace=0` leaves
what is under that asset in place, to compare. Without the keys the menu entries are left
out.

`indoor=1` starts in Berlin's main station at zoom 18 (unless `lat`, `lng`
and `zoom` say otherwise), on a map without 3D buildings:

```sh
flutter run -d macos --dart-define-from-file=../.env --dart-define='MAP_QUERY=indoor=1'
```

## Cache and offline use

The app keeps what it downloads in its support folder (`MapCache.open()`),
except Google's tiles, whose terms do not allow it. The layers menu saves
the current view, three zoom levels deep, for offline use, switches to
offline (saved data only) and empties the cache. `download=1` saves the
first view at start, `offline=1` starts offline:

```sh
flutter run -d macos --dart-define='MAP_QUERY=demo=buildings&terrain=1&lat=47.2692&lng=11.4041&zoom=13&download=1'
flutter run -d macos --dart-define='MAP_QUERY=demo=buildings&terrain=1&lat=47.2692&lng=11.4041&zoom=14.5&offline=1'
```
