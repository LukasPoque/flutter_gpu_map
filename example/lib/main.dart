import 'package:material_ui/material_ui.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';

void main() => runApp(const ExampleApp());

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'flutter_gpu_map',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2B6CB0)),
      home: const MapPage(),
    );
  }
}

/// The three kinds of map this package draws.
enum Demo {
  flat('2D', Icons.map_outlined),
  buildings('2.5D', Icons.location_city),
  tiles3d('3D Tiles', Icons.view_in_ar);

  const Demo(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// What the ground is drawn from.
enum BaseMap {
  vector('Vector (OpenFreeMap)', null),
  cyclingVector('Vector, for cycling', null),
  osm('OpenStreetMap', RasterSources.osm),
  topo('OpenTopoMap', RasterSources.openTopoMap),
  cycle('CyclOSM', RasterSources.cyclOsm),
  humanitarian('Humanitarian', RasterSources.osmHumanitarian);

  const BaseMap(this.label, this.source);

  final String label;

  /// The image tiles of this map, or null for the vector map.
  final RasterTileSource? source;
}

const _brandenburgGate = LatLng(52.5163, 13.3777);

/// Keys for the services that need one. Keep them out of the source: put
/// `GOOGLE_MAPS_API_KEY=...` and `CESIUM_ION_TOKEN=...` in a file and run
/// with `--dart-define-from-file=<that file>`.
const _googleKey = String.fromEnvironment('GOOGLE_MAPS_API_KEY');
const _ionToken = String.fromEnvironment('CESIUM_ION_TOKEN');

/// What the 3D Tiles mode shows: Google's photorealistic model of the Earth
/// (with a key), or one of the free sample tilesets of the 3D Tiles
/// repository (Apache 2.0). The 1.0 samples stand near Philadelphia; the 1.1
/// samples have no place on the globe and are put there.
enum Tileset {
  google('Google photorealistic', ''),
  city('City blocks', '1.0/TilesetWithRequestVolume'),
  dragon('Dragon, levels of detail', '1.0/TilesetWithDiscreteLOD'),
  trees('Instanced trees', '1.0/TilesetWithTreeBillboards'),
  quadtree('Implicit quadtree', '1.1/SparseImplicitQuadtree', local: true),
  octree('Implicit octree', '1.1/SparseImplicitOctree', local: true),
  contents('Several contents', '1.1/MultipleContents', local: true);

  const Tileset(this.label, this.path, {this.local = false});

  final String label;
  final String path;

  /// Whether the tileset is a model in its own coordinates.
  final bool local;

  String get url =>
      'https://raw.githubusercontent.com/CesiumGS/3d-tiles-samples/main/'
      '$path/tileset.json';
}

const _sampleTilesetCenter = LatLng(40.0425, -75.6125);

/// Only the buildings of the vector map, to stand on an image map.
final _buildingsOnly = MapStyles.openFreeMap().copyWith(
  name: 'buildings',
  layers: [
    for (final layer in MapStyles.openFreeMap().layers)
      if (layer is ExtrusionStyle) layer,
  ],
);

class MapPage extends StatefulWidget {
  const MapPage({super.key});

  @override
  State<MapPage> createState() => _MapPageState();
}

class _MapPageState extends State<MapPage> {
  late final MapController _controller;
  late Demo _demo;
  late BaseMap _base;
  TrailKind? _trails;
  bool _dark = false;
  bool _terrain = false;
  bool _hillshade = false;
  bool _contours = false;

  /// A style read from a MapLibre style document (the `style` parameter).
  MapStyle? _jsonStyle;

  /// The tileset of the 3D Tiles mode, and one put on top of it that
  /// replaces it where it stands.
  Tileset _tileset = Tileset.city;
  Tileset? _overlay;

  /// A Cesium ion asset put on top of everything (a survey of a building,
  /// say), replacing what is under it.
  int? _ionAsset;

  /// Whether the tilesets on top replace what is under them (`&replace=0`
  /// turns that off, to compare).
  bool _replace = true;

  /// Keeps what the map downloads, in the app's own folder; null until it
  /// is open. `&offline=1` starts without the network, `&download=1`
  /// saves the first view for that.
  MapCache? _cache;
  bool _offline = false;
  bool _flat = false;
  String? _cacheStatus;

  @override
  void initState() {
    super.initState();
    // Optional start parameters. On the web they come from the URL:
    // ?demo=buildings&lat=40.7&lng=-74&zoom=15&pitch=60&bearing=20&theme=dark
    // &base=topo&trails=hiking&terrain=1&hillshade=1&contours=1
    // Elsewhere pass the same string with --dart-define=MAP_QUERY=...
    final query = {
      ...Uri.splitQueryString(const String.fromEnvironment('MAP_QUERY')),
      ...Uri.base.queryParameters,
    };
    double? number(String key) => double.tryParse(query[key] ?? '');
    _demo = Demo.values.asNameMap()[query['demo']] ?? Demo.flat;
    _base = BaseMap.values.asNameMap()[query['base']] ?? BaseMap.vector;
    _trails = TrailKind.values.asNameMap()[query['trails']];
    _dark = query['theme'] == 'dark';
    _terrain = query['terrain'] == '1';
    _hillshade = query['hillshade'] == '1';
    _contours = query['contours'] == '1';
    // &tiles=quadtree&overlay=dragon
    // &tiles=google&asset=<Cesium ion asset id>
    _tileset = Tileset.values.asNameMap()[query['tiles']] ?? Tileset.city;
    if (_tileset == Tileset.google && _googleKey.isEmpty) {
      _tileset = Tileset.city;
    }
    _overlay = Tileset.values.asNameMap()[query['overlay']];
    if (_ionToken.isNotEmpty) _ionAsset = int.tryParse(query['asset'] ?? '');
    _replace = query['replace'] != '0';
    _offline = query['offline'] == '1';
    // &flat=1 keeps the map flat when zoomed out, instead of a globe.
    _flat = query['flat'] == '1';
    _openCache(downloadView: query['download'] == '1');
    // &style=https://tiles.openfreemap.org/styles/liberty
    if (query['style'] case final url?) _loadStyle(url);
    final start = _cameraFor(_demo);
    final lat = number('lat'), lng = number('lng');
    _controller = MapController(
      camera: MapCamera(
        center: lat != null && lng != null ? LatLng(lat, lng) : start.center,
        zoom: number('zoom') ?? start.zoom,
        pitch: number('pitch') ?? start.pitch,
        bearing: number('bearing') ?? start.bearing,
      ),
    );
  }

  Future<void> _openCache({bool downloadView = false}) async {
    final cache = await MapCache.open(
      policy: _offline ? MapCachePolicy.cacheOnly : MapCachePolicy.cacheFirst,
      // Google's terms do not allow keeping its tiles.
      shouldCache: (uri) => uri.host != 'tile.googleapis.com',
    );
    if (!mounted) return;
    setState(() {
      _cache = cache;
      if (_offline) _cacheStatus = 'Offline: showing saved data only';
    });
    if (downloadView) {
      // Once the map knows its size.
      WidgetsBinding.instance.addPostFrameCallback((_) => _saveView());
    }
    if (_offline) {
      // Started offline: say what the cache could answer.
      Future<void>.delayed(const Duration(seconds: 10), () {
        debugPrint('Offline: ${cache.stats}');
      });
    }
  }

  void _setOffline(bool offline) {
    setState(() {
      _offline = offline;
      _cacheStatus = offline ? 'Offline: showing saved data only' : null;
    });
    _cache?.policy = offline
        ? MapCachePolicy.cacheOnly
        : MapCachePolicy.cacheFirst;
  }

  /// Saves what the map shows, and three zoom levels further in, for use
  /// without a connection.
  Future<void> _saveView() async {
    final cache = _cache;
    final bounds = _controller.visibleBounds;
    if (cache == null || bounds == null) return;
    final zoom = _controller.camera.zoom;
    final download = cache.download(
      'saved view',
      MapRegion(bounds: bounds, minZoom: zoom - 1, maxZoom: zoom + 3),
      layers: _layers,
      terrain: _terrain && !_photorealistic ? const MapTerrain() : null,
      // 3D Tiles as fine as the deepest zoom shows them: 16 pixels of
      // error there.
      detail:
          16 *
          WebMercator.metersPerPixel(
            _controller.camera.center.latitude,
            zoom + 3,
          ),
      highDpi: MediaQuery.devicePixelRatioOf(context) >= 1.5,
    );
    download.progress.listen((progress) {
      if (mounted && progress.done % 20 == 0) {
        setState(() => _cacheStatus = 'Saving: $progress');
      }
    });
    final result = await download.done;
    debugPrint('Saved the view for offline use: $result');
    for (final error in download.errors.take(3)) {
      debugPrint('  failed: $error');
    }
    if (mounted) setState(() => _cacheStatus = 'Saved: $result');
  }

  Future<void> _clearCache() async {
    await _cache?.clear(regions: true);
    if (mounted) setState(() => _cacheStatus = 'Cache emptied');
  }

  Future<void> _loadStyle(String url) async {
    try {
      final style = await MapStyleJson.load(
        url,
        httpClient: _cache?.client,
        onWarning: (warning) => debugPrint('style: $warning'),
      );
      if (mounted) setState(() => _jsonStyle = style);
    } on Exception catch (error) {
      debugPrint('Could not load the style $url: $error');
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  MapCamera _cameraFor(Demo demo) => switch (demo) {
    Demo.flat => const MapCamera(center: _brandenburgGate, zoom: 14.5),
    Demo.buildings => const MapCamera(
      center: _brandenburgGate,
      zoom: 15.8,
      pitch: 58,
      bearing: -20,
    ),
    Demo.tiles3d => const MapCamera(
      center: _sampleTilesetCenter,
      zoom: 18.2,
      pitch: 60,
      bearing: 25,
    ),
  };

  /// Whether [place] is where the sample tilesets stand.
  static bool _atSamples(LatLng place) =>
      (place.latitude - _sampleTilesetCenter.latitude).abs() < 0.03 &&
      (place.longitude - _sampleTilesetCenter.longitude).abs() < 0.03;

  /// Switches between the kinds of map without leaving the place: the
  /// camera keeps looking at the same point, and only tilts as far as the
  /// new kind needs to be seen.
  void _show(Demo demo) {
    final camera = _controller.camera;
    setState(() {
      _demo = demo;
      // Google's model is everywhere, so it is what shows this place in
      // 3D; the samples stand in one spot only.
      if (demo == Demo.tiles3d &&
          _googleKey.isNotEmpty &&
          !_atSamples(camera.center)) {
        _tileset = Tileset.google;
      }
    });
    switch (demo) {
      case Demo.flat:
        _controller.animateTo(pitch: 0);
      case Demo.buildings:
        if (camera.pitch < 30) _controller.animateTo(pitch: 55);
      case Demo.tiles3d:
        if (_tileset != Tileset.google && !_atSamples(camera.center)) {
          // Without Google's tiles there is nothing here in 3D: over to
          // the samples.
          _goToSamples();
        } else if (camera.pitch < 30) {
          _controller.animateTo(pitch: 55);
        }
    }
  }

  void _goToSamples() {
    final camera = _cameraFor(Demo.tiles3d);
    _controller.flyTo(
      center: camera.center,
      zoom: camera.zoom,
      pitch: camera.pitch,
      bearing: camera.bearing,
    );
  }

  /// Shows another tileset in the 3D mode; the samples are flown to.
  void _pickTileset(Tileset tileset) {
    setState(() => _tileset = tileset);
    if (tileset != Tileset.google && !_atSamples(_controller.camera.center)) {
      _goToSamples();
    }
  }

  Tiles3DLayer _tilesLayer(Tileset tileset) => tileset == Tileset.google
      ? const Tiles3DLayer.google(apiKey: _googleKey)
      : Tiles3DLayer(
          url: tileset.url,
          // The samples without a place on the globe are unit cubes: made
          // 60 m wide and put beside the tower.
          origin: tileset.local ? const LatLng(40.0420, -75.6131) : null,
          scale: tileset.local ? 60 : 1,
        );

  /// Whether the map is Google's model of the Earth, which needs no other
  /// ground under it.
  bool get _photorealistic =>
      _demo == Demo.tiles3d && _tileset == Tileset.google;

  /// Asks for a Cesium ion asset and puts it on the map.
  Future<void> _pickIonAsset() async {
    final text = TextEditingController(text: '${_ionAsset ?? ''}');
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cesium ion asset'),
        content: TextField(
          controller: text,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Asset id',
            helperText: 'Empty to take the asset off the map',
          ),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, text.text),
            child: const Text('Show'),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _ionAsset = int.tryParse(picked.trim());
      _flyToAsset = _ionAsset != null;
    });
  }

  bool _flyToAsset = false;

  void _onAssetLoaded(Tileset3DInfo info) {
    if (!_flyToAsset) return;
    _flyToAsset = false;
    _controller.flyTo(
      center: info.center,
      zoom: info.zoomToFit(600),
      pitch: 55,
    );
  }

  /// What the map draws, bottom layer first.
  List<MapLayer> get _layers => [
    if (_photorealistic)
      ...[]
    else if (_base.source case final source?) ...[
      RasterTileLayer(source: source),
      if (_demo != Demo.flat) VectorTileLayer(style: _buildingsOnly),
    ] else
      VectorTileLayer(
        style:
            _jsonStyle ??
            (_base == BaseMap.cyclingVector
                ? MapStyles.cycling(buildings3d: _demo != Demo.flat)
                : MapStyles.openFreeMap(
                    theme: _dark ? MapTheme.dark : MapTheme.light,
                    buildings3d: _demo != Demo.flat,
                  )),
      ),
    if (_hillshade && !_photorealistic) const HillshadeLayer(),
    if (_contours && !_photorealistic) const ContourLayer(),
    if (_trails case final kind? when !_photorealistic)
      RasterTileLayer(source: RasterSources.waymarkedTrails(kind)),
    if (_demo == Demo.tiles3d) ...[
      _tilesLayer(_tileset),
      // A later layer replaces the earlier ones where it stands.
      if (_overlay case final overlay?) _tilesLayer(overlay),
      if (_ionAsset case final asset?)
        Tiles3DLayer.ion(
          assetId: asset,
          accessToken: _ionToken,
          replaceBelow: _replace,
          onLoaded: _onAssetLoaded,
        ),
    ],
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: GpuMap(
        controller: _controller,
        cache: _cache,
        projection: _flat ? MapProjection.mercator : MapProjection.globe,
        terrain: _terrain && !_photorealistic ? const MapTerrain() : null,
        maxPitch: _terrain || _photorealistic ? 75 : 60,
        maxZoom: 24,
        layers: _layers,
        children: [
          const MapMarker(
            position: _brandenburgGate,
            alignment: Alignment.bottomCenter,
            child: Icon(Icons.location_on, color: Color(0xFFD32F2F), size: 40),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Material(
                  elevation: 2,
                  borderRadius: BorderRadius.circular(24),
                  child: SegmentedButton<Demo>(
                    showSelectedIcon: false,
                    segments: [
                      for (final demo in Demo.values)
                        ButtonSegment(
                          value: demo,
                          icon: Icon(demo.icon),
                          label: Text(demo.label),
                        ),
                    ],
                    selected: {_demo},
                    onSelectionChanged: (selection) => _show(selection.first),
                  ),
                ),
              ),
            ),
          ),
          if (_cacheStatus case final status?)
            SafeArea(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 28),
                  child: Material(
                    elevation: 2,
                    borderRadius: BorderRadius.circular(16),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Text(status),
                    ),
                  ),
                ),
              ),
            ),
          SafeArea(
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    _LayersButton(
                      base: _base,
                      trails: _trails,
                      onBase: (base) => setState(() => _base = base),
                      onTrails: (kind) => setState(() => _trails = kind),
                      offline: _offline,
                      onOffline: _cache == null ? null : _setOffline,
                      onSave: _cache == null ? null : _saveView,
                      onClear: _cache == null ? null : _clearCache,
                    ),
                    if (_demo == Demo.tiles3d)
                      _TilesetButton(
                        tileset: _tileset,
                        overlay: _overlay,
                        onTileset: _pickTileset,
                        onOverlay: (value) => setState(() => _overlay = value),
                        onIonAsset: _ionToken.isEmpty ? null : _pickIonAsset,
                      ),
                    _MapButton(
                      icon: _terrain ? Icons.terrain : Icons.landscape_outlined,
                      tooltip: 'Terrain',
                      onPressed: () => setState(() => _terrain = !_terrain),
                    ),
                    _MapButton(
                      icon: _hillshade
                          ? Icons.wb_sunny
                          : Icons.wb_sunny_outlined,
                      tooltip: 'Hillshade',
                      onPressed: () => setState(() => _hillshade = !_hillshade),
                    ),
                    _MapButton(
                      icon: _contours ? Icons.waves : Icons.waves_outlined,
                      tooltip: 'Contour lines',
                      onPressed: () => setState(() => _contours = !_contours),
                    ),
                    _MapButton(
                      icon: _dark ? Icons.light_mode : Icons.dark_mode,
                      tooltip: 'Light or dark map',
                      onPressed: () => setState(() => _dark = !_dark),
                    ),
                    _MapButton(
                      icon: Icons.explore_outlined,
                      tooltip: 'North up',
                      onPressed: () => _controller.animateTo(bearing: 0),
                    ),
                    _MapButton(
                      icon: Icons.add,
                      tooltip: 'Zoom in',
                      onPressed: () => _controller.zoomSmoothlyBy(1),
                    ),
                    _MapButton(
                      icon: Icons.remove,
                      tooltip: 'Zoom out',
                      onPressed: () => _controller.zoomSmoothlyBy(-1),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MapButton extends StatelessWidget {
  const _MapButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return FloatingActionButton.small(
      heroTag: tooltip,
      tooltip: tooltip,
      onPressed: onPressed,
      child: Icon(icon),
    );
  }
}

/// Opens a menu to pick the base map and a trail overlay.
class _LayersButton extends StatelessWidget {
  const _LayersButton({
    required this.base,
    required this.trails,
    required this.onBase,
    required this.onTrails,
    required this.offline,
    required this.onOffline,
    required this.onSave,
    required this.onClear,
  });

  final BaseMap base;
  final TrailKind? trails;
  final ValueChanged<BaseMap> onBase;
  final ValueChanged<TrailKind?> onTrails;

  /// Whether the map uses saved data only; the actions are null until the
  /// cache is open.
  final bool offline;
  final ValueChanged<bool>? onOffline;
  final VoidCallback? onSave;
  final VoidCallback? onClear;

  static const _overlays = [null, TrailKind.hiking, TrailKind.cycling];

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      menuChildren: [
        for (final map in BaseMap.values)
          RadioMenuButton<BaseMap>(
            value: map,
            groupValue: base,
            onChanged: (value) => onBase(value!),
            child: Text(map.label),
          ),
        const Divider(height: 8),
        for (final kind in _overlays)
          RadioMenuButton<TrailKind?>(
            value: kind,
            groupValue: trails,
            onChanged: onTrails,
            child: Text(
              kind == null ? 'No trail overlay' : '${kind.name} routes',
            ),
          ),
        const Divider(height: 8),
        MenuItemButton(
          onPressed: onSave,
          child: const Text('Save this view for offline use'),
        ),
        CheckboxMenuButton(
          value: offline,
          onChanged: onOffline == null ? null : (on) => onOffline!(on!),
          child: const Text('Offline: saved data only'),
        ),
        MenuItemButton(
          onPressed: onClear,
          child: const Text('Empty the cache'),
        ),
      ],
      builder: (context, controller, _) => _MapButton(
        icon: Icons.layers_outlined,
        tooltip: 'Map layers',
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}

/// Opens a menu to pick the sample tileset and one to put on top of it.
class _TilesetButton extends StatelessWidget {
  const _TilesetButton({
    required this.tileset,
    required this.overlay,
    required this.onTileset,
    required this.onOverlay,
    required this.onIonAsset,
  });

  final Tileset tileset;
  final Tileset? overlay;
  final ValueChanged<Tileset> onTileset;
  final ValueChanged<Tileset?> onOverlay;

  /// Opens the choice of a Cesium ion asset; null without an ion token.
  final VoidCallback? onIonAsset;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      menuChildren: [
        for (final value in Tileset.values)
          if (value != Tileset.google || _googleKey.isNotEmpty)
            RadioMenuButton<Tileset>(
              value: value,
              groupValue: tileset,
              onChanged: (value) => onTileset(value!),
              child: Text(value.label),
            ),
        const Divider(height: 8),
        CheckboxMenuButton(
          value: overlay != null,
          onChanged: (on) => onOverlay(on! ? Tileset.octree : null),
          child: const Text('Cubes on top, replacing what is under them'),
        ),
        if (onIonAsset != null)
          MenuItemButton(
            onPressed: onIonAsset,
            child: const Text('Cesium ion asset on top…'),
          ),
      ],
      builder: (context, controller, _) => _MapButton(
        icon: Icons.view_in_ar_outlined,
        tooltip: '3D Tiles samples',
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}
