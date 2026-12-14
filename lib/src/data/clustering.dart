import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../mvt/vector_tile.dart' show GeometryType;
import 'data_tiles.dart';

/// How the points of a [MapData] are gathered into clusters when they come
/// close together on screen.
///
/// A cluster is a point feature with these properties, for filters and
/// labels of style layers:
///
/// * `cluster`: true,
/// * `point_count`: how many points it stands for,
/// * `point_count_abbreviated`: that number as a short text (`1.2k`),
/// * `cluster_id`: for `MapData.clusterExpansionZoom`.
@immutable
class MapClustering {
  /// Creates a description of clustering.
  const MapClustering({this.radius = 50, this.maxZoom = 14, this.minPoints = 2})
    : assert(radius > 0),
      assert(minPoints >= 2);

  /// How close points have to be to fall into one cluster, in logical
  /// pixels.
  final double radius;

  /// The deepest zoom with clusters; closer in, every point shows.
  final int maxZoom;

  /// How many points make a cluster.
  final int minPoints;

  @override
  bool operator ==(Object other) =>
      other is MapClustering &&
      other.radius == radius &&
      other.maxZoom == maxZoom &&
      other.minPoints == minPoints;

  @override
  int get hashCode => Object.hash(radius, maxZoom, minPoints);
}

// Cells of the search grid are numbered row by row; a row has more cells
// than the deepest zoom has cells across.
const int _stride = 0x4000000;

/// A point or a cluster of points at one zoom.
class ClusterNode {
  /// Creates a node at ([x], [y]) on the flat map of the world.
  ClusterNode(this.x, this.y, this.count, {this.point = -1, this.children});

  /// The place, from 0 to 1 on both axes.
  final double x, y;

  /// How many points the node stands for; 1 for a point.
  final int count;

  /// For a point: its number among the points that were clustered.
  final int point;

  /// For a cluster: its nodes one zoom deeper.
  final List<ClusterNode>? children;

  /// Whether the node is a cluster.
  bool get isCluster => children != null;

  /// The id of the cluster, unique in its index.
  int id = -1;
}

/// The clusters of a set of points at every zoom, after the method of
/// Mapbox's supercluster: from the deepest zoom up, points and clusters
/// that lie within the radius of each other are merged.
class ClusterIndex {
  /// Clusters the points at ([xs], [ys]) on the flat map of the world.
  ClusterIndex(Float64List xs, Float64List ys, this.options) {
    var nodes = [
      for (var i = 0; i < xs.length; i++)
        ClusterNode(xs[i], ys[i], 1, point: i),
    ];
    _levels = List.filled(options.maxZoom + 2, const []);
    _levels[options.maxZoom + 1] = nodes;
    for (var zoom = options.maxZoom; zoom >= 0; zoom--) {
      nodes = _cluster(nodes, zoom);
      _levels[zoom] = nodes;
    }
  }

  /// The settings.
  final MapClustering options;

  late final List<List<ClusterNode>> _levels;
  final _clusters = <ClusterNode>[];

  /// The points and clusters to show at [zoom].
  List<ClusterNode> at(int zoom) => _levels[zoom.clamp(0, options.maxZoom + 1)];

  /// The cluster with [id], or null.
  ClusterNode? cluster(int id) =>
      id >= 0 && id < _clusters.length ? _clusters[id] : null;

  /// The zoom at which the cluster [id] falls apart into several points or
  /// clusters: where to zoom to when it is tapped.
  int expansionZoom(int id) {
    var node = cluster(id);
    if (node == null) return options.maxZoom + 1;
    var zoom = _zoomOf[id];
    while (zoom <= options.maxZoom) {
      final children = node!.children!;
      zoom++;
      if (children.length != 1 || !children.single.isCluster) break;
      node = children.single;
    }
    return zoom;
  }

  /// The numbers of the points the cluster [id] stands for.
  List<int> leaves(int id) {
    final out = <int>[];
    void visit(ClusterNode node) {
      final children = node.children;
      if (children == null) {
        out.add(node.point);
      } else {
        children.forEach(visit);
      }
    }

    final node = cluster(id);
    if (node != null) visit(node);
    return out;
  }

  final _zoomOf = <int>[];

  List<ClusterNode> _cluster(List<ClusterNode> nodes, int zoom) {
    // The radius on the flat map of the world, where a tile of zoom 0 is
    // 512 logical pixels wide.
    final r = options.radius / (512 * (1 << zoom));
    final cells = <int, List<int>>{};
    int cell(double v) => (v / r).floor();
    for (var i = 0; i < nodes.length; i++) {
      final key = cell(nodes[i].x) * _stride + cell(nodes[i].y);
      (cells[key] ??= []).add(i);
    }
    final taken = Uint8List(nodes.length);
    final out = <ClusterNode>[];
    final near = <int>[];
    for (var i = 0; i < nodes.length; i++) {
      if (taken[i] != 0) continue;
      final node = nodes[i];
      near.clear();
      var count = node.count;
      final cx = cell(node.x), cy = cell(node.y);
      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          final list = cells[(cx + dx) * _stride + cy + dy];
          if (list == null) continue;
          for (final j in list) {
            if (j == i || taken[j] != 0) continue;
            final ex = nodes[j].x - node.x, ey = nodes[j].y - node.y;
            if (ex * ex + ey * ey > r * r) continue;
            near.add(j);
            count += nodes[j].count;
          }
        }
      }
      taken[i] = 1;
      if (near.isEmpty || count < options.minPoints) {
        // Alone at this zoom: shown as it is one zoom deeper.
        out.add(node);
        continue;
      }
      var x = node.x * node.count, y = node.y * node.count;
      final children = [node];
      for (final j in near) {
        taken[j] = 1;
        x += nodes[j].x * nodes[j].count;
        y += nodes[j].y * nodes[j].count;
        children.add(nodes[j]);
      }
      final merged = ClusterNode(
        x / count,
        y / count,
        count,
        children: children,
      )..id = _clusters.length;
      _clusters.add(merged);
      _zoomOf.add(zoom);
      out.add(merged);
    }
    return out;
  }
}

/// A count as a short text: 950, 1.2k, 35k, 2.1M.
String abbreviateCount(int count) {
  if (count < 1000) return '$count';
  final (value, unit) = count < 1000000
      ? (count / 1000, 'k')
      : (count / 1000000, 'M');
  final short = value < 10 ? (value * 10).floor() / 10 : value.floorToDouble();
  final text = short == short.floorToDouble()
      ? short.toStringAsFixed(0)
      : short.toStringAsFixed(1);
  return '$text$unit';
}

/// The clusters of [index] at [zoom] and the points left alone there, as
/// features to cut into tiles. [points] are the features the points came
/// from and [owner] tells for each point which one.
List<ProjectedFeature> clusterFeatures(
  ClusterIndex index,
  int zoom,
  List<ProjectedFeature> points,
  Int32List owner,
) => [
  for (final node in index.at(zoom))
    ProjectedFeature(
      GeometryType.point,
      [
        Float64List.fromList([node.x, node.y]),
      ],
      node.isCluster
          ? {
              'cluster': true,
              'cluster_id': node.id,
              'point_count': node.count,
              'point_count_abbreviated': abbreviateCount(node.count),
            }
          : points[owner[node.point]].properties,
    ),
];

/// Checks the settings against the deepest zoom [maxZoom] of the data.
MapClustering fitClustering(MapClustering options, int maxZoom) =>
    options.maxZoom < maxZoom
    ? options
    : MapClustering(
        radius: options.radius,
        maxZoom: math.max(0, maxZoom - 1),
        minPoints: options.minPoints,
      );
