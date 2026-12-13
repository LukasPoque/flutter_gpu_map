# flutter_gpu_map example

One screen with the three kinds of map the package draws: a flat vector map,
a 2.5D map with extruded buildings, and a 3D Tiles tileset on top of the
vector map.

The layers button switches the ground between the vector map and image maps
(OpenStreetMap, OpenTopoMap, CyclOSM, Humanitarian) and adds a hiking or
cycling route overlay. The mountain button turns terrain on, the sun button
hillshade, the waves button contour lines. In the 3D Tiles mode a menu
offers the free sample tilesets of the 3D Tiles repository: levels of detail,
instanced trees, a point cloud, implicit quadtree and octree, and a second
tileset that replaces the first where it stands.

```sh
flutter run -d chrome   # or any other device
```

On the web the view can be set from the URL, for example
`?demo=buildings&lat=40.7128&lng=-74.006&zoom=15.5&pitch=55&theme=dark` or
`?terrain=1&hillshade=1&contours=1&lat=47.42&lng=10.98&zoom=12&pitch=60`,
or `?style=https://tiles.openfreemap.org/styles/liberty` for a MapLibre
style. On other platforms
pass the same string at build time:

```sh
flutter run -d macos --dart-define='MAP_QUERY=base=topo&lat=47.42&lng=10.98&zoom=12'
```
