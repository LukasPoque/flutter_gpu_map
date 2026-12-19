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
/// * `cluster_id`: for `MapData.clusterExpansionZoom`,
/// * one property for each of the [totals].
@immutable
class MapClustering {
  /// Creates a description of clustering.
  const MapClustering({
    this.radius = 50,
    this.maxZoom = 14,
    this.minPoints = 2,
    this.totals = const {},
  }) : assert(radius > 0),
       assert(minPoints >= 2);

  /// How close points have to be to fall into one cluster, in logical
  /// pixels.
  final double radius;

  /// The deepest zoom with clusters; closer in, every point shows.
  final int maxZoom;

  /// How many points make a cluster.
  final int minPoints;

  /// Totals of properties of the points, which every cluster carries as
  /// properties of its own under the names given here:
  ///
  /// ```dart
  /// MapClustering(
  ///   totals: {
  ///     'seats': ClusterTotal.sum('seats'),
  ///     'worst': ClusterTotal.max('severity'),
  ///   },
  /// )
  /// ```
  ///
  /// Style layers can filter and label clusters by them, and a tap on a
  /// cluster finds them in `MapFeatureHit.properties`. Points that do not
  /// have the property, or whose value is not a finite number, are left
  /// out of a total; a cluster where no point has a number for it gets no
  /// such property. Only clusters get totals: a point that is shown alone
  /// keeps its own properties. The names of the properties every cluster
  /// has (`cluster`, `point_count` and so on) cannot be used.
  final Map<String, ClusterTotal> totals;

  @override
  bool operator ==(Object other) =>
      other is MapClustering &&
      other.radius == radius &&
      other.maxZoom == maxZoom &&
      other.minPoints == minPoints &&
      mapEquals(other.totals, totals);

  @override
  int get hashCode => Object.hash(
    radius,
    maxZoom,
    minPoints,
    Object.hashAllUnordered([
      for (final entry in totals.entries) Object.hash(entry.key, entry.value),
    ]),
  );
}

/// How a [ClusterTotal] puts the values of the points together.
enum ClusterTotalKind {
  /// The sum of the values.
  sum,

  /// The least value.
  min,

  /// The greatest value.
  max,

  /// How many points have a number for the property.
  count,

  /// The mean of the values: their sum divided by their count.
  mean,
}

/// A total of a property of the points of a cluster, for
/// [MapClustering.totals]: how many seats the restaurants of a cluster
/// have, or how bad the worst of its incidents is.
///
/// Only numbers count: points without the property, or with a text, a
/// flag or a number that is not finite (NaN, infinity) in it, are left out.
/// A total is that of the points, also when a cluster is made of smaller
/// clusters: the mean of a cluster is the mean of all its points, not the
/// mean of the means of its parts.
@immutable
class ClusterTotal {
  /// The sum of the values of [property]. A sum of whole numbers is a
  /// whole number.
  const ClusterTotal.sum(this.property) : kind = ClusterTotalKind.sum;

  /// The least value of [property].
  const ClusterTotal.min(this.property) : kind = ClusterTotalKind.min;

  /// The greatest value of [property].
  const ClusterTotal.max(this.property) : kind = ClusterTotalKind.max;

  /// How many points of the cluster have a number in [property]: the
  /// points the other totals of that property are made of.
  const ClusterTotal.count(this.property) : kind = ClusterTotalKind.count;

  /// The mean of the values of [property], a fraction.
  const ClusterTotal.mean(this.property) : kind = ClusterTotalKind.mean;

  /// The property of the points that is read.
  final String property;

  /// How the values are put together.
  final ClusterTotalKind kind;

  @override
  bool operator ==(Object other) =>
      other is ClusterTotal && other.kind == kind && other.property == property;

  @override
  int get hashCode => Object.hash(kind, property);

  @override
  String toString() => 'ClusterTotal.${kind.name}($property)';
}

// Cells of the search grid are numbered row by row; a row has more cells
// than the deepest zoom has cells across.
const int _stride = 0x4000000;

/// A point or a cluster of points at one zoom.
class ClusterNode {
  /// Creates a node at ([x], [y]) on the flat map of the world.
  ClusterNode(
    this.x,
    this.y,
    this.count, {
    this.point = -1,
    this.children,
    this.stats,
  });

  /// The place, from 0 to 1 on both axes.
  final double x, y;

  /// How many points the node stands for; 1 for a point.
  final int count;

  /// For a point: its number among the points that were clustered.
  final int point;

  /// For a cluster: its nodes one zoom deeper.
  final List<ClusterNode>? children;

  /// For a cluster with totals: the numbers of its points, one entry per
  /// property that the totals read.
  final List<ClusterStats>? stats;

  /// Whether the node is a cluster.
  bool get isCluster => children != null;

  /// The id of the cluster, unique in its index.
  int id = -1;
}

/// The numbers the points of a cluster have in one property: how many,
/// their sum, the least and the greatest. Every total follows from these,
/// and those of a cluster of clusters are those of its parts added up, so
/// a mean stays the mean of the points.
class ClusterStats {
  /// How many points have a number.
  int count = 0;

  /// The sum of the numbers; whole while all of them are.
  num sum = 0;

  /// The least number; meaningless while [count] is 0.
  num min = 0;

  /// The greatest number; meaningless while [count] is 0.
  num max = 0;

  /// Takes in [value] if it is a finite number.
  void add(Object? value) {
    if (value is! num || !value.isFinite) return;
    if (count == 0 || value < min) min = value;
    if (count == 0 || value > max) max = value;
    sum += value;
    count++;
  }

  /// Takes in the numbers of [other].
  void merge(ClusterStats other) {
    if (other.count == 0) return;
    if (count == 0 || other.min < min) min = other.min;
    if (count == 0 || other.max > max) max = other.max;
    sum += other.sum;
    count += other.count;
  }

  /// The value of a total of [kind], or null without numbers.
  num? total(ClusterTotalKind kind) => count == 0
      ? null
      : switch (kind) {
          ClusterTotalKind.sum => sum,
          ClusterTotalKind.min => min,
          ClusterTotalKind.max => max,
          ClusterTotalKind.count => count,
          ClusterTotalKind.mean => sum / count,
        };
}

/// The clusters of a set of points at every zoom, after the method of
/// Mapbox's supercluster: from the deepest zoom up, points and clusters
/// that lie within the radius of each other are merged.
class ClusterIndex {
  /// Clusters the points at ([xs], [ys]) on the flat map of the world.
  /// [properties] holds those of each point, for the totals of the
  /// [options].
  ClusterIndex(
    Float64List xs,
    Float64List ys,
    this.options, {
    List<Map<String, Object?>>? properties,
  }) : _properties = properties,
       _read = properties == null
           ? const []
           : {
               for (final total in options.totals.values) total.property,
             }.toList() {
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

  final List<Map<String, Object?>>? _properties;

  // The properties the totals read; each cluster keeps its numbers in
  // them in this order.
  final List<String> _read;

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

  /// The [MapClustering.totals] of [node], by their names; empty for a
  /// point. A total that no point of the cluster has a number for is left
  /// out.
  Map<String, num> totalsOf(ClusterNode node) {
    final stats = node.stats;
    if (stats == null) return const {};
    return {
      for (final MapEntry(key: name, value: total) in options.totals.entries)
        name: ?stats[_read.indexOf(total.property)].total(total.kind),
    };
  }

  // The numbers of the cluster made of [children].
  List<ClusterStats>? _statsOf(List<ClusterNode> children) {
    final properties = _properties;
    if (properties == null || _read.isEmpty) return null;
    final stats = [for (final _ in _read) ClusterStats()];
    for (final child in children) {
      final its = child.stats;
      if (its != null) {
        for (var k = 0; k < stats.length; k++) {
          stats[k].merge(its[k]);
        }
      } else if (!child.isCluster) {
        final values = properties[child.point];
        for (var k = 0; k < stats.length; k++) {
          stats[k].add(values[_read[k]]);
        }
      }
    }
    return stats;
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
        stats: _statsOf(children),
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
              // First, so that the properties every cluster has win.
              ...index.totalsOf(node),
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
        totals: options.totals,
      );
