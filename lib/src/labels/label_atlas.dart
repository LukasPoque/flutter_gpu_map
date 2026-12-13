import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../geometry/tile_mesh.dart';
import '../style/map_style.dart';
import '../style/style_layer.dart';

/// One label of a tile, drawn into the tile's atlas.
class LabelSprite {
  /// Creates a sprite.
  LabelSprite({
    required this.text,
    required this.x,
    required this.z,
    required this.rank,
    this.y = 0,
    required this.width,
    required this.height,
    required this.anchorX,
    required this.anchorY,
    required this.u0,
    required this.v0,
    required this.u1,
    required this.v1,
    required this.padding,
    this.angle,
    this.lineLength = 0,
  });

  /// The label text, to recognize repeats of the same name.
  final String text;

  /// The anchor in tile-local scene coordinates.
  final double x, z;

  /// The height of the anchor in scene units: the ground under the label.
  final double y;

  /// Placement priority; lower ranks win.
  final double rank;

  /// The size of the quad in logical pixels.
  final double width, height;

  /// Where the anchor sits inside the quad, in logical pixels from its left
  /// and top edges.
  final double anchorX, anchorY;

  /// The quad's rectangle in the atlas, in texture coordinates.
  final double u0, v0, u1, v1;

  /// How far other labels must stay away from the quad's edges, in logical
  /// pixels. Negative when the quad has an empty margin around the text.
  final double padding;

  /// For a label along a line: the line's direction in radians, counter-
  /// clockwise from east. Null for a label that faces the screen.
  final double? angle;

  /// For a label along a line: the length of straight line available, in
  /// scene units.
  final double lineLength;
}

/// The labels of one tile as a picture and the sprites cut from it.
class LabelAtlas {
  /// Creates an atlas.
  LabelAtlas(this.pixels, this.width, this.height, this.sprites);

  /// Premultiplied RGBA pixels, [width] x [height].
  final Uint8List pixels;

  /// The atlas size in physical pixels.
  final int width, height;

  /// The labels in the atlas, most important first.
  final List<LabelSprite> sprites;
}

class _Laid {
  _Laid(this.candidate, this.style, this.paragraph, this.textWidth);

  final LabelCandidate candidate;
  final SymbolStyle style;
  final ui.Paragraph paragraph;
  final double textWidth;
  late double cellWidth, cellHeight;
  double cellX = 0, cellY = 0;
}

/// Renders the most important of [candidates] with Flutter's text engine
/// into one atlas image.
///
/// Returns null when there is nothing to draw. [pixelRatio] is the number of
/// atlas pixels per logical pixel. Runs on the UI isolate; the text is laid
/// out synchronously and rasterized asynchronously.
Future<LabelAtlas?> buildLabelAtlas(
  List<LabelCandidate> candidates,
  MapStyle style,
  int styleZoom, {
  required double pixelRatio,
  int maxLabels = 72,
}) async {
  if (candidates.isEmpty) return null;
  final sorted = [...candidates]..sort((a, b) => a.rank.compareTo(b.rank));
  final zoom = styleZoom + 0.5;
  final ratio = pixelRatio.clamp(1.0, 3.0);

  final laid = <_Laid>[];
  for (final candidate in sorted) {
    if (laid.length >= maxLabels) break;
    final layer = style.layers[candidate.styleIndex];
    if (layer is! SymbolStyle) continue;
    final size = layer.size.at(zoom);
    if (size < 4) continue;
    final color = layer.color.at(zoom);
    final halo = layer.haloWidth;
    final isLine = candidate.angle != null;
    final builder =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              textAlign: ui.TextAlign.center,
              maxLines: isLine ? 1 : 3,
              height: 1.15,
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: color,
              fontSize: size,
              fontWeight: ui
                  .FontWeight
                  .values[((layer.fontWeight ~/ 100) - 1).clamp(0, 8)],
              fontStyle: layer.italic ? ui.FontStyle.italic : null,
              letterSpacing: layer.letterSpacing * size,
              shadows: halo <= 0
                  ? null
                  : [
                      // An outline made of the text shifted in eight
                      // directions.
                      for (var i = 0; i < 8; i++)
                        ui.Shadow(
                          color: layer.haloColor,
                          offset: ui.Offset(
                            math.cos(i * math.pi / 4) * halo,
                            math.sin(i * math.pi / 4) * halo,
                          ),
                          blurRadius: 0.6,
                        ),
                    ],
            ),
          )
          ..addText(
            layer.uppercase ? candidate.text.toUpperCase() : candidate.text,
          );
    final paragraph = builder.build()
      ..layout(const ui.ParagraphConstraints(width: double.infinity));
    if (!isLine) {
      // Wrap long names, but never inside a word.
      final wrap = math.max(
        layer.maxWidthEms * size,
        paragraph.minIntrinsicWidth.ceilToDouble() + 1,
      );
      if (paragraph.longestLine > wrap) {
        paragraph.layout(ui.ParagraphConstraints(width: wrap));
      }
    }
    final textWidth = paragraph.longestLine.ceilToDouble();
    if (textWidth <= 0) continue;
    // Lay out again at the measured width, so centered lines start at 0.
    paragraph.layout(ui.ParagraphConstraints(width: textWidth + 1));
    final margin = halo.ceilToDouble() + 2;
    final dot = layer.dot ? size * 0.75 : 0.0;
    laid.add(
      _Laid(candidate, layer, paragraph, textWidth + 1)
        ..cellWidth = textWidth + 1 + 2 * margin
        ..cellHeight = paragraph.height.ceilToDouble() + 2 * margin + dot,
    );
  }
  if (laid.isEmpty) return null;

  // Shelf packing: tallest first, rows of a width that makes the atlas
  // roughly square.
  var area = 0.0;
  var widest = 0.0;
  for (final l in laid) {
    area += (l.cellWidth + 1) * (l.cellHeight + 1);
    widest = math.max(widest, l.cellWidth);
  }
  final atlasWidth = math
      .max(widest + 2, math.sqrt(area * 1.25))
      .ceilToDouble();
  final byHeight = [...laid]
    ..sort((a, b) => b.cellHeight.compareTo(a.cellHeight));
  var x = 1.0, y = 1.0, rowHeight = 0.0;
  for (final l in byHeight) {
    if (x + l.cellWidth + 1 > atlasWidth) {
      x = 1;
      y += rowHeight + 1;
      rowHeight = 0;
    }
    l
      ..cellX = x
      ..cellY = y;
    x += l.cellWidth + 1;
    rowHeight = math.max(rowHeight, l.cellHeight);
  }
  final atlasHeight = y + rowHeight + 1;
  final pixelWidth = (atlasWidth * ratio).ceil();
  final pixelHeight = (atlasHeight * ratio).ceil();
  if (pixelWidth > 4096 || pixelHeight > 4096) return null;

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)..scale(ratio);
  final sprites = <LabelSprite>[];
  for (final l in laid) {
    final layer = l.style;
    final size = layer.size.at(zoom);
    final margin = layer.haloWidth.ceilToDouble() + 2;
    canvas.drawParagraph(
      l.paragraph,
      ui.Offset(l.cellX + margin, l.cellY + margin),
    );
    var anchorY = l.cellHeight / 2;
    if (layer.dot) {
      // The dot marks the place; the name sits above it.
      final radius = size * 0.2;
      final center = ui.Offset(
        l.cellX + l.cellWidth / 2,
        l.cellY + l.cellHeight - margin - radius,
      );
      canvas
        ..drawCircle(
          center,
          radius + math.max(layer.haloWidth, 1),
          ui.Paint()..color = layer.haloColor,
        )
        ..drawCircle(center, radius, ui.Paint()..color = layer.color.at(zoom));
      anchorY = l.cellHeight - margin - radius;
    }
    final c = l.candidate;
    sprites.add(
      LabelSprite(
        text: c.text,
        x: c.x,
        y: c.y,
        z: c.z,
        rank: c.rank,
        width: l.cellWidth,
        height: l.cellHeight,
        anchorX: l.cellWidth / 2,
        anchorY: anchorY,
        u0: l.cellX * ratio / pixelWidth,
        v0: l.cellY * ratio / pixelHeight,
        u1: (l.cellX + l.cellWidth) * ratio / pixelWidth,
        v1: (l.cellY + l.cellHeight) * ratio / pixelHeight,
        padding: layer.padding - margin,
        angle: c.angle,
        lineLength: c.lineLength,
      ),
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(pixelWidth, pixelHeight);
  picture.dispose();
  for (final l in laid) {
    l.paragraph.dispose();
  }
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  if (data == null) return null;
  return LabelAtlas(
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    pixelWidth,
    pixelHeight,
    sprites,
  );
}
