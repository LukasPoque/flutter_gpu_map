import 'package:flutter/painting.dart' show ImageProvider;
import 'package:http/http.dart' as http;

import '../geo/image_corners.dart';
import '../render/image_overlay_renderer.dart';
import 'map_layer.dart';

/// One picture lying on the map, placed by its four corners: a scanned
/// historic map, a floor plan, a drone photo, a weather chart.
///
/// ```dart
/// GpuMap(
///   layers: [
///     const VectorTileLayer(),
///     ImageOverlayLayer(
///       image: const AssetImage('assets/plan.png'),
///       corners: const ImageCorners(
///         topLeft: LatLng(52.5230, 13.3590),
///         topRight: LatLng(52.5290, 13.3880),
///         bottomRight: LatLng(52.5120, 13.3900),
///         bottomLeft: LatLng(52.5095, 13.3700),
///       ),
///       opacity: 0.8,
///     ),
///   ],
/// )
/// ```
///
/// The corners can be any four places that make a convex shape, so the
/// picture can be turned, stretched and skewed to fit the map;
/// `ImageCorners.bounds` puts it, north up, on a rectangle. Straight lines of
/// the picture stay straight on the map (a perspective transform, as in the
/// `image` sources of MapLibre).
///
/// The picture lies on the ground like an image tile: on the terrain, bent
/// with the globe, fading into the haze of the sky, between the layers
/// before and after it in the map's list.
///
/// [image] takes the picture from anywhere Flutter finds pictures: an
/// asset, a file, bytes in memory, or the network. [ImageOverlayLayer.url]
/// downloads it through the map's HTTP client instead, so that the map's
/// cache keeps it and `MapCache.download` saves it for offline use.
class ImageOverlayLayer extends MapLayer {
  /// Lays [image] on the map with its corners at [corners].
  const ImageOverlayLayer({
    required ImageProvider this.image,
    required this.corners,
    this.opacity = 1,
    this.maxSize = 4096,
    this.attribution,
  }) : url = null,
       headers = const {},
       httpClient = null,
       assert(opacity >= 0 && opacity <= 1),
       assert(maxSize > 0);

  /// Lays the picture downloaded from [url] (a PNG, JPEG or WebP file) on
  /// the map with its corners at [corners].
  ///
  /// The picture is downloaded with the map's HTTP client (`GpuMap.cache`)
  /// unless [httpClient] is given, with [headers] and a `User-Agent`.
  const ImageOverlayLayer.url(
    String this.url, {
    required this.corners,
    this.headers = const {},
    this.httpClient,
    this.opacity = 1,
    this.maxSize = 4096,
    this.attribution,
  }) : image = null,
       assert(opacity >= 0 && opacity <= 1),
       assert(maxSize > 0);

  /// The picture, for the default constructor; null for one from [url].
  final ImageProvider? image;

  /// The address of the picture, for [ImageOverlayLayer.url]; null for one
  /// from [image].
  final String? url;

  /// Extra HTTP headers for the download from [url], such as an
  /// `Authorization`.
  final Map<String, String> headers;

  /// The HTTP client for the download from [url]; null for the map's. The
  /// layer does not close a client it was given.
  final http.Client? httpClient;

  /// Where the corners of the picture go.
  final ImageCorners corners;

  /// How opaque the picture is, from 0 (invisible) to 1.
  final double opacity;

  /// The longest side, in pixels, a picture is kept at: a larger one is
  /// scaled down when it is read. GPUs take textures of 4096 pixels
  /// everywhere and of 8192 or more on most devices; a picture of 4096 by
  /// 4096 pixels takes about 90 MB of GPU memory.
  final int maxSize;

  /// A credit line for the picture, shown with the map's attribution.
  final String? attribution;

  @override
  MapLayerRenderer createRenderer() => ImageOverlayRenderer(this);
}
