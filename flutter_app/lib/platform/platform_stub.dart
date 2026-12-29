import 'dart:typed_data';

import 'package:flutter/widgets.dart';

final Map<String, String> _store = {};

String? readSetting(String key) => _store[key];
void writeSetting(String key, String value) => _store[key] = value;

/// The last file "downloaded", for tests.
(String, Uint8List)? lastDownload;
void download(String name, Uint8List bytes, String type) => lastDownload = (name, bytes);
void openDownload(String url) {}
Future<(String, Uint8List)?> pickFile(String accept) async => null;

bool get canListen => false;
void Function() listen(void Function(String) onText, void Function(String) onEnd) => () {};
void speak(String text) {}
void quiet() {}

abstract class GlobeHandle {
  void load(String csv);
  void update(String json);
  void zoom(double factor);
  void reset();
}

/// Null means there is no browser to draw in.
Widget? globeWidget({
  required String options,
  required void Function(GlobeHandle?) onReady,
  required void Function(int) onSelect,
  required void Function(String) onReport,
}) => null;

abstract class TwinHandle {
  void update(String json);
  void zoom(double factor);
  void reset();
}

/// Null means 3D is not available, so the caller shows the 2D drawing.
Widget? twinWidget({
  required void Function(TwinHandle?) onReady,
  required void Function(String) onSelect,
}) => null;
