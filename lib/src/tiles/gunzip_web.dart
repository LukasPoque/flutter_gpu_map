import 'dart:js_interop';
import 'dart:typed_data';

@JS('DecompressionStream')
extension type _DecompressionStream._(JSObject _) implements JSObject {
  external factory _DecompressionStream(String format);
}

@JS('Blob')
extension type _Blob._(JSObject _) implements JSObject {
  external factory _Blob(JSArray<JSAny> parts);
  external _ReadableStream stream();
}

extension type _ReadableStream._(JSObject _) implements JSObject {
  external _ReadableStream pipeThrough(JSObject transform);
}

@JS('Response')
extension type _Response._(JSObject _) implements JSObject {
  external factory _Response(JSObject body);
  external JSPromise<JSArrayBuffer> arrayBuffer();
}

/// Decompresses gzip [bytes] with the browser's `DecompressionStream`.
Future<Uint8List> gunzip(Uint8List bytes) async {
  final stream = _Blob(
    [bytes.toJS].toJS,
  ).stream().pipeThrough(_DecompressionStream('gzip'));
  final buffer = await _Response(stream).arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}
