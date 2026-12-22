import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/data/data_tiles.dart';
import 'package:flutter_gpu_map/src/geometry/line_progress.dart';
import 'package:flutter_gpu_map/src/mvt/vector_tile.dart';
import 'package:flutter_test/flutter_test.dart';

Float64List _points(List<(double, double)> points) => Float64List.fromList([
  for (final (x, y) in points) ...[x, y],
]);

TileId _tileOf(LatLng place, int zoom) {
  final p = WebMercator.project(place);
  final n = 1 << zoom;
  return TileId(zoom, (p.x * n).floor(), (p.y * n).floor());
}

/// How far ([x], [y]) is from the line [path] (interleaved `x, y`).
double _distance(double x, double y, List<double> path, {bool ring = false}) {
  final n = path.length ~/ 2;
  var least = double.infinity;
  for (var i = 0; i < (ring ? n : n - 1); i++) {
    final j = (i + 1) % n;
    final ax = path[i * 2], ay = path[i * 2 + 1];
    final ex = path[j * 2] - ax, ey = path[j * 2 + 1] - ay;
    final length = ex * ex + ey * ey;
    final t = length > 0
        ? (((x - ax) * ex + (y - ay) * ey) / length).clamp(0.0, 1.0)
        : 0.0;
    final dx = x - ax - ex * t, dy = y - ay - ey * t;
    least = math.min(least, math.sqrt(dx * dx + dy * dy));
  }
  return least;
}

/// A walk of [n] points around Berlin.
List<LatLng> _walk(int n, {int seed = 1}) {
  final random = math.Random(seed);
  var lat = 52.5, lng = 13.4, heading = 0.0;
  return [
    for (var i = 0; i < n; i++)
      () {
        heading += (random.nextDouble() - 0.5) * 0.6;
        return LatLng(
          lat += math.cos(heading) * 1e-5,
          lng += math.sin(heading) * 1e-5,
        );
      }(),
  ];
}

void main() {
  group('weighPoints', () {
    test('points on a straight line weigh nothing, corners do', () {
      final weights = weighPoints(
        _points([(0, 0), (1, 0), (2, 0), (3, 0), (3, 1), (3, 4)]),
      );
      expect(weights.first, double.infinity);
      expect(weights.last, double.infinity);
      expect(weights[1], 0);
      expect(weights[2], 0);
      expect(weights[3], greaterThan(1));
      expect(weights[4], 0);
    });

    test('a loop back to its start keeps its far corners', () {
      // Start and end at one place: the distance is that to the place.
      final weights = weighPoints(_points([(0, 0), (5, 0), (5, 5), (0, 0)]));
      expect(weights[2], closeTo(50, 1e-4));
      expect(weights[1], greaterThan(0));
    });

    test('short lines, empty ones and places that are none', () {
      expect(weighPoints(Float64List(0)), isEmpty);
      expect(weighPoints(_points([(1, 1)])), [double.infinity]);
      expect(weighPoints(_points([(1, 1), (1, 1)])), [
        double.infinity,
        double.infinity,
      ]);
      expect(
        weighPoints(_points([(0, 0), (1, double.nan), (2, 0), (3, 0)])),
        everyElement(double.infinity),
      );
    });

    test('a long tangled line takes no more than a moment', () {
      // Every point is further out than the last: the worst case, which
      // splits off one point at a time.
      final spiral = Float64List(400000);
      for (var i = 0; i < 200000; i++) {
        spiral[i * 2] = math.cos(i * 0.5) * i;
        spiral[i * 2 + 1] = math.sin(i * 0.5) * i;
      }
      final watch = Stopwatch()..start();
      weighPoints(spiral);
      expect(watch.elapsedMilliseconds, lessThan(5000));
    });
  });

  group('ProjectedFeature.simplified', () {
    test('stays within the tolerance, with the ends in place', () {
      final feature = ProjectedFeature.of(MapFeature.line(_walk(5000)), 0);
      final whole = feature.paths.single;
      var before = whole.length;
      for (final tolerance in [1e-8, 1e-7, 1e-6]) {
        final path = feature.simplified(tolerance).paths.single;
        expect(path.length, lessThan(before), reason: '$tolerance');
        before = path.length;
        expect(path.sublist(0, 2), whole.sublist(0, 2));
        expect(path.sublist(path.length - 2), whole.sublist(whole.length - 2));
        for (var i = 0; i < whole.length; i += 2) {
          expect(
            _distance(whole[i], whole[i + 1], path),
            lessThan(tolerance * 1.0001),
          );
        }
      }
    });

    test('points and lines without a point to spare are the same object', () {
      final point = ProjectedFeature.of(
        MapFeature.point(const LatLng(1, 2)),
        0,
      );
      expect(point.simplified(1), same(point));
      final line = ProjectedFeature.of(
        MapFeature.line(const [LatLng(1, 2), LatLng(3, 4)]),
        0,
      );
      expect(line.simplified(1), same(line));
    });

    test('an area too small to see keeps three corners, its holes too', () {
      List<LatLng> ring(double size) => [
        for (var i = 0; i < 40; i++)
          LatLng(
            52 + math.sin(i / 40 * 2 * math.pi) * size,
            13 + math.cos(i / 40 * 2 * math.pi) * size,
          ),
      ];
      final area = ProjectedFeature.of(
        MapFeature.polygon(ring(1e-4), holes: [ring(1e-5)]),
        0,
      );
      final simple = area.simplified(0.01);
      expect(simple.paths, hasLength(2));
      for (final path in simple.paths) {
        expect(path.length ~/ 2, 3);
      }
      expect(simple.hole, area.hole);
    });

    test('points keep their progress along the line', () {
      final feature = ProjectedFeature.of(MapFeature.line(_walk(2000)), 0);
      final simple = feature.simplified(1e-7);
      final whole = feature.paths.single, path = simple.paths.single;
      final progress = simple.progress!.single!;
      expect(progress.length, path.length ~/ 2);
      expect((progress.first, progress.last), (0, 1));
      var k = 0;
      for (var i = 0; i < progress.length; i++) {
        while (whole[k * 2] != path[i * 2] ||
            whole[k * 2 + 1] != path[i * 2 + 1]) {
          k++;
        }
        expect(progress[i], feature.progress!.single![k]);
      }
    });
  });

  group('progress along a piece', () {
    test('a piece whose length tells is not written', () {
      expect(encodeProgress([0, 0, 50, 0, 100, 0], [0.2, 0.3, 0.4]), isNull);
      expect(encodeProgress([0, 0, 100, 0], [0, 1]), isNull);
      expect(encodeProgress([5, 5, 5, 5, 5, 5], [0, 0.5, 1]), isNull);
    });

    test('a piece with a tangled part keeps the progress there', () {
      // Half of the way was lost between the first two points.
      final points = [0.0, 0.0, 10.0, 0.0, 55.0, 0.0, 100.0, 0.0];
      final values = [0.0, 0.5, 0.75, 1.0];
      final known = decodeProgress(encodeProgress(points, values)!)!;
      final line = Float64List.fromList(points);
      final along = progressAlong(line, 0, 1, known: known);
      for (var i = 0; i < 4; i++) {
        expect(along[i], closeTo(values[i], 0.03), reason: '$i');
      }
      // In between it goes on from place to place.
      final finer = progressAlong(
        _points([(0, 0), (5, 0), (10, 0), (32.5, 0), (100, 0)]),
        0,
        1,
        known: known,
      );
      expect(finer[1], closeTo(0.25, 0.03));
      expect(finer[3], closeTo(0.625, 0.03));
    });

    test('what is no such text is nothing', () {
      expect(decodeProgress('!'), isNull);
      expect(decodeProgress(''), isNull);
      expect(decodeProgress('AAAA'), isNull);
    });
  });

  group('MapData', () {
    int pointsOf(Uint8List? bytes) {
      var count = 0;
      for (final layer in MvtTile.decode(bytes!).layers.values) {
        for (final feature in layer.features) {
          for (final path in feature.decodeGeometry()) {
            count += path.length ~/ 2;
          }
        }
      }
      return count;
    }

    final straight = MapFeature.line([
      for (var i = 0; i <= 100; i++) LatLng(52.5, 13.3 + i * 0.001),
    ]);

    test('zoomed out, tiles have the points that count only', () async {
      final data = MapData([straight]);
      final tile = _tileOf(const LatLng(52.5, 13.35), 8);
      expect(pointsOf(await data.tile(tile)), 2);
      final exact = MapData([straight], tolerance: 0);
      expect(pointsOf(await exact.tile(tile)), greaterThan(30));
    });

    test('the deepest tiles keep every point', () async {
      final data = MapData([straight], maxZoom: 8);
      final tile = _tileOf(const LatLng(52.5, 13.35), 8);
      expect(pointsOf(await data.tile(tile)), greaterThan(30));
    });

    test('colors of points that were left out are kept', () async {
      const red = Color(0xFFFF0000), blue = Color(0xFF0000FF);
      final data = MapData([
        MapFeature.line(
          [for (var i = 0; i <= 10; i++) LatLng(52.5, 13.3 + i * 0.01)],
          pointColors: [for (var i = 0; i <= 10; i++) i == 5 ? blue : red],
        ),
      ]);
      final tile = _tileOf(const LatLng(52.5, 13.35), 8);
      final feature = MvtTile.decode(
        (await data.tile(tile))!,
      ).layers.values.single.features.single;
      expect(feature.decodeGeometry().single, hasLength(4));
      final stops = decodeColorStops(feature[lineColorsProperty]! as String)!;
      final blues = [
        for (var i = 0; i < stops.progress.length; i++)
          if (stops.rgba[i * 4 + 2] > 0.9) stops.progress[i],
      ];
      expect(blues.single, closeTo(0.5, 0.01));
    });

    test('clusters are as before', () async {
      final data = MapData([
        for (var i = 0; i < 20; i++)
          MapFeature.point(LatLng(52.5, 13.35 + i * 1e-6)),
        straight,
      ], cluster: const MapClustering());
      final tile = _tileOf(const LatLng(52.5, 13.35), 8);
      // One bubble and the two ends of the line.
      expect(pointsOf(await data.tile(tile)), 3);
    });
  });
}
