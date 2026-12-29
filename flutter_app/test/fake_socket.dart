import 'dart:async';
import 'dart:convert';

import 'package:vehicle_intelligence/api.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Hands out sockets the test controls.
class FakeServer {
  final List<FakeSocket> sockets = [];
  FakeSocket get last => sockets.last;

  WebSocketChannel connect(Uri _) {
    sockets.add(FakeSocket());
    return last;
  }
}

class FakeSocket implements WebSocketChannel {
  final _in = StreamController<dynamic>();
  final List<Json> sent = [];
  bool closed = false;

  void send(Json message) => _in.add(jsonEncode(message));
  void drop() => unawaited(_in.close());

  @override
  Stream<dynamic> get stream => _in.stream;
  @override
  WebSocketSink get sink => _Sink(this);
  @override
  Future<void> get ready async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Sink implements WebSocketSink {
  _Sink(this._socket);
  final FakeSocket _socket;

  @override
  void add(dynamic data) => _socket.sent.add(jsonDecode(data as String) as Json);
  @override
  Future<void> close([int? code, String? reason]) async => _socket.closed = true;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _row = [60, 80, 220, 150, 149, 48, 48, 47, 48];

Json hello({bool resumed = false, int t = 240}) => {
  'type': 'hello',
  'v': 1,
  't': t,
  'resumed': resumed,
  'trucks': [
    {'name': 'Truck 101', 'route': 'Winter route', 'fault': null, 'fault_at': null},
    {'name': 'Truck 102', 'route': 'Mountain pass', 'fault': null, 'fault_at': null},
  ],
  'history': [if (!resumed) frame(t)],
};

Json frame(int t, {List<Json> events = const []}) => {
  'type': 'frame',
  't': t,
  'trucks': [_row, _row],
  'events': events,
};

Json alert(int truck, int t, String fault) => {
  'truck': truck,
  't': t,
  'code': 'TEST-01',
  'severity': 'warning',
  'title': 'Test alert',
  'detail': 'Detail.',
  'action': 'Action.',
  'fault': fault,
  'evidence': <String, Object>{},
};
