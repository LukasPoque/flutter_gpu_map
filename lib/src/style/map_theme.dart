import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

/// The color palette the built-in [MapStyles] are drawn with.
///
/// Start from [MapTheme.light] or [MapTheme.dark] and override what you need
/// with [copyWith]:
///
/// ```dart
/// MapStyles.openFreeMap(
///   theme: MapTheme.light.copyWith(water: const Color(0xFF7FC8F8)),
/// )
/// ```
@immutable
class MapTheme {
  /// Creates a palette. Every color is required; prefer [copyWith] on one of
  /// the presets.
  const MapTheme({
    required this.land,
    required this.water,
    required this.wood,
    required this.grass,
    required this.park,
    required this.farmland,
    required this.sand,
    required this.ice,
    required this.wetland,
    required this.residential,
    required this.commercial,
    required this.industrial,
    required this.cemetery,
    required this.hospital,
    required this.school,
    required this.pitch,
    required this.aeroway,
    required this.pedestrian,
    required this.building,
    required this.buildingOutline,
    required this.building3d,
    required this.motorway,
    required this.motorwayCasing,
    required this.major,
    required this.majorCasing,
    required this.minor,
    required this.minorCasing,
    required this.tunnel,
    required this.path,
    required this.rail,
    required this.boundary,
    required this.placeText,
    required this.secondaryText,
    required this.waterText,
    required this.roadText,
    required this.textHalo,
  });

  /// Bare ground, the map background.
  final Color land;

  /// Oceans, lakes and rivers.
  final Color water;

  /// Forest and woodland.
  final Color wood;

  /// Grass, meadows and scrub.
  final Color grass;

  /// Parks, gardens and nature reserves.
  final Color park;

  /// Farmland and orchards.
  final Color farmland;

  /// Sand and beaches.
  final Color sand;

  /// Glaciers and ice.
  final Color ice;

  /// Wetland and marsh.
  final Color wetland;

  /// Residential areas.
  final Color residential;

  /// Commercial and retail areas.
  final Color commercial;

  /// Industrial areas and railway land.
  final Color industrial;

  /// Cemeteries.
  final Color cemetery;

  /// Hospital grounds.
  final Color hospital;

  /// School and university grounds.
  final Color school;

  /// Sports pitches and stadiums.
  final Color pitch;

  /// Airport aprons, runways and taxiways.
  final Color aeroway;

  /// Pedestrian squares and footways.
  final Color pedestrian;

  /// Flat building footprints.
  final Color building;

  /// The outline of flat building footprints.
  final Color buildingOutline;

  /// Extruded (2.5D) buildings.
  final Color building3d;

  /// Motorway surface.
  final Color motorway;

  /// Motorway outline.
  final Color motorwayCasing;

  /// Trunk, primary, secondary and tertiary road surface.
  final Color major;

  /// Outline of trunk to tertiary roads.
  final Color majorCasing;

  /// Residential and service street surface.
  final Color minor;

  /// Outline of residential and service streets.
  final Color minorCasing;

  /// Road surface inside tunnels.
  final Color tunnel;

  /// Footpaths, cycleways and tracks.
  final Color path;

  /// Railway lines.
  final Color rail;

  /// Administrative boundaries.
  final Color boundary;

  /// City, town and country names.
  final Color placeText;

  /// Minor labels: suburbs, points of interest, parks.
  final Color secondaryText;

  /// Names of seas, lakes and rivers.
  final Color waterText;

  /// Street names.
  final Color roadText;

  /// The outline drawn around text to keep it legible.
  final Color textHalo;

  /// A bright, low-contrast palette in the spirit of the classic
  /// OpenStreetMap "bright" styles.
  static const MapTheme light = MapTheme(
    land: Color(0xFFF7F4EF),
    water: Color(0xFFA6CEE8),
    wood: Color(0xFFC6E0B4),
    grass: Color(0xFFD7EBC3),
    park: Color(0xFFCFE9BC),
    farmland: Color(0xFFF0EDDC),
    sand: Color(0xFFF5EBC8),
    ice: Color(0xFFFFFFFF),
    wetland: Color(0xFFD5E5DA),
    residential: Color(0xFFEEEBE4),
    commercial: Color(0xFFF5E6E3),
    industrial: Color(0xFFEDE9DC),
    cemetery: Color(0xFFDDE5D8),
    hospital: Color(0xFFF9E3E6),
    school: Color(0xFFF2EBDA),
    pitch: Color(0xFFC4E2B4),
    aeroway: Color(0xFFE6E4EA),
    pedestrian: Color(0xFFF3F1F6),
    building: Color(0xFFE2DCD3),
    buildingOutline: Color(0xFFCFC7BB),
    building3d: Color(0xFFE6E0D8),
    motorway: Color(0xFFFFC978),
    motorwayCasing: Color(0xFFE3A257),
    major: Color(0xFFFFEBA8),
    majorCasing: Color(0xFFDDBB70),
    minor: Color(0xFFFFFFFF),
    minorCasing: Color(0xFFD2CEC8),
    tunnel: Color(0xFFEFECE6),
    path: Color(0xFFC9AE99),
    rail: Color(0xFFB4B2B8),
    boundary: Color(0xFF9E9CAB),
    placeText: Color(0xFF2C2F36),
    secondaryText: Color(0xFF5F6470),
    waterText: Color(0xFF4A7CAE),
    roadText: Color(0xFF63594D),
    textHalo: Color(0xFFFFFFFF),
  );

  /// A dark palette for night mode and dashboards.
  static const MapTheme dark = MapTheme(
    land: Color(0xFF1B1E24),
    water: Color(0xFF0F2A44),
    wood: Color(0xFF1C2B24),
    grass: Color(0xFF1F2D26),
    park: Color(0xFF20322A),
    farmland: Color(0xFF1F2226),
    sand: Color(0xFF2A2924),
    ice: Color(0xFF2F3640),
    wetland: Color(0xFF1B2A2B),
    residential: Color(0xFF20232A),
    commercial: Color(0xFF26232A),
    industrial: Color(0xFF24242A),
    cemetery: Color(0xFF1F2925),
    hospital: Color(0xFF2B2329),
    school: Color(0xFF282620),
    pitch: Color(0xFF223629),
    aeroway: Color(0xFF282B33),
    pedestrian: Color(0xFF262932),
    building: Color(0xFF2A2E37),
    buildingOutline: Color(0xFF353A45),
    building3d: Color(0xFF343944),
    motorway: Color(0xFF7A6240),
    motorwayCasing: Color(0xFF3D3323),
    major: Color(0xFF59595F),
    majorCasing: Color(0xFF2B2C31),
    minor: Color(0xFF3B3E47),
    minorCasing: Color(0xFF23262D),
    tunnel: Color(0xFF2A2D35),
    path: Color(0xFF4E4A46),
    rail: Color(0xFF4A4D57),
    boundary: Color(0xFF6C6F7D),
    placeText: Color(0xFFE4E7EC),
    secondaryText: Color(0xFFA2A8B4),
    waterText: Color(0xFF6C9BC9),
    roadText: Color(0xFFB4B8C2),
    textHalo: Color(0xFF14161B),
  );

  /// A copy of this palette with some colors replaced.
  MapTheme copyWith({
    Color? land,
    Color? water,
    Color? wood,
    Color? grass,
    Color? park,
    Color? farmland,
    Color? sand,
    Color? ice,
    Color? wetland,
    Color? residential,
    Color? commercial,
    Color? industrial,
    Color? cemetery,
    Color? hospital,
    Color? school,
    Color? pitch,
    Color? aeroway,
    Color? pedestrian,
    Color? building,
    Color? buildingOutline,
    Color? building3d,
    Color? motorway,
    Color? motorwayCasing,
    Color? major,
    Color? majorCasing,
    Color? minor,
    Color? minorCasing,
    Color? tunnel,
    Color? path,
    Color? rail,
    Color? boundary,
    Color? placeText,
    Color? secondaryText,
    Color? waterText,
    Color? roadText,
    Color? textHalo,
  }) => MapTheme(
    land: land ?? this.land,
    water: water ?? this.water,
    wood: wood ?? this.wood,
    grass: grass ?? this.grass,
    park: park ?? this.park,
    farmland: farmland ?? this.farmland,
    sand: sand ?? this.sand,
    ice: ice ?? this.ice,
    wetland: wetland ?? this.wetland,
    residential: residential ?? this.residential,
    commercial: commercial ?? this.commercial,
    industrial: industrial ?? this.industrial,
    cemetery: cemetery ?? this.cemetery,
    hospital: hospital ?? this.hospital,
    school: school ?? this.school,
    pitch: pitch ?? this.pitch,
    aeroway: aeroway ?? this.aeroway,
    pedestrian: pedestrian ?? this.pedestrian,
    building: building ?? this.building,
    buildingOutline: buildingOutline ?? this.buildingOutline,
    building3d: building3d ?? this.building3d,
    motorway: motorway ?? this.motorway,
    motorwayCasing: motorwayCasing ?? this.motorwayCasing,
    major: major ?? this.major,
    majorCasing: majorCasing ?? this.majorCasing,
    minor: minor ?? this.minor,
    minorCasing: minorCasing ?? this.minorCasing,
    tunnel: tunnel ?? this.tunnel,
    path: path ?? this.path,
    rail: rail ?? this.rail,
    boundary: boundary ?? this.boundary,
    placeText: placeText ?? this.placeText,
    secondaryText: secondaryText ?? this.secondaryText,
    waterText: waterText ?? this.waterText,
    roadText: roadText ?? this.roadText,
    textHalo: textHalo ?? this.textHalo,
  );

  List<Color> get _colors => [
    land,
    water,
    wood,
    grass,
    park,
    farmland,
    sand,
    ice,
    wetland,
    residential,
    commercial,
    industrial,
    cemetery,
    hospital,
    school,
    pitch,
    aeroway,
    pedestrian,
    building,
    buildingOutline,
    building3d,
    motorway,
    motorwayCasing,
    major,
    majorCasing,
    minor,
    minorCasing,
    tunnel,
    path,
    rail,
    boundary,
    placeText,
    secondaryText,
    waterText,
    roadText,
    textHalo,
  ];

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MapTheme && listEquals(other._colors, _colors);

  @override
  int get hashCode => Object.hashAll(_colors);
}
