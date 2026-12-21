import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../tiles/ogc_services.dart';
import '../tiles/url_privacy.dart';
import 'map_cache_store.dart';

/// A request header with which the package asks the client of a `MapCache`
/// for an answer of the server, however fresh the one in the store is: to
/// start over with a tileset whose session has run out, say.
///
/// The cache takes the header off, so that no server sees it; the new answer
/// replaces the stored one. The stored one is still used when the network
/// does not answer, and offline (`MapCachePolicy.cacheOnly`).
///
/// Other clients would send it on: use [reloadHeadersFor], which adds it
/// only for a client that knows it.
const String reloadHeader = 'x-flutter-gpu-map-reload';

/// A client that understands [reloadHeader].
abstract interface class ReloadingClient implements http.Client {}

/// The headers that make [client] ask the server again: [reloadHeader] for
/// the client of a `MapCache`, none for any other, which keeps nothing.
Map<String, String> reloadHeadersFor(http.Client client) =>
    client is ReloadingClient ? const {reloadHeader: '1'} : const {};

/// Whether [bytes], the answer with the status 200 to a request for [uri]
/// with [headers], are a web page where data was asked for: what the login
/// page of a hotel's network sends in the place of every file.
///
/// It goes by the bytes, not by the content type, since scripts of tile
/// servers often say `text/html` for their tiles. An address that ends as
/// pages do (`.html`), and a request that accepts `text/html` by name, mean
/// to have a page.
bool isUnexpectedPage(Uri uri, Map<String, String> headers, Uint8List bytes) {
  if (!isHtmlPage(bytes)) return false;
  final path = uri.path.toLowerCase();
  if (const ['.html', '.htm', '.xhtml'].any(path.endsWith)) return false;
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == 'accept' &&
        entry.value.toLowerCase().contains('html')) {
      return false;
    }
  }
  return true;
}

// The answer of Cesium ion that says where an asset is holds a token for
// it, or for an asset kept elsewhere an address with a key.
final _token = RegExp(
  r'("(?:accessToken|access_token)"\s*:\s*")((?:[^"\\]|\\.)+)"',
);
final _external = RegExp(r'"externalType"\s*:\s*"');
final _url = RegExp(r'("url"\s*:\s*")((?:[^"\\]|\\.)+)"');

/// Marks a stored answer whose tokens were left out.
const _lacksTokens = 'x-flutter-gpu-map-without-tokens';

/// Tokens inside the answers a cache stores. They are not written to the
/// store. The rest of such an answer is: offline it still says where the
/// data is, which the cache finds without a token.
extension TokensOfEntry on MapCacheEntry {
  /// Whether tokens were left out of this entry, or should have been (by an
  /// older version): of no use while there is a network to ask.
  bool get lacksTokens =>
      headers.containsKey(_lacksTokens) || !identical(withoutTokens, this);

  /// This entry without the tokens in it, or itself when it holds none.
  MapCacheEntry get withoutTokens {
    // A short JSON document: tiles and pictures are not looked through.
    if (bytes.length > 65536 || !_startsAsJson) return this;
    // One character per byte, whatever the encoding: the rest stays as it is.
    final text = latin1.decode(bytes);
    var clean = text.replaceAllMapped(_token, (m) => '${m.group(1)}"');
    if (_external.hasMatch(clean)) {
      clean = clean.replaceAllMapped(_url, (m) {
        final uri = Uri.tryParse(m.group(2)!.replaceAll(r'\/', '/'));
        return uri == null || !(uri.hasQuery || uri.userInfo.isNotEmpty)
            ? m.group(0)!
            : '${m.group(1)}${withoutSecretParameters(uri)}"';
      });
    }
    if (clean == text) return this;
    return MapCacheEntry(
      bytes: latin1.encode(clean),
      storedAt: storedAt,
      statusCode: statusCode,
      headers: {...headers, _lacksTokens: '1'},
    );
  }

  bool get _startsAsJson {
    for (final byte in bytes) {
      if (byte == 0x7B) return true; // {
      if (byte > 0x20) return false;
    }
    return false;
  }
}
