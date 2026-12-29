import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'api.dart';

double _d(dynamic v) => (v as num).toDouble();
List<int> _ints(dynamic v) => [for (final x in v as List) (x as num).round()];
List<double> _doubles(dynamic v) => [for (final x in v as List) _d(x)];

/// Position of the satellite link in every list of links.
const satelliteLink = 3;

/// Something that happened in a mission, and which part of the system noticed it.
class MissionEvent {
  MissionEvent(Json j)
    : t = j['t'] as int,
      kind = j['kind'] as String,
      severity = j['severity'] as String,
      title = j['title'] as String,
      detail = j['detail'] as String,
      source = j['source'] as String;
  final int t;
  final String kind, severity, title, detail, source;
}

class MissionLinkSeries {
  MissionLinkSeries(this.id, Json j)
    : name = j['name'] as String,
      signal = _doubles(j['signal']),
      latency = [for (final v in j['latency_ms'] as List) (v as num?)?.toDouble()],
      loss = [for (final v in j['loss_pct'] as List) (v as num?)?.toDouble()],
      mbps = _doubles(j['mbps']);
  final String id, name;
  final List<double> signal, mbps;

  /// Null while the link is out of range.
  final List<double?> latency, loss;
}

/// What the delivery protocol achieved over a run.
class DeliveryResult {
  DeliveryResult(Json j)
    : name = j['name'] as String? ?? '',
      created = j['created'] as int,
      delivered = j['delivered'] as int,
      dropped = j['dropped'] as int,
      waitingAtEnd = j['waiting_at_end'] as int,
      duplicates = j['duplicates_ignored'] as int,
      outOfOrder = j['out_of_order'] as int,
      resent = j['resent'] as int,
      peakWaiting = j['peak_waiting'] as int,
      criticalCreated = j['critical_created'] as int,
      criticalDelivered = j['critical_delivered'] as int,
      criticalWait = _d(j['critical_longest_wait_s']),
      p50 = _d((j['latency_ms'] as Json)['p50'] ?? 0),
      p95 = _d((j['latency_ms'] as Json)['p95'] ?? 0),
      p99 = _d((j['latency_ms'] as Json)['p99'] ?? 0),
      offline = j['offline_s'] as int,
      outages = j['outages'] as int,
      recovery = j['recovery_s'] as int?,
      switches = j['switches'] as int,
      seamless = j['switches_without_a_gap'] as int,
      watts = _d(j['average_watts']),
      satelliteShare = _d(j['satellite_share']);
  final String name;
  final int created, delivered, dropped, waitingAtEnd, duplicates, outOfOrder, resent;
  final int peakWaiting, criticalCreated, criticalDelivered, offline, outages, switches, seamless;
  final int? recovery;
  final double criticalWait, p50, p95, p99, watts, satelliteShare;
}

/// One simulated drive with its connections. The same number always gives the same run.
class Mission {
  Mission(this.json)
    : id = json['id'] as String,
      base = json['base'] as String,
      name = json['name'] as String,
      summary = json['summary'] as String,
      place = json['place'] as String,
      seed = json['seed'] as int,
      seconds = json['seconds'] as int,
      epoch = _d(json['epoch']),
      minElevation = _d(json['min_elevation']),
      links = [
        for (final e in (json['links'] as Json).entries) MissionLinkSeries(e.key, e.value as Json),
      ],
      active = _ints(_series(json, 'active')),
      connected = _ints(_series(json, 'connected')),
      waiting = _ints(_series(json, 'waiting')),
      delivered = _ints(_series(json, 'delivered')),
      satellites = _ints(_series(json, 'satellites')),
      speed = _ints(_series(json, 'speed_mph')),
      lat = _doubles(_series(json, 'lat')),
      lon = _doubles(_series(json, 'lon')),
      motor = _doubles(_series(json, 'motor_f')),
      motorExpected = _doubles(_series(json, 'motor_expected_f')),
      risk = [for (final v in _series(json, 'risk') as List) (v as num?)?.toDouble()],
      serving = (_series(json, 'serving') as List).cast<String?>(),
      elevation = [for (final v in _series(json, 'elevation') as List) (v as num?)?.toDouble()],
      range = [for (final v in _series(json, 'range_km') as List) (v as num?)?.toDouble()],
      events = [for (final e in json['events'] as List) MissionEvent(e as Json)],
      result = DeliveryResult(json['result'] as Json),
      comparison = [for (final c in json['comparison'] as List) DeliveryResult(c as Json)],
      explanation = json['explanation'] as String;

  static dynamic _series(Json j, String key) => (j['series'] as Json)[key];

  final Json json;
  final String id, base, name, summary, place, explanation;
  final int seed, seconds;
  final double epoch, minElevation;
  final List<MissionLinkSeries> links;

  /// Index into [links] of the link in use, or -1 for none.
  final List<int> active;
  final List<int> connected, waiting, delivered, satellites, speed;
  final List<double> lat, lon, motor, motorExpected;

  /// Chance that cellular is lost within a minute. Null when it already is.
  final List<double?> risk, elevation, range;
  final List<String?> serving;
  final List<MissionEvent> events;
  final DeliveryResult result;
  final List<DeliveryResult> comparison;

  MissionEvent? first(bool Function(MissionEvent) test) => events.where(test).firstOrNull;
}

class DemoStep {
  const DemoStep(this.t, this.title, this.detail);
  final int t;
  final String title, detail;
}

/// The story of the engineering demo, read back from what the run did. A step that did not happen
/// is left out, so the story can never claim something the simulation did not do.
List<DemoStep> demoSteps(Mission m) {
  final last = m.seconds - 1;
  final out = <DemoStep>[
    DemoStep(0, 'A truck sets off', '${m.place}. The road is real and the truck is simulated.'),
  ];
  void add(int? t, String title, String detail) {
    if (t != null) out.add(DemoStep(t.clamp(out.last.t, last), title, detail));
  }

  MissionEvent? event(String kind, [bool Function(MissionEvent)? also]) =>
      m.first((e) => e.kind == kind && (also == null || also(e)));

  final seen = m.satellites.indexWhere((n) => n > 0, min(15, last));
  if (seen >= 0) {
    add(
      seen,
      'Amazon Leo satellites identified',
      '${m.satellites[seen]} are above ${m.minElevation.round()}° right now, worked out from '
          'their published orbits.',
    );
  }
  final loss = event('prediction', (e) => e.title.startsWith('Cellular'));
  final switched = event('failover');
  final limit = loss?.t ?? switched?.t ?? last;
  final start = m.links.first.signal.first;
  final weak = m.links.first.signal.indexWhere((s) => s < start * 0.6);
  if (weak > 0 && weak <= limit) {
    add(
      weak,
      'Cellular gets worse',
      '5G signal is down to ${(m.links[0].signal[weak] * 100).round()}%.',
    );
  }
  add(loss?.t, 'Interruption predicted', loss?.detail ?? '');
  if (switched != null) add(switched.t, 'Switched: ${switched.title}', switched.detail);
  final fault = event('fault', (e) => e.source == 'scripted' && !e.title.contains('link'));
  add(
    fault?.t,
    'A motor cooling fault starts',
    'The coolant pump fades. The detectors are not told.',
  );
  final early = event('prediction', (e) => !e.title.startsWith('Cellular'));
  add(early?.t, 'Early warning', '${early?.title}. ${early?.detail}');
  final outage = event('outage');
  add(outage?.t, 'Temporary outage', outage?.detail ?? '');
  final alarm = event('detection');
  if (alarm != null && m.connected[alarm.t] == 0) {
    add(
      alarm.t,
      'Critical telemetry stored',
      '${alarm.title}. The alert waits on the truck and goes first.',
    );
  }
  final synced = m.first((e) => e.kind == 'sync' && e.title.contains('caught up'));
  if (synced != null) {
    add(synced.t, 'Reconnected and synchronized', synced.detail);
    add(min(synced.t + 20, last), 'What happened', m.explanation);
  }
  add(last, 'Final report', '${m.result.delivered} of ${m.result.created} messages arrived.');
  return out;
}

/// Loads missions and plays them back. A whole run arrives at once, so pausing, scrubbing and
/// replaying need no connection.
class MissionController extends ChangeNotifier {
  MissionController(this._api, this.preset);
  final Api _api;

  /// The mission this controller opens with.
  final String preset;

  Mission? mission;
  Json? catalog;
  String? error;
  bool loading = false, playing = false, finished = false, onScreen = true;
  int t = 0, speed = 10;

  /// Null while a published mission is showing. Otherwise the visitor's own changes to it.
  Json? changes;
  Timer? _timer;
  int _request = 0;
  bool _disposed = false;

  List<DemoStep> steps = const [];
  int get step => max(0, steps.lastIndexWhere((s) => s.t <= t));
  List<MissionEvent> get events => [
    for (final e in mission?.events ?? const <MissionEvent>[])
      if (e.t <= t) e,
  ];

  /// Identifies this run, so the server can recompute it for the copilot.
  Json get request => {
    'mission': changes ?? {'base': mission!.base, 'seed': mission!.seed, 'preset': true},
    't': t,
  };

  Future<void> open(String id, int seed, {bool start = false}) =>
      _show(() => _api.mission(id, seed), () {
        changes = null;
        t = 0;
      }, start: start);

  Future<void> openPreset({bool start = false}) async {
    if (catalog == null) {
      error = null;
      loading = true;
      notifyListeners();
      try {
        catalog = await _api.missions();
      } on ApiException catch (e) {
        loading = false;
        error = e.message;
        if (!_disposed) notifyListeners();
        return;
      }
      if (_disposed) return;
    }
    final m = missions.firstWhere((m) => m['id'] == preset);
    await open(preset, m['seed'] as int, start: start);
  }

  List<Json> get missions => ((catalog?['missions'] as List?) ?? const []).cast<Json>();

  /// The settings of the run on screen, as a starting point for changing them.
  Json get settings {
    if (changes != null) return changes!;
    final j = mission!.json;
    final policy = {...j['policy'] as Json};
    const known = [
      'latency',
      'reliability',
      'bandwidth',
      'energy',
      'quality',
      'margin',
      'predictive',
    ];
    return {
      'base': mission!.base,
      'seed': mission!.seed,
      'network_faults': j['faults'],
      'vehicle_fault': j['vehicle_fault'],
      'min_elevation': j['min_elevation'],
      'rain': j['rain'],
      'policy': {for (final k in known) k: policy[k]},
    };
  }

  /// Runs the mission again with some settings changed. A fault can only affect what comes after
  /// it, so by default playback carries on from the same moment.
  Future<void> change(Json next, {bool restart = false}) {
    final body = {...settings, ...next};
    return _show(() => _api.runMission(body), () {
      changes = body;
      if (restart) t = 0;
    }, start: true);
  }

  Future<void> _show(
    Future<Mission> Function() get,
    void Function() then, {
    bool start = false,
  }) async {
    final request = ++_request;
    pause();
    loading = true;
    error = null;
    notifyListeners();
    try {
      final next = await get();
      if (request != _request || _disposed) return;
      mission = next;
      steps = demoSteps(next);
      then();
      t = t.clamp(0, next.seconds - 1);
      finished = false;
      loading = false;
      start ? play() : notifyListeners();
    } on ApiException catch (e) {
      if (request != _request || _disposed) return;
      loading = false;
      error = e.message;
      notifyListeners();
    }
  }

  void play() {
    final m = mission;
    if (m == null) return;
    if (t >= m.seconds - 1) t = 0;
    finished = false;
    playing = true;
    _timer?.cancel();
    // Redraw at most ten times a second whatever the playback speed.
    final by = max(1, speed ~/ 10);
    _timer = Timer.periodic(Duration(milliseconds: 1000 * by ~/ speed), (_) {
      if (!onScreen) return;
      t = min(t + by, m.seconds - 1);
      if (t == m.seconds - 1) {
        finished = true;
        pause();
      } else {
        notifyListeners();
      }
    });
    notifyListeners();
  }

  void pause() {
    _timer?.cancel();
    playing = false;
    notifyListeners();
  }

  void restart() {
    t = 0;
    play();
  }

  /// Jumps to the next step of the story.
  void skip() {
    final next = steps.where((s) => s.t > t).firstOrNull;
    if (next != null) seek(next.t);
  }

  void setSpeed(int value) {
    speed = value;
    playing ? play() : notifyListeners();
  }

  void seek(int value) {
    final last = (mission?.seconds ?? 1) - 1;
    t = value.clamp(0, last);
    finished = t == last;
    if (finished) _timer?.cancel();
    if (finished) playing = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
