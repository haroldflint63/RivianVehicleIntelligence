import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

// Storage throws when a browser blocks it, for example in some private windows.
String? readSetting(String key) {
  try {
    return web.window.localStorage.getItem('vi.$key');
  } catch (_) {
    return null;
  }
}

void writeSetting(String key, String value) {
  try {
    web.window.localStorage.setItem('vi.$key', value);
  } catch (_) {}
}

void download(String name, Uint8List bytes, String type) {
  final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: type));
  final url = web.URL.createObjectURL(blob);
  (web.document.createElement('a') as web.HTMLAnchorElement)
    ..href = url
    ..download = name
    ..click();
  Timer(const Duration(seconds: 10), () => web.URL.revokeObjectURL(url));
}

/// For files the server sends with its own name.
void openDownload(String url) =>
    (web.document.createElement('a') as web.HTMLAnchorElement)
      ..href = url
      ..download = ''
      ..click();

Future<(String, Uint8List)?> pickFile(String accept) {
  final done = Completer<(String, Uint8List)?>();
  final input =
      web.document.createElement('input') as web.HTMLInputElement
        ..type = 'file'
        ..accept = accept;
  input.addEventListener(
    'change',
    ((web.Event _) {
      final file = input.files?.item(0);
      if (file == null) return done.complete(null);
      unawaited(
        file.arrayBuffer().toDart.then(
          (b) => done.complete((file.name, b.toDart.asUint8List())),
          onError: (_) => done.complete(null),
        ),
      );
    }).toJS,
  );
  input.addEventListener('cancel', ((web.Event _) => done.complete(null)).toJS);
  input.click();
  return done.future;
}

@JS('vehicleVoice')
external _Voice? get _voice;

extension type _Voice(JSObject _) implements JSObject {
  external bool canListen();
  external JSFunction listen(JSFunction onText, JSFunction onEnd);
  external void speak(String text);
  external void quiet();
}

bool get canListen => _voice?.canListen() ?? false;

void Function() listen(void Function(String) onText, void Function(String) onEnd) {
  final stop = _voice!.listen(
    ((JSString s) => onText(s.toDart)).toJS,
    ((JSString s) => onEnd(s.toDart)).toJS,
  );
  return () => stop.callAsFunction();
}

void speak(String text) => _voice?.speak(text);
void quiet() => _voice?.quiet();

extension type _TwinModule(JSObject _) implements JSObject {
  external _Twin? create(web.HTMLElement host, JSFunction onSelect);
}

extension type _Twin(JSObject _) implements JSObject {
  external void update(String json);
  external void zoom(num factor);
  external void reset();
  external void destroy();
}

abstract class TwinHandle {
  void update(String json);
  void zoom(double factor);
  void reset();
}

class _Handle implements TwinHandle {
  _Handle(this.twin);
  final _Twin twin;
  @override
  void update(String json) => twin.update(json);
  @override
  void zoom(double factor) => twin.zoom(factor);
  @override
  void reset() => twin.reset();
}

final bool _hasWebGl = () {
  try {
    return web.HTMLCanvasElement().getContext('webgl2') != null;
  } catch (_) {
    return false;
  }
}();

/// Null means 3D is not available, so the caller shows the 2D drawing.
Widget? twinWidget({
  required void Function(TwinHandle?) onReady,
  required void Function(String) onSelect,
}) => _hasWebGl ? _TwinHost(onReady, onSelect) : null;

class _TwinHost extends StatefulWidget {
  const _TwinHost(this.onReady, this.onSelect);
  final void Function(TwinHandle?) onReady;
  final void Function(String) onSelect;

  @override
  State<_TwinHost> createState() => _TwinHostState();
}

class _TwinHostState extends State<_TwinHost> {
  _Twin? _twin;

  Future<void> _start(web.HTMLElement host) async {
    try {
      final url = Uri.base.resolve('twin/twin.js').removeFragment().toString();
      final module = _TwinModule(await importModule(url.toJS).toDart);
      if (!mounted) return;
      _twin = module.create(host, ((JSString id) => widget.onSelect(id.toDart)).toJS);
      widget.onReady(_twin == null ? null : _Handle(_twin!));
    } catch (_) {
      if (mounted) widget.onReady(null);
    }
  }

  @override
  void dispose() {
    _twin?.destroy();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView.fromTagName(
    tagName: 'div',
    onElementCreated: (e) {
      final host = e as web.HTMLElement;
      host.style
        ..width = '100%'
        ..height = '100%';
      unawaited(_start(host));
    },
  );
}
