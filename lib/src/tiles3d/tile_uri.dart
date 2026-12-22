/// Whether [a] and [b] are on the same server: the same scheme, host and
/// port. A key or token given for one may be sent to the other then.
bool sameOrigin(Uri a, Uri b) =>
    a.scheme == b.scheme && a.host == b.host && a.port == b.port;

/// The address of the file that the file at [base] names as [reference], with
/// the query parameters of [base] (an API key, a session) unless the
/// reference sets its own.
///
/// They are only passed on to the server they were given for. Google's
/// tiles need no more: the key and the session go with every request, all to
/// tile.googleapis.com. Neither does Cesium ion, whose assets are whole on
/// assets.ion.cesium.com. A tileset that keeps its files on another server
/// has to name them with the key that server wants, if any; an
/// `httpClient` of the app can add one too.
Uri resolveTileUri(Uri base, String reference) =>
    _withQueryOf(base, base.resolve(reference));

/// Like [resolveTileUri], for a [name] as the glTF importer hands it over:
/// with its percent-encoding undone.
Uri resolveTileResource(Uri base, String name) =>
    _withQueryOf(base, resolveModelResource(base, name));

Uri _withQueryOf(Uri base, Uri resolved) {
  if (!base.hasQuery || !sameOrigin(base, resolved)) return resolved;
  return resolved.replace(
    queryParameters: {
      ...base.queryParametersAll,
      ...resolved.queryParametersAll,
    },
  );
}

/// Whether [name], a reference of a `.gltf` file to a file, is an address
/// of its own: an absolute URI, or one that starts with `//` and takes only
/// the scheme of the `.gltf` file's address.
bool isAddress(String name) => name.startsWith('//') || _scheme.hasMatch(name);

final _scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*:');

/// Where the file is that a `.gltf` file at [base] names as [name] (as the
/// importer hands it over, its percent-encoding undone): next to the
/// `.gltf` file, or at its own address when [name] is one. The query of
/// [base] (a signature, a key) is its own: a reference of a path has none.
Uri resolveModelResource(Uri base, String name) => isAddress(name)
    ? base.resolveUri(Uri.parse(Uri.encodeFull(name)))
    : base.resolveUri(Uri(path: name));
