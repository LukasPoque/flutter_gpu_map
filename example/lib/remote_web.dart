import 'dart:js_interop';

@JS('gpuMapCamera')
external set _gpuMapCamera(JSFunction? value);

/// Moves the camera of the example.
typedef CameraMove =
    void Function(
      double lat,
      double lng,
      double zoom,
      double pitch,
      double bearing,
    );

/// Lets a script of the page set the camera, for recordings and checks:
/// `gpuMapCamera(lat, lng, zoom, pitch, bearing)`.
void exposeCamera(CameraMove move) {
  _gpuMapCamera =
      ((
            JSNumber lat,
            JSNumber lng,
            JSNumber zoom,
            JSNumber pitch,
            JSNumber bearing,
          ) {
            move(
              lat.toDartDouble,
              lng.toDartDouble,
              zoom.toDartDouble,
              pitch.toDartDouble,
              bearing.toDartDouble,
            );
          })
          .toJS;
}
