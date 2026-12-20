import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A picture of a widget and its size in logical pixels.
typedef WidgetPicture = ({ui.Image image, Size size, double pixelRatio});

/// Draws [widget] once, off screen, into a picture of [pixelRatio] pixels
/// per logical pixel (by default that of the screen of [context]).
///
/// The widget gets the themes (`InheritedTheme.captureAll`), the text
/// direction, the media query, the localizations and the asset bundle of
/// [context]. It is
/// [size] large, or as large as it makes itself within [maxSize]. Images in
/// it (`Image.asset`, `Image.network`), and localizations that load
/// asynchronously, are waited for, frame after frame, for at most [wait];
/// the picture then shows what has arrived. Fonts are not waited for: a
/// font the app loads itself must be there first.
///
/// Throws an [ArgumentError] for a [size] or [pixelRatio] that is not
/// positive, a [StateError] when [context] is no longer mounted, its
/// localizations did not load within [wait], or the widget takes no room,
/// and a [FlutterError] with the first error the widget reported while it
/// was built, laid out or painted.
Future<WidgetPicture> pictureOfWidget(
  Widget widget, {
  required BuildContext context,
  Size? size,
  double? pixelRatio,
  Size maxSize = const Size(256, 256),
  Duration wait = const Duration(seconds: 3),
}) async {
  if (size != null &&
      (!(size.width > 0) ||
          !(size.height > 0) ||
          !size.width.isFinite ||
          !size.height.isFinite)) {
    throw ArgumentError.value(size, 'size', 'must be positive and finite');
  }
  if (!context.mounted) {
    throw StateError('The context of the picture is no longer mounted.');
  }
  final ratio =
      pixelRatio ??
      MediaQuery.maybeDevicePixelRatioOf(context) ??
      View.maybeOf(context)?.devicePixelRatio ??
      1.0;
  if (!(ratio > 0) || !ratio.isFinite) {
    throw ArgumentError.value(pixelRatio, 'pixelRatio', 'must be positive');
  }
  final dispatcher = WidgetsBinding.instance.platformDispatcher;
  final view =
      View.maybeOf(context) ??
      dispatcher.implicitView ??
      dispatcher.views.first;

  // What the widget inherits where the app asks for its picture.
  Widget tree = InheritedTheme.captureAll(
    context,
    size == null ? widget : SizedBox.fromSize(size: size, child: widget),
  );
  // The assets of `Image.asset` come from the bundle the app gives.
  tree = DefaultAssetBundle(
    bundle: DefaultAssetBundle.of(context),
    child: tree,
  );
  final media = MediaQuery.maybeOf(context) ?? MediaQueryData.fromView(view);
  tree = MediaQuery(
    data: media.copyWith(devicePixelRatio: ratio),
    child: tree,
  );
  if (Directionality.maybeOf(context) case final direction?) {
    tree = Directionality(textDirection: direction, child: tree);
  }
  // A `Localizations` builds nothing until its delegates have loaded, which
  // some do asynchronously: the widget is there once this has built.
  var localized = true;
  if (Localizations.maybeLocaleOf(context) != null) {
    localized = false;
    final inner = tree;
    tree = Localizations.override(
      context: context,
      child: Builder(
        builder: (_) {
          localized = true;
          return inner;
        },
      ),
    );
  }

  final room = size ?? maxSize;
  final boundary = RenderRepaintBoundary();
  final positioned = RenderPositionedBox(
    alignment: Alignment.topLeft,
    child: boundary,
  );
  final renderView = RenderView(
    view: view,
    child: positioned,
    configuration: ViewConfiguration(
      logicalConstraints: BoxConstraints.tight(room),
      physicalConstraints: BoxConstraints.tight(room * ratio),
      devicePixelRatio: ratio,
    ),
  );
  final pipelineOwner = PipelineOwner()..rootNode = renderView;
  renderView.prepareInitialFrame();
  final focusManager = FocusManager();
  final buildOwner = BuildOwner(focusManager: focusManager);
  final errors = <FlutterErrorDetails>[];

  /// Runs [step] with the errors it reports kept, instead of drawn into
  /// the picture as an error widget.
  void keepingErrors(void Function() step) {
    final previous = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      step();
    } finally {
      FlutterError.onError = previous;
    }
  }

  RenderObjectToWidgetElement<RenderBox>? root;

  /// Builds what changed (the first time: everything), lays it out and
  /// paints it.
  void pump() => keepingErrors(() {
    final element = root ??= RenderObjectToWidgetAdapter<RenderBox>(
      container: boundary,
      debugShortDescription: 'marker picture',
      child: tree,
    ).attachToRenderTree(buildOwner);
    buildOwner
      ..buildScope(element)
      ..finalizeTree();
    pipelineOwner
      ..flushLayout()
      ..flushCompositingBits()
      ..flushPaint();
  });

  /// Whether the localizations or an image of the widget have not arrived
  /// yet.
  bool waiting() {
    if (!localized) return true;
    var found = false;
    void visit(Element element) {
      if (found) return;
      final widget = element.widget;
      if (widget is RawImage && widget.image == null) {
        found = true;
        return;
      }
      element.visitChildren(visit);
    }

    root?.visitChildren(visit);
    return found;
  }

  try {
    pump();
    final deadline = DateTime.now().add(wait);
    while (errors.isEmpty && waiting() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 16));
      pump();
    }
    if (errors.isNotEmpty) {
      final first = errors.first;
      throw FlutterError.fromParts([
        ErrorSummary('The widget of a marker icon could not be drawn.'),
        ErrorDescription('${first.exception}'),
        ?first.context,
      ]);
    }
    if (!localized) {
      throw StateError(
        'The localizations of the context of a marker icon did not load '
        'in time ($wait).',
      );
    }
    final laid = boundary.size;
    if (laid.isEmpty) {
      throw StateError(
        'The widget of a marker icon takes no room: give it a size.',
      );
    }
    final image = await boundary.toImage(pixelRatio: ratio);
    return (image: image, size: laid, pixelRatio: ratio);
  } finally {
    // Unmount the widgets (their states let go of images and streams),
    // then the render objects and their layers.
    final element = root;
    if (element != null) {
      keepingErrors(() {
        RenderObjectToWidgetAdapter<RenderBox>(
          container: boundary,
        ).attachToRenderTree(buildOwner, element);
        buildOwner
          ..buildScope(element)
          ..finalizeTree();
      });
    }
    pipelineOwner.rootNode = null;
    boundary.dispose();
    positioned.dispose();
    renderView.dispose();
    pipelineOwner.dispose();
    focusManager.dispose();
  }
}
