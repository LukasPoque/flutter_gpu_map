import 'package:flutter/widgets.dart';

/// The credit line of a map, in its bottom right corner.
///
/// On a wide map it is a line of text; credits that are wider than the map
/// go on in a further line. On a narrow map ([compactWidth] or less) it is
/// a small round button that opens the credits and closes them again.
///
/// A child of the [Stack] the map is drawn in.
class MapAttribution extends StatefulWidget {
  /// Creates the credit line with [text]. [compact] chooses the button
  /// (true) or the line (false); left out, the width of the map decides.
  const MapAttribution(this.text, {super.key, this.compact});

  /// The credits of the layers.
  final String text;

  /// Whether to show the button instead of the line; null for by width.
  final bool? compact;

  /// Maps this wide or narrower show the button.
  static const double compactWidth = 640;

  /// The key of the button, for tests.
  static const Key buttonKey = ValueKey('flutter_gpu_map.attribution');

  @override
  State<MapAttribution> createState() => _MapAttributionState();
}

class _MapAttributionState extends State<MapAttribution> {
  bool _open = false;

  static const _style = TextStyle(
    fontSize: 10,
    height: 1.2,
    color: Color(0xDD000000),
    decoration: TextDecoration.none,
    fontWeight: FontWeight.normal,
  );

  @override
  Widget build(BuildContext context) {
    // The line gets the width of the map as its limit, so that credits that
    // do not fit go on in a further line. Without a limit they would leave
    // the map on the left, and a credit that the data asks for would not
    // show.
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact =
              widget.compact ??
              constraints.maxWidth <= MapAttribution.compactWidth;
          return Align(
            alignment: Alignment.bottomRight,
            child: compact ? _button() : IgnorePointer(child: _line()),
          );
        },
      ),
    );
  }

  Widget _line() => DecoratedBox(
    decoration: const BoxDecoration(
      color: Color(0xB3FFFFFF),
      borderRadius: BorderRadius.only(topLeft: Radius.circular(4)),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Text(widget.text, textAlign: TextAlign.right, style: _style),
    ),
  );

  Widget _button() {
    final button = GestureDetector(
      key: MapAttribution.buttonKey,
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _open = !_open),
      child: Container(
        width: 20,
        height: 20,
        margin: const EdgeInsets.all(4),
        alignment: Alignment.center,
        decoration: const BoxDecoration(
          color: Color(0xCCFFFFFF),
          shape: BoxShape.circle,
        ),
        child: const Text(
          'i',
          style: TextStyle(
            fontSize: 12,
            height: 1,
            fontWeight: FontWeight.bold,
            fontStyle: FontStyle.italic,
            color: Color(0xDD000000),
            decoration: TextDecoration.none,
          ),
        ),
      ),
    );
    if (!_open) return button;
    return Container(
      margin: const EdgeInsets.all(2),
      padding: const EdgeInsets.only(left: 8),
      decoration: BoxDecoration(
        color: const Color(0xE6FFFFFF),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                widget.text,
                textAlign: TextAlign.right,
                style: _style,
              ),
            ),
          ),
          button,
        ],
      ),
    );
  }
}

/// The single credits in the credit lines of all layers, each once: two
/// assets of Cesium ion, say, share a part of theirs.
Set<String> uniqueCredits(Iterable<String?> lines) => {
  for (final line in lines)
    for (final credit in (line ?? '').split(' · '))
      if (credit.trim().isNotEmpty) credit.trim(),
};
