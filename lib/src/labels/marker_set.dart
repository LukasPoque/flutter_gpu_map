import 'dart:math' as math;
import 'dart:typed_data';

import '../geo/lat_lng.dart';
import '../geo/web_mercator.dart';
import '../layers/marker_layer.dart' show MapPin;
import '../style/style_layer.dart' show SymbolAnchor;
import 'label_atlas.dart';
import 'label_placer.dart';
import 'label_set.dart';
import 'marker_atlas.dart';

/// One marker of a [MarkerSet] as it is drawn.
class _Entry {
  _Entry(this.pin, this.x, this.y)
    : fromX = x,
      fromY = y,
      toX = x,
      toY = y,
      rotation = pin.rotation ?? 0 {
    fromRotation = toRotation = rotation;
  }

  MapPin pin;

  /// Where it is drawn, where it glides from and to, in normalized
  /// Mercator. A marker that glides across the antimeridian runs past 0 or
  /// 1 in x.
  double x, y, fromX, fromY, toX, toY;

  /// Its turn in degrees as it is drawn, and where it turns from and to.
  double rotation;
  double fromRotation = 0, toRotation = 0;

  /// How far it has glided (1: there) and how long the glide takes.
  double t = 1, seconds = 0;

  /// The height of the ground under it, in scene units.
  double height = 0;

  /// Whether [height] was read where it is now: not for a new marker and
  /// for one that jumped.
  bool grounded = false;

  /// How far it has faded in.
  double alpha = 0;

  late LabelSprite sprite;

  bool get moving => t < 1;
}

/// The markers of a `MarkerLayer` without clusters, drawn as one set of
/// quads that is updated in place: every marker is the quad of its icon and
/// the quad of its text, at fixed places in the vertex streams, and the
/// draw order is the order of the indices.
///
/// Plain data, without a GPU: the renderer uploads what changed
/// ([rebuildNeeded], [positionsDirty], ...). Positions are scene units
/// relative to [originX], [originY], which the renderer moves near the
/// camera so that 32-bit floats keep them exact.
class MarkerSet implements PlaceableLabels {
  List<_Entry> _entries = [];
  List<int> _order = const [];
  MarkerCells? _cells;

  /// The vertex streams: quad `2 i` is the icon of marker `i`, quad
  /// `2 i + 1` its text.
  LabelQuads quads = LabelQuads(0);

  /// The quads in the order they are drawn: later ones over earlier ones.
  Uint32List indices = Uint32List(0);

  @override
  List<LabelSprite> sprites = const [];

  @override
  Uint8List shown = Uint8List(0);

  /// The point the positions are relative to, in normalized Mercator.
  double originX = 0.5, originY = 0.5;

  /// Whether the markers leave their room to the labels under them.
  bool ignorePlacement = false;

  /// Whether the number of quads or the draw order changed: the geometry is
  /// made again.
  bool rebuildNeeded = true;

  /// Which streams changed in place since the renderer last took them.
  bool positionsDirty = false,
      shapesDirty = false,
      directionsDirty = false,
      colorsDirty = false;

  /// Whether markers changed, moved or turned since the placement of the
  /// labels last looked.
  bool placementChanged = false;

  // Whether a marker is new or jumped since the heights were last read.
  bool _ungrounded = false;

  /// Called when [advance] changed the fade of a marker.
  void Function()? onColorsChanged;

  /// The number of markers.
  int get length => _entries.length;

  /// The markers in the order they are drawn, as their places in the list.
  List<int> get drawOrder => _order;

  /// Whether a marker is still gliding or turning.
  bool get isGliding => _entries.any((e) => e.moving);

  /// The marker at [index] of the list it was last given.
  MapPin pinAt(int index) => _entries[index].pin;

  /// Where the marker at [index] is drawn now.
  LatLng shownPositionOf(int index) {
    final e = _entries[index];
    return WebMercator.unproject(e.x - e.x.floorToDouble(), e.y);
  }

  /// The height of the ground under the marker at [index], in scene units.
  double heightOf(int index) => _entries[index].height;

  /// The turn of the marker at [index] as it is drawn, in degrees.
  double rotationOf(int index) => _entries[index].rotation;

  /// Takes [pins] as the markers now, with the pictures of [cells].
  ///
  /// A pin is matched to a marker of the set by its id, else by its place
  /// in the list; a matched marker that moves glides from where it is drawn
  /// to its new place in [glideSeconds] (and turns the short way), unless
  /// [glideSeconds] is 0, the move is longer than [farApart] (normalized
  /// Mercator), or [jumps] says so for the pin it was. New markers fade in.
  /// Only what changed is written again.
  void update(
    List<MapPin> pins,
    MarkerCells cells, {
    double glideSeconds = 0.3,
    double farApart = double.infinity,
    bool ignorePlacement = false,
    bool Function(MapPin before)? jumps,
  }) {
    final allChanged =
        !identical(cells, _cells) || ignorePlacement != this.ignorePlacement;
    _cells = cells;
    this.ignorePlacement = ignorePlacement;
    final old = _entries;
    final byId = <Object, _Entry>{
      for (final e in old)
        if (e.pin.id case final Object id) id: e,
    };
    final next = <_Entry>[];
    final changed = <int>[];
    for (var i = 0; i < pins.length; i++) {
      final pin = pins[i];
      final id = pin.id;
      final entry = id != null
          ? byId.remove(id)
          : i < old.length && old[i].pin.id == null
          ? old[i]
          : null;
      if (entry == null) {
        final p = WebMercator.project(pin.position);
        next.add(_Entry(pin, p.x, p.y));
        _ungrounded = true;
        changed.add(i);
        continue;
      }
      next.add(entry);
      final before = entry.pin;
      entry.pin = pin;
      if (before == pin) {
        if (allChanged) changed.add(i);
        continue;
      }
      _retarget(entry, before, glideSeconds, farApart, jumps);
      changed.add(i);
    }

    var structural = next.length != old.length;
    for (var i = 0; !structural && i < next.length; i++) {
      structural = !identical(next[i], old[i]);
    }
    _entries = next;
    if (structural) {
      quads = LabelQuads(next.length * 2);
      final fades = shown;
      shown = Uint8List(next.length);
      // Markers that stay keep showing until the placement looks again.
      final places = <_Entry, int>{
        for (var i = 0; i < old.length; i++) old[i]: i,
      };
      for (var i = 0; i < next.length; i++) {
        final at = places[next[i]];
        if (at != null && at < fades.length) shown[i] = fades[at];
      }
      for (var i = 0; i < next.length; i++) {
        _write(i);
      }
      sprites = [for (final e in next) e.sprite];
      rebuildNeeded = true;
    } else if (changed.isNotEmpty) {
      for (final i in changed) {
        _write(i);
        sprites[i] = next[i].sprite;
      }
      positionsDirty = shapesDirty = directionsDirty = colorsDirty = true;
    }
    if (structural || changed.isNotEmpty) {
      placementChanged = true;
      _sort();
    }
  }

  /// Points [entry] at the place and turn of its new pin.
  void _retarget(
    _Entry entry,
    MapPin before,
    double glideSeconds,
    double farApart,
    bool Function(MapPin before)? jumps,
  ) {
    final pin = entry.pin;
    final moves = pin.position != before.position;
    final rotation = pin.rotation, was = before.rotation;
    final turns = rotation != was;
    if (!moves && !turns) return;
    var toX = entry.toX, toY = entry.toY;
    if (moves) {
      final p = WebMercator.project(pin.position);
      // The short way, also across the antimeridian.
      toX = p.x - (p.x - entry.x).roundToDouble();
      toY = p.y;
    }
    var toRotation = entry.toRotation;
    if (turns && rotation != null) {
      final from = was == null ? rotation : entry.rotation;
      toRotation = from + ((rotation - from) % 360 + 540) % 360 - 180;
    }
    final far = math.sqrt(
      (toX - entry.x) * (toX - entry.x) + (toY - entry.y) * (toY - entry.y),
    );
    final jump =
        glideSeconds <= 0 || far > farApart || (jumps?.call(before) ?? false);
    if (jump) {
      entry
        ..x = entry.fromX = entry.toX = toX
        ..y = entry.fromY = entry.toY = toY
        ..rotation = entry.fromRotation = entry.toRotation = toRotation
        ..t = 1;
      if (moves) {
        entry.grounded = false;
        _ungrounded = true;
      }
    } else {
      entry
        ..fromX = entry.x
        ..fromY = entry.y
        ..toX = toX
        ..toY = toY
        ..fromRotation = entry.rotation
        ..toRotation = toRotation
        ..t = 0
        ..seconds = glideSeconds;
    }
    // An icon that starts or stops turning with the map has no turn to
    // glide from.
    if (turns && (rotation == null || was == null)) {
      entry.rotation = entry.fromRotation = entry.toRotation = rotation ?? 0;
    }
    // Nothing left to glide.
    if (entry.x == entry.toX &&
        entry.y == entry.toY &&
        entry.rotation == entry.toRotation) {
      entry.t = 1;
    }
  }

  /// Works out the draw order: by z order, then further south in front
  /// (where the marker goes, so that a glide does not change the order),
  /// then by place in the list.
  void _sort() {
    final order = List<int>.generate(_entries.length, (i) => i);
    order.sort((a, b) {
      final ea = _entries[a], eb = _entries[b];
      final byZ = ea.pin.zIndex.compareTo(eb.pin.zIndex);
      if (byZ != 0) return byZ;
      final bySouth = ea.toY.compareTo(eb.toY);
      return bySouth != 0 ? bySouth : a.compareTo(b);
    });
    var same = order.length == _order.length;
    for (var i = 0; same && i < order.length; i++) {
      same = order[i] == _order[i];
    }
    if (same && !rebuildNeeded) return;
    _order = order;
    indices = LabelQuads.indicesOf([
      for (final i in order) ...[i * 2, i * 2 + 1],
    ]);
    rebuildNeeded = true;
  }

  /// Where [entry] is in the scene, relative to the origin: in the copy of
  /// the world nearest to it.
  (double, double) _sceneOf(_Entry entry) {
    var dx = entry.x - originX;
    dx -= dx.roundToDouble();
    return (
      dx * WebMercator.worldSize,
      -(entry.y - originY) * WebMercator.worldSize,
    );
  }

  /// Writes both quads and the sprite of the marker at [index]. A marker
  /// whose icon is not in the pictures is left out: its quads are empty,
  /// and its sprite has nothing to place or to hit.
  void _write(int index) {
    final e = _entries[index];
    final pin = e.pin;
    final cells = _cells!;
    final icon = cells.iconCell(pin.icon);
    final label = pin.label;
    final text = label == null || icon == null ? null : cells.textCell(label);
    final kind = pin.flat
        ? LabelQuadKind.ground
        : pin.rotation != null
        ? LabelQuadKind.screenTurnedWithMap
        : LabelQuadKind.screen;
    final iconWidth = icon?.width ?? 0, iconHeight = icon?.height ?? 0;
    final bottom = pin.icon.anchor == SymbolAnchor.bottom;
    // The anchor in the icon, and how far under it the text starts.
    final anchorX = iconWidth / 2;
    final anchorY = bottom ? iconHeight : iconHeight / 2;
    final textTop = bottom ? 0.0 : iconHeight / 2;
    final textWidth = text?.width ?? 0, textHeight = text?.height ?? 0;
    final (x, z) = _sceneOf(e);
    final iconSprite = icon == null
        ? null
        : LabelIcon(
            width: iconWidth,
            height: iconHeight,
            anchorX: anchorX,
            anchorY: anchorY,
            u0: icon.u0,
            v0: icon.v0,
            u1: icon.u1,
            v1: icon.v1,
            kind: kind,
            rotate: kind == LabelQuadKind.screen ? 0 : e.rotation,
            opacity: pin.opacity,
          );
    e.sprite = LabelSprite(
      text: label ?? '',
      x: x,
      y: e.height,
      z: z,
      rank: 0,
      width: textWidth,
      height: textHeight,
      anchorX: textWidth / 2,
      anchorY: -textTop,
      u0: text?.u0 ?? 0,
      v0: text?.v0 ?? 0,
      u1: text?.u1 ?? 0,
      v1: text?.v1 ?? 0,
      padding: 0,
      overlap: true,
      // A marker that is not drawn keeps no room.
      ignorePlacement: ignorePlacement || pin.opacity <= 0,
      icon: iconSprite,
    );
    final (dx, dy) = iconSprite?.direction ?? (0.0, 1.0);
    quads.write(
      index * 2,
      x: x,
      y: e.height,
      z: z,
      left: -anchorX,
      right: iconWidth - anchorX,
      top: anchorY,
      bottom: anchorY - iconHeight,
      u0: icon?.u0 ?? 0,
      v0: icon?.v0 ?? 0,
      u1: icon?.u1 ?? 0,
      v1: icon?.v1 ?? 0,
      kind: kind,
      directionX: dx,
      directionY: dy,
      opacity: pin.opacity,
      fade: e.alpha,
    );
    quads.write(
      index * 2 + 1,
      x: x,
      y: e.height,
      z: z,
      left: -textWidth / 2,
      right: textWidth / 2,
      top: -textTop,
      bottom: -textTop - textHeight,
      u0: text?.u0 ?? 0,
      v0: text?.v0 ?? 0,
      u1: text?.u1 ?? 0,
      v1: text?.v1 ?? 0,
      kind: LabelQuadKind.screen,
      opacity: pin.opacity,
      fade: e.alpha,
    );
  }

  /// Moves the quads and the sprite of the marker at [index] to where it
  /// is drawn now.
  void _place(int index) {
    final e = _entries[index];
    final (x, z) = _sceneOf(e);
    e.sprite
      ..x = x
      ..z = z
      ..y = e.height;
    quads
      ..moveTo(index * 2, x, e.height, z)
      ..moveTo(index * 2 + 1, x, e.height, z);
  }

  /// Glides and turns the markers that move by [deltaSeconds], with the
  /// height of the ground where they are now from [heightAt] (scene
  /// position relative to the origin), if given. Returns whether a marker
  /// moved.
  bool advanceGlides(
    double deltaSeconds, {
    double Function(double x, double z)? heightAt,
  }) {
    var moved = false;
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (!e.moving) continue;
      e.t = e.seconds <= 0 ? 1 : math.min(1, e.t + deltaSeconds / e.seconds);
      // Fast at first, gently at the end.
      final k = 1 - math.pow(1 - e.t, 3).toDouble();
      e
        ..x = e.fromX + (e.toX - e.fromX) * k
        ..y = e.fromY + (e.toY - e.fromY) * k
        ..rotation = e.fromRotation + (e.toRotation - e.fromRotation) * k;
      if (!e.moving) {
        e
          ..x = e.toX
          ..y = e.toY
          ..rotation = e.toRotation;
      }
      if (heightAt != null) {
        final (x, z) = _sceneOf(e);
        e.height = heightAt(x, z);
      }
      _place(i);
      final icon = e.sprite.icon;
      if (icon != null && icon.kind != LabelQuadKind.screen) {
        icon.rotate = e.rotation;
        final (dx, dy) = icon.direction;
        quads.pointTo(i * 2, dx, dy);
        directionsDirty = true;
      }
      moved = true;
    }
    if (moved) {
      positionsDirty = true;
      // Where it shows changed: the labels under it, whether it is in view.
      placementChanged = true;
    }
    return moved;
  }

  /// Puts the positions relative to a new origin ([x], [y] in normalized
  /// Mercator).
  void rebase(double x, double y) {
    originX = x;
    originY = y;
    for (var i = 0; i < _entries.length; i++) {
      _place(i);
    }
    if (_entries.isNotEmpty) {
      positionsDirty = true;
      placementChanged = true;
    }
  }

  /// Puts the markers that are new or jumped since the heights were last
  /// read at the height [heightAt] gives for their place (scene position
  /// relative to the origin). Returns whether there were any.
  bool groundNew(double Function(double x, double z) heightAt) {
    if (!_ungrounded) return false;
    _ungrounded = false;
    var any = false;
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (e.grounded) continue;
      final (x, z) = _sceneOf(e);
      e
        ..height = heightAt(x, z)
        ..grounded = true;
      _place(i);
      any = true;
    }
    if (any) {
      positionsDirty = true;
      placementChanged = true;
    }
    return any;
  }

  /// Puts every marker at the height [heightAt] gives for its place (scene
  /// position relative to the origin). Returns whether one moved by more
  /// than [tolerance] scene units.
  bool setHeights(
    double Function(double x, double z) heightAt, {
    double tolerance = 0.01,
  }) {
    var moved = false;
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      final (x, z) = _sceneOf(e);
      final height = heightAt(x, z);
      if ((height - e.height).abs() <= tolerance) continue;
      e.height = height;
      _place(i);
      moved = true;
    }
    if (moved) {
      positionsDirty = true;
      placementChanged = true;
    }
    return moved;
  }

  @override
  bool advance(double deltaSeconds) {
    final step = deltaSeconds / 0.2;
    var fading = false, changed = false;
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      final target = shown[i].toDouble();
      if (e.alpha == target) continue;
      e.alpha = target > e.alpha
          ? math.min(e.alpha + step, target)
          : math.max(e.alpha - step, target);
      if (e.alpha != target) fading = true;
      quads
        ..setFade(i * 2, e.alpha)
        ..setFade(i * 2 + 1, e.alpha);
      changed = true;
    }
    if (changed) {
      colorsDirty = true;
      onColorsChanged?.call();
    }
    return fading;
  }
}
