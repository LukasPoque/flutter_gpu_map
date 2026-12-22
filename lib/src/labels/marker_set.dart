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

  /// Its place in the list of the set, -1 for one that is new.
  int index = -1;

  late LabelSprite sprite;

  bool get moving => t < 1;
}

/// The markers of a `MarkerLayer` without clusters, drawn as one set of
/// quads that is updated in place: every marker is the quad of its icon and,
/// when any marker has a text, the quad of its text, at fixed places in the
/// vertex streams, and the draw order is the order of the indices.
///
/// Plain data, without a GPU: the renderer uploads what changed
/// ([rebuildNeeded], [positionsDirty], ...). Positions are scene units
/// relative to [originX], [originY], which the renderer moves near the
/// camera so that 32-bit floats keep them exact.
class MarkerSet implements PlaceableLabels {
  List<_Entry> _entries = [];
  Int32List _order = Int32List(0);
  MarkerCells? _cells;

  /// The vertex streams. With [quadsPerMarker] 2, quad `2 i` is the icon of
  /// marker `i` and quad `2 i + 1` its text; with 1, quad `i` is its icon.
  LabelQuads quads = LabelQuads(0);

  /// How many quads every marker has: 2 while any of them has a text, else 1.
  int get quadsPerMarker => _per;
  int _per = 1;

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

  // How many markers glide, and whether any may still have to fade.
  int _gliding = 0;
  bool _fading = false;

  /// Called when [advance] changed the fade of a marker.
  void Function()? onColorsChanged;

  /// The number of markers.
  int get length => _entries.length;

  /// The markers in the order they are drawn, as their places in the list.
  List<int> get drawOrder => _order;

  /// Whether a marker is still gliding or turning.
  bool get isGliding => _gliding > 0;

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
    final next = <_Entry>[];
    // Markers to write anew, and whether one has another place in the order.
    final rewrite = <int>[];
    var reorder = false, changed = false, texts = false;
    // Mostly the list holds the same markers in the same places. The first
    // one that does not match its place makes the search by id worth it.
    Map<Object, _Entry>? byId;
    for (var i = 0; i < pins.length; i++) {
      final pin = pins[i];
      final id = pin.id;
      if (pin.label != null) texts = true;
      _Entry? entry;
      if (i < old.length &&
          (byId == null || id == null) &&
          old[i].pin.id == id) {
        entry = old[i];
      } else if (id != null) {
        if (byId == null) {
          byId = {};
          for (var k = i; k < old.length; k++) {
            final e = old[k];
            if (e.pin.id case final Object id) byId[id] = e;
          }
        }
        entry = byId.remove(id);
      }
      if (entry == null) {
        final p = WebMercator.project(pin.position);
        next.add(_Entry(pin, p.x, p.y));
        _ungrounded = _fading = true;
        continue;
      }
      next.add(entry);
      final before = entry.pin;
      entry.pin = pin;
      if (before == pin) {
        if (allChanged) rewrite.add(i);
        continue;
      }
      changed = true;
      final toY = entry.toY;
      _retarget(entry, before, glideSeconds, farApart, jumps);
      if (entry.toY != toY || pin.zIndex != before.zIndex) reorder = true;
      if (allChanged ||
          pin.icon != before.icon ||
          pin.label != before.label ||
          pin.flat != before.flat ||
          pin.opacity != before.opacity ||
          (pin.rotation == null) != (before.rotation == null)) {
        rewrite.add(i);
      } else if (i == entry.index) {
        // Only its place or its turn: gliding moves it from here on, and a
        // jump is written at once.
        if (!entry.moving) _place(i, entry);
        if (pin.rotation != before.rotation) _turn(i, entry);
      }
    }
    changed |= rewrite.isNotEmpty;

    final per = texts ? 2 : 1;
    var structural = next.length != old.length || per != _per;
    for (var i = 0; !structural && i < next.length; i++) {
      structural = next[i].index != i;
    }
    _entries = next;
    _per = per;
    if (structural) {
      quads = LabelQuads(next.length * per);
      // Markers that stay keep showing until the placement looks again.
      final fades = shown;
      shown = Uint8List(next.length);
      for (var i = 0; i < next.length; i++) {
        final e = next[i];
        if (e.index >= 0) shown[i] = fades[e.index];
        e.index = i;
        _write(i);
      }
      sprites = [for (final e in next) e.sprite];
      rebuildNeeded = true;
    } else if (rewrite.isNotEmpty) {
      for (final i in rewrite) {
        _write(i);
        sprites[i] = next[i].sprite;
      }
      positionsDirty = shapesDirty = directionsDirty = colorsDirty = true;
    }
    if (structural || changed) {
      placementChanged = true;
      _gliding = 0;
      for (final e in next) {
        if (e.moving) _gliding++;
      }
      if (structural || reorder) _sort();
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
    final n = _entries.length;
    // Where each goes, in steps of a hundredth of a meter.
    final keys = Uint32List(n);
    final levels = <int>{};
    for (var i = 0; i < n; i++) {
      final e = _entries[i];
      final y = e.toY;
      // A place that is none (NaN) goes first.
      keys[i] = y > 0 ? (math.min(y, 1) * 0xFFFFFFFF).round() : 0;
      levels.add(e.pin.zIndex);
    }
    var order = sortedByKey(keys);
    if (levels.length > 1) {
      // Stable, so markers of one z order stay sorted by where they are.
      final ranks = {
        for (final (rank, level) in (levels.toList()..sort()).indexed)
          level: rank,
      };
      for (var i = 0; i < n; i++) {
        keys[i] = ranks[_entries[i].pin.zIndex]!;
      }
      order = sortedByKey(keys, order);
    }
    var same = order.length == _order.length;
    for (var i = 0; same && i < n; i++) {
      same = order[i] == _order[i];
    }
    if (same && !rebuildNeeded) return;
    _order = order;
    indices = LabelQuads.indicesOf(order, _per);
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

  /// Writes the quads and the sprite of the marker at [index]. A marker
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
      index * _per,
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
    if (_per == 1) return;
    quads.write(
      index * _per + 1,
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

  /// Moves the quads and the sprite of [e], the marker at [index], to where
  /// it is drawn now.
  void _place(int index, _Entry e) {
    final (x, z) = _sceneOf(e);
    e.sprite
      ..x = x
      ..z = z
      ..y = e.height;
    for (var q = index * _per; q < (index + 1) * _per; q++) {
      quads.moveTo(q, x, e.height, z);
    }
    positionsDirty = true;
  }

  /// Turns the icon of [e], the marker at [index], as it is drawn now.
  void _turn(int index, _Entry e) {
    final icon = e.sprite.icon;
    if (icon == null || icon.kind == LabelQuadKind.screen) return;
    icon.rotate = e.rotation;
    final (dx, dy) = icon.direction;
    quads.pointTo(index * _per, dx, dy);
    directionsDirty = true;
  }

  /// Glides and turns the markers that move by [deltaSeconds], with the
  /// height of the ground where they are now from [heightAt] (scene
  /// position relative to the origin), if given. Returns whether a marker
  /// moved.
  bool advanceGlides(
    double deltaSeconds, {
    double Function(double x, double z)? heightAt,
  }) {
    if (_gliding == 0) return false;
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      if (!e.moving) continue;
      e.t = e.seconds <= 0 ? 1 : math.min(1, e.t + deltaSeconds / e.seconds);
      if (e.moving) {
        // Fast at first, gently at the end.
        final left = 1 - e.t;
        final k = 1 - left * left * left;
        e
          ..x = e.fromX + (e.toX - e.fromX) * k
          ..y = e.fromY + (e.toY - e.fromY) * k
          ..rotation = e.fromRotation + (e.toRotation - e.fromRotation) * k;
      } else {
        _gliding--;
        e
          ..x = e.toX
          ..y = e.toY
          ..rotation = e.toRotation;
      }
      if (heightAt != null) {
        final (x, z) = _sceneOf(e);
        e.height = heightAt(x, z);
      }
      _place(i, e);
      _turn(i, e);
    }
    // Where they show changed: the labels under them, whether they are in
    // view.
    placementChanged = true;
    return true;
  }

  /// Puts the positions relative to a new origin ([x], [y] in normalized
  /// Mercator).
  void rebase(double x, double y) {
    originX = x;
    originY = y;
    for (var i = 0; i < _entries.length; i++) {
      _place(i, _entries[i]);
    }
    if (_entries.isNotEmpty) placementChanged = true;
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
      _place(i, e);
      any = true;
    }
    if (any) placementChanged = true;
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
      _place(i, e);
      moved = true;
    }
    if (moved) placementChanged = true;
    return moved;
  }

  @override
  bool get overlapsFreely => true;

  @override
  void placed() => _fading = true;

  @override
  bool advance(double deltaSeconds) {
    if (!_fading) return false;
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
      for (var q = i * _per; q < (i + 1) * _per; q++) {
        quads.setFade(q, e.alpha);
      }
      changed = true;
    }
    _fading = fading;
    if (changed) {
      colorsDirty = true;
      onColorsChanged?.call();
    }
    return fading;
  }
}

/// The places 0, 1, 2, ... of [keys] sorted by their key, those of one key in
/// the order of [from] (or of their place): a radix sort, which takes the
/// same few passes over the keys whatever their order.
Int32List sortedByKey(Uint32List keys, [Int32List? from]) {
  final n = keys.length;
  var order = Int32List(n);
  if (from != null) {
    order.setAll(0, from);
  } else {
    for (var i = 0; i < n; i++) {
      order[i] = i;
    }
  }
  var all = 0, common = 0xFFFFFFFF;
  for (var i = 0; i < n; i++) {
    all |= keys[i];
    common &= keys[i];
  }
  // The bits in which any two keys differ.
  final differ = n == 0 ? 0 : all ^ common;
  var other = Int32List(n);
  final starts = Int32List(2048);
  for (var shift = 0; shift < 32; shift += 11) {
    if ((differ >>> shift) & 2047 == 0) continue;
    starts.fillRange(0, 2048, 0);
    for (var i = 0; i < n; i++) {
      starts[(keys[i] >>> shift) & 2047]++;
    }
    var sum = 0;
    for (var b = 0; b < 2048; b++) {
      final count = starts[b];
      starts[b] = sum;
      sum += count;
    }
    for (var i = 0; i < n; i++) {
      final at = order[i];
      other[starts[(keys[at] >>> shift) & 2047]++] = at;
    }
    (order, other) = (other, order);
  }
  return order;
}
