import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'elevation_tile.dart';

/// Paints the relief of [dem] as light and shadow: an image of the same size
/// (RGBA, straight alpha) that is transparent on level ground, [shadow] on
/// slopes facing away from the light and [highlight] on slopes facing it.
///
/// [metersPerPixel] is the ground distance between two heights of [dem].
/// The light comes from [lightDirection] degrees clockwise from north, from
/// halfway up the sky. [exaggeration] steepens the slopes before shading;
/// maps of whole mountain ranges need it to show any relief.
Uint8List shadeElevation(
  ElevationTile dem, {
  required double metersPerPixel,
  double lightDirection = 335,
  double exaggeration = 1,
  Color shadow = const Color(0xFF000000),
  Color highlight = const Color(0xFFFFFFFF),
}) {
  final n = dem.size;
  final h = dem.heights;
  final out = Uint8List(n * n * 4);
  // Light direction as east, south, up.
  final azimuth = lightDirection * math.pi / 180;
  const altitude = math.pi / 4;
  final lx = math.sin(azimuth) * math.cos(altitude);
  final ly = -math.cos(azimuth) * math.cos(altitude);
  final lz = math.sin(altitude);
  final scale = exaggeration / (8 * metersPerPixel);

  final sr = (shadow.r * 255).round(), sg = (shadow.g * 255).round();
  final sb = (shadow.b * 255).round(), sa = shadow.a * 255;
  final hr = (highlight.r * 255).round(), hg = (highlight.g * 255).round();
  final hb = (highlight.b * 255).round(), ha = highlight.a * 255;

  for (var y = 0; y < n; y++) {
    final y0 = (y > 0 ? y - 1 : y) * n, y1 = y * n;
    final y2 = (y < n - 1 ? y + 1 : y) * n;
    // In the outermost row and column the slope is measured over one pixel
    // instead of two, toward the inside of the tile.
    final scaleY = y > 0 && y < n - 1 ? scale : scale * 2;
    for (var x = 0; x < n; x++) {
      final x0 = x > 0 ? x - 1 : x, x2 = x < n - 1 ? x + 1 : x;
      final scaleX = x > 0 && x < n - 1 ? scale : scale * 2;
      // Horn's method over the eight neighbors.
      final a = h[y0 + x0], b = h[y0 + x], c = h[y0 + x2];
      final d = h[y1 + x0], f = h[y1 + x2];
      final g = h[y2 + x0], k = h[y2 + x], l = h[y2 + x2];
      final dzdx = ((c + 2 * f + l) - (a + 2 * d + g)) * scaleX;
      final dzdy = ((g + 2 * k + l) - (a + 2 * b + c)) * scaleY;
      // Surface normal (-dzdx, -dzdy, 1), normalized, dotted with the light.
      final lit =
          (lz - dzdx * lx - dzdy * ly) /
          math.sqrt(1 + dzdx * dzdx + dzdy * dzdy);
      final p = (y1 + x) * 4;
      if (lit < lz) {
        final t = ((lz - lit) / lz).clamp(0.0, 1.0);
        out[p] = sr;
        out[p + 1] = sg;
        out[p + 2] = sb;
        out[p + 3] = (t * sa).round();
      } else {
        final t = ((lit - lz) / (1 - lz)).clamp(0.0, 1.0);
        out[p] = hr;
        out[p + 1] = hg;
        out[p + 2] = hb;
        out[p + 3] = (t * ha).round();
      }
    }
  }
  return out;
}
