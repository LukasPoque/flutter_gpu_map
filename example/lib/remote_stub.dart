import 'dart:developer';

/// Moves the camera of the example.
typedef CameraMove =
    void Function(
      double lat,
      double lng,
      double zoom,
      double pitch,
      double bearing,
    );

CameraMove? _move;

/// Lets a script set the camera of a debug build through the Dart VM
/// service, for recordings and checks: the extension `ext.gpuMap.camera`
/// with the parameters `lat`, `lng`, `zoom`, `pitch` and `bearing`.
void exposeCamera(CameraMove move) {
  final registered = _move != null;
  _move = move;
  // An extension can be registered only once in an isolate.
  if (registered) return;
  assert(() {
    registerExtension('ext.gpuMap.camera', (method, parameters) async {
      final values = [
        for (final key in const ['lat', 'lng', 'zoom', 'pitch', 'bearing'])
          double.tryParse(parameters[key] ?? ''),
      ];
      if (values.contains(null)) {
        return ServiceExtensionResponse.error(
          ServiceExtensionResponse.invalidParams,
          'Needs the numbers lat, lng, zoom, pitch and bearing.',
        );
      }
      _move?.call(values[0]!, values[1]!, values[2]!, values[3]!, values[4]!);
      return ServiceExtensionResponse.result('{}');
    });
    return true;
  }());
}
