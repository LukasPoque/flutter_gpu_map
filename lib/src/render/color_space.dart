import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:vector_math/vector_math.dart';

/// The linear light of one sRGB channel [c], both 0 to 1.
double srgbToLinear(double c) =>
    c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

/// The linear-light RGB of an sRGB [color], as shaders expect it.
Vector3 linearFromColor(Color color) => Vector3(
  srgbToLinear(color.r),
  srgbToLinear(color.g),
  srgbToLinear(color.b),
);
