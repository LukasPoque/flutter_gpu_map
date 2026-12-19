import 'dart:convert';
import 'dart:typed_data';

import '../../geo/lat_lng.dart';
import '../map_feature.dart';
import 'feature_parts.dart';

/// Reads a TopoJSON topology, as text or already decoded; see
/// `MapFeature.fromTopoJson`.
List<MapFeature> readTopoJson(Object topoJson, {String? object}) {
  final Object? json = topoJson is String ? jsonDecode(topoJson) : topoJson;
  if (json is! Map || json['type'] != 'Topology') {
    throw const FormatException('Not TopoJSON: no object of type Topology');
  }
  final objects = json['objects'];
  if (objects is! Map) {
    throw const FormatException('TopoJSON: the topology has no objects');
  }
  final arcs = json['arcs'] ?? const <Object?>[];
  if (arcs is! List) {
    throw const FormatException('TopoJSON: the arcs are not a list');
  }
  final reader = _TopologyReader(json['transform'], arcs);
  if (object != null) {
    if (!objects.containsKey(object)) {
      throw FormatException(
        'TopoJSON: the topology has no object named "$object"; '
        'it has ${objects.keys.join(', ')}',
      );
    }
    reader.feature(objects[object], null, null);
  } else {
    for (final value in objects.values) {
      reader.feature(value, null, null);
    }
  }
  return reader.out;
}

class _TopologyReader {
  _TopologyReader(Object? transform, List<Object?> arcs) {
    if (transform is Map) {
      final scale = transform['scale'], translate = transform['translate'];
      if (scale is List &&
          translate is List &&
          scale.length >= 2 &&
          translate.length >= 2 &&
          [...scale.take(2), ...translate.take(2)].every((v) => v is num)) {
        _quantized = true;
        _scaleX = (scale[0] as num).toDouble();
        _scaleY = (scale[1] as num).toDouble();
        _translateX = (translate[0] as num).toDouble();
        _translateY = (translate[1] as num).toDouble();
      }
    }
    _arcs = [for (final arc in arcs) _arc(arc)];
  }

  final out = <MapFeature>[];

  var _quantized = false;
  var _scaleX = 1.0, _scaleY = 1.0, _translateX = 0.0, _translateY = 0.0;

  /// The arcs as longitude and latitude, interleaved; null where broken.
  late final List<Float64List?> _arcs;

  Float64List? _arc(Object? arc) {
    if (arc is! List) return null;
    final out = Float64List(arc.length * 2);
    num x = 0, y = 0;
    for (var i = 0; i < arc.length; i++) {
      final position = arc[i];
      if (position is! List || position.length < 2) return null;
      final px = position[0], py = position[1];
      if (px is! num || py is! num) return null;
      if (_quantized) {
        // Delta-encoded: each position is the step from the one before.
        x += px;
        y += py;
        out[i * 2] = x * _scaleX + _translateX;
        out[i * 2 + 1] = y * _scaleY + _translateY;
      } else {
        out[i * 2] = px.toDouble();
        out[i * 2 + 1] = py.toDouble();
      }
    }
    return out;
  }

  /// Reads the geometry object [value] as a feature; members of a
  /// collection without properties of their own take [properties] and
  /// [id] of the collection.
  void feature(Object? value, Map<String, Object?>? properties, Object? id) {
    if (value is! Map) return;
    final own = value['properties'];
    final featureProperties = own is Map
        ? {for (final entry in own.entries) '${entry.key}': entry.value}
        : properties;
    final featureId = value['id'] ?? id;
    if (value['type'] == 'GeometryCollection') {
      final members = value['geometries'];
      if (members is List) {
        for (final member in members) {
          feature(member, featureProperties, featureId);
        }
      }
      return;
    }
    final parts = FeatureParts();
    _geometry(value, parts);
    parts.addTo(out, featureProperties ?? const {}, id: featureId);
  }

  void _geometry(Map<Object?, Object?> value, FeatureParts parts) {
    final arcs = value['arcs'];
    switch (value['type']) {
      case 'Point':
        if (_position(value['coordinates']) case final point?) {
          parts.points.add(point);
        }
      case 'MultiPoint':
        final coordinates = value['coordinates'];
        if (coordinates is List) {
          for (final position in coordinates) {
            if (_position(position) case final point?) parts.points.add(point);
          }
        }
      case 'LineString':
        if (_line(arcs) case final line?) parts.addLine(line);
      case 'MultiLineString':
        if (arcs is List) {
          for (final indexes in arcs) {
            if (_line(indexes) case final line?) parts.addLine(line);
          }
        }
      case 'Polygon':
        _polygon(arcs, parts);
      case 'MultiPolygon':
        if (arcs is List) {
          for (final polygon in arcs) {
            _polygon(polygon, parts);
          }
        }
    }
  }

  /// Adds the polygon of [rings], the outline first. A broken hole is left
  /// out; a broken outline leaves out the polygon.
  void _polygon(Object? rings, FeatureParts parts) {
    if (rings is! List || rings.isEmpty) return;
    final outline = _line(rings.first);
    if (outline == null) return;
    parts.addPolygon([outline, for (final ring in rings.skip(1)) ?_line(ring)]);
  }

  LatLng? _position(Object? value) {
    if (value is! List || value.length < 2) return null;
    final x = value[0], y = value[1];
    if (x is! num || y is! num) return null;
    // Positions of points are quantized, but not delta-encoded.
    return _quantized
        ? LatLng(y * _scaleY + _translateY, x * _scaleX + _translateX)
        : LatLng(y.toDouble(), x.toDouble());
  }

  /// The line made of the arcs [indexes]; a negative index `~i` is the arc
  /// `i` backwards. Null when an arc is missing or broken.
  List<LatLng>? _line(Object? indexes) {
    if (indexes is! List) return null;
    final out = <LatLng>[];
    for (final index in indexes) {
      if (index is! num || !index.isFinite || index != index.roundToDouble()) {
        return null;
      }
      final i = index.toInt();
      final reversed = i < 0;
      final k = reversed ? ~i : i;
      final arc = k < _arcs.length ? _arcs[k] : null;
      if (arc == null) return null;
      // The arcs of a line meet in a point they both have.
      if (out.isNotEmpty) out.removeLast();
      final count = arc.length ~/ 2;
      for (var j = 0; j < count; j++) {
        final m = reversed ? count - 1 - j : j;
        out.add(LatLng(arc[m * 2 + 1], arc[m * 2]));
      }
    }
    return out;
  }
}
