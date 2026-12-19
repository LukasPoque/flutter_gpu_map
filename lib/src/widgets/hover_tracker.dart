import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MouseCursor;

import '../layers/map_hit.dart';
import '../layers/map_layer.dart';

/// Keeps track of what the mouse is over in each layer that wants to know,
/// and tells the layers about it: where the mouse is while it is over them,
/// and once when it leaves.
@internal
class HoverTracker {
  final Map<MapLayer, MapHit> _over = {};
  List<MapLayer> _order = const [];

  /// Takes the hits of this moment, layer by layer from the bottom up, and
  /// calls [report] for every layer the mouse is over and every layer it
  /// has just left (with null).
  void update(
    Map<MapLayer, MapHit?> hits,
    void Function(MapLayer layer, MapHit? hit) report,
  ) {
    _order = hits.keys.toList();
    for (final MapEntry(key: layer, value: hit) in hits.entries) {
      if (hit != null) {
        _over[layer] = hit;
        report(layer, hit);
      } else if (_over.remove(layer) != null) {
        report(layer, null);
      }
    }
    // Layers that left the map are forgotten without a word.
    _over.removeWhere((layer, _) => !hits.containsKey(layer));
  }

  /// The mouse left the map: every layer it was over hears of it.
  void leave(void Function(MapLayer layer, MapHit? hit) report) {
    final left = _over.keys.toList();
    _over.clear();
    for (final layer in left) {
      report(layer, null);
    }
  }

  /// The cursor of the topmost layer the mouse is over that sets one.
  MouseCursor cursor(MouseCursor Function(MapLayer layer) cursorOf) {
    for (final layer in _order.reversed) {
      if (!_over.containsKey(layer)) continue;
      final cursor = cursorOf(layer);
      if (cursor != MouseCursor.defer) return cursor;
    }
    return MouseCursor.defer;
  }
}
