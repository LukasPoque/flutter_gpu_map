import 'dart:typed_data';

import 'package:flutter/painting.dart' show MemoryImage;
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/geometry/image_quad.dart';
import 'package:flutter_gpu_map/src/render/image_overlay_renderer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// [x] as a 32-bit float, as the GPU keeps it.
double f32(double x) => (Float32List(1)..[0] = x)[0];

/// The point of the picture that [rows] (as `ImageQuad.tileRows` gives
/// them) put at ([u], [v]) of a tile, worked out in [precision].
(double, double) pictureAt(
  Float64List rows,
  double u,
  double v, {
  double Function(double) precision = _exact,
}) {
  final p = precision;
  double row(int i) =>
      p(p(p(p(rows[i]) * p(u)) + p(p(rows[i + 1]) * p(v))) + p(rows[i + 2]));
  final w = row(6);
  return (p(row(0) / w), p(row(3) / w));
}

double _exact(double x) => x;

/// A tile's uv as normalized Mercator.
(double, double) mercatorOfTile(TileId tile, int wrap, double u, double v) {
  final n = (1 << tile.z).toDouble();
  return ((tile.x + u) / n + wrap, (tile.y + v) / n);
}

/// Whether [b] lies on the line through [a] and [c], up to [tolerance] of
/// their distance.
bool collinear(
  (double, double) a,
  (double, double) b,
  (double, double) c, {
  double tolerance = 1e-9,
}) {
  final cross = (b.$1 - a.$1) * (c.$2 - a.$2) - (b.$2 - a.$2) * (c.$1 - a.$1);
  final length = (c.$1 - a.$1) * (c.$1 - a.$1) + (c.$2 - a.$2) * (c.$2 - a.$2);
  return cross.abs() <= tolerance * length;
}

/// A picture 2 km wide over Berlin, turned by about 20 degrees and wider at
/// the top than at the bottom.
const skewed = ImageCorners(
  topLeft: LatLng(52.5230, 13.3590),
  topRight: LatLng(52.5290, 13.3880),
  bottomRight: LatLng(52.5120, 13.3900),
  bottomLeft: LatLng(52.5095, 13.3700),
);

ImageQuad quadOf(ImageCorners corners) => ImageQuad.fromCorners(corners)!;

void main() {
  group('Homography', () {
    // A trapezoid, wider at the top: top left, top right, bottom right,
    // bottom left, with y growing down as in the picture.
    const trapezoid = [(0.0, 0.0), (4.0, 0.0), (3.0, 2.0), (1.0, 2.0)];

    test('puts the corners of the picture on the four points', () {
      final h = Homography.squareToQuad(trapezoid);
      for (final (i, (u, v)) in const [
        (0.0, 0.0),
        (1.0, 0.0),
        (1.0, 1.0),
        (0.0, 1.0),
      ].indexed) {
        final (x, y) = h.apply(u, v);
        expect(x, closeTo(trapezoid[i].$1, 1e-12));
        expect(y, closeTo(trapezoid[i].$2, 1e-12));
      }
    });

    test('puts the middle of a skewed picture where its diagonals cross', () {
      // Two flat triangles cut along a diagonal would put it in the middle
      // of that diagonal, at (1.5, 1) or (2.5, 1).
      final (x, y) = Homography.squareToQuad(trapezoid).apply(0.5, 0.5);
      expect(x, closeTo(2, 1e-12));
      expect(y, closeTo(4 / 3, 1e-12));
    });

    test('keeps straight lines of the picture straight', () {
      final h = Homography.squareToQuad(trapezoid);
      for (final u in const [0.2, 0.5, 0.9]) {
        expect(
          collinear(h.apply(u, 0), h.apply(u, 0.37), h.apply(u, 1)),
          isTrue,
        );
      }
      for (final v in const [0.1, 0.5, 0.75]) {
        expect(
          collinear(h.apply(0, v), h.apply(0.61, v), h.apply(1, v)),
          isTrue,
        );
      }
    });

    test('its inverse takes the points back to the picture', () {
      final h = Homography.squareToQuad(trapezoid);
      final back = h.inverse;
      for (final (u, v) in const [(0.0, 0.0), (0.3, 0.8), (1.0, 0.5)]) {
        final (x, y) = h.apply(u, v);
        final (bu, bv) = back.apply(x, y);
        expect(bu, closeTo(u, 1e-12));
        expect(bv, closeTo(v, 1e-12));
      }
      // A product with the inverse changes nothing.
      final (x, y) = (back * h).apply(0.25, 0.75);
      expect(x, closeTo(0.25, 1e-12));
      expect(y, closeTo(0.75, 1e-12));
    });

    test('a parallelogram is mapped without perspective', () {
      final h = Homography.squareToQuad(const [
        (1.0, 1.0),
        (3.0, 2.0),
        (3.0, 4.0),
        (1.0, 3.0),
      ]);
      expect(h.m[6], closeTo(0, 1e-12));
      expect(h.m[7], closeTo(0, 1e-12));
      final (x, y) = h.apply(0.5, 0.5);
      expect(x, closeTo(2, 1e-12));
      expect(y, closeTo(2.5, 1e-12));
    });
  });

  group('ImageCorners', () {
    test('a rectangle of bounds: from the north-west corner, clockwise', () {
      const corners = ImageCorners.bounds(
        LatLngBounds(
          southwest: LatLng(52.50, 13.30),
          northeast: LatLng(52.52, 13.35),
        ),
      );
      expect(corners.topLeft, const LatLng(52.52, 13.30));
      expect(corners.topRight, const LatLng(52.52, 13.35));
      expect(corners.bottomRight, const LatLng(52.50, 13.35));
      expect(corners.bottomLeft, const LatLng(52.50, 13.30));
      expect(corners.toList(), [
        corners.topLeft,
        corners.topRight,
        corners.bottomRight,
        corners.bottomLeft,
      ]);
    });

    test('compare by value', () {
      const fromBounds = ImageCorners.bounds(
        LatLngBounds(southwest: LatLng(1, 2), northeast: LatLng(3, 4)),
      );
      const same = ImageCorners(
        topLeft: LatLng(3, 2),
        topRight: LatLng(3, 4),
        bottomRight: LatLng(1, 4),
        bottomLeft: LatLng(1, 2),
      );
      expect(fromBounds, same);
      expect(fromBounds.hashCode, same.hashCode);
      expect(skewed, isNot(same));
    });

    test('the area they span', () {
      final bounds = skewed.bounds;
      expect(bounds.southwest, const LatLng(52.5095, 13.3590));
      expect(bounds.northeast, const LatLng(52.5290, 13.3900));
    });
  });

  group('ImageQuad', () {
    test('lays the picture from its top left corner clockwise', () {
      final quad = quadOf(skewed);
      final corners = skewed.toList();
      for (final (i, (u, v)) in const [
        (0.0, 0.0),
        (1.0, 0.0),
        (1.0, 1.0),
        (0.0, 1.0),
      ].indexed) {
        final (x, y) = quad.mercatorOf(u, v);
        final at = WebMercator.unproject(x, y);
        expect(at.latitude, closeTo(corners[i].latitude, 1e-9));
        expect(at.longitude, closeTo(corners[i].longitude, 1e-9));
        final (bu, bv) = quad.imageOf(x, y);
        expect(bu, closeTo(u, 1e-9));
        expect(bv, closeTo(v, 1e-9));
      }
    });

    test('only corners that make a convex shape are drawn', () {
      // One corner pushed inside the triangle of the other three.
      expect(
        ImageQuad.fromCorners(
          const ImageCorners(
            topLeft: LatLng(1, 0),
            topRight: LatLng(1, 1),
            bottomRight: LatLng(0.6, 0.3),
            bottomLeft: LatLng(0, 0),
          ),
        ),
        isNull,
      );
      // Two corners swapped: a bow tie.
      expect(
        ImageQuad.fromCorners(
          const ImageCorners(
            topLeft: LatLng(1, 0),
            topRight: LatLng(1, 1),
            bottomRight: LatLng(0, 0),
            bottomLeft: LatLng(0, 1),
          ),
        ),
        isNull,
      );
      // Three in a line, and all in one place.
      expect(
        ImageQuad.fromCorners(
          const ImageCorners(
            topLeft: LatLng(1, 0),
            topRight: LatLng(1, 0.5),
            bottomRight: LatLng(1, 1),
            bottomLeft: LatLng(0, 0),
          ),
        ),
        isNull,
      );
      expect(
        ImageQuad.fromCorners(
          const ImageCorners(
            topLeft: LatLng(1, 1),
            topRight: LatLng(1, 1),
            bottomRight: LatLng(1, 1),
            bottomLeft: LatLng(1, 1),
          ),
        ),
        isNull,
      );
    });

    test('a mirrored picture is drawn mirrored', () {
      // Left and right swapped: the picture is seen from below.
      final quad = ImageQuad.fromCorners(
        const ImageCorners(
          topLeft: LatLng(52.52, 13.35),
          topRight: LatLng(52.52, 13.30),
          bottomRight: LatLng(52.50, 13.30),
          bottomLeft: LatLng(52.50, 13.35),
        ),
      )!;
      final west = WebMercator.project(const LatLng(52.51, 13.31));
      final (u, v) = quad.imageOf(west.x, west.y);
      expect(u, closeTo(0.8, 1e-3));
      expect(v, inInclusiveRange(0, 1));
    });

    test('corners on both sides of the antimeridian take the short way', () {
      final quad = quadOf(
        const ImageCorners(
          topLeft: LatLng(10, 179.9),
          topRight: LatLng(10, -179.9),
          bottomRight: LatLng(9.9, -179.9),
          bottomLeft: LatLng(9.9, 179.9),
        ),
      );
      expect(quad.maxX - quad.minX, closeTo(0.2 / 360, 1e-12));
      // The tiles on both sides of the line each show their half.
      final east = quad.tileRows(const TileId(10, 0, 483), 0);
      final west = quad.tileRows(const TileId(10, 1023, 483), 0);
      expect(east, isNotNull);
      expect(west, isNotNull);
      final (u, _) = pictureAt(east!, 0, 0.5);
      expect(u, closeTo(0.5, 1e-9));
      final (wu, _) = pictureAt(west!, 1, 0.5);
      expect(wu, closeTo(0.5, 1e-9));
    });

    test('knows the tiles it lies on', () {
      final quad = quadOf(skewed);
      final middle = quad.mercatorOf(0.5, 0.5);
      TileId tileAt(int z, (double, double) p) =>
          TileId(z, (p.$1 * (1 << z)).floor(), (p.$2 * (1 << z)).floor());
      // The tile under the middle, at any zoom.
      for (final z in const [0, 8, 14, 20]) {
        expect(quad.tileRows(tileAt(z, middle), 0), isNotNull, reason: '$z');
      }
      // A tile next to it at zoom 14 is beyond its edge.
      final inside = tileAt(14, middle);
      expect(quad.tileRows(TileId(14, inside.x + 4, inside.y), 0), isNull);
      // Within its bounding box but outside the turned shape: the tile at
      // the box's north-west corner.
      final corner = tileAt(17, (quad.minX, quad.minY));
      expect(quad.tileRows(TileId(17, corner.x + 1, corner.y + 1), 0), isNull);
    });

    test('lies in every copy of the world', () {
      final quad = quadOf(skewed);
      final (x, y) = quad.mercatorOf(0.5, 0.5);
      final tile = TileId(12, (x * 4096).floor(), (y * 4096).floor());
      final own = quad.tileRows(tile, 0)!;
      for (final wrap in const [-1, 1]) {
        // The tile of the copy that lies on the picture's copy.
        final rows = quad.tileRows(tile, wrap);
        expect(rows, isNotNull);
        final (u, v) = pictureAt(rows!, 0.3, 0.6);
        final (ou, ov) = pictureAt(own, 0.3, 0.6);
        expect(u, closeTo(ou, 1e-9));
        expect(v, closeTo(ov, 1e-9));
      }
    });

    test('gives a tile the map from its uv to the picture', () {
      final quad = quadOf(skewed);
      final middle = quad.mercatorOf(0.5, 0.5);
      for (final z in const [13, 15, 18]) {
        final n = 1 << z;
        final tile = TileId(
          z,
          (middle.$1 * n).floor(),
          (middle.$2 * n).floor(),
        );
        final rows = quad.tileRows(tile, 0)!;
        // The points of the grid a tile is drawn with, and between them.
        for (var j = 0; j <= 8; j++) {
          for (var i = 0; i <= 8; i++) {
            final (u, v) = (i / 8, j / 8);
            final (x, y) = mercatorOfTile(tile, 0, u, v);
            final (eu, ev) = quad.imageOf(x, y);
            final (pu, pv) = pictureAt(rows, u, v);
            expect(pu, closeTo(eu, 1e-9));
            expect(pv, closeTo(ev, 1e-9));
          }
        }
      }
    });

    test('the map of a tile holds in 32-bit floats at the deepest zoom', () {
      final quad = quadOf(skewed);
      final (x, y) = quad.mercatorOf(0.37, 0.61);
      const z = 24;
      const n = 1 << z;
      final tile = TileId(z, (x * n).floor(), (y * n).floor());
      final rows = quad.tileRows(tile, 0)!;
      for (final (u, v) in const [(0.0, 0.0), (0.5, 0.5), (1.0, 0.25)]) {
        final (eu, ev) = pictureAt(rows, u, v);
        final (gu, gv) = pictureAt(rows, u, v, precision: f32);
        // A hundredth of a pixel of a picture 4096 pixels wide.
        expect(gu, closeTo(eu, 2.5e-6));
        expect(gv, closeTo(ev, 2.5e-6));
      }
      // So is the map of a tile that holds the whole picture, where the
      // picture is a few pixels.
      const whole = TileId(4, 8, 5);
      final rows4 = quad.tileRows(whole, 0)!;
      final (tu, tv) = (x * 16 - whole.x, y * 16 - whole.y);
      final (wu, wv) = pictureAt(rows4, tu, tv);
      final (hu, hv) = pictureAt(rows4, tu, tv, precision: f32);
      expect(wu, closeTo(0.37, 1e-6));
      expect(wv, closeTo(0.61, 1e-6));
      expect((hu - wu).abs() + (hv - wv).abs(), lessThan(1e-2));
    });

    test('is positive inside the picture, so the GPU can tell', () {
      final quad = quadOf(skewed);
      final (x, y) = quad.mercatorOf(0.5, 0.5);
      final tile = TileId(16, (x * 65536).floor(), (y * 65536).floor());
      final rows = quad.tileRows(tile, 0)!;
      final w = rows[6] * 0.5 + rows[7] * 0.5 + rows[8];
      expect(w, greaterThan(0));
    });

    test('tells whether it touches an area', () {
      final quad = quadOf(skewed);
      final middle = quad.mercatorOf(0.5, 0.5);
      expect(
        quad.touches(
          middle.$1 - 1e-6,
          middle.$2 - 1e-6,
          middle.$1 + 1e-6,
          middle.$2 + 1e-6,
        ),
        isTrue,
      );
      expect(quad.touches(0.1, 0.1, 0.2, 0.2), isFalse);
      // An area around the whole world.
      expect(quad.touches(0, 0, 1, 1), isTrue);
    });
  });

  group('ImageOverlayLayer', () {
    test('a picture of the app, or one from an address', () {
      final bytes = Uint8List(4);
      final own = ImageOverlayLayer(image: MemoryImage(bytes), corners: skewed);
      expect(own.url, isNull);
      expect(own.opacity, 1);
      expect(own.maxSize, 4096);
      expect(own.corners, skewed);

      const remote = ImageOverlayLayer.url(
        'https://example.com/plan.png',
        corners: skewed,
        opacity: 0.6,
        headers: {'Authorization': 'Bearer abc'},
        attribution: 'City archive',
      );
      expect(remote.image, isNull);
      expect(remote.url, 'https://example.com/plan.png');
      expect(remote.headers, {'Authorization': 'Bearer abc'});
      expect(remote.opacity, 0.6);
      expect(remote.attribution, 'City archive');
      expect(remote.createRenderer(), isA<ImageOverlayRenderer>());
    });
  });

  group('downloadOverlayImage', () {
    test('asks with the headers and a User-Agent', () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return http.Response.bytes([1, 2, 3], 200);
      });
      final bytes = await downloadOverlayImage(
        client,
        'https://example.com/plan.png',
        const {'X-Test': 'yes'},
      );
      expect(bytes, [1, 2, 3]);
      expect(requests.single.headers['X-Test'], 'yes');
      expect(requests.single.headers['User-Agent'], 'flutter_gpu_map');
    });

    test('fails on anything but a picture, without telling the key', () {
      final client = MockClient((_) async => http.Response('', 404));
      expect(
        downloadOverlayImage(
          client,
          'https://example.com/plan.png?key=SECRET',
          const {},
        ),
        throwsA(
          isA<http.ClientException>()
              .having((e) => '$e', 'text', contains('HTTP 404'))
              .having((e) => '$e', 'text', isNot(contains('SECRET'))),
        ),
      );
    });
  });
}
