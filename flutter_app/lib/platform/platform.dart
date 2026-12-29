/// Browser features the app uses. Tests and other platforms get harmless stand-ins.
library;

export 'platform_stub.dart' if (dart.library.js_interop) 'platform_web.dart';
