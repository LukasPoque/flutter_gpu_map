import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../tiles/url_privacy.dart';

/// Where one image sits in a sprite sheet.
///
/// Plain data, so the index of a sheet can be handed to a background
/// isolate.
@immutable
class SpriteImage {
  /// Creates the description of an image at ([x], [y]) in the sheet, of
  /// [width] by [height] pixels.
  const SpriteImage({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.pixelRatio = 1,
  });

  /// The position of the image in the sheet, in pixels.
  final int x, y;

  /// The size of the image in the sheet, in pixels.
  final int width, height;

  /// Sheet pixels per logical pixel: 2 for a `@2x` sheet.
  final double pixelRatio;

  /// The width the image is drawn at, in logical pixels.
  double get displayWidth => width / pixelRatio;

  /// The height the image is drawn at, in logical pixels.
  double get displayHeight => height / pixelRatio;
}

/// Paints one picture of a sheet made with [SpriteSheet.paint].
@immutable
class SpritePainter {
  /// Creates a painter of a picture of [size] logical pixels.
  const SpritePainter(this.size, this.paint);

  /// The size of the picture in logical pixels.
  final ui.Size size;

  /// Paints the picture on [canvas], from the origin to [size].
  final void Function(ui.Canvas canvas, ui.Size size) paint;
}

/// A sprite sheet in the MapLibre / Mapbox format: one picture holding many
/// small images (icons, road shields, fill patterns) and an index of where
/// each one is.
class SpriteSheet {
  /// Creates a sheet from its decoded [image] and the index [images].
  SpriteSheet(this.image, this.images);

  /// Creates a sheet from the decoded [index] document (`sprite.json`) and
  /// its [image].
  factory SpriteSheet.fromJson(Map<String, Object?> index, ui.Image image) =>
      SpriteSheet(image, parseSpriteIndex(index));

  /// Makes a sheet of pictures of your own, such as the icons of markers:
  /// [images] by the names that style layers call them (`iconImage`,
  /// `pattern`). [pixelRatio] is the number of pixels of the pictures per
  /// logical pixel: 2 for pictures made for dense screens.
  factory SpriteSheet.fromImages(
    Map<String, ui.Image> images, {
    double pixelRatio = 1,
  }) {
    // One row, each picture with a clear pixel around it.
    var width = 1, height = 2;
    final index = <String, SpriteImage>{};
    for (final entry in images.entries) {
      final image = entry.value;
      index[entry.key] = SpriteImage(
        x: width,
        y: 1,
        width: image.width,
        height: image.height,
        pixelRatio: pixelRatio,
      );
      width += image.width + 1;
      if (image.height + 2 > height) height = image.height + 2;
    }
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    for (final entry in images.entries) {
      final at = index[entry.key]!;
      canvas.drawImage(
        entry.value,
        ui.Offset(at.x.toDouble(), at.y.toDouble()),
        ui.Paint(),
      );
    }
    final picture = recorder.endRecording();
    final sheet = picture.toImageSync(width, height);
    picture.dispose();
    return SpriteSheet(sheet, index);
  }

  /// Makes a sheet of pictures drawn here: every entry of [painters]
  /// paints one picture of its [SpritePainter.size] in logical pixels. The
  /// sheet has [pixelRatio] pixels per logical pixel.
  factory SpriteSheet.paint(
    Map<String, SpritePainter> painters, {
    double pixelRatio = 3,
  }) {
    var width = 1, height = 2;
    final index = <String, SpriteImage>{};
    for (final entry in painters.entries) {
      final w = (entry.value.size.width * pixelRatio).ceil();
      final h = (entry.value.size.height * pixelRatio).ceil();
      index[entry.key] = SpriteImage(
        x: width,
        y: 1,
        width: w,
        height: h,
        pixelRatio: pixelRatio,
      );
      width += w + 1;
      if (h + 2 > height) height = h + 2;
    }
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    for (final entry in painters.entries) {
      final at = index[entry.key]!;
      canvas
        ..save()
        ..translate(at.x.toDouble(), at.y.toDouble())
        ..clipRect(
          ui.Rect.fromLTWH(0, 0, at.width.toDouble(), at.height.toDouble()),
        )
        ..scale(pixelRatio);
      entry.value.paint(canvas, entry.value.size);
      canvas.restore();
    }
    final picture = recorder.endRecording();
    final sheet = picture.toImageSync(width, height);
    picture.dispose();
    return SpriteSheet(sheet, index);
  }

  /// The picture.
  final ui.Image image;

  /// The images by name.
  final Map<String, SpriteImage> images;

  /// The width of the picture in pixels.
  int get width => image.width;

  /// The height of the picture in pixels.
  int get height => image.height;

  /// Downloads the sheet at [url]: the address of a sprite without its file
  /// extension, as a style document's `sprite` gives it. With [highDpi] the
  /// double-resolution sheet is tried first.
  static Future<SpriteSheet> load(
    String url, {
    http.Client? httpClient,
    Map<String, String> headers = const {},
    bool highDpi = false,
  }) async {
    final client = httpClient ?? http.Client();
    try {
      Future<SpriteSheet?> attempt(String suffix) async {
        final index = await client.get(
          spriteUri(url, '$suffix.json'),
          headers: headers,
        );
        if (index.statusCode != 200) return null;
        final picture = await client.get(
          spriteUri(url, '$suffix.png'),
          headers: headers,
        );
        if (picture.statusCode != 200) return null;
        final Object? json = jsonDecode(utf8.decode(index.bodyBytes));
        if (json is! Map<String, Object?>) return null;
        return SpriteSheet.fromJson(json, await _decode(picture.bodyBytes));
      }

      final sheet =
          (highDpi ? await attempt('@2x') : null) ?? await attempt('');
      if (sheet == null) {
        throw http.ClientException(
          'No sprite sheet at this address',
          shownUri(Uri.parse(url)),
        );
      }
      return sheet;
    } on http.ClientException catch (error) {
      // The text of the exception has the address, keys included.
      throw http.ClientException(
        withoutSecrets(error.message),
        shownUri(error.uri ?? Uri.parse(url)),
      );
    } finally {
      if (httpClient == null) client.close();
    }
  }

  static Future<ui.Image> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  /// Releases the picture.
  void dispose() => image.dispose();
}

/// The address of the part of the sprite at [base] that ends in [suffix]
/// (`.json`, `@2x.png`), keeping a query string such as an API key.
Uri spriteUri(String base, String suffix) {
  final query = base.indexOf('?');
  return Uri.parse(
    query < 0
        ? '$base$suffix'
        : '${base.substring(0, query)}$suffix${base.substring(query)}',
  );
}

/// Reads the index document of a sprite sheet.
Map<String, SpriteImage> parseSpriteIndex(Map<String, Object?> index) {
  final images = <String, SpriteImage>{};
  for (final entry in index.entries) {
    final value = entry.value;
    if (value is! Map) continue;
    final x = value['x'], y = value['y'];
    final width = value['width'], height = value['height'];
    if (x is! num || y is! num || width is! num || height is! num) continue;
    if (width <= 0 || height <= 0) continue;
    images[entry.key] = SpriteImage(
      x: x.toInt(),
      y: y.toInt(),
      width: width.toInt(),
      height: height.toInt(),
      pixelRatio: (value['pixelRatio'] as num?)?.toDouble() ?? 1,
    );
  }
  return images;
}

/// Replaces every `{property}` in [template] by the value [lookup] gives for
/// it. Returns null when a property is missing, so that an image name with a
/// hole in it is never looked up.
String? fillTemplate(String template, Object? Function(String key) lookup) {
  if (!template.contains('{')) return template;
  var missing = false;
  final filled = template.replaceAllMapped(RegExp(r'\{([^}]+)\}'), (match) {
    final value = lookup(match.group(1)!);
    if (value == null) {
      missing = true;
      return '';
    }
    // Whole numbers arrive as doubles from some tiles.
    if (value is double && value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return '$value';
  });
  return missing ? null : filled;
}
