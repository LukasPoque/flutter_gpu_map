import 'package:flutter/widgets.dart';

import '../camera/map_controller.dart';
import '../geo/lat_lng.dart';
import 'gpu_map.dart';

/// A widget pinned to a place on the map: a pin, a label, an avatar,
/// anything.
///
/// Put markers in [GpuMap.children]:
///
/// ```dart
/// GpuMap(
///   children: const [
///     MapMarker(
///       position: LatLng(52.5163, 13.3777),
///       alignment: Alignment.bottomCenter,
///       child: Icon(Icons.location_on, color: Colors.red, size: 40),
///     ),
///   ],
/// )
/// ```
///
/// Markers are ordinary Flutter widgets laid over the map, so they take
/// gestures and animate like any other widget; they are not hidden by 3D
/// buildings in front of them.
///
/// A [draggable] marker follows the finger and reports its new place; the
/// map does not pan meanwhile:
///
/// ```dart
/// MapMarker(
///   position: pin,
///   draggable: true,
///   onDragEnd: (position) => setState(() => pin = position),
///   child: const Icon(Icons.location_on),
/// )
/// ```
class MapMarker extends StatefulWidget {
  /// Creates a marker at [position].
  const MapMarker({
    super.key,
    required this.position,
    required this.child,
    this.alignment = Alignment.center,
    this.altitude = 0,
    this.draggable = false,
    this.onDragStart,
    this.onDrag,
    this.onDragEnd,
    this.onTap,
    this.semanticsLabel,
  });

  /// Where the marker is.
  final LatLng position;

  /// The point of [child] that sits on [position]: [Alignment.center] for a
  /// dot, [Alignment.bottomCenter] for a pin.
  final Alignment alignment;

  /// The height of the marker above the ground, in meters.
  final double altitude;

  /// The marker's content.
  final Widget child;

  /// Whether the user can drag the marker to another place.
  ///
  /// While it is dragged the marker follows the finger; when the finger
  /// lifts it goes back to [position]. Set [position] to the place that
  /// [onDragEnd] reports to keep it there.
  final bool draggable;

  /// Called when a drag of the marker starts, with its place.
  final ValueChanged<LatLng>? onDragStart;

  /// Called as the dragged marker moves, with the place under its anchor.
  final ValueChanged<LatLng>? onDrag;

  /// Called when the dragged marker is dropped, with its new place.
  final ValueChanged<LatLng>? onDragEnd;

  /// Called when the marker is tapped.
  final VoidCallback? onTap;

  /// What a screen reader says the marker is. With [onTap] it is read as a
  /// button.
  final String? semanticsLabel;

  @override
  State<MapMarker> createState() => _MapMarkerState();
}

class _MapMarkerState extends State<MapMarker> {
  // While the marker is dragged: where it is, where its anchor was on the
  // screen and where the finger was when the drag started.
  LatLng? _dragged;
  Offset _startAnchor = Offset.zero;
  Offset _startFinger = Offset.zero;

  @override
  void didUpdateWidget(MapMarker oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A marker that may no longer be dragged goes back to its position;
    // its detector and the rest of the drag are gone.
    if (!widget.draggable) _dragged = null;
  }

  @override
  Widget build(BuildContext context) {
    final controller = GpuMap.controllerOf(context);
    var child = widget.child;
    final onTap = widget.onTap;
    if (onTap != null && !widget.draggable) {
      child = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: child,
      );
    }
    if (widget.draggable) {
      child = GestureDetector(
        onTap: onTap,
        // The whole marker takes the drag, also where it is transparent.
        behavior: HitTestBehavior.opaque,
        onPanStart: (details) => _start(controller, details),
        onPanUpdate: (details) => _move(controller, details),
        onPanEnd: (_) => _end(),
        onPanCancel: _end,
        child: child,
      );
    }
    final label = widget.semanticsLabel;
    if (label != null) {
      child = Semantics(
        container: true,
        button: onTap != null,
        label: label,
        onTap: onTap,
        child: child,
      );
    }
    return ListenableBuilder(
      listenable: controller,
      child: child,
      builder: (context, child) =>
          _place(controller, _dragged ?? widget.position, child!),
    );
  }

  void _start(MapController controller, DragStartDetails details) {
    final anchor = controller.latLngToScreen(
      widget.position,
      altitude: widget.altitude,
    );
    if (anchor == null) return;
    _startAnchor = anchor;
    _startFinger = details.globalPosition;
    setState(() => _dragged = widget.position);
    widget.onDragStart?.call(widget.position);
  }

  void _move(MapController controller, DragUpdateDetails details) {
    if (_dragged == null) return;
    final place = controller.screenToLatLng(
      _startAnchor + (details.globalPosition - _startFinger),
    );
    if (place == null) return;
    setState(() => _dragged = place);
    widget.onDrag?.call(place);
  }

  void _end() {
    final place = _dragged;
    if (place == null) return;
    setState(() => _dragged = null);
    widget.onDragEnd?.call(place);
  }

  Widget _place(MapController controller, LatLng position, Widget child) {
    final point = controller.latLngToScreen(
      position,
      altitude: widget.altitude,
    );
    final size = controller.size;
    // Behind the camera, or far outside the view.
    if (point == null ||
        size == null ||
        point.dx < -size.width ||
        point.dy < -size.height ||
        point.dx > size.width * 2 ||
        point.dy > size.height * 2) {
      return const Positioned(left: 0, top: 0, child: SizedBox.shrink());
    }
    final alignment = widget.alignment;
    return Positioned(
      left: point.dx,
      top: point.dy,
      child: FractionalTranslation(
        translation: Offset(-(alignment.x + 1) / 2, -(alignment.y + 1) / 2),
        child: child,
      ),
    );
  }
}

/// A widget that stands above a place of the map and points at it: a
/// bubble with details of what was tapped, a form, anything. The package
/// places it; the app builds its look, the pointer tail included.
///
/// ```dart
/// GpuMap(
///   children: [
///     if (selected case final hit?)
///       MapPopup(
///         position: hit.position,
///         child: Card(child: Text('${hit.properties['name']}')),
///       ),
///   ],
/// )
/// ```
///
/// The popup keeps [margin] away from the edges of the map, moving off
/// its place if it has to. While its place is out of view it is hidden,
/// and its content keeps its state.
class MapPopup extends StatelessWidget {
  /// Creates a popup over [position].
  const MapPopup({
    super.key,
    required this.position,
    required this.child,
    this.alignment = Alignment.bottomCenter,
    this.offset = Offset.zero,
    this.margin = const EdgeInsets.all(8),
    this.altitude = 0,
  });

  /// The place the popup points at.
  final LatLng position;

  /// The point of [child] that sits on [position] (moved by [offset]):
  /// by default the middle of its lower edge, so it stands above the place.
  final Alignment alignment;

  /// How far [child] is moved from the place, in logical pixels: for
  /// example `Offset(0, -40)` to stand above a pin 40 pixels tall.
  final Offset offset;

  /// The room the popup keeps from the edges of the map.
  final EdgeInsets margin;

  /// The height of the place above the ground, in meters.
  final double altitude;

  /// The content of the popup.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final controller = GpuMap.controllerOf(context);
    return ListenableBuilder(
      listenable: controller,
      child: child,
      builder: (context, child) {
        final point = controller.latLngToScreen(position, altitude: altitude);
        final size = controller.size;
        final inView =
            point != null &&
            size != null &&
            point.dx >= 0 &&
            point.dy >= 0 &&
            point.dx <= size.width &&
            point.dy <= size.height;
        // Out of view the content is hidden, not dropped: a form in it
        // keeps what was typed while the place is away for a moment.
        return Positioned.fill(
          child: Offstage(
            offstage: !inView,
            child: CustomSingleChildLayout(
              delegate: _PopupLayout(
                (point ?? Offset.zero) + offset,
                alignment,
                margin,
              ),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

class _PopupLayout extends SingleChildLayoutDelegate {
  _PopupLayout(this.anchor, this.alignment, this.margin);

  final Offset anchor;
  final Alignment alignment;
  final EdgeInsets margin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(margin);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = anchor.dx - (alignment.x + 1) / 2 * childSize.width;
    final y = anchor.dy - (alignment.y + 1) / 2 * childSize.height;
    double keep(double v, double low, double high) =>
        high < low ? low : v.clamp(low, high);
    return Offset(
      keep(x, margin.left, size.width - margin.right - childSize.width),
      keep(y, margin.top, size.height - margin.bottom - childSize.height),
    );
  }

  @override
  bool shouldRelayout(_PopupLayout oldDelegate) =>
      oldDelegate.anchor != anchor ||
      oldDelegate.alignment != alignment ||
      oldDelegate.margin != margin;
}
