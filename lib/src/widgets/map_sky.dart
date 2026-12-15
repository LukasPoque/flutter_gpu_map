import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

/// The sun in a [MapSky]: a bright spot with a glow around it.
@immutable
class MapSun {
  /// Creates a sun. [azimuth] is its compass direction in degrees clockwise
  /// from north, [elevation] its height above the horizon in degrees.
  const MapSun({
    this.azimuth = 135,
    this.elevation = 30,
    this.color = const Color(0xFFFFF1D0),
    this.intensity = 1,
  });

  /// The compass direction of the sun, in degrees clockwise from north.
  final double azimuth;

  /// The height of the sun above the horizon, in degrees.
  final double elevation;

  /// The color of the sun and of its glow.
  final Color color;

  /// How bright the sun is: 1 is a clear disk with a soft glow, 0 none.
  final double intensity;

  /// The direction toward the sun in scene space (`+x` east, `+y` up,
  /// `+z` north), of length 1.
  ({double x, double y, double z}) get direction {
    final a = azimuth * math.pi / 180;
    final e = elevation * math.pi / 180;
    return (
      x: math.sin(a) * math.cos(e),
      y: math.sin(e),
      z: math.cos(a) * math.cos(e),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MapSun &&
      other.azimuth == azimuth &&
      other.elevation == elevation &&
      other.color == color &&
      other.intensity == intensity;

  @override
  int get hashCode => Object.hash(azimuth, elevation, color, intensity);
}

/// Creates the sky of a [MapSky.custom]. Called once the map's [scene]
/// exists; it may configure the scene (its environment, say) before it
/// returns the source of the sky.
typedef MapSkyBuilder = SkySource Function(Scene scene);

/// The sky of a map: what shows above the horizon once the camera is tilted
/// far enough to see it (from about 72° of pitch).
///
/// ```dart
/// GpuMap(sky: const MapSky())                      // the default
/// GpuMap(sky: const MapSky(sun: MapSun()))         // with a sun
/// GpuMap(sky: null, maxPitch: 60)                  // no sky
/// ```
///
/// The default sky goes with the map: a day sky over a light map, a night
/// sky over a dark one. Toward the horizon the map fades into the haze of
/// the sky, and zoomed out, where the map is a globe, the sky gives way to
/// space.
@immutable
class MapSky {
  /// A sky that runs from [horizonColor] at the horizon to [zenithColor]
  /// straight up. Colors left out follow the map: day colors over a light
  /// map, night colors over a dark one.
  const MapSky({
    this.zenithColor,
    this.horizonColor,
    this.sun,
    this.hazeStart = defaultHazeStart,
    this.hazeEnd = defaultHazeEnd,
  }) : assert(hazeStart > 0),
       assert(hazeEnd > hazeStart),
       builder = null,
       hazeColor = null;

  /// A sky of your own: any `SkySource` of flutter_scene, such as a
  /// `PhysicalSkySource`, an `EnvironmentSkySource` for an environment
  /// image, or a `ShaderSkySource` with your own shader.
  ///
  /// [builder] is called once, when the map's scene exists. The map draws
  /// its ground out to the horizon in [hazeColor], which should be the
  /// color your sky has at the horizon; left out, it is the map's
  /// background color. Keep the object: a new [MapSky.custom] with another
  /// [builder] creates the sky again.
  const MapSky.custom(
    MapSkyBuilder this.builder, {
    this.hazeColor,
    this.hazeStart = defaultHazeStart,
    this.hazeEnd = defaultHazeEnd,
  }) : assert(hazeStart > 0),
       assert(hazeEnd > hazeStart),
       zenithColor = null,
       horizonColor = null,
       sun = null;

  /// Where the haze starts unless [hazeStart] says otherwise.
  static const double defaultHazeStart = 5;

  /// Where the haze ends unless [hazeEnd] says otherwise.
  static const double defaultHazeEnd = 9;

  /// The color of the sky straight up, or null to follow the map.
  final Color? zenithColor;

  /// The color of the sky at the horizon, or null to follow the map.
  final Color? horizonColor;

  /// The sun, or null for a sky without one.
  final MapSun? sun;

  /// Creates the sky of a [MapSky.custom]; null for the built-in sky.
  final MapSkyBuilder? builder;

  /// For a [MapSky.custom]: the color the map fades into toward the horizon.
  final Color? hazeColor;

  /// How far from the camera the map starts to fade into the haze of the
  /// sky, as a multiple of the distance from the camera to the middle of
  /// the view. 5 by default.
  final double hazeStart;

  /// How far from the camera the haze has taken the map over, as a
  /// multiple of the distance from the camera to the middle of the view. 9
  /// by default. This is also how far the map is drawn in a view that
  /// shows the horizon: a larger value shows more of the distance and
  /// needs more tiles for it. The number of tiles a layer draws at once
  /// grows with it, up to four times the usual.
  final double hazeEnd;

  /// Whether this is a sky of your own ([MapSky.custom]).
  bool get isCustom => builder != null;

  @override
  bool operator ==(Object other) =>
      other is MapSky &&
      other.zenithColor == zenithColor &&
      other.horizonColor == horizonColor &&
      other.sun == sun &&
      other.builder == builder &&
      other.hazeColor == hazeColor &&
      other.hazeStart == hazeStart &&
      other.hazeEnd == hazeEnd;

  @override
  int get hashCode => Object.hash(
    zenithColor,
    horizonColor,
    sun,
    builder,
    hazeColor,
    hazeStart,
    hazeEnd,
  );
}

/// The colors of a built-in [MapSky] over a map of a given land color, in
/// linear RGB as shaders expect them.
class SkyColors {
  /// Works out the colors of [sky] over a map whose land has the color
  /// [land], [space] being what is around the globe and [globe] how much of
  /// a globe the map is (0 flat, 1 round): the sky turns into space as the
  /// map turns into a globe.
  factory SkyColors(
    MapSky sky, {
    required Color land,
    required Color space,
    double globe = 0,
  }) {
    final night = isDark(land);
    final zenith =
        sky.zenithColor ??
        (night ? const Color(0xFF03050B) : const Color(0xFF4F97DC));
    // The haze at the horizon takes some of the color of the land under it.
    final horizon =
        sky.horizonColor ??
        (night
            ? Color.lerp(land, const Color(0xFF26324D), 0.6)!
            : Color.lerp(land, const Color(0xFFE6F1FB), 0.85)!);
    final t = globe.clamp(0.0, 1.0);
    return SkyColors._(
      zenith: _linear(Color.lerp(zenith, space, t)!),
      horizon: _linear(Color.lerp(horizon, space, t)!),
      ground: _linear(Color.lerp(land, space, t)!),
      sunScale: 1 - t,
    );
  }

  SkyColors._({
    required this.zenith,
    required this.horizon,
    required this.ground,
    required this.sunScale,
  });

  /// The color straight up.
  final Vector3 zenith;

  /// The color at the horizon.
  final Vector3 horizon;

  /// The color below the horizon: that of the land.
  final Vector3 ground;

  /// How much of the sun is left (it fades with the sky into space).
  final double sunScale;

  /// The color of the sky at the direction whose upward part is [dirY]
  /// (-1 straight down, 0 the horizon, 1 straight up): the same gradient as
  /// the sky shader of flutter_scene draws.
  Vector3 at(double dirY) {
    final y = dirY.clamp(-1.0, 1.0);
    final to = y >= 0 ? zenith : ground;
    final t = math.sqrt(y.abs());
    return horizon * (1 - t) + to * t;
  }

  /// The color the map fades into toward the horizon: what the sky shows
  /// where the map ends, [reach] scene units away for an eye [height] above
  /// the ground.
  Vector3 haze({required double height, required double reach}) =>
      at(-(height / math.max(reach, 1e-6)).clamp(0.0, 1.0));

  /// Whether a map with this [land] color is a dark map.
  static bool isDark(Color land) => land.computeLuminance() < 0.2;

  static double _channel(double c) =>
      c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

  static Vector3 _linear(Color c) =>
      Vector3(_channel(c.r), _channel(c.g), _channel(c.b));

  /// The sRGB color of a linear [rgb].
  static Color toColor(Vector3 rgb) {
    double channel(double c) => c <= 0.0031308
        ? c * 12.92
        : 1.055 * math.pow(c, 1 / 2.4).toDouble() - 0.055;
    return Color.from(
      alpha: 1,
      red: channel(rgb.x.clamp(0.0, 1.0)),
      green: channel(rgb.y.clamp(0.0, 1.0)),
      blue: channel(rgb.z.clamp(0.0, 1.0)),
    );
  }
}
