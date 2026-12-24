import 'dart:math' as math;

/// The side of the made-up city in meters.
const worldSize = 4096.0;

/// The side of the building site in its middle, which is captured every
/// month.
const siteSize = 256.0;

/// How many captures of the site there are, one a month.
const months = 12;

/// The height and the color of a place, in meters east and north of the
/// middle of the city.
typedef Surface = ({double height, int red, int green, int blue});

int _hash(int x, int y) {
  var h = x * 374761393 + y * 668265263;
  h = (h ^ (h >> 13)) * 1274126177;
  return (h ^ (h >> 16)) & 0x7fffffff;
}

double _ground(double x, double y) =>
    2 * math.sin(x / 190) + 1.5 * math.cos(y / 140);

/// The city as an old survey shows it: blocks of 64 m with buildings, and a
/// low hall where the site is now.
Surface citySurface(double x, double y) {
  final ground = _ground(x, y);
  if (x.abs() < siteSize / 2 && y.abs() < siteSize / 2) {
    if (x.abs() < 70 && y.abs() < 45) {
      return (height: ground + 9, red: 150, green: 140, blue: 130);
    }
    return (height: ground, red: 118, green: 128, blue: 96);
  }
  final column = (x / 64).floor(), row = (y / 64).floor();
  final inX = x - column * 64, inY = y - row * 64;
  final h = _hash(column, row);
  if (inX > 8 && inX < 56 && inY > 8 && inY < 56) {
    if (h % 7 == 0) {
      final tree = 3 + 3 * math.sin(x * 1.3) * math.cos(y * 1.1);
      return (height: ground + tree, red: 72, green: 112, blue: 58);
    }
    // Two parts of different height.
    final part = inX < 20 + h % 24 ? 0 : 1;
    return (
      height: ground + 9 + (h >> (part * 5)) % 30,
      red: 130 + (h >> 3) % 70,
      green: 95 + (h >> 7) % 70,
      blue: 85 + (h >> 11) % 60,
    );
  }
  return (height: ground, red: 104, green: 104, blue: 108);
}

/// The site in [month], 0 to 11: a pit is dug, and a building grows out of
/// it. Its colors differ a little from month to month.
Surface siteSurface(double x, double y, int month) {
  final ground = _ground(x, y);
  final warm = 20 * math.sin(month * math.pi / 6);
  Surface of(double height, double r, double g, double b) => (
    height: height,
    red: (r + warm).round().clamp(0, 255),
    green: g.round().clamp(0, 255),
    blue: (b - warm).round().clamp(0, 255),
  );
  if (x.abs() < 60 && y.abs() < 40) {
    if (month < 3) {
      return of(ground - [2.0, 6.0, 6.0][month], 150, 118, 84);
    }
    // The floors are set back a little, one after the other.
    final floor = month - 2;
    final setBack = math.max(x.abs() - 40, y.abs() - 26);
    final floors = setBack > 8 ? math.min(floor, 5) : floor;
    return of(ground + floors * 4, 176, 172, 164);
  }
  if ((x - 90).abs() < 14 && (y - 70).abs() < 14) {
    return of(ground + 3 * (month + 1), 160, 90, 70);
  }
  // A heap of earth that moves along the site.
  final dx = x + 95 - month * 6, dy = y + 85;
  final heap = 7 * math.exp(-(dx * dx + dy * dy) / 220);
  return of(ground + heap, 158 - heap * 3, 136 - heap * 3, 104 - heap * 3);
}
