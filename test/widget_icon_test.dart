import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
// MaterialApp, Scaffold and Chip, for the contexts apps have.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_gpu_map/flutter_gpu_map.dart';
import 'package:flutter_gpu_map/src/labels/marker_atlas.dart';
import 'package:flutter_test/flutter_test.dart';

/// Assets in memory, with the manifest `Image.asset` asks for.
class _Bundle extends CachingAssetBundle {
  _Bundle(this.files);

  final Map<String, Uint8List> files;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage({
        for (final name in files.keys)
          name: [
            {'asset': name},
          ],
      })!;
    }
    final bytes = files[key];
    if (bytes == null) throw FlutterError('No asset $key');
    return ByteData.sublistView(bytes);
  }
}

/// An image that never arrives.
class _Never extends ImageProvider<_Never> {
  const _Never();

  @override
  Future<_Never> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_Never key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(Completer<ImageInfo>().future);
}

/// Tells when its state is disposed.
class _Probe extends StatefulWidget {
  const _Probe(this.disposed);

  final void Function() disposed;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  void dispose() {
    widget.disposed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      const SizedBox(width: 4, height: 4, child: ColoredBox(color: _red));
}

/// Strings of an app that are loaded asynchronously.
class _Late {
  final name = 'late';
}

class _LateDelegate extends LocalizationsDelegate<_Late> {
  const _LateDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<_Late> load(Locale locale) async => _Late();

  @override
  bool shouldReload(_LateDelegate old) => false;
}

var _slowLoads = 0;

/// Strings that load at once for the app, and never again.
class _SlowDelegate extends LocalizationsDelegate<_Late> {
  const _SlowDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<_Late> load(Locale locale) => _slowLoads++ == 0
      ? SynchronousFuture(_Late())
      : Completer<_Late>().future;

  @override
  bool shouldReload(_SlowDelegate old) => false;
}

class _Broken extends StatelessWidget {
  const _Broken();

  @override
  Widget build(BuildContext context) => throw StateError('broken on purpose');
}

const _red = ui.Color(0xFFFF0000);
const _blue = ui.Color(0xFF0000FF);
const _green = ui.Color(0xFF00FF00);

/// The color of pixel ([x], [y]) of [pixels], an image [width] pixels wide
/// in straight RGBA.
ui.Color _at(ByteData pixels, int width, int x, int y) {
  final i = (y * width + x) * 4;
  return ui.Color.fromARGB(
    pixels.getUint8(i + 3),
    pixels.getUint8(i),
    pixels.getUint8(i + 1),
    pixels.getUint8(i + 2),
  );
}

Future<ByteData> _pixels(ui.Image image) async =>
    (await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;

/// A place in a widget tree under [wrap], for the context of a picture.
Future<BuildContext> _contextUnder(
  WidgetTester tester,
  Widget Function(Widget child) wrap,
) async {
  late BuildContext context;
  await tester.pumpWidget(
    wrap(
      Builder(
        builder: (inner) {
          context = inner;
          return const SizedBox();
        },
      ),
    ),
  );
  return context;
}

Widget _plain(Widget child) => MediaQuery(
  data: const MediaQueryData(devicePixelRatio: 2),
  child: Directionality(textDirection: TextDirection.ltr, child: child),
);

/// Two halves of 5 by 10 logical pixels: red on the left, blue on the right.
const _halves = SizedBox(
  width: 10,
  height: 10,
  child: Row(
    textDirection: TextDirection.ltr,
    children: [
      SizedBox(width: 5, height: 10, child: ColoredBox(color: _red)),
      SizedBox(width: 5, height: 10, child: ColoredBox(color: _blue)),
    ],
  ),
);

void main() {
  group('MarkerIcon.fromWidget', () {
    testWidgets('draws the widget at its size and the pixel ratio', (
      tester,
    ) async {
      final context = await _contextUnder(tester, _plain);
      await tester.runAsync(() async {
        final sharp = await MarkerIcon.fromWidget(
          const SizedBox(width: 20, height: 10, child: ColoredBox(color: _red)),
          context: context,
          pixelRatio: 3,
          anchor: SymbolAnchor.bottom,
        );
        expect((sharp.image!.width, sharp.image!.height), (60, 30));
        expect(sharp.size, 20);
        expect(sharp.painter.size, const Size(20, 10));
        expect(sharp.anchor, SymbolAnchor.bottom);
        final pixels = await _pixels(sharp.image!);
        expect(_at(pixels, 60, 30, 15), _red);
        sharp.dispose();

        // The pixel ratio of the screen of the context.
        final plain = await MarkerIcon.fromWidget(
          const SizedBox(width: 20, height: 10),
          context: context,
        );
        expect((plain.image!.width, plain.image!.height), (40, 20));
        expect(plain.anchor, SymbolAnchor.center);
        plain.dispose();

        // A size given wins over the widget's own.
        final sized = await MarkerIcon.fromWidget(
          const SizedBox(width: 20, height: 10),
          context: context,
          size: const Size(30, 15),
          pixelRatio: 1,
        );
        expect((sized.image!.width, sized.image!.height), (30, 15));
        sized.dispose();

        // A widget that fills what it gets fills the largest size.
        final filling = await MarkerIcon.fromWidget(
          Container(color: _red),
          context: context,
          pixelRatio: 1,
          maxSize: const Size(50, 40),
        );
        expect((filling.image!.width, filling.image!.height), (50, 40));
        filling.dispose();

        // Parts of a pixel: the picture takes the whole last pixel, and the
        // icon is as large as the picture.
        final odd = await MarkerIcon.fromWidget(
          const SizedBox(width: 10.2, height: 5),
          context: context,
          pixelRatio: 2,
        );
        expect(odd.image!.width, 21);
        expect(odd.size, 10.5);
        expect(odd.painter.size.height, 5);
        odd.dispose();
      });
    });

    testWidgets('takes the theme and the text direction of the context', (
      tester,
    ) async {
      final context = await _contextUnder(
        tester,
        (child) => MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 1),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: DefaultTextStyle(
              style: const TextStyle(color: _green),
              child: IconTheme(
                data: const IconThemeData(color: _blue),
                child: child,
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        final icon = await MarkerIcon.fromWidget(
          Builder(
            builder: (context) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 10,
                  height: 10,
                  child: ColoredBox(
                    color: DefaultTextStyle.of(context).style.color!,
                  ),
                ),
                SizedBox(
                  width: 10,
                  height: 10,
                  child: ColoredBox(color: IconTheme.of(context).color!),
                ),
              ],
            ),
          ),
          context: context,
        );
        expect((icon.image!.width, icon.image!.height), (20, 10));
        final pixels = await _pixels(icon.image!);
        // From right to left: the first child on the right.
        expect(_at(pixels, 20, 15, 5), _green);
        expect(_at(pixels, 20, 5, 5), _blue);
        icon.dispose();
      });
    });

    testWidgets('takes the localizations of the context', (tester) async {
      final context = await _contextUnder(
        tester,
        (child) => _plain(
          Localizations(
            locale: const Locale('de'),
            delegates: const [DefaultWidgetsLocalizations.delegate],
            child: child,
          ),
        ),
      );
      Locale? seen;
      await tester.runAsync(() async {
        final icon = await MarkerIcon.fromWidget(
          Builder(
            builder: (context) {
              seen = Localizations.localeOf(context);
              return const SizedBox(width: 2, height: 2);
            },
          ),
          context: context,
        );
        icon.dispose();
      });
      expect(seen, const Locale('de'));
    });

    testWidgets('waits for the images in the widget', (tester) async {
      final png = (await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(
          recorder,
        ).drawRect(const Rect.fromLTWH(0, 0, 8, 8), ui.Paint()..color = _red);
        final image = await recorder.endRecording().toImage(8, 8);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        return bytes!.buffer.asUint8List();
      }))!;
      final context = await _contextUnder(
        tester,
        (child) => _plain(
          DefaultAssetBundle(bundle: _Bundle({'dot.png': png}), child: child),
        ),
      );
      await tester.runAsync(() async {
        final icon = await MarkerIcon.fromWidget(
          Image.asset('dot.png', width: 10, height: 10, fit: BoxFit.fill),
          context: context,
          pixelRatio: 1,
        );
        final pixels = await _pixels(icon.image!);
        expect(_at(pixels, 10, 5, 5), _red);
        icon.dispose();

        // An image that never arrives is waited for no longer than asked.
        final waited = Stopwatch()..start();
        final empty = await MarkerIcon.fromWidget(
          const Image(image: _Never(), width: 10, height: 10),
          context: context,
          pixelRatio: 1,
          imageTimeout: const Duration(milliseconds: 100),
        );
        expect(waited.elapsedMilliseconds, lessThan(2000));
        expect((empty.image!.width, empty.image!.height), (10, 10));
        empty.dispose();
      });
    });

    testWidgets('lets go of the widget, and says what went wrong', (
      tester,
    ) async {
      final context = await _contextUnder(tester, _plain);
      await tester.runAsync(() async {
        var disposed = false;
        final icon = await MarkerIcon.fromWidget(
          _Probe(() => disposed = true),
          context: context,
        );
        expect(disposed, isTrue, reason: 'the widget is unmounted');
        icon.dispose();

        await expectLater(
          MarkerIcon.fromWidget(const _Broken(), context: context),
          throwsA(
            isA<FlutterError>().having(
              (e) => e.message,
              'message',
              contains('broken on purpose'),
            ),
          ),
        );
        await expectLater(
          MarkerIcon.fromWidget(const SizedBox.shrink(), context: context),
          throwsStateError,
        );
        await expectLater(
          MarkerIcon.fromWidget(
            const SizedBox(),
            context: context,
            size: const Size(0, 10),
          ),
          throwsArgumentError,
        );
        await expectLater(
          MarkerIcon.fromWidget(
            const SizedBox(width: 1, height: 1),
            context: context,
            pixelRatio: 0,
          ),
          throwsArgumentError,
        );
      });
      // A context that is gone.
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(
        () => expectLater(
          MarkerIcon.fromWidget(
            const SizedBox(width: 1, height: 1),
            context: context,
          ),
          throwsStateError,
        ),
      );
    });

    testWidgets('waits for localizations that load asynchronously', (
      tester,
    ) async {
      late BuildContext context;
      await tester.pumpWidget(
        _plain(
          Localizations(
            locale: const Locale('de'),
            delegates: const [
              DefaultWidgetsLocalizations.delegate,
              _LateDelegate(),
            ],
            child: Builder(
              builder: (inner) {
                context = inner;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      // The app's own strings arrive a moment later, as they do in apps
      // whose delegate's `load` is `async`.
      await tester.pump();
      expect(Localizations.of<_Late>(context, _Late), isNotNull);
      await tester.runAsync(() async {
        String? seen;
        final icon = await MarkerIcon.fromWidget(
          Builder(
            builder: (context) {
              seen = Localizations.of<_Late>(context, _Late)?.name;
              return const SizedBox(
                width: 10,
                height: 10,
                child: ColoredBox(color: _red),
              );
            },
          ),
          context: context,
          pixelRatio: 1,
        );
        expect((icon.image!.width, icon.image!.height), (10, 10));
        expect(seen, 'late');
        icon.dispose();
      });
    });

    testWidgets('says so when localizations do not load in time', (
      tester,
    ) async {
      final context = await _contextUnder(
        tester,
        (child) => _plain(
          Localizations(
            locale: const Locale('de'),
            delegates: const [
              DefaultWidgetsLocalizations.delegate,
              _SlowDelegate(),
            ],
            child: child,
          ),
        ),
      );
      await tester.runAsync(() async {
        final waited = Stopwatch()..start();
        await expectLater(
          MarkerIcon.fromWidget(
            const SizedBox(width: 10, height: 10),
            context: context,
            imageTimeout: const Duration(milliseconds: 100),
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('localizations'),
            ),
          ),
        );
        expect(waited.elapsedMilliseconds, lessThan(2000));
      });
    });

    testWidgets('draws a Material widget in a transparent Material, as the '
        'README shows', (tester) async {
      final context = await _contextUnder(
        tester,
        (child) => MaterialApp(home: Scaffold(body: child)),
      );
      await tester.runAsync(() async {
        final badge = await MarkerIcon.fromWidget(
          const Material(
            type: MaterialType.transparency,
            child: Badge(
              label: Text('12'),
              child: Icon(Icons.local_cafe, size: 32),
            ),
          ),
          context: context,
          anchor: SymbolAnchor.bottom,
        );
        expect(badge.image, isNotNull);
        badge.dispose();
        // Widgets that find their parts by a GlobalKey (Material's Ink, in
        // chips and list tiles) cannot be drawn off screen, as the docs say.
        await expectLater(
          MarkerIcon.fromWidget(
            const Material(
              type: MaterialType.transparency,
              child: Chip(label: Text('12')),
            ),
            context: context,
          ),
          throwsA(isA<FlutterError>()),
        );
      });
    });

    testWidgets('a text in a transparent Material has the text style of the '
        'app, also from the context of a page', (tester) async {
      // The context a page's State has: under the MaterialApp, above the
      // Scaffold its build returns.
      late BuildContext page;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              page = context;
              return const Scaffold(body: SizedBox());
            },
          ),
        ),
      );
      TextStyle? seen;
      await tester.runAsync(() async {
        final icon = await MarkerIcon.fromWidget(
          Material(
            type: MaterialType.transparency,
            child: Builder(
              builder: (context) {
                seen = DefaultTextStyle.of(context).style;
                return const Text('12 seats');
              },
            ),
          ),
          context: page,
          pixelRatio: 1,
        );
        icon.dispose();
      });
      // Without the Material: Flutter's fallback style, 48 pixels, red,
      // with a yellow double underline.
      expect(seen!.debugLabel, isNot(contains('fallback style')));
      expect(seen!.fontSize, 14);
      expect(seen!.decoration, isNot(TextDecoration.underline));
    });

    testWidgets('stays sharp in the pictures of the markers', (tester) async {
      final context = await _contextUnder(tester, _plain);
      await tester.runAsync(() async {
        final icon = await MarkerIcon.fromWidget(
          _halves,
          context: context,
          pixelRatio: 3,
        );
        // Markers without clusters: one picture at the screen's ratio.
        final atlas = await MarkerAtlas.build(
          icons: [icon],
          texts: const [],
          style: (
            color: const ui.Color(0xFF000000),
            halo: const ui.Color(0xFFFFFFFF),
            size: 12,
            fontFamily: null,
          ),
          pixelRatio: 3,
        );
        final cell = atlas.iconCell(icon)!;
        final left = (cell.u0 * atlas.width).round();
        final top = (cell.v0 * atlas.height).round();
        final rgba = ByteData.sublistView(atlas.pixels);
        // The edge between the halves is between two pixels, as in the
        // picture of the widget: 15 pixels of red, then blue.
        ui.Color atlasAt(int x) {
          final i = ((top + 15) * atlas.width + left + x) * 4;
          return ui.Color.fromARGB(
            rgba.getUint8(i + 3),
            rgba.getUint8(i),
            rgba.getUint8(i + 1),
            rgba.getUint8(i + 2),
          );
        }

        expect(atlasAt(14), _red);
        expect(atlasAt(15), _blue);

        // Markers with clusters: a sprite sheet of three pixels per logical
        // pixel.
        final sheet = SpriteSheet.paint({'badge': icon.painter});
        final at = sheet.images['badge']!;
        expect((at.width, at.height), (30, 30));
        final pixels = await _pixels(sheet.image);
        expect(_at(pixels, sheet.width, at.x + 14, at.y + 15), _red);
        expect(_at(pixels, sheet.width, at.x + 15, at.y + 15), _blue);
        sheet.dispose();
        icon.dispose();
      });
    });
  });
}
