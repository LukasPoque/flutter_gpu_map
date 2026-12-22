import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../geometry/tile_mesh.dart';
import '../style/map_style.dart';
import '../style/sprite_sheet.dart';
import '../style/style_layer.dart';
import 'marker_atlas.dart';

/// How a quad of a label is laid out by `label.fmat`: the `kind` of its
/// vertices, in this order.
enum LabelQuadKind {
  /// Faces the screen, turned on it.
  screen,

  /// Lies on the ground along a line and is never upside down: the name
  /// of a street.
  line,

  /// Lies on the ground, turned with the map: a flat arrow.
  ground,

  /// Faces the screen and is turned with the map: its top points where a
  /// direction on the map points on the screen.
  screenTurnedWithMap,

  /// Lies on the ground, turned with the screen: its top points away from
  /// the viewer, unless it is turned.
  groundTurnedWithScreen;

  /// Whether quads of this kind lie on the ground.
  bool get liesOnGround =>
      this == ground || this == line || this == groundTurnedWithScreen;

  /// Whether quads of this kind turn as the map turns.
  bool get turnsWithMap => this == ground || this == screenTurnedWithMap;
}

/// The icon of a label drawn as a quad of its own: one that is turned,
/// lies on the ground, turns with the map, or is translucent. Its picture
/// is drawn upright and opaque in the atlas; the label material turns it
/// and makes it translucent, so labels that differ only in that share it.
class LabelIcon {
  /// Creates the icon of a label.
  LabelIcon({
    required this.width,
    required this.height,
    required this.anchorX,
    required this.anchorY,
    required this.u0,
    required this.v0,
    required this.u1,
    required this.v1,
    this.kind = LabelQuadKind.screen,
    this.rotate = 0,
    this.opacity = 1,
  });

  /// The size of the icon in logical pixels.
  final double width, height;

  /// Where the label's anchor is in the icon, in logical pixels from its
  /// left and top edges: its middle, or the middle of its lower edge for a
  /// pin.
  final double anchorX, anchorY;

  /// The icon's rectangle in the atlas, in texture coordinates.
  final double u0, v0, u1, v1;

  /// How the icon stands and turns. Never [LabelQuadKind.line].
  final LabelQuadKind kind;

  /// How far the icon is turned clockwise, in degrees: on the screen for
  /// [LabelQuadKind.screen] and [LabelQuadKind.groundTurnedWithScreen],
  /// from north on the map for the kinds that turn with the map. Changed in
  /// place by layers whose icons turn (markers).
  double rotate;

  /// The opacity of the icon, 0 to 1. Changed in place like [rotate].
  double opacity;

  /// Whether it faces the screen and is not turned.
  bool get isUpright => kind == LabelQuadKind.screen && rotate == 0;

  /// Where the top of the icon points: for the kinds that turn with the
  /// map as (east, north) on the map, for the others as (right, up) on
  /// the screen. The `tangent` of the label material.
  (double, double) get direction {
    final radians = rotate * math.pi / 180;
    return (math.sin(radians), math.cos(radians));
  }
}

/// One label of a tile, drawn into the tile's atlas.
///
/// A label is one quad of the atlas, or its text and its [icon] as two
/// quads; text that bends with its line is one quad per letter.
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
    this.ignorePlacement = false,
    this.styleIndex = -1,
    this.icon,
  });

  /// The index of the label's `SymbolStyle` in the layers of its style.
  final int styleIndex;

  /// Whether the label shows also where it covers others, or is covered.
  final bool overlap;

  /// Whether the label leaves the space it covers to the labels placed
  /// after it, which may then cover it.
  final bool ignorePlacement;

  /// The label text, to recognize repeats of the same name.
  final String text;

  /// The anchor in tile-local scene coordinates. Changed in place by layers
  /// whose labels move (markers that glide to a new place).
  double x, z;

  /// The icon as a quad of its own, or null when the icon (if any) is part
  /// of the picture of the label. With an icon, [width], [height],
  /// [anchorX], [anchorY] and the texture rectangle are those of the text
  /// alone: an empty rectangle for a label without text.
  final LabelIcon? icon;

  /// Whether the label has a quad besides its [icon]: its text, or the
  /// whole label.
  bool get hasBody => width > 0 && height > 0;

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

/// How the icons of [layer] stand and turn, as MapLibre's
/// `icon-rotation-alignment` and `icon-pitch-alignment` say for labels on
/// points.
LabelQuadKind iconKindOf(SymbolStyle layer) {
  final turnsWithMap = layer.iconRotationAlignment == SymbolAlignment.map;
  final lies = switch (layer.iconPitchAlignment) {
    SymbolAlignment.map => true,
    SymbolAlignment.viewport => false,
    SymbolAlignment.auto => turnsWithMap,
  };
  return switch ((turnsWithMap, lies)) {
    (false, false) => LabelQuadKind.screen,
    (true, false) => LabelQuadKind.screenTurnedWithMap,
    (true, true) => LabelQuadKind.ground,
    (false, true) => LabelQuadKind.groundTurnedWithScreen,
  };
}

/// Whether the icon of [candidate] is drawn as a quad of its own (see
/// [LabelIcon]): an icon on a point that is turned, translucent, turns with
/// the map or lies on the ground. Icons along lines and icons stretched
/// around their text keep their turn and opacity in the picture.
bool _iconApart(SymbolStyle layer, LabelCandidate candidate, double zoom) {
  if (candidate.angle != null || candidate.icon == null || layer.iconTextFit) {
    return false;
  }
  if (iconKindOf(layer) != LabelQuadKind.screen) return true;
  final rotate = candidate.look?.iconRotate ?? layer.iconRotate.at(zoom);
  final opacity = candidate.look?.iconOpacity ?? layer.iconOpacity.at(zoom);
  return rotate % 360 != 0 || opacity < 1;
}

/// [look] without the turn and the opacity of the icon, which an icon of a
/// quad of its own does not draw into its picture.
LabelLook? _withoutIconTurn(LabelLook? look) {
  if (look == null) return null;
  final rest = LabelLook(
    size: look.size,
    color: look.color,
    haloColor: look.haloColor,
    haloWidth: look.haloWidth,
    iconSize: look.iconSize,
  );
  return rest == const LabelLook() ? null : rest;
}

class _Laid {
  _Laid(this.candidate, this.style, double zoom, {this.apart = false})
    : size = candidate.look?.size ?? style.size.at(zoom),
      color = switch (candidate.look?.color) {
        final int argb => ui.Color(argb),
        null => style.color.at(zoom),
      },
      haloColor = switch (candidate.look?.haloColor) {
        final int argb => ui.Color(argb),
        null => style.haloColor.at(zoom),
      },
      haloWidth = candidate.look?.haloWidth ?? style.haloWidth.at(zoom),
      iconScale = candidate.look?.iconSize ?? style.iconSize.at(zoom),
      iconRotate = candidate.look?.iconRotate ?? style.iconRotate.at(zoom),
      iconOpacity = (candidate.look?.iconOpacity ?? style.iconOpacity.at(zoom))
          .clamp(0.0, 1.0);

  final LabelCandidate candidate;
  final SymbolStyle style;

  /// Whether the icon is a quad of its own (see [LabelIcon]): the cell then
  /// holds the icon upright on top and the text under it, and [textQuad] is
  /// where the text goes around the anchor.
  bool apart;

  /// For an icon of its own: the text's part of the cell, its size and
  /// where the anchor is in it, in logical pixels from its left and top
  /// edges (negative when the text is below the anchor).
  ui.Rect textQuad = ui.Rect.zero;
  double textAnchorX = 0, textAnchorY = 0;

  /// The look of the label: those of its style layer, or of its feature.
  final double size, haloWidth, iconScale, iconRotate, iconOpacity;
  final ui.Color color, haloColor;

  /// For a turned icon: the size it is drawn at, before it is turned.
  ui.Size iconSize = ui.Size.zero;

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

/// Places the cells of [laid] in rows and gives the size of the picture that
/// holds them, in logical pixels, or null when a side is longer than
/// [maxSide]. Tallest cells first, in rows of a width that makes the picture
/// roughly square.
ui.Size? _pack(List<_Laid> laid, double maxSide) {
  var area = 0.0;
  var widest = 0.0;
  for (final l in laid) {
    area += (l.cellWidth + 1) * (l.cellHeight + 1);
    widest = math.max(widest, l.cellWidth);
  }
  final width = math.min(
    math.max(widest + 2, math.sqrt(area * 1.25)).ceilToDouble(),
    maxSide,
  );
  final byHeight = [...laid]
    ..sort((a, b) => b.cellHeight.compareTo(a.cellHeight));
  var x = 1.0, y = 1.0, rowHeight = 0.0;
  for (final l in byHeight) {
    if (l.cellWidth + 2 > width) return null;
    if (x + l.cellWidth + 1 > width) {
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
  final height = y + rowHeight + 1;
  return height > maxSide ? null : ui.Size(width, height);
}

/// Renders the most important of [candidates] with Flutter's text engine
/// into one atlas image, with their icons from [sprites].
///
/// Returns null when there is nothing to draw. [pixelRatio] is the number of
/// atlas pixels per logical pixel. Runs on the UI isolate; the text is laid
/// out synchronously and rasterized asynchronously.
///
/// At most [maxLabels] labels that have to find room are drawn, and at most
/// [maxOverlapping] (by default as many) that show wherever they are
/// (`SymbolStyle.allowOverlap`): markers, of which a tile may hold
/// thousands, take nothing from the budget of the names beside them.
///
/// The picture is at most [maxSide] pixels wide and high. Where the labels
/// do not all fit, the most important ones are drawn.
Future<LabelAtlas?> buildLabelAtlas(
  List<LabelCandidate> candidates,
  MapStyle style,
  int styleZoom, {
  required double pixelRatio,
  SpriteSheet? sprites,
  int maxLabels = 72,
  int? maxOverlapping,
  int maxSide = MarkerAtlas.maxSide,
}) async {
  if (candidates.isEmpty) return null;
  final sorted = [...candidates]..sort((a, b) => a.rank.compareTo(b.rank));
  final zoom = styleZoom + 0.5;
  final ratio = pixelRatio.clamp(1.0, 3.0);
  final overlapping = maxOverlapping ?? maxLabels;

  var laid = <_Laid>[];
  // Labels that look the same (a thousand pins) are drawn once; icons of
  // quads of their own also when they are turned or translucent in another
  // way.
  final shared = <(int, String, String?, LabelLook?, bool), _Laid>{};
  var count = 0, overlapCount = 0;
  for (final candidate in sorted) {
    if (count >= maxLabels && overlapCount >= overlapping) break;
    final layer = style.layers[candidate.styleIndex];
    if (layer is! SymbolStyle) continue;
    final overlaps = layer.allowOverlap;
    if (overlaps ? overlapCount >= overlapping : count >= maxLabels) continue;
    void counted() => overlaps ? overlapCount++ : count++;
    final isLine = candidate.angle != null;
    final apart = _iconApart(layer, candidate, zoom);
    final look = (
      candidate.styleIndex,
      candidate.text,
      candidate.icon,
      apart ? _withoutIconTurn(candidate.look) : candidate.look,
      apart,
    );
    if (!isLine) {
      final same = shared[look];
      if (same != null) {
        same.more.add(candidate);
        counted();
        continue;
      }
    }
    final entry = _Laid(candidate, layer, zoom, apart: apart);
    final size = entry.size;

    if (candidate.text.isNotEmpty && size >= 4) {
      final halo = entry.haloWidth;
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
                color: entry.color,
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
                            color: entry.haloColor,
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
    if (icon == null) entry.apart = false;
    if (entry.apart) {
      _arrangeApart(entry, entry.iconScale);
    } else {
      _arrange(entry, size, entry.iconScale);
    }
    if (icon != null &&
        !entry.apart &&
        layer.iconAnchor == SymbolAnchor.bottom) {
      // The middle of the lower edge of the icon: a turned pin turns about
      // its tip.
      final turn = layer.iconTextFit ? 0.0 : entry.iconRotate * math.pi / 180;
      final reach = entry.iconSize.height / 2;
      entry
        ..anchorX = entry.iconRect.center.dx - reach * math.sin(turn)
        ..anchorY = entry.iconRect.center.dy + reach * math.cos(turn);
    }
    laid.add(entry);
    counted();
    if (!isLine) shared[look] = entry;
  }
  if (laid.isEmpty) return null;

  final maxLogical = (maxSide / ratio).floorToDouble();
  var size = _pack(laid, maxLogical);
  if (size == null) {
    // Too much for one picture: without the labels that are too large by
    // themselves, and then the most important ones that fit.
    bool fits(_Laid l) =>
        l.cellWidth + 2 <= maxLogical && l.cellHeight + 2 <= maxLogical;
    final fitting = laid.where(fits).toList();
    var count = fitting.length;
    while (count > 0) {
      size = _pack(fitting.sublist(0, count), maxLogical);
      if (size != null) break;
      count = math.min(count - 1, (count * 0.9).floor());
    }
    final kept = fitting.sublist(0, count);
    final keeps = kept.toSet();
    for (final l in laid) {
      if (!keeps.contains(l)) l.paragraph?.dispose();
    }
    if (size == null) return null;
    laid = kept;
  }
  final pixelWidth = (size.width * ratio).ceil();
  final pixelHeight = (size.height * ratio).ceil();

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)..scale(ratio);
  final labelSprites = <LabelSprite>[];
  for (final l in laid) {
    final layer = l.style;
    final icon = l.icon;
    if (icon != null && sprites != null && (l.apart || l.iconOpacity > 0)) {
      final iconPaint = ui.Paint()
        ..filterQuality = ui.FilterQuality.medium
        ..color = ui.Color.from(
          // An icon of its own is made translucent by the material.
          alpha: l.apart ? 1 : l.iconOpacity,
          red: 0,
          green: 0,
          blue: 0,
        );
      final source = ui.Rect.fromLTWH(
        icon.x.toDouble(),
        icon.y.toDouble(),
        icon.width.toDouble(),
        icon.height.toDouble(),
      );
      final box = l.iconRect.shift(ui.Offset(l.cellX, l.cellY));
      // A shield stretched around its text is not turned, and an icon of
      // its own is turned by the material.
      if (l.apart || l.iconRotate % 360 == 0 || layer.iconTextFit) {
        canvas.drawImageRect(sprites.image, source, box, iconPaint);
      } else {
        // Turned about the middle of its box, which holds it turned.
        canvas
          ..save()
          ..translate(box.center.dx, box.center.dy)
          ..rotate(l.iconRotate * math.pi / 180);
        canvas
          ..drawImageRect(
            sprites.image,
            source,
            ui.Rect.fromCenter(
              center: ui.Offset.zero,
              width: l.iconSize.width,
              height: l.iconSize.height,
            ),
            iconPaint,
          )
          ..restore();
      }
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
      final radius = l.size * 0.2;
      final center = ui.Offset(
        l.cellX + l.cellWidth / 2,
        l.cellY + l.cellHeight - l.margin - radius,
      );
      canvas
        ..drawCircle(
          center,
          radius + math.max(l.haloWidth, 1),
          ui.Paint()..color = l.haloColor,
        )
        ..drawCircle(center, radius, ui.Paint()..color = l.color);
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
    // The rectangle of the quad besides an icon of its own (the text, or
    // nothing), else of the whole cell.
    final bodyX = l.cellX + (l.apart ? l.textQuad.left : 0);
    final bodyY = l.cellY + (l.apart ? l.textQuad.top : 0);
    final bodyWidth = l.apart ? l.textQuad.width : l.cellWidth;
    final bodyHeight = l.apart ? l.textQuad.height : l.cellHeight;
    final iconBox = l.iconRect.shift(ui.Offset(l.cellX, l.cellY));
    for (final c in [l.candidate, ...l.more]) {
      labelSprites.add(
        LabelSprite(
          text: c.text,
          x: c.x,
          y: c.y,
          z: c.z,
          rank: c.rank,
          width: bodyWidth,
          height: bodyHeight,
          anchorX: l.apart ? l.textAnchorX : l.anchorX,
          anchorY: l.apart ? l.textAnchorY : anchorY,
          u0: bodyX * ratio / pixelWidth,
          v0: bodyY * ratio / pixelHeight,
          u1: (bodyX + bodyWidth) * ratio / pixelWidth,
          v1: (bodyY + bodyHeight) * ratio / pixelHeight,
          icon: !l.apart
              ? null
              : LabelIcon(
                  width: iconBox.width,
                  height: iconBox.height,
                  anchorX: iconBox.width / 2,
                  anchorY: layer.iconAnchor == SymbolAnchor.bottom
                      ? iconBox.height
                      : iconBox.height / 2,
                  u0: iconBox.left * ratio / pixelWidth,
                  v0: iconBox.top * ratio / pixelHeight,
                  u1: iconBox.right * ratio / pixelWidth,
                  v1: iconBox.bottom * ratio / pixelHeight,
                  kind: iconKindOf(layer),
                  rotate: c.look?.iconRotate ?? layer.iconRotate.at(zoom),
                  opacity: (c.look?.iconOpacity ?? layer.iconOpacity.at(zoom))
                      .clamp(0.0, 1.0),
                ),
          padding: layer.padding - l.margin,
          angle: c.angle,
          lineLength: c.lineLength,
          strips: strips,
          path: strips == null ? null : c.path,
          pathAnchor: c.pathAnchor,
          overlap: layer.allowOverlap,
          ignorePlacement: layer.ignorePlacement,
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

/// Sizes the cell of [entry], whose icon is a quad of its own, and places
/// the icon (upright, at the top) and the text (under it) in it. Works out
/// where the text goes around the anchor, as `_arrange` places it: under
/// the icon, or on its middle with `SymbolStyle.textOverIcon`.
void _arrangeApart(_Laid entry, double iconScale) {
  final layer = entry.style;
  final icon = entry.icon!;
  final width = icon.displayWidth * iconScale;
  final height = icon.displayHeight * iconScale;
  entry
    ..iconSize = ui.Size(width, height)
    ..iconRect = ui.Rect.fromLTWH(1, 1, width, height);
  if (entry.paragraph == null) {
    entry
      ..margin = 1
      ..cellWidth = width + 2
      ..cellHeight = height + 2;
    return;
  }
  final margin = entry.haloWidth.ceilToDouble() + 2;
  final textWidth = entry.textWidth + 2 * margin;
  final textHeight = entry.textHeight + 2 * margin;
  final bottom = layer.iconAnchor == SymbolAnchor.bottom;
  // The top of the text below the anchor, in logical pixels.
  final top = layer.textOverIcon
      ? (bottom ? -height / 2 : 0.0) - textHeight / 2
      : (bottom ? 0.0 : height / 2);
  entry
    ..margin = margin
    ..cellWidth = math.max(width + 2, textWidth)
    ..cellHeight = height + 2 + textHeight
    ..textX = margin
    ..textY = height + 2 + margin
    ..textQuad = ui.Rect.fromLTWH(0, height + 2, textWidth, textHeight)
    ..textAnchorX = textWidth / 2
    ..textAnchorY = -top;
}

/// Sizes the cell of [entry] and places its icon, text and anchor in it.
/// [size] is the font size and [iconScale] the icon's enlargement.
void _arrange(_Laid entry, double size, double iconScale) {
  final layer = entry.style;
  final icon = entry.icon;
  final hasText = entry.paragraph != null;
  final margin = hasText ? entry.haloWidth.ceilToDouble() + 2 : 1.0;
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

  var iconWidth = icon.displayWidth * iconScale;
  var iconHeight = icon.displayHeight * iconScale;
  entry.iconSize = ui.Size(iconWidth, iconHeight);
  final turn = entry.iconRotate * math.pi / 180;
  if (entry.iconRotate % 360 != 0 && !layer.iconTextFit) {
    // A turned icon takes the room of the box around it.
    // Whole quarter turns give whole boxes.
    double round(double v) => (v * 1e9).roundToDouble() / 1e9;
    final c = round(math.cos(turn).abs()), s = round(math.sin(turn).abs());
    (iconWidth, iconHeight) = (
      iconWidth * c + iconHeight * s,
      iconWidth * s + iconHeight * c,
    );
  }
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
      ..iconSize = ui.Size(width, height)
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
