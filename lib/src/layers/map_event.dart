import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../camera/map_camera.dart';
import '../tiles/tile_fetcher.dart';
import '../tiles3d/tiles3d_renderer.dart' show TileRequestException;
import 'map_layer.dart';

/// Something that happened while a map loads its data: what
/// `MapController.events` reports.
///
/// ```dart
/// controller.events.listen((event) {
///   switch (event) {
///     case MapLayerReady(:final layer):
///       print('ready: $layer');
///     case MapRendered():
///       print('everything in view is drawn');
///     case MapLoadError(:final message):
///       print('failed: $message');
///   }
/// });
/// ```
///
/// Camera moves are not events of this kind: see `GpuMap.onCameraChanged`
/// and `GpuMap.onCameraIdle`.
@immutable
sealed class MapEvent {
  /// Const constructor for the subclasses.
  const MapEvent();
}

/// A layer has what it needs before it can draw: its tile source, its
/// style's sprite sheet, the root of its tileset.
final class MapLayerReady extends MapEvent {
  /// Creates the event for [layer].
  const MapLayerReady(this.layer);

  /// The layer as it was given to the map.
  final MapLayer layer;

  @override
  String toString() => 'MapLayerReady(${layer.runtimeType})';
}

/// Everything in view is drawn: no layer is waiting for data, content has
/// finished fading in, and the camera rests. Comes once each time the map
/// gets there, after the frame that shows it.
///
/// A tile that failed to load does not hold it back: it is reported as a
/// [MapLoadError] and retried later. While the camera follows a location
/// that moves, the camera does not rest.
///
/// Only a map that draws sends it: in widget tests, where Flutter GPU is
/// not available, it never comes.
final class MapRendered extends MapEvent {
  /// Creates the event for the view of [camera].
  const MapRendered(this.camera);

  /// The camera of the view that is drawn.
  final MapCamera camera;

  @override
  String toString() => 'MapRendered($camera)';
}

/// A download or the decoding of something the map loads has failed.
///
/// The map retries what failed on the network, with a growing delay; each
/// tile, source or file is reported once until it loads again. Addresses
/// and messages never contain the query of an address, where keys, tokens
/// and sessions are.
final class MapLoadError extends MapEvent {
  /// Creates the event.
  const MapLoadError({
    required this.message,
    this.layer,
    this.uri,
    this.statusCode,
  });

  /// The event for [error], with addresses cut short of their query.
  factory MapLoadError.of(Object error, {MapLayer? layer}) {
    final (message, uri, status) = switch (error) {
      TileRequestException() => (error.message, error.uri, error.statusCode),
      TileFetchException() => (
        error.message,
        error.uri,
        _statusIn(error.message),
      ),
      http.ClientException() => (error.message, error.uri, null),
      FormatException() => (error.message, null, null),
      _ => ('$error', null, null),
    };
    return MapLoadError(
      message: withoutSecrets(message),
      layer: layer,
      uri: uri == null ? null : _shown(uri),
      statusCode: status,
    );
  }

  /// What went wrong, in words.
  final String message;

  /// The layer the failure belongs to; null for the terrain of the map.
  final MapLayer? layer;

  /// The address that failed, without its query; null when the failure
  /// was not a download.
  final Uri? uri;

  /// The HTTP status of the answer, when there was one.
  final int? statusCode;

  @override
  String toString() =>
      'MapLoadError($message${uri == null ? '' : ', $uri'}'
      '${layer == null ? '' : ', ${layer.runtimeType}'})';
}

// The address without what may hold a secret: the query, the fragment and
// a user name with a password.
Uri _shown(Uri uri) => Uri(
  scheme: uri.scheme,
  host: uri.host,
  port: uri.hasPort ? uri.port : null,
  path: uri.path,
);

// An address inside a message: its scheme, a user part, the rest up to
// the query, and the query or fragment.
final _address = RegExp(
  r'([a-zA-Z][a-zA-Z0-9+.-]*://)(?:[^\s/?#@]*@)?([^\s?#]*)(?:[?#][^\s,)]*)?',
);

/// [text] with every address in it cut short of its user part, its query
/// and its fragment, where keys and tokens are.
@internal
String withoutSecrets(String text) =>
    text.replaceAllMapped(_address, (m) => '${m.group(1)}${m.group(2)}');

// The status of an answer, as the fetcher writes it: "HTTP 404".
int? _statusIn(String message) => int.tryParse(
  RegExp(r'\bHTTP ([1-5]\d\d)\b').firstMatch(message)?.group(1) ?? '',
);

/// Decides, frame after frame, when a view is completely drawn: the first
/// frame without anything loading after the map was busy or the view
/// changed.
@internal
class RenderTracker {
  bool _pending = true;

  /// Something changed that is to be drawn: the camera, the layers.
  void changed() => _pending = true;

  /// Called after each frame, with whether anything is still loading or
  /// moving. Returns whether this frame completes the view.
  bool frame({required bool busy}) {
    if (busy) {
      _pending = true;
      return false;
    }
    if (!_pending) return false;
    _pending = false;
    return true;
  }
}
