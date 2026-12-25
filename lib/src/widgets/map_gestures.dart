import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../camera/map_controller.dart';
import '../layers/map_layer.dart' show MapLayerDrag;

/// Which gestures move the camera of a map.
///
/// ```dart
/// GpuMap(interactions: const MapInteractions(rotate: false, tilt: false))
/// ```
@immutable
class MapInteractions {
  /// Every gesture, unless turned off here.
  const MapInteractions({
    this.drag = true,
    this.pinchZoom = true,
    this.scrollZoom = true,
    this.doubleTapZoom = true,
    this.rotate = true,
    this.tilt = true,
    this.keyboard = true,
  });

  /// Every gesture.
  static const MapInteractions all = MapInteractions();

  /// No gesture: the camera moves from code only.
  static const MapInteractions none = MapInteractions(
    drag: false,
    pinchZoom: false,
    scrollZoom: false,
    doubleTapZoom: false,
    rotate: false,
    tilt: false,
    keyboard: false,
  );

  /// Dragging pans the map, with momentum.
  final bool drag;

  /// Pinching, on the screen or on a trackpad, zooms.
  final bool pinchZoom;

  /// The scroll wheel zooms.
  final bool scrollZoom;

  /// A double tap zooms in. Without it single taps are reported at once,
  /// not after the wait for a second tap.
  final bool doubleTapZoom;

  /// Twisting two fingers, or dragging with the right button or Ctrl,
  /// turns the map.
  final bool rotate;

  /// Dragging two fingers up or down, or dragging with the right button
  /// or Ctrl, tilts the map.
  final bool tilt;

  /// The keyboard moves the map while it has the focus (after a click into
  /// it, or with the Tab key): the arrows pan, `+` and `-` zoom, Shift with
  /// the arrows turns and tilts. Keys typed into a text field are left
  /// alone.
  final bool keyboard;

  @override
  bool operator ==(Object other) =>
      other is MapInteractions &&
      other.drag == drag &&
      other.pinchZoom == pinchZoom &&
      other.scrollZoom == scrollZoom &&
      other.doubleTapZoom == doubleTapZoom &&
      other.rotate == rotate &&
      other.tilt == tilt &&
      other.keyboard == keyboard;

  @override
  int get hashCode => Object.hash(
    drag,
    pinchZoom,
    scrollZoom,
    doubleTapZoom,
    rotate,
    tilt,
    keyboard,
  );
}

/// Turns pointer input into camera moves on a [MapController].
///
/// * drag: pan, with momentum
/// * pinch / trackpad pinch / scroll wheel: zoom around the pointer
/// * two-finger twist: rotate
/// * two-finger vertical drag: tilt
/// * right-button drag or Ctrl + drag: rotate and tilt
/// * double tap: zoom in
class MapGestures extends StatefulWidget {
  /// Creates the gesture layer.
  const MapGestures({
    super.key,
    required this.controller,
    required this.enabled,
    this.interactions = MapInteractions.all,
    this.onTap,
    this.onLongPress,
    this.onHover,
    this.cursor = MouseCursor.defer,
    this.dragAt,
    this.child,
  });

  /// The controller to move.
  final MapController controller;

  /// Whether camera gestures are handled. Taps are reported either way.
  final bool enabled;

  /// Which of the gestures are handled.
  final MapInteractions interactions;

  /// Called with the position of a tap.
  final ValueChanged<Offset>? onTap;

  /// Called with the position of a long press.
  final ValueChanged<Offset>? onLongPress;

  /// Called as the mouse moves over the map without a button pressed, with
  /// its position, and with null when it leaves the map.
  final ValueChanged<Offset?>? onHover;

  /// The mouse cursor over the map.
  final MouseCursor cursor;

  /// Asked when a drag with one finger (or the primary mouse button)
  /// starts, with the point where the finger came down: returns what to
  /// drag there instead of the map, or null to pan.
  final MapLayerDrag? Function(Offset point)? dragAt;

  /// The widget below.
  final Widget? child;

  @override
  State<MapGestures> createState() => _MapGesturesState();
}

enum _TwoFingerMode { undecided, zoomRotate, tilt }

class _MapGesturesState extends State<MapGestures> {
  Offset _lastFocal = Offset.zero;
  Offset _startFocal = Offset.zero;
  double _lastScale = 1;
  double _lastRotation = 0;
  bool _rotating = false;
  bool _orbit = false;
  bool _trackpad = false;

  /// Where the mouse pointer was when two fingers came down on a trackpad.
  Offset _trackpadAt = Offset.zero;

  /// Whether the gesture on a trackpad of Windows has turned out to zoom.
  bool _trackpadZooms = false;
  int _buttons = 0;
  int _pointers = 0;
  _TwoFingerMode _mode = _TwoFingerMode.undecided;
  Offset _doubleTapPosition = Offset.zero;

  /// The presses of the mouse that have not been released, by pointer.
  final Set<int> _mouseDown = {};

  /// Where the last pointer came down.
  Offset? _downAt;

  // The pointers on the map now, of every kind.
  final Set<int> _down = {};

  // A pinch lost a finger and the other one still rests on the map: the
  // recognizer starts a gesture of one finger, which goes on the pinch and
  // is not a new drag.
  bool _afterPinch = false;
  bool _continued = false;

  /// Something of a layer that is being dragged instead of the map.
  MapLayerDrag? _itemDrag;

  /// How often the gesture recognizers were thrown away
  /// ([_dropLostPointers]).
  int _epoch = 0;

  /// Keeps the state of the child when the recognizers above it are made
  /// anew.
  final GlobalKey _childKey = GlobalKey();

  /// Whether this map has taken the context menu of the browser away.
  bool _menuTaken = false;

  MapController get _controller => widget.controller;
  MapInteractions get _on => widget.interactions;

  /// Whether a drag with the right button, or with Ctrl, turns the map.
  bool get _orbits => widget.enabled && (_on.rotate || _on.tilt);

  void _onPointerDown(PointerDownEvent event) {
    _trackpad = false;
    _buttons = event.buttons;
    _down.add(event.pointer);
    // Where a drag of one finger may take an item; a second finger makes
    // the gesture a pinch.
    _downAt = _down.length == 1 ? event.localPosition : null;
    // A click into the map gives it the keyboard. A finger does not: it
    // would take the focus from a text field and close the soft keyboard.
    if (event.kind == PointerDeviceKind.mouse &&
        widget.enabled &&
        _on.keyboard &&
        !_focus.hasFocus) {
      _focus.requestFocus();
    }
    if (event.kind == PointerDeviceKind.mouse) {
      // One mouse is not down twice: the earlier press lost its release.
      if (_mouseDown.isNotEmpty) _dropLostPointers();
      _mouseDown.add(event.pointer);
    }
  }

  void _onPointerUp(PointerEvent event) {
    _mouseDown.remove(event.pointer);
    _down.remove(event.pointer);
  }

  void _onPointerHover(PointerHoverEvent event) {
    // A mouse that hovers has no button down.
    if (event.kind == PointerDeviceKind.mouse && _mouseDown.isNotEmpty) {
      _dropLostPointers();
    }
  }

  /// Forgets presses whose release never came.
  ///
  /// A browser that opens its context menu on a press (the right button, or
  /// Ctrl + click on macOS) keeps the release to itself, and the web engine
  /// then reports the mouse as hovering without lifting the pointer. The
  /// recognizers would count that pointer as a finger that rests on the map
  /// for good, and take every later drag for a pinch. They cannot be told
  /// to let one pointer go, so they are replaced.
  void _dropLostPointers() {
    _mouseDown.clear();
    _down.clear();
    _controller.gestureActive = false;
    // The new recognizers will not end the drag of an item.
    _endItemDrag();
    setState(() => _epoch++);
  }

  void _endItemDrag() {
    final itemDrag = _itemDrag;
    if (itemDrag == null) return;
    _itemDrag = null;
    itemDrag.end(_lastFocal);
  }

  /// Takes the context menu of the browser away while the mouse is over a
  /// map that the right button turns, and gives it back afterwards. An app
  /// that has turned the menu off itself is left alone.
  void _takeMenu(bool take) {
    if (!kIsWeb || take == _menuTaken) return;
    if (take) {
      if (!BrowserContextMenu.enabled) return;
      _menuTaken = true;
      unawaited(BrowserContextMenu.disableContextMenu());
    } else {
      _menuTaken = false;
      unawaited(BrowserContextMenu.enableContextMenu());
    }
  }

  @override
  void didUpdateWidget(MapGestures oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_orbits) _takeMenu(false);
    // Gestures switched off in the middle of a drag of an item: it ends,
    // after this build.
    if (!widget.enabled && _itemDrag != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _endItemDrag());
    }
  }

  void _onPanZoomStart(PointerPanZoomStartEvent event) {
    _trackpad = true;
    _trackpadAt = event.localPosition;
    _trackpadZooms = false;
  }

  /// Whether the fingers of [details] zoom on a trackpad of Windows, where a
  /// zoom is one about the pointer and nothing else.
  ///
  /// Windows tells how the content has moved, as a scale about its top left
  /// corner and a shift. A zoom about the pointer has a shift as well, away
  /// from that corner, which is not a move of the fingers: taken for one, it
  /// would zoom the map about a place twice as far from the corner. How much
  /// of the shift the fingers made cannot be told apart, so none of it counts
  /// from the first change of the scale on, as in browsers.
  bool _zoomsOnWindows(ScaleUpdateDetails details) {
    if (!_trackpad ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.windows) {
      return false;
    }
    return _trackpadZooms |= (details.scale - 1).abs() > 1e-4;
  }

  void _onScaleStart(ScaleStartDetails details) {
    final keyboard = HardwareKeyboard.instance;
    final dragAt = widget.dragAt;
    _itemDrag = null;
    _continued = _afterPinch;
    _afterPinch = false;
    if (dragAt != null &&
        !_continued &&
        details.pointerCount == 1 &&
        (_buttons & kSecondaryMouseButton) == 0 &&
        !keyboard.isControlPressed) {
      _itemDrag = dragAt(_downAt ?? details.localFocalPoint);
      if (_itemDrag != null) {
        _lastFocal = details.localFocalPoint;
        _itemDrag!.update(_lastFocal);
        return;
      }
    }
    _controller
      ..gestureActive = true
      ..stop();
    _lastFocal = _startFocal = details.localFocalPoint;
    _lastScale = 1;
    _lastRotation = 0;
    _rotating = false;
    _pointers = details.pointerCount;
    _mode = _TwoFingerMode.undecided;
    _orbit =
        !_trackpad &&
        details.pointerCount == 1 &&
        ((_buttons & kSecondaryMouseButton) != 0 || keyboard.isControlPressed);
  }

  /// [angle] in radians as the turn of at most half a circle it stands for.
  /// Flutter reports the angle between two fingers as a difference that is
  /// off by a full turn when the first finger is the left one.
  static double _halfTurn(double angle) =>
      angle - (angle / (2 * math.pi)).roundToDouble() * 2 * math.pi;

  void _onScaleUpdate(ScaleUpdateDetails details) {
    final zoomsOnly = _zoomsOnWindows(details);
    final focal = zoomsOnly ? _trackpadAt : details.localFocalPoint;
    final itemDrag = _itemDrag;
    if (itemDrag != null) {
      _lastFocal = focal;
      itemDrag.update(focal);
      return;
    }
    final delta = focal - _lastFocal;
    if (_orbit) {
      if (_on.rotate) _controller.rotateBy(delta.dx * 0.5);
      if (_on.tilt) _controller.pitchBy(-delta.dy * 0.35);
      _lastFocal = focal;
      return;
    }
    if (details.pointerCount < 2) {
      // The finger left over from a pinch does not end following.
      final keepsFollowing =
          _continued && _controller.followMode != MapFollowMode.none;
      if (_on.drag && !keepsFollowing) _controller.drag(_lastFocal, focal);
      _lastFocal = focal;
      return;
    }

    final rotation = _halfTurn(details.rotation);

    // Two fingers moving straight up or down without spreading tilt the
    // camera; anything else pans, zooms and rotates.
    if (_mode == _TwoFingerMode.undecided) {
      if (_trackpad) {
        _mode = _TwoFingerMode.zoomRotate;
      } else {
        final travel = focal - _startFocal;
        final spread = (details.scale - 1).abs();
        final twist = rotation.abs();
        if (spread > 0.06 || twist > 0.12 || travel.dx.abs() > 14) {
          _mode = _TwoFingerMode.zoomRotate;
        } else if (travel.dy.abs() > 14) {
          _mode = _on.tilt ? _TwoFingerMode.tilt : _TwoFingerMode.zoomRotate;
        }
      }
    }
    if (_mode == _TwoFingerMode.tilt) {
      _controller.pitchBy(-delta.dy * 0.35);
      _lastFocal = focal;
      return;
    }

    // While the camera follows the user's location, two fingers zoom and
    // turn around it and do not pan.
    if (_on.drag &&
        !zoomsOnly &&
        _controller.followMode == MapFollowMode.none) {
      _controller.drag(_lastFocal, focal);
    }
    if (_on.pinchZoom && details.scale > 0 && _lastScale > 0) {
      final zoom = math.log(details.scale / _lastScale) / math.ln2;
      if (zoom != 0) _controller.zoomBy(zoom, focal: focal);
    }
    // Ignore the small twist that comes with every pinch.
    if (_on.rotate && !_rotating && rotation.abs() > 0.14) {
      _rotating = true;
      _lastRotation = rotation;
    }
    if (_rotating) {
      final turn = _halfTurn(rotation - _lastRotation);
      _controller.rotateBy(-turn * 180 / math.pi, focal: focal);
      _lastRotation = rotation;
    }
    _lastScale = details.scale;
    _lastFocal = focal;
  }

  void _onScaleEnd(ScaleEndDetails details) {
    if (_itemDrag != null) {
      _endItemDrag();
      return;
    }
    _controller.gestureActive = false;
    // A finger of a pinch lifted, another still rests on the map.
    _afterPinch = details.pointerCount > 0;
    final following = _controller.followMode != MapFollowMode.none;
    if (_on.drag &&
        !_orbit &&
        _pointers == 1 &&
        !_trackpad &&
        !(_continued && following)) {
      _controller.fling(details.velocity.pixelsPerSecond);
    }
    if (!_afterPinch) _continued = false;
  }

  @override
  void dispose() {
    _controller.gestureActive = false;
    _takeMenu(false);
    _focus.dispose();
    super.dispose();
  }

  /// The focus of the map, for the keyboard.
  final FocusNode _focus = FocusNode(debugLabel: 'GpuMap');

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!widget.enabled || !_on.keyboard) return KeyEventResult.ignored;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final view = _controller.viewport;
    if (view == null) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final camera = _controller.camera;
    const quick = Duration(milliseconds: 200);
    if (HardwareKeyboard.instance.isShiftPressed) {
      final turn = switch (key) {
        LogicalKeyboardKey.arrowLeft => -15.0,
        LogicalKeyboardKey.arrowRight => 15.0,
        _ => 0.0,
      };
      final tilt = switch (key) {
        LogicalKeyboardKey.arrowUp => 10.0,
        LogicalKeyboardKey.arrowDown => -10.0,
        _ => 0.0,
      };
      if (turn != 0 && _on.rotate) {
        _controller.animateTo(bearing: camera.bearing + turn, duration: quick);
        return KeyEventResult.handled;
      }
      if (tilt != 0 && _on.tilt) {
        _controller.animateTo(pitch: camera.pitch + tilt, duration: quick);
        return KeyEventResult.handled;
      }
    }
    final pan = switch (key) {
      LogicalKeyboardKey.arrowLeft => const Offset(-100, 0),
      LogicalKeyboardKey.arrowRight => const Offset(100, 0),
      LogicalKeyboardKey.arrowUp => const Offset(0, -100),
      LogicalKeyboardKey.arrowDown => const Offset(0, 100),
      _ => null,
    };
    if (pan != null && _on.drag) {
      final target = view.screenToLatLng(view.centerOnScreen + pan);
      if (target == null) return KeyEventResult.ignored;
      _controller
        ..followMode = MapFollowMode.none
        ..animateTo(center: target, duration: quick);
      return KeyEventResult.handled;
    }
    final zoom = switch (key) {
      LogicalKeyboardKey.equal ||
      LogicalKeyboardKey.add ||
      LogicalKeyboardKey.numpadAdd => 1.0,
      LogicalKeyboardKey.minus || LogicalKeyboardKey.numpadSubtract => -1.0,
      _ => 0.0,
    };
    if (zoom != 0 && (_on.scrollZoom || _on.pinchZoom)) {
      _controller.animateTo(zoom: camera.zoom + zoom, duration: quick);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      if (!_on.scrollZoom) return;
      GestureBinding.instance.pointerSignalResolver.register(event, (event) {
        final scroll = event as PointerScrollEvent;
        final delta = (-scroll.scrollDelta.dy * 0.004).clamp(-1.0, 1.0);
        _controller.zoomSmoothlyBy(delta, focal: scroll.localPosition);
      });
    } else if (event is PointerScaleEvent) {
      if (!_on.pinchZoom) return;
      GestureBinding.instance.pointerSignalResolver.register(event, (event) {
        final scale = event as PointerScaleEvent;
        _controller
          ..stop()
          ..zoomBy(
            math.log(scale.scale) / math.ln2,
            focal: scale.localPosition,
          );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap;
    final onLongPress = widget.onLongPress;
    final enabled = widget.enabled;
    final child = widget.child;
    final onHover = widget.onHover;
    final keys = enabled && _on.keyboard;
    return Focus(
      focusNode: _focus,
      canRequestFocus: keys,
      skipTraversal: !keys,
      onKeyEvent: _onKey,
      child: _gestures(onTap, onLongPress, enabled, child, onHover),
    );
  }

  Widget _gestures(
    ValueChanged<Offset>? onTap,
    ValueChanged<Offset>? onLongPress,
    bool enabled,
    Widget? child,
    ValueChanged<Offset?>? onHover,
  ) {
    return MouseRegion(
      opaque: false,
      cursor: widget.cursor,
      onEnter: (_) => _takeMenu(_orbits),
      onHover: onHover == null ? null : (event) => onHover(event.localPosition),
      onExit: (_) {
        _takeMenu(false);
        onHover?.call(null);
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onPointerDown,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerUp,
        onPointerHover: _onPointerHover,
        onPointerPanZoomStart: _onPanZoomStart,
        onPointerSignal: enabled ? _onPointerSignal : null,
        child: RawGestureDetector(
          key: ValueKey(_epoch),
          behavior: HitTestBehavior.opaque,
          gestures: {
            if (enabled)
              ScaleGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<ScaleGestureRecognizer>(
                    () => ScaleGestureRecognizer(
                      debugOwner: this,
                      allowedButtonsFilter: (buttons) =>
                          buttons == kPrimaryButton ||
                          buttons == kSecondaryButton,
                    ),
                    (recognizer) => recognizer
                      ..onStart = _onScaleStart
                      ..onUpdate = _onScaleUpdate
                      ..onEnd = _onScaleEnd,
                  ),
            if (enabled && _on.doubleTapZoom)
              DoubleTapGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    DoubleTapGestureRecognizer
                  >(
                    () => DoubleTapGestureRecognizer(debugOwner: this),
                    (recognizer) => recognizer
                      ..onDoubleTapDown = (details) {
                        _doubleTapPosition = details.localPosition;
                      }
                      ..onDoubleTap = () {
                        _controller.zoomSmoothlyBy(
                          1,
                          focal: _doubleTapPosition,
                        );
                      },
                  ),
            if (onTap != null)
              TapGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                    () => TapGestureRecognizer(debugOwner: this),
                    (recognizer) =>
                        recognizer
                          ..onTapUp = (details) => onTap(details.localPosition),
                  ),
            if (onLongPress != null)
              LongPressGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    LongPressGestureRecognizer
                  >(
                    () => LongPressGestureRecognizer(debugOwner: this),
                    (recognizer) =>
                        recognizer
                          ..onLongPressStart = (details) =>
                              onLongPress(details.localPosition),
                  ),
          },
          child: child == null
              ? null
              : KeyedSubtree(key: _childKey, child: child),
        ),
      ),
    );
  }
}
