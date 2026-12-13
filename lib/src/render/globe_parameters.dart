import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import '../camera/map_globe.dart';

/// Tells [material] how the map is bent onto a globe this frame: every
/// material that draws on the ground has the `globe` and `globe_center`
/// parameters and bends its vertices the way [MapGlobe.bend] does.
void setGlobe(PreprocessedMaterial material, MapGlobe globe) {
  material.parameters
    ..setVec4('globe', Vector4(globe.mix, globe.radius, globe.mercatorY, 0))
    ..setVec2('globe_center', Vector2(globe.sinLatitude, globe.cosLatitude));
}
