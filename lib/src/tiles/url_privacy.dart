import 'ogc_services.dart' show queryName;

/// The query parameters that hold keys, tokens, sessions and the signatures
/// of presigned addresses (Amazon S3 and CloudFront, Google Cloud Storage),
/// in lower case: names are compared in any case.
const Set<String> secretParameters = {
  'key',
  'api_key',
  'api-key',
  'apikey',
  'appid',
  'access_token',
  'accesstoken',
  'token',
  'session',
  'sig',
  'signature',
  'subscription-key',
  'ocp-apim-subscription-key',
  'policy',
  'key-pair-id',
  'expires',
  'googleaccessid',
  'x-amz-signature',
  'x-amz-credential',
  'x-amz-security-token',
  'x-amz-date',
  'x-amz-expires',
  'x-goog-signature',
  'x-goog-credential',
  'x-goog-date',
  'x-goog-expires',
};

/// [uri] for a message: without its query, its fragment and a user name with
/// a password, all of which may hold a secret, whatever its name.
Uri shownUri(Uri uri) => Uri(
  scheme: uri.hasScheme ? uri.scheme : null,
  host: uri.hasAuthority ? uri.host : null,
  port: uri.hasPort ? uri.port : null,
  path: uri.path,
);

// An address inside a message: its scheme, a user part, the rest up to
// the query, and the query or fragment.
final _address = RegExp(
  r'([a-zA-Z][a-zA-Z0-9+.-]*://)(?:[^\s/?#@]*@)?([^\s?#]*)(?:[?#][^\s,)]*)?',
);

/// [text] with every address in it cut short of its user part, its query
/// and its fragment, where keys and tokens are.
String withoutSecrets(String text) =>
    text.replaceAllMapped(_address, (m) => '${m.group(1)}${m.group(2)}');

/// [uri] as a name for what it leads to: without its fragment, a user name
/// with a password and the [secretParameters]. The other parameters stay as
/// they are written, also when they cannot be decoded.
String withoutSecretParameters(Uri uri) {
  var bare = uri.removeFragment();
  if (bare.hasAuthority && bare.userInfo.isNotEmpty) {
    bare = bare.replace(userInfo: '');
  }
  if (!bare.hasQuery) return bare.toString();
  final kept = [
    for (final part in uri.query.split('&'))
      if (part.isNotEmpty && !secretParameters.contains(queryName(part))) part,
  ];
  final base = bare.toString().split('?').first;
  return kept.isEmpty ? base : '$base?${kept.join('&')}';
}
