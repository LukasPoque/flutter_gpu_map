import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../layers/marker_layer.dart' show MarkerIcon;

/// The look of the texts under markers, as their layer sets it.
typedef MarkerTextStyle = ({
  ui.Color color,
  ui.Color halo,
  double size,
  String? fontFamily,
});

/// Where a picture is in a [MarkerAtlas].
@immutable
class MarkerCell {
  /// Creates the place of a picture of [width] by [height] logical pixels
  /// at [u0], [v0] to [u1], [v1] of the atlas.
  const MarkerCell(this.u0, this.v0, this.u1, this.v1, this.width, this.height);

  /// The rectangle of the picture in the atlas, in texture coordinates.
  final double u0, v0, u1, v1;

  /// The size of the picture in logical pixels: for a text with the clear
  /// margin around it that its outline needs.
  final double width, height;
}

/// The pictures that markers are drawn from: their icons and their texts.
abstract interface class MarkerCells {
  /// The picture of [icon], or null when it is not in the atlas.
  MarkerCell? iconCell(MarkerIcon icon);

  /// The picture of [text], or null when it is not in the atlas.
  MarkerCell? textCell(String text);
}

/// One picture of the icons and the texts of the markers of a layer that
/// are drawn without tiles. Made again only when a marker needs a picture
/// that is not in it: markers that move, turn or fade need none.
class MarkerAtlas implements MarkerCells {
  MarkerAtlas._(
    this.pixels,
    this.width,
    this.height,
    this.pixelRatio,
    this.style,
    this._icons,
    this._texts,
    this._asked,
  );

  /// The longest side of an atlas in physical pixels. Texts that do not fit
  /// are left out.
  static const int maxSide = 4096;

  /// Premultiplied RGBA pixels, [width] by [height].
  final Uint8List pixels;

  /// The size of the atlas in physical pixels.
  final int width, height;

  /// Physical pixels per logical pixel.
  final double pixelRatio;

  /// The look of the texts.
  final MarkerTextStyle style;

  final Map<MarkerIcon, MarkerCell> _icons;
  final Map<String, MarkerCell> _texts;
  // The texts it was made for, also those that did not fit.
  final Set<String> _asked;

  @override
  MarkerCell? iconCell(MarkerIcon icon) => _icons[icon];

  @override
  MarkerCell? textCell(String text) => _texts[text];

  /// The number of icons and of texts in the atlas.
  ({int icons, int texts}) get counts =>
      (icons: _icons.length, texts: _texts.length);

  /// Whether the atlas was made for all of [icons] and [texts] in [style]
  /// at [pixelRatio], so that markers with them need no new one.
  bool holds(
    Iterable<MarkerIcon> icons,
    Iterable<String> texts,
    MarkerTextStyle style,
    double pixelRatio,
  ) =>
      style == this.style &&
      pixelRatio == this.pixelRatio &&
      icons.every(_icons.containsKey) &&
      texts.every(_asked.contains);

  /// Draws [icons] and [texts] in [style] at [pixelRatio] physical pixels
  /// per logical pixel (1 to 3). Icons come first; texts that no longer fit
  /// into [maxSide] are left out.
  static Future<MarkerAtlas> build({
    required Iterable<MarkerIcon> icons,
    required Iterable<String> texts,
    required MarkerTextStyle style,
    required double pixelRatio,
  }) async {
    final ratio = pixelRatio.clamp(1.0, 3.0);
    final maxLogical = (maxSide / ratio).floorToDouble();
    final iconList = icons.toSet().toList();
    final textList = texts.toSet().toList();

    // The texts, laid out with an outline as the tiles' labels are.
    final halo = 1.5;
    final margin = halo.ceilToDouble() + 2;
    final paragraphs = <ui.Paragraph>[];
    for (final text in textList) {
      final paragraph =
          (ui.ParagraphBuilder(
                  ui.ParagraphStyle(
                    textAlign: ui.TextAlign.center,
                    maxLines: 3,
                    height: 1.15,
                  ),
                )
                ..pushStyle(
                  ui.TextStyle(
                    color: style.color,
                    fontSize: style.size,
                    fontWeight: ui.FontWeight.w600,
                    fontFamily: style.fontFamily,
                    shadows: [
                      for (var i = 0; i < 8; i++)
                        ui.Shadow(
                          color: style.halo,
                          offset: ui.Offset(
                            math.cos(i * math.pi / 4) * halo,
                            math.sin(i * math.pi / 4) * halo,
                          ),
                          blurRadius: 0.6,
                        ),
                    ],
                  ),
                )
                ..addText(text))
              .build()
            ..layout(const ui.ParagraphConstraints(width: double.infinity));
      // Wrap long names, but never inside a word.
      final wrap = math.max(
        9 * style.size,
        paragraph.minIntrinsicWidth.ceilToDouble() + 1,
      );
      if (paragraph.longestLine > wrap) {
        paragraph.layout(ui.ParagraphConstraints(width: wrap));
      }
      final width = paragraph.longestLine.ceilToDouble();
      paragraph.layout(ui.ParagraphConstraints(width: width + 1));
      paragraphs.add(paragraph);
    }

    // Sizes in logical pixels: icons, then texts with their margins.
    final sizes = [
      for (final icon in iconList) icon.painter.size,
      for (final paragraph in paragraphs)
        ui.Size(
          paragraph.longestLine.ceilToDouble() + 1 + 2 * margin,
          paragraph.height.ceilToDouble() + 2 * margin,
        ),
    ];
    var area = 0.0, widest = 0.0;
    for (final size in sizes) {
      area += (size.width + 2) * (size.height + 2);
      widest = math.max(widest, size.width);
    }
    final atlasWidth = math
        .min(maxLogical, math.max(widest + 2, math.sqrt(area * 1.25)))
        .ceilToDouble();

    // Shelves in the order given, so that what does not fit is last.
    final places = List<ui.Offset?>.filled(sizes.length, null);
    var x = 1.0, y = 1.0, row = 0.0, used = 0.0;
    var full = false;
    for (var i = 0; i < sizes.length && !full; i++) {
      final size = sizes[i];
      if (size.width + 2 > atlasWidth || size.height + 2 > maxLogical) {
        continue;
      }
      if (x + size.width + 1 > atlasWidth) {
        x = 1;
        y += row + 1;
        row = 0;
      }
      if (y + size.height + 1 > maxLogical) {
        full = true;
        break;
      }
      places[i] = ui.Offset(x, y);
      x += size.width + 1;
      row = math.max(row, size.height);
      used = math.max(used, y + row + 1);
    }
    if (full) {
      debugPrint(
        'flutter_gpu_map: the texts of the markers do not all fit into one '
        'picture; some are left out',
      );
    }

    final pixelWidth = math.max(1, (atlasWidth * ratio).ceil());
    final pixelHeight = math.max(1, (math.max(used, 2) * ratio).ceil());
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)..scale(ratio);
    final iconCells = <MarkerIcon, MarkerCell>{};
    final textCells = <String, MarkerCell>{};
    MarkerCell cell(ui.Offset at, ui.Size size) => MarkerCell(
      at.dx * ratio / pixelWidth,
      at.dy * ratio / pixelHeight,
      (at.dx + size.width) * ratio / pixelWidth,
      (at.dy + size.height) * ratio / pixelHeight,
      size.width,
      size.height,
    );
    for (var i = 0; i < sizes.length; i++) {
      final at = places[i];
      if (at == null) continue;
      final size = sizes[i];
      if (i < iconList.length) {
        final painter = iconList[i].painter;
        canvas
          ..save()
          ..translate(at.dx, at.dy)
          ..clipRect(ui.Offset.zero & size);
        painter.paint(canvas, painter.size);
        canvas.restore();
        iconCells[iconList[i]] = cell(at, size);
      } else {
        final k = i - iconList.length;
        canvas.drawParagraph(paragraphs[k], at + ui.Offset(margin, margin));
        textCells[textList[k]] = cell(at, size);
      }
    }
    final picture = recorder.endRecording();
    for (final paragraph in paragraphs) {
      paragraph.dispose();
    }
    final image = await picture.toImage(pixelWidth, pixelHeight);
    picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return MarkerAtlas._(
      data == null
          ? Uint8List(pixelWidth * pixelHeight * 4)
          : data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      pixelWidth,
      pixelHeight,
      ratio,
      style,
      iconCells,
      textCells,
      textList.toSet(),
    );
  }
}
