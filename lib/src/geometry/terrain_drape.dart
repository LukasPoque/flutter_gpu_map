import 'dart:typed_data';

import '../terrain/terrain_grid.dart';

/// Lays flat tile geometry on a [TerrainGrid]: cuts it along the edges of
/// the grid's triangles, so that every piece lies in one plane of the
/// terrain, and gives heights to its points.
///
/// Works in tile-local scene coordinates: the origin is the tile center,
/// `x` grows east and `z` north.
class TerrainDraper {
  /// Creates a draper for a tile of side [tileSize] over [grid].
  TerrainDraper(this.grid, this.tileSize)
    : _cell = tileSize / grid.cells,
      _half = tileSize / 2;

  /// The terrain surface.
  final TerrainGrid grid;

  /// The side of the tile in scene units.
  final double tileSize;

  final double _cell;
  final double _half;

  /// The height of the terrain at ([x], [z]).
  double heightAt(double x, double z) => grid.heightAtLocal(x, z, tileSize);

  /// The slope of the terrain just beside ([x], [z]) in direction
  /// ([towardX], [towardZ]): height gained per scene unit east and north.
  (double dx, double dz) slopeBeside(
    double x,
    double z,
    double towardX,
    double towardZ,
  ) {
    final nudge = _cell * 1e-3;
    final (du, dv) = grid.slopeAt(
      (x + towardX * nudge) / tileSize + 0.5,
      0.5 - (z + towardZ * nudge) / tileSize,
    );
    return (du / tileSize, -dv / tileSize);
  }

  // The edges of the grid's triangles are three families of parallel lines,
  // each family at multiples of the cell size of one of these functions:
  // north-south lines, east-west lines and the diagonals.
  double _f(int family, double x, double z) => switch (family) {
    0 => x + _half,
    1 => z + _half,
    _ => x + z,
  };

  /// Cuts the triangle `a, b, c` along the grid and calls [emit] with every
  /// piece: a convex polygon as interleaved `x, z` coordinates.
  ///
  /// Cuts on an edge shared by two triangles come out at identical
  /// coordinates for both, so that neighboring pieces leave no gaps.
  void split(
    double ax,
    double az,
    double bx,
    double bz,
    double cx,
    double cz,
    void Function(List<double> polygon) emit,
  ) {
    var pieces = <List<double>>[
      [ax, az, bx, bz, cx, cz],
    ];
    for (var family = 0; family < 3; family++) {
      final next = <List<double>>[];
      for (final piece in pieces) {
        _slice(piece, family, next);
      }
      pieces = next;
    }
    pieces.forEach(emit);
  }

  /// Cuts convex [polygon] into the strips between neighboring lines of
  /// [family], appending the pieces to [out].
  void _slice(List<double> polygon, int family, List<List<double>> out) {
    var low = double.infinity, high = double.negativeInfinity;
    for (var i = 0; i < polygon.length; i += 2) {
      final f = _f(family, polygon[i], polygon[i + 1]);
      if (f < low) low = f;
      if (f > high) high = f;
    }
    final first = (low / _cell).floor();
    final last = (high / _cell).ceil() - 1;
    if (last <= first || last - first > 4096) {
      out.add(polygon);
      return;
    }
    for (var k = first; k <= last; k++) {
      var piece = _clip(polygon, family, k * _cell, true);
      if (piece.length < 6) continue;
      piece = _clip(piece, family, (k + 1) * _cell, false);
      if (piece.length >= 6) out.add(piece);
    }
  }

  /// The part of convex [polygon] where `f >= level` ([keepAbove]) or
  /// `f <= level`.
  List<double> _clip(
    List<double> polygon,
    int family,
    double level,
    bool keepAbove,
  ) {
    final out = <double>[];
    final n = polygon.length;
    var px = polygon[n - 2], pz = polygon[n - 1];
    var pf = _f(family, px, pz) - level;
    if (!keepAbove) pf = -pf;
    for (var i = 0; i < n; i += 2) {
      final qx = polygon[i], qz = polygon[i + 1];
      var qf = _f(family, qx, qz) - level;
      if (!keepAbove) qf = -qf;
      if ((pf < 0) != (qf < 0) && pf != 0 && qf != 0) {
        _cross(px, pz, qx, qz, family, level, out);
      }
      if (qf >= 0) out.add2(qx, qz);
      px = qx;
      pz = qz;
      pf = qf;
    }
    return out;
  }

  /// Appends the point where segment `p, q` crosses the line `f = level`.
  void _cross(
    double px,
    double pz,
    double qx,
    double qz,
    int family,
    double level,
    List<double> out,
  ) {
    // Always computed from the same end, whichever way the segment runs.
    if (px > qx || (px == qx && pz > qz)) {
      final tx = px, tz = pz;
      px = qx;
      pz = qz;
      qx = tx;
      qz = tz;
    }
    final pf = _f(family, px, pz), qf = _f(family, qx, qz);
    final t = (level - pf) / (qf - pf);
    var x = px + (qx - px) * t, z = pz + (qz - pz) * t;
    // Exactly on the line where the line is axis-aligned.
    if (family == 0) x = level - _half;
    if (family == 1) z = level - _half;
    out.add2(x, z);
  }

  /// Adds a point to [path] (interleaved `x, z`) wherever it crosses an
  /// edge of the grid's triangles, so that a line laid on the terrain bends
  /// where the terrain does. [closed] also treats the way from the last
  /// point back to the first.
  Float64List densify(Float64List path, {bool closed = false}) {
    final n = path.length ~/ 2;
    if (n < 2) return path;
    final out = <double>[];
    final crossings = <double>[];
    final segments = closed ? n : n - 1;
    for (var s = 0; s < segments; s++) {
      final e = (s + 1) % n;
      final px = path[s * 2], pz = path[s * 2 + 1];
      final qx = path[e * 2], qz = path[e * 2 + 1];
      out.add2(px, pz);
      crossings.clear();
      for (var family = 0; family < 3; family++) {
        final pf = _f(family, px, pz), qf = _f(family, qx, qz);
        if (pf == qf) continue;
        final low = pf < qf ? pf : qf, high = pf < qf ? qf : pf;
        final first = (low / _cell).floor() + 1;
        final last = (high / _cell).ceil() - 1;
        if (last - first > 512) continue;
        for (var k = first; k <= last; k++) {
          final t = (k * _cell - pf) / (qf - pf);
          if (t > 1e-9 && t < 1 - 1e-9) crossings.add(t);
        }
      }
      if (crossings.isEmpty) continue;
      crossings.sort();
      var previous = -1.0;
      for (final t in crossings) {
        if (t - previous < 1e-9) continue;
        previous = t;
        out.add2(px + (qx - px) * t, pz + (qz - pz) * t);
      }
    }
    if (!closed) out.add2(path[(n - 1) * 2], path[(n - 1) * 2 + 1]);
    return Float64List.fromList(out);
  }
}

extension on List<double> {
  void add2(double a, double b) {
    add(a);
    add(b);
  }
}
