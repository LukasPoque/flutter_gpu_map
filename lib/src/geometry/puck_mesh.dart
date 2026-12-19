import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../render/color_space.dart';

/// How the location of the user looks on the map (see `UserLocationLayer`).
@immutable
class UserLocationStyle {
  /// Creates a look; the defaults are a blue dot with a white rim.
  const UserLocationStyle({
    this.color = const Color(0xFF1A73E8),
    this.borderColor = const Color(0xFFFFFFFF),
    this.size = 18,
    this.borderWidth = 3,
    this.accuracyColor = const Color(0x261A73E8),
    this.accuracyBorderColor = const Color(0x661A73E8),
    this.headingColor = const Color(0x991A73E8),
    this.headingLength = 36,
    this.headingAngle = 60,
  });

  /// The color of the dot.
  final Color color;

  /// The color of the rim around the dot.
  final Color borderColor;

  /// The diameter of the dot with its rim, in logical pixels.
  final double size;

  /// The width of the rim, in logical pixels.
  final double borderWidth;

  /// The fill of the circle that shows how accurate the location is.
  final Color accuracyColor;

  /// The edge of that circle.
  final Color accuracyBorderColor;

  /// The color of the cone that shows the heading, at the dot; it fades out
  /// toward its end.
  final Color headingColor;

  /// How far the cone reaches from the middle of the dot, in logical
  /// pixels.
  final double headingLength;

  /// How wide the cone opens, in degrees.
  final double headingAngle;

  @override
  bool operator ==(Object other) =>
      other is UserLocationStyle &&
      other.color == color &&
      other.borderColor == borderColor &&
      other.size == size &&
      other.borderWidth == borderWidth &&
      other.accuracyColor == accuracyColor &&
      other.accuracyBorderColor == accuracyBorderColor &&
      other.headingColor == headingColor &&
      other.headingLength == headingLength &&
      other.headingAngle == headingAngle;

  @override
  int get hashCode => Object.hash(
    color,
    borderColor,
    size,
    borderWidth,
    accuracyColor,
    accuracyBorderColor,
    headingColor,
    headingLength,
    headingAngle,
  );
}

/// The vertices of the location of the user, for `puck.fmat`.
@internal
typedef PuckMesh = ({
  Float32List positions,
  Float32List colors,
  Uint16List indices,
});

/// Builds the location of the user around the origin of the scene: the
/// accuracy circle ([accuracy] meters, when it is larger than the dot), the
/// cone of the [heading] (degrees clockwise from north) and the dot, in
/// that drawing order. `+x` is east, `+z` north. Every vertex lies at the
/// height [heightAt] gives for it. Sizes in pixels become scene units with
/// [unitsPerPixel], meters with [unitsPerMeter].
@internal
PuckMesh buildPuckMesh({
  double? accuracy,
  double? heading,
  required double unitsPerMeter,
  required double unitsPerPixel,
  required UserLocationStyle style,
  required double Function(double x, double z) heightAt,
  bool showDot = true,
}) {
  final positions = <double>[];
  final colors = <double>[];
  final indices = <int>[];

  int vertex(double x, double z, Color color) {
    positions
      ..add(x)
      ..add(heightAt(x, z))
      ..add(z);
    final linear = linearFromColor(color);
    colors
      ..add(linear.x)
      ..add(linear.y)
      ..add(linear.z)
      ..add(color.a);
    return positions.length ~/ 3 - 1;
  }

  // A ring from radius [inner] to [outer] (a disk when inner is 0).
  void ring(double inner, double outer, Color color, {Color? outerColor}) {
    const steps = 48;
    if (inner <= 0) {
      final center = vertex(0, 0, color);
      final first = positions.length ~/ 3;
      for (var i = 0; i < steps; i++) {
        final a = i / steps * 2 * math.pi;
        vertex(math.sin(a) * outer, math.cos(a) * outer, outerColor ?? color);
      }
      for (var i = 0; i < steps; i++) {
        indices.addAll([center, first + i, first + (i + 1) % steps]);
      }
      return;
    }
    final first = positions.length ~/ 3;
    for (var i = 0; i < steps; i++) {
      final a = i / steps * 2 * math.pi;
      final s = math.sin(a), c = math.cos(a);
      vertex(s * inner, c * inner, color);
      vertex(s * outer, c * outer, outerColor ?? color);
    }
    for (var i = 0; i < steps; i++) {
      final a = first + i * 2, b = first + (i + 1) % steps * 2;
      indices.addAll([a, a + 1, b, b, a + 1, b + 1]);
    }
  }

  final dotRadius = style.size / 2 * unitsPerPixel;
  if (accuracy != null && accuracy * unitsPerMeter > dotRadius) {
    final r = accuracy * unitsPerMeter;
    ring(0, r, style.accuracyColor);
    ring(math.max(r - unitsPerPixel, 0.0001), r, style.accuracyBorderColor);
  }
  if (heading != null) {
    final length = style.headingLength * unitsPerPixel;
    final half = style.headingAngle / 2 * math.pi / 180;
    final direction = heading * math.pi / 180;
    const steps = 12;
    final apex = vertex(0, 0, style.headingColor);
    final first = positions.length ~/ 3;
    final faded = style.headingColor.withValues(alpha: 0);
    for (var i = 0; i <= steps; i++) {
      final a = direction - half + 2 * half * i / steps;
      vertex(math.sin(a) * length, math.cos(a) * length, faded);
    }
    for (var i = 0; i < steps; i++) {
      indices.addAll([apex, first + i, first + i + 1]);
    }
  }
  if (showDot) {
    ring(0, dotRadius, style.borderColor);
    ring(
      0,
      math.max(dotRadius - style.borderWidth * unitsPerPixel, 0),
      style.color,
    );
  }
  return (
    positions: Float32List.fromList(positions),
    colors: Float32List.fromList(colors),
    indices: Uint16List.fromList(indices),
  );
}
