export 'gunzip_stub.dart'
    if (dart.library.io) 'gunzip_io.dart'
    if (dart.library.js_interop) 'gunzip_web.dart';
