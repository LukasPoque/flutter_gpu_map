import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../camera/map_controller.dart';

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
    this.onTap,
    this.onLongPress,
    this.child,
  });

  /// The controller to move.
  final MapController controller;

  /// Whether camera gestures are handled. Taps are reported either way.
  final bool enabled;

  /// Called with the position of a tap.
  final ValueChanged<Offset>? onTap;

  /// Called with the position of a long press.
  final ValueChanged<Offset>? onLongPress;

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
  int _buttons = 0;
  int _pointers = 0;
  _TwoFingerMode _mode = _TwoFingerMode.undecided;
  Offset _doubleTapPosition = Offset.zero;

  MapController get _controller => widget.controller;

  void _onPointerDown(PointerDownEvent event) {
    _trackpad = false;
    _buttons = event.buttons;
  }

  void _onScaleStart(ScaleStartDetails details) {
    _controller.stop();
    _lastFocal = _startFocal = details.localFocalPoint;
    _lastScale = 1;
    _lastRotation = 0;
    _rotating = false;
    _pointers = details.pointerCount;
    _mode = _TwoFingerMode.undecided;
    final keyboard = HardwareKeyboard.instance;
    _orbit =
        !_trackpad &&
        details.pointerCount == 1 &&
        ((_buttons & kSecondaryMouseButton) != 0 || keyboard.isControlPressed);
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    final focal = details.localFocalPoint;
    final delta = focal - _lastFocal;
    if (_orbit) {
      _controller
        ..rotateBy(delta.dx * 0.5)
        ..pitchBy(-delta.dy * 0.35);
      _lastFocal = focal;
      return;
    }
    if (details.pointerCount < 2) {
      _controller.drag(_lastFocal, focal);
      _lastFocal = focal;
      return;
    }

    // Two fingers moving straight up or down without spreading tilt the
    // camera; anything else pans, zooms and rotates.
    if (_mode == _TwoFingerMode.undecided) {
      if (_trackpad) {
        _mode = _TwoFingerMode.zoomRotate;
      } else {
        final travel = focal - _startFocal;
        final spread = (details.scale - 1).abs();
        final twist = details.rotation.abs();
        if (spread > 0.06 || twist > 0.12 || travel.dx.abs() > 14) {
          _mode = _TwoFingerMode.zoomRotate;
        } else if (travel.dy.abs() > 14) {
          _mode = _TwoFingerMode.tilt;
        }
      }
    }
    if (_mode == _TwoFingerMode.tilt) {
      _controller.pitchBy(-delta.dy * 0.35);
      _lastFocal = focal;
      return;
    }

    _controller.drag(_lastFocal, focal);
    if (details.scale > 0 && _lastScale > 0) {
      final zoom = math.log(details.scale / _lastScale) / math.ln2;
      if (zoom != 0) _controller.zoomBy(zoom, focal: focal);
    }
    // Ignore the small twist that comes with every pinch.
    if (!_rotating && details.rotation.abs() > 0.14) {
      _rotating = true;
      _lastRotation = details.rotation;
    }
    if (_rotating) {
      final turn = details.rotation - _lastRotation;
      _controller.rotateBy(-turn * 180 / math.pi, focal: focal);
      _lastRotation = details.rotation;
    }
    _lastScale = details.scale;
    _lastFocal = focal;
  }

  void _onScaleEnd(ScaleEndDetails details) {
    if (!_orbit && _pointers == 1 && !_trackpad) {
      _controller.fling(details.velocity.pixelsPerSecond);
    }
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(event, (event) {
        final scroll = event as PointerScrollEvent;
        final delta = (-scroll.scrollDelta.dy * 0.004).clamp(-1.0, 1.0);
        _controller.zoomSmoothlyBy(delta, focal: scroll.localPosition);
      });
    } else if (event is PointerScaleEvent) {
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
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerPanZoomStart: (_) => _trackpad = true,
      onPointerSignal: enabled ? _onPointerSignal : null,
      child: RawGestureDetector(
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
          if (enabled)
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
                      _controller.zoomSmoothlyBy(1, focal: _doubleTapPosition);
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
        child: widget.child,
      ),
    );
  }
}
