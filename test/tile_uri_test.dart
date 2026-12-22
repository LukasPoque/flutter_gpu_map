import 'package:flutter_gpu_map/src/tiles3d/tile_uri.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final base = Uri.parse('https://city.test/a/tileset.json?key=K&v=1');

  test('files of the same server get the query, but for what they set', () {
    expect(
      '${resolveTileUri(base, 'b/c.glb')}',
      'https://city.test/a/b/c.glb?key=K&v=1',
    );
    expect(resolveTileUri(base, '/d.glb?v=2&s=x').queryParameters, {
      'key': 'K',
      'v': '2',
      's': 'x',
    });
  });

  test('files of another server do not', () {
    for (final address in [
      'https://cdn.test/c.glb',
      'https://city.test:8443/c.glb',
      'http://city.test/c.glb',
    ]) {
      expect('${resolveTileUri(base, address)}', address);
    }
    expect(resolveTileUri(base, '//cdn.test/c.glb').hasQuery, isFalse);
  });

  test('names from the importer are paths', () {
    expect(
      '${resolveTileResource(base, 'my wall?.png')}',
      'https://city.test/a/my%20wall%3F.png?key=K&v=1',
    );
  });

  test('the origin is scheme, host and port', () {
    bool same(String a, String b) => sameOrigin(Uri.parse(a), Uri.parse(b));
    expect(same('https://a.test/x', 'https://a.test:443/y?z'), isTrue);
    expect(same('https://a.test/x', 'https://b.a.test/x'), isFalse);
    expect(same('https://a.test/x', 'http://a.test/x'), isFalse);
  });
}
