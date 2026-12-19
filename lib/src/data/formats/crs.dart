/// What the readers of files say when the coordinates are not longitude and
/// latitude.
const _advice =
    'only longitude and latitude in degrees (WGS 84, EPSG:4326) are read. '
    'Convert the data first, for example with '
    '"ogr2ogr -t_srs EPSG:4326 out in"';

/// Throws a [FormatException] unless the coordinate system described by
/// [wkt] (well-known text, version 1 or 2, as `.prj` files and FlatGeobuf
/// headers hold it) is geographic: longitude and latitude on an
/// ellipsoid. Projected and geocentric systems are refused. A datum other
/// than WGS 84 is taken as WGS 84; for ETRS89, NAD83 and their like the
/// difference is a meter or two.
///
/// [what] names the data in the message: `'The shapefile'`.
void checkGeographicWkt(String wkt, String what) {
  final text = wkt.trim();
  if (text.isEmpty) return;
  final upper = text.toUpperCase();
  final keyword = RegExp(r'^[A-Z_]+').firstMatch(upper)?[0] ?? '';
  String name() =>
      RegExp(r'^[A-Za-z_]+\s*\[\s*"([^"]*)"').firstMatch(text)?[1] ?? keyword;
  switch (keyword) {
    case 'GEOGCS' || 'GEOGCRS' || 'GEOGRAPHICCRS':
      return;
    case 'GEODCRS' || 'GEODETICCRS':
      if (upper.contains('ELLIPSOIDAL')) return;
      throw FormatException(
        '$what has geocentric coordinates ("${name()}"); $_advice',
      );
    case 'PROJCS' || 'PROJCRS' || 'PROJECTEDCRS':
      throw FormatException(
        '$what has projected coordinates ("${name()}"); $_advice',
      );
    case 'COMPD_CS' || 'COMPOUNDCRS' || 'BOUNDCRS':
      // The horizontal part decides.
      final inner = RegExp(
        r'(PROJCS|PROJCRS|PROJECTEDCRS|GEOGCS|GEOGCRS|GEOGRAPHICCRS)\s*\[',
      ).firstMatch(upper);
      if (inner != null) {
        checkGeographicWkt(text.substring(inner.start), what);
        return;
      }
  }
  throw FormatException(
    '$what has coordinates in a system that is not understood ("${name()}"); '
    '$_advice',
  );
}

/// The EPSG codes of WGS 84 in two and three dimensions, and of the
/// geographic systems that agree with it to a meter or two (ETRS89,
/// NAD83, GDA94, GDA2020, NZGD2000, SIRGAS 2000).
const geographicEpsgCodes = {
  4326, 4979, 4258, 4937, 4269, 4617, 6318, 4283, 7844, 4167, 4674, //
};

/// Throws a [FormatException] for a coordinate system given by [org]
/// (`EPSG` when null) and [code], unless it is WGS 84 or agrees with it.
void checkGeographicCode(
  String? org,
  int code,
  String? codeString,
  String what,
) {
  final organization = (org == null || org.isEmpty ? 'EPSG' : org)
      .toUpperCase();
  if (organization == 'EPSG' && geographicEpsgCodes.contains(code)) return;
  if (organization == 'OGC' && (codeString == 'CRS84' || code == 84)) return;
  if (code == 0 && (codeString == null || codeString.isEmpty)) return;
  throw FormatException(
    '$what has coordinates in $organization:'
    '${code == 0 ? codeString : code}; $_advice',
  );
}

/// Throws a [FormatException] when the area from [west], [south] to
/// [east], [north] is not one of longitudes and latitudes: data without a
/// coordinate system that is projected.
void checkDegrees(
  double west,
  double south,
  double east,
  double north,
  String what,
) {
  if (!west.isFinite || !south.isFinite || !east.isFinite || !north.isFinite) {
    return;
  }
  if (west < -180.5 || east > 180.5 || south < -90.5 || north > 90.5) {
    throw FormatException(
      '$what has coordinates from ($west, $south) to ($east, $north), '
      'which are not degrees: the data is projected; $_advice',
    );
  }
}
