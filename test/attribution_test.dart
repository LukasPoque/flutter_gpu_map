import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_gpu_map/src/widgets/map_attribution.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const mapKey = Key('map');

  // The credit line as the map shows it: a child of the stack of a map of
  // the given width.
  Widget mapWith(String text, {double width = 300}) => Directionality(
    textDirection: TextDirection.ltr,
    child: Center(
      child: SizedBox(
        key: mapKey,
        width: width,
        height: 200,
        child: Stack(
          fit: StackFit.expand,
          children: [MapAttribution(text, compact: false)],
        ),
      ),
    ),
  );

  // The credits of an image map with buildings and terrain: wider than a
  // phone.
  const long =
      'Map data: © OpenStreetMap contributors, SRTM | '
      'Map style: © OpenTopoMap (CC-BY-SA) · '
      'OpenFreeMap © OpenMapTiles Data from OpenStreetMap · '
      'Terrain: Mapzen, AWS Terrain Tiles';

  testWidgets('a short credit line sits in the bottom right corner', (
    tester,
  ) async {
    await tester.pumpWidget(mapWith('© Example'));
    final map = tester.getRect(find.byKey(mapKey));
    final box = tester.getRect(find.byType(DecoratedBox));
    expect(box.right, map.right);
    expect(box.bottom, map.bottom);
    // As wide as its text, not as the map.
    expect(box.left, greaterThan(map.center.dx));
    expect(box.height, lessThan(20));
  });

  testWidgets('a credit line that is wider than the map stays inside it', (
    tester,
  ) async {
    await tester.pumpWidget(mapWith(long));
    final map = tester.getRect(find.byKey(mapKey));
    final box = tester.getRect(find.byType(DecoratedBox));
    expect(box.left, greaterThanOrEqualTo(map.left));
    expect(box.right, map.right);
    expect(box.bottom, map.bottom);
  });

  testWidgets('a credit line that is wider than the map shows all its text', (
    tester,
  ) async {
    await tester.pumpWidget(mapWith(long));
    final text = tester.renderObject<RenderParagraph>(find.text(long));
    expect(text.didExceedMaxLines, isFalse);
    // It goes on in further lines.
    final oneLine = tester.getSize(find.text(long)).height;
    await tester.pumpWidget(mapWith('© Example'));
    expect(oneLine, greaterThan(tester.getSize(find.text('© Example')).height));
  });

  testWidgets('the credit line lets taps through to the map', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 300,
            height: 200,
            child: Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps++,
                ),
                const MapAttribution(long, compact: false),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text(long), warnIfMissed: false);
    expect(taps, 1);
  });
}
