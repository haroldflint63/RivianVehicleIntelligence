import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'platform/platform.dart';

/// Loads a drive and plays it back. The whole drive arrives at once, so pausing, scrubbing
/// and replaying need no connection.
class DriveController extends ChangeNotifier {
  DriveController(this._api);

  final Api _api;
  static const speeds = [1, 10, 30];

  List<Scenario> scenarios = [];
  Drive? drive;
  String? error;
  bool loading = false;
  bool playing = false;
  int speed = 10;
  int t = 0;

  /// Playback waits while another page is showing.
  bool onScreen = true;
  Timer? _timer;
  int _request = 0;

  List<VehicleEvent> get events => [
    for (final e in drive?.events ?? const <VehicleEvent>[])
      if (e.t <= t) e,
  ];

  /// Most serious alert so far, ignoring plain advice.
  VehicleEvent? get alert {
    final active = events.where((e) => e.severity != 'info').toList();
    if (active.isEmpty) return null;
    return active.firstWhere((e) => e.severity == 'critical', orElse: () => active.first);
  }

  Future<void> start() async {
    error = null;
    loading = true;
    notifyListeners();
    try {
      scenarios = await _api.scenarios();
      await load(scenarios.first);
    } on ApiException catch (e) {
      loading = false;
      error = e.message;
      notifyListeners();
    }
  }

  Future<void> load(Scenario scenario, {int? seed}) async {
    final request = ++_request;
    pause();
    loading = true;
    error = null;
    notifyListeners();
    try {
      final next = await _api.drive(scenario.id, seed ?? scenario.demoSeed);
      if (request != _request) return;
      drive = next;
      _remember(next);
      // Open with history on the charts and, on a showcase drive, about ten seconds of
      // playback before the first alert.
      final first = next.events.where((e) => e.severity != 'info').firstOrNull;
      t = seed == null && first != null ? max(200, first.t - 100) : 200;
      loading = false;
      play();
    } on ApiException catch (e) {
      if (request != _request) return;
      loading = false;
      error = e.message;
      notifyListeners();
    }
  }

  /// Shows a recording from a file. Throws [ApiException] if the server rejects it.
  Future<void> upload(List<int> csv) async {
    final next = await _api.upload(csv);
    _request++;
    pause();
    drive = next;
    t = next.length - 1;
    error = null;
    loading = false;
    _remember(next);
    notifyListeners();
  }

  void restart() {
    t = 0;
    play();
  }

  /// Drives opened on this device, newest first. A drive is fully described by its scenario
  /// and number, so nothing else needs storing.
  List<(String, int, String)> recent = [
    for (final line in (readSetting('recent') ?? '').split('\n'))
      if (line.split('|') case [final id, final seed, final name] when int.tryParse(seed) != null)
        (id, int.parse(seed), name),
  ];

  void _remember(Drive d) {
    if (d.uploaded) return;
    final entry = (d.scenario, d.seed, d.name);
    recent = [entry, ...recent.where((r) => r != entry)].take(8).toList();
    writeSetting('recent', recent.map((r) => '${r.$1}|${r.$2}|${r.$3}').join('\n'));
  }

  Future<void> openRecent((String, int, String) r) async {
    final s = scenarios.where((s) => s.id == r.$1).firstOrNull;
    if (s != null) await load(s, seed: r.$2);
  }

  Future<void> randomDrive() async {
    if (scenarios.isEmpty) return;
    final random = Random();
    await load(scenarios[random.nextInt(scenarios.length)], seed: random.nextInt(100000));
  }

  void play() {
    final d = drive;
    if (d == null) return;
    if (t >= d.length - 1) t = 0;
    playing = true;
    _timer?.cancel();
    // Redraw at most ten times a second whatever the playback speed.
    final step = max(1, speed ~/ 10);
    _timer = Timer.periodic(Duration(milliseconds: 1000 * step ~/ speed), (_) {
      if (!onScreen) return;
      t = min(t + step, d.length - 1);
      if (t == d.length - 1) pause();
      notifyListeners();
    });
    notifyListeners();
  }

  void pause() {
    _timer?.cancel();
    playing = false;
    notifyListeners();
  }

  void setSpeed(int value) {
    speed = value;
    playing ? play() : notifyListeners();
  }

  void seek(int value) {
    t = value.clamp(0, (drive?.length ?? 1) - 1);
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

String clock(int seconds) => '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
