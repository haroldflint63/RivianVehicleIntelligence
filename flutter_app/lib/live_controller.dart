import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'api.dart';

enum LiveStatus { connecting, live, reconnecting, offline, finished }

class LiveSample {
  const LiveSample(this.t, this.values);
  final int t;
  final List<double> values;
  double get speed => values[0];
  double get charge => values[1];
  double get range => values[2];
  double get motor => values[3];
  double get motorExpected => values[4];
  List<double> get tires => values.sublist(5, 9);
}

class LiveTruck {
  LiveTruck(this.index, this.name, this.route, this.fault, this.faultAt);
  final int index;
  final String name, route;

  /// The fault that was switched on, by the schedule or the viewer. The detectors never see it.
  String? fault;
  int? faultAt;
  bool byViewer = false;
  bool requested = false;
  final List<LiveSample> samples = [];
  final List<VehicleEvent> events = [];

  LiveSample? get now => samples.lastOrNull;
  VehicleEvent? get alert {
    final faults = events.where((e) => e.severity != 'info');
    return faults.where((e) => e.severity == 'critical').firstOrNull ?? faults.firstOrNull;
  }

  VehicleEvent? get caught => events.where((e) => e.fault == fault).firstOrNull;
}

/// Keeps the live fleet connected.
///
/// The server holds no session. This remembers the last frame and the faults the viewer added,
/// and sends both when it reconnects, so any server can carry on without a gap.
class LiveController extends ChangeNotifier {
  LiveController({Uri? url, WebSocketChannel Function(Uri)? connect})
    : _url = url ?? defaultUrl(),
      _connect = connect ?? WebSocketChannel.connect;

  static Uri defaultUrl() {
    const base = String.fromEnvironment('API_BASE');
    final http = Uri.base.resolve('$base/api/live');
    return Uri(
      scheme: http.scheme == 'https' ? 'wss' : 'ws',
      host: http.host,
      port: http.hasPort ? http.port : null,
      path: http.path,
    );
  }

  static const _keep = 180;
  static const _giveUpAfter = 5;

  final Uri _url;
  final WebSocketChannel Function(Uri) _connect;

  LiveStatus status = LiveStatus.connecting;
  List<LiveTruck> trucks = [];
  int selected = 0;
  int t = 0;
  int? latencyMs;

  /// Round trips measured on this device, newest last, and frames received.
  final List<int> pings = [];
  int frames = 0;
  DateTime? since;
  int reconnects = 0;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _retry, _ping;
  int _failures = 0;
  int _pingId = 0;
  final Stopwatch _pingClock = Stopwatch();
  bool _wanted = false;
  bool _disposed = false;

  LiveTruck? get truck => trucks.elementAtOrNull(selected);
  int get alerts => trucks.where((x) => x.alert != null).length;

  List<Json> get injections => [
    for (final x in trucks)
      if (x.byViewer) {'truck': x.index, 'fault': x.fault, 'at': x.faultAt},
  ];

  /// Connects only while someone is looking, so an unattended tab costs nothing.
  void setVisible(bool visible) {
    if (visible == _wanted) return;
    _wanted = visible;
    if (visible) {
      _failures = 0;
      if (status != LiveStatus.finished) _open();
    } else {
      _close();
    }
  }

  void retry() {
    _failures = 0;
    _open();
  }

  void restart() {
    _close();
    trucks = [];
    t = 0;
    reconnects = 0;
    _failures = 0;
    _open();
  }

  void select(int index) {
    selected = index;
    notifyListeners();
  }

  void inject(String fault) {
    final x = truck;
    if (x == null || x.fault != null || x.requested || status != LiveStatus.live) return;
    x.requested = true;
    _send({'type': 'inject', 'truck': x.index, 'fault': fault});
    notifyListeners();
  }

  void _send(Json message) => _channel?.sink.add(jsonEncode(message));

  void _close() {
    _retry?.cancel();
    _ping?.cancel();
    unawaited(_sub?.cancel());
    unawaited(_channel?.sink.close());
    _sub = null;
    _channel = null;
  }

  void _open() {
    _close();
    if (_disposed || !_wanted) return;
    status = trucks.isEmpty ? LiveStatus.connecting : LiveStatus.reconnecting;
    notifyListeners();
    for (final x in trucks) {
      x.requested = false;
    }
    final channel = _channel = _connect(_url);
    // A refused connection is reported here and again as the stream closing.
    unawaited(channel.ready.catchError((_) {}));
    _sub = channel.stream.listen(
      _receive,
      onError: (_) => _lost(),
      onDone: _lost,
      cancelOnError: true,
    );
    _send({
      'type': 'start',
      'v': 1,
      if (trucks.isNotEmpty) 'resume_from': t,
      if (trucks.isNotEmpty) 'injections': injections,
    });
  }

  void _lost() {
    if (_disposed || !_wanted || status == LiveStatus.finished) return;
    _close();
    _failures++;
    latencyMs = null;
    if (_failures > _giveUpAfter) {
      status = LiveStatus.offline;
    } else {
      status = trucks.isEmpty ? LiveStatus.connecting : LiveStatus.reconnecting;
      // Half to one-and-a-half times 0.5, 1, 2, 4... seconds, so clients do not retry in step.
      final base = 500 * pow(2, _failures - 1);
      _retry = Timer(Duration(milliseconds: (base * (0.5 + Random().nextDouble())).round()), _open);
    }
    notifyListeners();
  }

  void _receive(dynamic raw) {
    final m = jsonDecode(raw as String) as Json;
    switch (m['type']) {
      case 'hello':
        _failures = 0;
        if (m['resumed'] == true) {
          reconnects++;
        } else {
          trucks = [
            for (final (i, x) in (m['trucks'] as List).cast<Json>().indexed)
              LiveTruck(
                i,
                x['name'] as String,
                x['route'] as String,
                x['fault'] as String?,
                x['fault_at'] as int?,
              ),
          ];
          for (final f in (m['history'] as List).cast<Json>()) {
            _frame(f);
          }
        }
        status = LiveStatus.live;
        _ping = Timer.periodic(const Duration(seconds: 5), (_) => _sendPing());
        _sendPing();
      case 'frame':
        frames++;
        since ??= DateTime.now();
        _frame(m);
      case 'injected':
        final x = trucks[m['truck'] as int];
        x
          ..fault = m['fault'] as String
          ..faultAt = m['at'] as int
          ..byViewer = true
          ..requested = false;
      case 'rejected':
        trucks[m['truck'] as int].requested = false;
      case 'pong':
        if (m['id'] == _pingId) {
          latencyMs = _pingClock.elapsedMilliseconds;
          pings.add(latencyMs!);
          if (pings.length > 200) pings.removeAt(0);
        }
      case 'handover':
        // The server is about to close a healthy connection. Move over straight away.
        _open();
        return;
      case 'end':
        status = LiveStatus.finished;
        _close();
    }
    notifyListeners();
  }

  void _sendPing() {
    _pingClock
      ..reset()
      ..start();
    _send({'type': 'ping', 'id': ++_pingId});
  }

  void _frame(Json f) {
    final at = f['t'] as int;
    if (at <= t) return;
    t = at;
    for (final (i, row) in (f['trucks'] as List).indexed) {
      final samples =
          trucks[i].samples
            ..add(LiveSample(at, [for (final v in row as List) (v as num).toDouble()]));
      if (samples.length > _keep) samples.removeAt(0);
    }
    for (final e in (f['events'] as List).cast<Json>()) {
      trucks[e['truck'] as int].events.add(VehicleEvent(e));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _close();
    super.dispose();
  }
}
