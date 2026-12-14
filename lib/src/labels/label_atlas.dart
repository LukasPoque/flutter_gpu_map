import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../geometry/tile_mesh.dart';
import '../style/map_style.dart';
import '../style/sprite_sheet.dart';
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
    this.strips,
    this.path,
    this.pathAnchor = 0,
    this.overlap = false,
    this.styleIndex = -1,
  });

  /// The index of the label's `SymbolStyle` in the layers of its style.
  final int styleIndex;

  /// Whether the label shows also where it covers others, or is covered.
  final bool overlap;

  /// The label text, to recognize repeats of the same name.
  final String text;

  /// The anchor in tile-local scene coordinates.
  final double x, z;

  /// The height of the anchor in scene units: the ground under the label.
  /// Changed through `LabelSet.setHeights` where the ground is only known
  /// while the map is drawn.
  double y;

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

  /// For a label along a line: the length of line available, in scene
  /// units.
  final double lineLength;

  /// For text that bends with its line: where the quad is cut into upright
  /// strips, one per letter, as `left, right` pairs in logical pixels from
  /// the quad's left edge. Null for a label drawn in one piece.
  final Float32List? strips;

  /// The line the strips are laid along; see `LabelCandidate.path`.
  final Float64List? path;

  /// How far along [path] the anchor is, in scene units.
  final double pathAnchor;
}

/// Where to cut the text of [paragraph] into strips, one per letter: the
/// left edges of its characters, ending at [textWidth].
List<double>? _letterEdges(
  ui.Paragraph paragraph,
  int length,
  double textWidth,
) {
  final edges = <double>[];
  for (var i = 0; i < length; i++) {
    final boxes = paragraph.getBoxesForRange(i, i + 1);
    if (boxes.isEmpty) continue;
    edges.add(boxes.first.left.clamp(0.0, textWidth));
  }
  if (edges.length < 2) return null;
  edges.sort();
  final out = <double>[0];
  for (final edge in edges) {
    // Letters that share an edge (marks, ligatures) stay in one strip.
    if (edge - out.last >= 1) out.add(edge);
  }
  if (textWidth - out.last < 1) out.removeLast();
  out.add(textWidth);
  return out.length < 3 || out.length > 64 ? null : out;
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
  _Laid(this.candidate, this.style);

  final LabelCandidate candidate;
  final SymbolStyle style;

  /// The other labels that look just the same and share the cell.
  final more = <LabelCandidate>[];

  /// The text, or null for a label that is only an icon.
  ui.Paragraph? paragraph;
  double textWidth = 0, textHeight = 0;

  /// For text that bends with its line: where the letters start, in
  /// logical pixels from the left of the text.
  List<double>? letterEdges;

  /// The icon and the rectangle it is drawn into, relative to the cell.
  SpriteImage? icon;
  ui.Rect iconRect = ui.Rect.zero;

  /// Where the text starts, relative to the cell.
  double textX = 0, textY = 0;

  /// The anchor of the label, relative to the cell.
  double anchorX = 0, anchorY = 0;

  /// The clear margin around the content of the cell.
  double margin = 0;

  double cellWidth = 0, cellHeight = 0;
  double cellX = 0, cellY = 0;
}

/// Renders the most important of [candidates] with Flutter's text engine
/// into one atlas image, with their icons from [sprites].
///
/// Returns null when there is nothing to draw. [pixelRatio] is the number of
/// atlas pixels per logical pixel. Runs on the UI isolate; the text is laid
/// out synchronously and rasterized asynchronously.
Future<LabelAtlas?> buildLabelAtlas(
  List<LabelCandidate> candidates,
  MapStyle style,
  int styleZoom, {
  required double pixelRatio,
  SpriteSheet? sprites,
  int maxLabels = 72,
}) async {
  if (candidates.isEmpty) return null;
  final sorted = [...candidates]..sort((a, b) => a.rank.compareTo(b.rank));
  final zoom = styleZoom + 0.5;
  final ratio = pixelRatio.clamp(1.0, 3.0);

  final laid = <_Laid>[];
  // Labels that look the same (a thousand pins) are drawn once.
  final shared = <(int, String, String?), _Laid>{};
  var count = 0;
  for (final candidate in sorted) {
    if (count >= maxLabels) break;
    final layer = style.layers[candidate.styleIndex];
    if (layer is! SymbolStyle) continue;
    final size = layer.size.at(zoom);
    final isLine = candidate.angle != null;
    final look = (candidate.styleIndex, candidate.text, candidate.icon);
    if (!isLine) {
      final same = shared[look];
      if (same != null) {
        same.more.add(candidate);
        count++;
        continue;
      }
    }
    final entry = _Laid(candidate, layer);

    if (candidate.text.isNotEmpty && size >= 4) {
      final halo = layer.haloWidth;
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
                color: layer.color.at(zoom),
                fontSize: size,
                fontWeight: ui
                    .FontWeight
                    .values[((layer.fontWeight ~/ 100) - 1).clamp(0, 8)],
                fontStyle: layer.italic ? ui.FontStyle.italic : null,
                fontFamily: layer.fontFamily ?? style.fontFamily,
                fontFamilyFallback:
                    layer.fontFamilyFallback ?? style.fontFamilyFallback,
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
      if (textWidth > 0) {
        // Lay out again at the measured width, so centered lines start at 0.
        paragraph.layout(ui.ParagraphConstraints(width: textWidth + 1));
        entry
          ..paragraph = paragraph
          ..textWidth = textWidth + 1
          ..textHeight = paragraph.height.ceilToDouble();
        if (isLine && candidate.path != null && candidate.icon == null) {
          entry.letterEdges = _letterEdges(
            paragraph,
            candidate.text.length,
            textWidth + 1,
          );
        }
      } else {
        paragraph.dispose();
      }
    }

    final iconName = candidate.icon;
    final icon = iconName == null ? null : sprites?.images[iconName];
    entry.icon = icon;
    if (entry.paragraph == null && icon == null) continue;
    _arrange(entry, size, layer.iconSize.at(zoom));
    if (icon != null && layer.iconAnchor == SymbolAnchor.bottom) {
      entry.anchorY = entry.iconRect.bottom;
    }
    laid.add(entry);
    count++;
    if (!isLine) shared[look] = entry;
  }
  if (laid.isEmpty) return null;

  // Shelf packing: tallest cells first, in rows of a width that makes the atlas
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
  if (pixelWidth > 4096 || pixelHeight > 4096) {
    for (final l in laid) {
      l.paragraph?.dispose();
    }
    return null;
  }

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)..scale(ratio);
  final iconPaint = ui.Paint()..filterQuality = ui.FilterQuality.medium;
  final labelSprites = <LabelSprite>[];
  for (final l in laid) {
    final layer = l.style;
    final icon = l.icon;
    if (icon != null && sprites != null) {
      canvas.drawImageRect(
        sprites.image,
        ui.Rect.fromLTWH(
          icon.x.toDouble(),
          icon.y.toDouble(),
          icon.width.toDouble(),
          icon.height.toDouble(),
        ),
        l.iconRect.shift(ui.Offset(l.cellX, l.cellY)),
        iconPaint,
      );
    }
    final paragraph = l.paragraph;
    if (paragraph != null) {
      canvas.drawParagraph(
        paragraph,
        ui.Offset(l.cellX + l.textX, l.cellY + l.textY),
      );
    }
    var anchorY = l.anchorY;
    if (layer.dot && icon == null) {
      // The dot marks the place; the name sits above it.
      final size = layer.size.at(zoom);
      final radius = size * 0.2;
      final center = ui.Offset(
        l.cellX + l.cellWidth / 2,
        l.cellY + l.cellHeight - l.margin - radius,
      );
      canvas
        ..drawCircle(
          center,
          radius + math.max(layer.haloWidth, 1),
          ui.Paint()..color = layer.haloColor,
        )
        ..drawCircle(center, radius, ui.Paint()..color = layer.color.at(zoom));
      anchorY = l.cellHeight - l.margin - radius;
    }
    // The strips of bending text, from the left edge of the cell: the first
    // and the last take the margin with them.
    Float32List? strips;
    final edges = l.letterEdges;
    if (edges != null && icon == null) {
      strips = Float32List((edges.length - 1) * 2);
      for (var i = 0; i + 1 < edges.length; i++) {
        strips[i * 2] = i == 0 ? 0 : l.textX + edges[i];
        strips[i * 2 + 1] = i + 2 == edges.length
            ? l.cellWidth
            : l.textX + edges[i + 1];
      }
    }
    for (final c in [l.candidate, ...l.more]) {
      labelSprites.add(
        LabelSprite(
          text: c.text,
          x: c.x,
          y: c.y,
          z: c.z,
          rank: c.rank,
          width: l.cellWidth,
          height: l.cellHeight,
          anchorX: l.anchorX,
          anchorY: anchorY,
          u0: l.cellX * ratio / pixelWidth,
          v0: l.cellY * ratio / pixelHeight,
          u1: (l.cellX + l.cellWidth) * ratio / pixelWidth,
          v1: (l.cellY + l.cellHeight) * ratio / pixelHeight,
          padding: layer.padding - l.margin,
          angle: c.angle,
          lineLength: c.lineLength,
          strips: strips,
          path: strips == null ? null : c.path,
          pathAnchor: c.pathAnchor,
          overlap: layer.allowOverlap,
          styleIndex: c.styleIndex,
        ),
      );
    }
  }
  // Most important first, also where labels shared a cell.
  if (laid.any((l) => l.more.isNotEmpty)) {
    labelSprites.sort((a, b) => a.rank.compareTo(b.rank));
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(pixelWidth, pixelHeight);
  picture.dispose();
  for (final l in laid) {
    l.paragraph?.dispose();
  }
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  if (data == null) return null;
  return LabelAtlas(
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    pixelWidth,
    pixelHeight,
    labelSprites,
  );
}

/// Sizes the cell of [entry] and places its icon, text and anchor in it.
/// [size] is the font size and [iconScale] the icon's enlargement.
void _arrange(_Laid entry, double size, double iconScale) {
  final layer = entry.style;
  final icon = entry.icon;
  final hasText = entry.paragraph != null;
  final margin = hasText ? layer.haloWidth.ceilToDouble() + 2 : 1.0;
  entry.margin = margin;
  final textWidth = entry.textWidth, textHeight = entry.textHeight;

  if (icon == null) {
    // Text alone, with room for the place dot under it.
    final dot = layer.dot ? size * 0.75 : 0.0;
    entry
      ..cellWidth = textWidth + 2 * margin
      ..cellHeight = textHeight + 2 * margin + dot
      ..textX = margin
      ..textY = margin
      ..anchorX = (textWidth + 2 * margin) / 2
      ..anchorY = (textHeight + 2 * margin + dot) / 2;
    return;
  }

  final iconWidth = icon.displayWidth * iconScale;
  final iconHeight = icon.displayHeight * iconScale;
  if (!hasText) {
    entry
      ..cellWidth = iconWidth + 2
      ..cellHeight = iconHeight + 2
      ..iconRect = ui.Rect.fromLTWH(1, 1, iconWidth, iconHeight)
      ..anchorX = iconWidth / 2 + 1
      ..anchorY = iconHeight / 2 + 1;
    return;
  }

  if (layer.iconTextFit) {
    // A shield: the icon stretched around the text.
    final width = math.max(iconWidth, textWidth + size * 0.7);
    final height = math.max(iconHeight, textHeight + size * 0.3);
    entry
      ..cellWidth = width + 2
      ..cellHeight = height + 2
      ..iconRect = ui.Rect.fromLTWH(1, 1, width, height)
      ..textX = 1 + (width - textWidth) / 2
      ..textY = 1 + (height - textHeight) / 2
      ..anchorX = width / 2 + 1
      ..anchorY = height / 2 + 1;
    return;
  }

  if (layer.textOverIcon) {
    // The text on the middle of the icon, both at their own size.
    final width = math.max(iconWidth, textWidth) + 2;
    final height = math.max(iconHeight, textHeight) + 2;
    entry
      ..cellWidth = width
      ..cellHeight = height
      ..iconRect = ui.Rect.fromLTWH(
        (width - iconWidth) / 2,
        (height - iconHeight) / 2,
        iconWidth,
        iconHeight,
      )
      ..textX = (width - textWidth) / 2
      ..textY = (height - textHeight) / 2
      ..anchorX = width / 2
      ..anchorY = height / 2;
    return;
  }

  // An icon on its place with the name under it.
  final width = math.max(iconWidth, textWidth + 2 * margin);
  entry
    ..cellWidth = width
    ..cellHeight = iconHeight + textHeight + 2 * margin
    ..iconRect = ui.Rect.fromLTWH(
      (width - iconWidth) / 2,
      0,
      iconWidth,
      iconHeight,
    )
    ..textX = (width - textWidth) / 2
    ..textY = iconHeight + margin
    ..anchorX = width / 2
    ..anchorY = iconHeight / 2;
}
