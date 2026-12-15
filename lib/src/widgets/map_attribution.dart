import 'package:flutter/widgets.dart';

/// The credit line of a map, in its bottom right corner. Credits that are
/// wider than the map go on in further lines.
///
/// A child of the [Stack] the map is drawn in.
class MapAttribution extends StatelessWidget {
  /// Creates the credit line with [text].
  const MapAttribution(this.text, {super.key});

  /// The credits of the layers.
  final String text;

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
      child: IgnorePointer(
        child: Align(
          alignment: Alignment.bottomRight,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              color: Color(0xB3FFFFFF),
              borderRadius: BorderRadius.only(topLeft: Radius.circular(4)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                text,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 10,
                  height: 1.2,
                  color: Color(0xDD000000),
                  decoration: TextDecoration.none,
                  fontWeight: FontWeight.normal,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
