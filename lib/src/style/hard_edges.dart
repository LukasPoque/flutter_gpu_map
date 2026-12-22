import 'style_layer.dart';
import 'zoom_value.dart';

/// Whether the edges of areas or buildings show in what [layers] draw, so
/// that the map has to smooth them (see `MapLayerRenderer.hasHardEdges`).
/// Lines, circles and labels are drawn with soft edges, and an area whose
/// outline is drawn over it has none to see.
bool showHardEdges(List<StyleLayer> layers) {
  for (var i = 0; i < layers.length; i++) {
    final layer = layers[i];
    if (layer is ExtrusionStyle) return true;
    if (layer is FillStyle &&
        !layers
            .skip(i + 1)
            .any((other) => other is LineStyle && _covers(other, layer))) {
      return true;
    }
  }
  return false;
}

/// Whether [line] runs over every edge of the areas of [fill], wide and
/// opaque enough to hide the steps of an edge that is not smoothed.
bool _covers(LineStyle line, FillStyle fill) {
  if (line.sourceLayer != fill.sourceLayer ||
      line.filter != fill.filter ||
      line.minZoom > fill.minZoom ||
      line.maxZoom < fill.maxZoom ||
      line.dash != null ||
      line.pattern != null ||
      line.gapWidth != null ||
      line.offset != const ZoomDouble(0) ||
      line.width.dependsOnFeature ||
      line.opacity.dependsOnFeature ||
      line.color.dependsOnFeature) {
    return false;
  }
  for (var zoom = 0; zoom <= 24; zoom++) {
    if (!fill.isVisibleAt(zoom)) continue;
    final z = zoom.toDouble();
    if (line.width.at(z) < 2 ||
        line.opacity.at(z) * line.color.at(z).a < 0.99) {
      return false;
    }
  }
  return true;
}
