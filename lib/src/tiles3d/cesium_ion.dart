import 'dart:convert';

import 'package:http/http.dart' as http;

/// Where and how to download a Cesium ion asset.
class IonEndpoint {
  /// Creates an endpoint description.
  IonEndpoint({required this.url, this.headers = const {}, this.attribution});

  /// The URL of the asset's `tileset.json`.
  final String url;

  /// The headers every request for the asset needs.
  final Map<String, String> headers;

  /// The credits the asset asks for, as plain text.
  final String? attribution;
}

/// Asks Cesium ion where asset [assetId] is, using [accessToken]. [headers]
/// go with the request.
///
/// Throws an [http.ClientException] when ion refuses (a wrong token, an
/// asset the token may not read), and a [FormatException] when the asset is
/// not a 3D Tiles tileset.
Future<IonEndpoint> resolveIonEndpoint(
  http.Client client, {
  required int assetId,
  required String accessToken,
  String server = 'https://api.cesium.com',
  Map<String, String> headers = const {},
}) async {
  final uri = Uri.parse(
    '$server/v1/assets/$assetId/endpoint',
  ).replace(queryParameters: {'access_token': accessToken});
  final response = await client.get(uri, headers: headers);
  // Never put the token into an error message.
  final shown = uri.replace(queryParameters: const {});
  if (response.statusCode != 200) {
    throw http.ClientException(
      'Cesium ion answered HTTP ${response.statusCode} for asset $assetId',
      shown,
    );
  }
  final Object? json = jsonDecode(utf8.decode(response.bodyBytes));
  if (json is! Map<String, Object?>) {
    throw FormatException('Cesium ion sent no endpoint for asset $assetId');
  }
  final attributions = <String>{
    for (final a in (json['attributions'] as List? ?? const []))
      if (a is Map && a['html'] is String) _plainText(a['html'] as String),
  }..remove('');
  final attribution = attributions.isEmpty ? null : attributions.join(' · ');

  // An asset that lives elsewhere (Google's photorealistic tiles): ion only
  // hands out its address.
  final options = json['options'];
  if (json['externalType'] != null && options is Map) {
    final url = options['url'];
    if (json['externalType'] != '3DTILES' || url is! String) {
      throw FormatException(
        'Asset $assetId is ${json['externalType']}, not a 3D Tiles tileset',
      );
    }
    return IonEndpoint(url: url, attribution: attribution);
  }
  final url = json['url'];
  if (json['type'] != '3DTILES' || url is! String) {
    throw FormatException(
      'Asset $assetId is ${json['type']}, not a 3D Tiles tileset',
    );
  }
  final token = json['accessToken'];
  return IonEndpoint(
    url: url,
    headers: {if (token is String) 'Authorization': 'Bearer $token'},
    attribution: attribution,
  );
}

/// The text of a credit in HTML. Logos count with their name: ion credits
/// itself and Google with pictures alone.
String _plainText(String html) => html
    .replaceAllMapped(
      RegExp(
        r'''<img\b[^>]*?\salt\s*=\s*(?:"([^"]*)"|'([^']*)')[^>]*>''',
        caseSensitive: false,
      ),
      (image) => ' ${image[1] ?? image[2]} ',
    )
    .replaceAll(RegExp('<[^>]*>'), ' ')
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&copy;', '©')
    .replaceAll('&amp;', '&')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();
