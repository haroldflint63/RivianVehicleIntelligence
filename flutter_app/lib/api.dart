import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'mission.dart';

typedef Json = Map<String, dynamic>;

/// A failure with a message that is safe and useful to show.
class ApiException implements Exception {
  const ApiException(this.message);
  final String message;
  @override
  String toString() => message;
}

double _d(dynamic v) => (v as num).toDouble();
List<double> _doubles(dynamic v) => [for (final x in v as List) _d(x)];
List<T> _rows<T>(dynamic v, T Function(Json) f) => [for (final x in v as List) f(x as Json)];

class Scenario {
  Scenario(Json j)
    : id = j['id'] as String,
      name = j['name'] as String,
      summary = j['summary'] as String,
      demoSeed = j['demo_seed'] as int;
  final String id, name, summary;
  final int demoSeed;
}

class VehicleEvent {
  VehicleEvent(Json j)
    : t = j['t'] as int,
      code = j['code'] as String,
      severity = j['severity'] as String,
      title = j['title'] as String,
      detail = j['detail'] as String,
      action = j['action'] as String,
      fault = j['fault'] as String;
  final int t;
  final String code, severity, title, detail, action, fault;
}

class Drive {
  Drive(Json j)
    : scenario = j['scenario'] as String,
      name = j['name'] as String,
      summary = j['summary'] as String,
      seed = j['seed'] as int,
      fault = (j['truth'] as Json)['fault'] as String,
      onset = (j['truth'] as Json)['onset_s'] as int?,
      speed = _doubles((j['series'] as Json)['speed_mph']),
      power = _doubles((j['series'] as Json)['power_kw']),
      soc = _doubles((j['series'] as Json)['soc']),
      range = _doubles((j['series'] as Json)['range_mi']),
      motor = _doubles((j['series'] as Json)['motor_f']),
      motorExpected = _doubles((j['series'] as Json)['motor_expected_f']),
      outside = _doubles((j['series'] as Json)['outside_f']),
      voltage = _doubles((j['series'] as Json)['voltage']),
      tires = [for (final t in (j['series'] as Json)['tires'] as List) _doubles(t)],
      grade = _doubles((j['series'] as Json)['grade_pct']),
      pack = _doubles((j['series'] as Json)['pack_f']),
      insights = Insights(j['insights'] as Json),
      events = _rows(j['events'], VehicleEvent.new);

  final String scenario, name, summary, fault;
  final int seed;
  final int? onset;
  final List<double> speed, power, soc, range, motor, motorExpected, outside, voltage;
  final List<double> grade, pack;
  final Insights insights;
  final List<List<double>> tires;
  final List<VehicleEvent> events;
  int get length => speed.length;
  bool get uploaded => scenario == 'upload';

  /// Energy per mile since the start.
  int efficiency(int t) {
    var wh = 0.0, miles = 0.0;
    for (var i = 0; i <= t; i++) {
      wh += power[i] / 3.6;
      miles += speed[i] / 3600;
    }
    return miles < 0.05 ? 0 : (wh / miles).round();
  }
}

class SystemInsight {
  SystemInsight(this.id, Json j)
    : name = j['name'] as String,
      alarmT = j['alarm_t'] as int?,
      threshold = (j['threshold'] as num?)?.toDouble(),
      margin = _doubles(j['margin']),
      health = (j['health'] as List).cast<int>(),
      risk = {
        for (final e in (j['risk'] as Json).entries)
          int.parse(e.key): [for (final v in e.value as List) (v as num?)?.toDouble()],
      };
  final String id, name;
  final int? alarmT;
  final double? threshold;
  final List<double> margin;
  final List<int> health;

  /// Chance of an alarm within 30, 60 or 120 seconds. Null once the alarm has fired.
  final Map<int, List<double?>> risk;
}

/// Health and early warnings, worked out every few seconds of the drive.
class Insights {
  Insights(Json j)
    : t = (j['t'] as List).cast<int>(),
      health = (j['health'] as List).cast<int>(),
      systems = [
        for (final e in (j['systems'] as Json).entries) SystemInsight(e.key, e.value as Json),
      ],
      forecast = {
        for (final e in (j['motor_forecast_f'] as Json).entries)
          int.parse(e.key): (
            _doubles((e.value as Json)['values']),
            _d((e.value as Json)['p90_error']),
          ),
      };
  final List<int> t, health;
  final List<SystemInsight> systems;

  /// Motor temperature 30, 60 and 120 s ahead, and the error 90% of test cases stay within.
  final Map<int, (List<double>, double)> forecast;

  /// Position of the latest result at or before [time], or null in the first three minutes.
  int? at(int time) {
    final i = t.lastIndexWhere((x) => x <= time);
    return i < 0 ? null : i;
  }

  /// The system most likely to raise an alarm within a minute, if that is more likely than not.
  SystemInsight? warning(int? i) {
    if (i == null) return null;
    double risk(SystemInsight s) => s.risk[60]?[i] ?? 0;
    final top = systems.reduce((a, b) => risk(b) > risk(a) ? b : a);
    return risk(top) >= 0.5 ? top : null;
  }

  SystemInsight system(String id) => systems.firstWhere((s) => s.id == id);
}

class Contribution {
  Contribution(Json j)
    : label = j['label'] as String,
      unit = j['unit'] as String,
      value = _d(j['value']),
      effect = _d(j['effect']);
  final String label, unit;
  final double value, effect;
}

class Explanation {
  Explanation(Json j)
    : name = j['name'] as String,
      confirmed = j['confirmed'] as bool,
      evidence = j['evidence'] as String?,
      alternatives = (j['alternatives'] as List).cast<String>(),
      nextStep = j['next_step'] as String,
      note = j['note'] as String?,
      t = j['t'] as int,
      risk = (j['risk'] as num?)?.toDouble(),
      typical = (j['typical_risk'] as num?)?.toDouble(),
      observed = ((j['observed_when_similar'] as Json?)?['observed'] as num?)?.toDouble(),
      observedCount = (j['observed_when_similar'] as Json?)?['n'] as int?,
      contributions = _rows(j['contributions'], Contribution.new);
  final String name, nextStep;
  final String? evidence, note;
  final bool confirmed;
  final List<String> alternatives;
  final int t;
  final double? risk, typical, observed;
  final int? observedCount;
  final List<Contribution> contributions;
}

class Complaint {
  Complaint(Json j)
    : id = j['id'] as int,
      filed = j['filed'] as String,
      groups = (j['groups'] as List).cast<String>(),
      summary = j['summary'] as String,
      crash = j['crash'] as bool,
      fire = j['fire'] as bool;
  final int id;
  final String filed, summary;
  final List<String> groups;
  final bool crash, fire;
}

class Complaints {
  Complaints(Json j)
    : total = j['total'] as int,
      crashes = j['crashes'] as int,
      fires = j['fires'] as int,
      byGroup = {
        for (final g in (j['by_group'] as List).cast<Json>())
          g['name'] as String: g['count'] as int,
      },
      byMonth = {
        for (final g in (j['by_month'] as List).cast<Json>())
          g['month'] as String: g['count'] as int,
      },
      rows = _rows(j['complaints'], Complaint.new);
  final int total, crashes, fires;
  final Map<String, int> byGroup, byMonth;
  final List<Complaint> rows;
}

class Place {
  const Place(this.lat, this.lon, this.label);
  Place.fromJson(Json j) : this(_d(j['lat']), _d(j['lon']), j['label'] as String);
  final double lat, lon;
  final String label;
  @override
  String toString() => label;
}

class ChargeStop {
  ChargeStop(Json j)
    : name = j['name'] as String,
      network = j['network'] as String,
      city = j['city'] as String,
      lat = _d(j['lat']),
      lon = _d(j['lon']),
      kw = _d(j['kw']),
      ports = j['ports'] as int,
      mile = _d(j['mile']),
      arrive = _d(j['arrive_soc']),
      depart = _d(j['depart_soc']),
      minutes = j['minutes'] as int;
  final String name, network, city;
  final double lat, lon, kw, mile, arrive, depart;
  final int ports, minutes;
}

class ProfilePoint {
  ProfilePoint(Json j)
    : mile = _d(j['mile']),
      lat = _d(j['lat']),
      lon = _d(j['lon']),
      soc = _d(j['soc']),
      low = _d(j['low']),
      high = _d(j['high']);
  final double mile, lat, lon, soc, low, high;
}

class TripOption {
  TripOption(Json j)
    : id = j['id'] as String,
      name = j['name'] as String,
      note = j['note'] as String,
      feasible = j['feasible'] as bool,
      miles = _d(j['miles']),
      driveMinutes = j['drive_minutes'] as int,
      chargeMinutes = j['charge_minutes'] as int,
      kwh = _d(j['kwh']),
      whPerMile = j['wh_per_mi'] as int,
      arrive = _d(j['arrive_soc']),
      arriveLow = _d(j['arrive_soc_low']),
      arriveHigh = _d(j['arrive_soc_high']),
      reserve = _d(j['reserve_soc']),
      confidence = _d(j['confidence']),
      coldestF = j['coldest_f'] as int,
      warmestF = j['warmest_f'] as int,
      climbFt = j['climb_ft'] as int,
      why = j['why'] as String? ?? '',
      signal = TripSignal(j['connectivity'] as Json? ?? const {}),
      cost = _d(j['charge_cost_usd']),
      drivers = {for (final e in (j['energy_drivers_kwh'] as Json).entries) e.key: _d(e.value)},
      stops = _rows(j['stops'], ChargeStop.new),
      profile = _rows(j['profile'], ProfilePoint.new);
  final String id, name, note;

  /// How this option was chosen.
  final String why;
  final TripSignal signal;
  final bool feasible;
  final double cost, miles, kwh, arrive, arriveLow, arriveHigh, reserve, confidence;
  final int driveMinutes, chargeMinutes, whPerMile, coldestF, warmestF, climbFt;
  final Map<String, double> drivers;
  final List<ChargeStop> stops;
  final List<ProfilePoint> profile;
  int get totalMinutes => driveMinutes + chargeMinutes;
}

/// Where one route can be expected to lose its connection. Cellular is an estimate.
class TripSignal {
  TripSignal(Json j)
    : cellularScore = ((j['cellular_score'] ?? 0) as num).toDouble(),
      satelliteShare = ((j['satellite_share'] ?? 0) as num).toDouble(),
      score = ((j['score'] ?? 0) as num).toDouble(),
      weakMinutes = j['weak_cellular_minutes'] as int? ?? 0,
      noSatelliteMinutes = j['no_satellite_minutes'] as int? ?? 0,
      offlineMinutes = j['offline_minutes'] as int? ?? 0,
      known = j.isNotEmpty,
      zones = _rows(j['zones'] ?? const <dynamic>[], SignalZone.new);
  final double score, cellularScore, satelliteShare;
  final int weakMinutes, noSatelliteMinutes, offlineMinutes;
  final bool known;
  final List<SignalZone> zones;
}

class SignalZone {
  SignalZone(Json j)
    : lat = _d(j['lat']),
      lon = _d(j['lon']),
      cellular = _d(j['cellular']),
      satellites = j['satellites'] as int;
  final double lat, lon, cellular;
  final int satellites;
}

class Trip {
  Trip(Json j)
    : origin = j['origin'] as String,
      destination = j['destination'] as String,
      chargersUpdated = j['charger_data_updated'] as String,
      pricePerKwh = _d(j['price_per_kwh']),
      conditions = j['conditions'] as Json? ?? const {},
      options = _rows(j['options'], TripOption.new);
  final String origin, destination, chargersUpdated;
  final double pricePerKwh;

  /// Weather alerts and road closures along the way, with where each came from.
  final Json conditions;

  /// The most serious weather warning on the way, if there is one.
  String? get severe =>
      ((conditions['alerts'] as List?) ?? const [])
          .cast<Json>()
          .where((a) => a['severity'] == 'Extreme' || a['severity'] == 'Severe')
          .map((a) => a['event'] as String)
          .firstOrNull;

  /// The fastest plan first.
  final List<TripOption> options;
}

class Recall {
  Recall(Json j)
    : campaign = j['campaign'] as String,
      date = j['date'] as String,
      component = j['component'] as String,
      summary = j['summary'] as String,
      consequence = j['consequence'] as String,
      remedy = j['remedy'] as String,
      overTheAir = j['over_the_air'] as bool,
      doNotDrive = j['do_not_drive'] as bool;
  final String campaign, date, component, summary, consequence, remedy;
  final bool overTheAir, doNotDrive;
}

class ScenarioScore {
  ScenarioScore(Json j)
    : name = j['name'] as String,
      faulty = j['faulty'] as bool,
      drives = j['drives'] as int,
      identified = j['identified'] as int,
      falseAlarmDrives = j['drives_with_false_alarm'] as int,
      delay = (j['median_delay_s'] as num?)?.toDouble();
  final String name;
  final bool faulty;
  final int drives, identified, falseAlarmDrives;
  final double? delay;
}

class SystemScore {
  SystemScore(Json j)
    : faults = j['faults'] as int,
      identified = j['identified'] as int,
      falseAlarmsPerHour = _d(j['false_alarms_per_hour']),
      scenarios = [for (final s in (j['scenarios'] as Json).values) ScenarioScore(s as Json)];
  final int faults, identified;
  final double falseAlarmsPerHour;
  final List<ScenarioScore> scenarios;
}

class OperatingPoint {
  OperatingPoint(Json j)
    : slack = _d(j['slack_c']),
      faults = j['faults'] as int,
      identified = j['identified'] as int,
      falseAlarmsPerHour = _d(j['false_alarms_per_hour']);
  final double slack, falseAlarmsPerHour;
  final int faults, identified;
}

class Benchmark {
  Benchmark(Json j)
    : baseline = SystemScore((j['systems'] as Json)['baseline'] as Json),
      physics = SystemScore((j['systems'] as Json)['physics'] as Json),
      points = _rows(j['cooling_operating_points'], OperatingPoint.new);
  final SystemScore baseline, physics;
  final List<OperatingPoint> points;
}

class CopilotReply {
  CopilotReply(Json j)
    : text = j['text'] as String,
      verified = j['verified'] as bool,
      model = j['model'] as String?,
      tools = (j['tools'] as List).cast<String>(),
      chart = j['chart'] as Json?;
  final String text;
  final bool verified;
  final String? model;
  final Json? chart;
  final List<String> tools;
}

class Api {
  Api({http.Client? client, String base = const String.fromEnvironment('API_BASE')})
    : _client = client ?? http.Client(),
      _base = base;
  final http.Client _client;
  final String _base;

  Future<dynamic> _send(
    String path, {
    Json? body,
    List<int>? raw,
    Map<String, String>? query,
  }) async {
    final uri =
        Uri.base
            .resolve('$_base/api/$path')
            .replace(queryParameters: query, fragment: '')
            .removeFragment();
    http.Response r;
    try {
      r = await (raw != null
              ? _client.post(uri, headers: {'Content-Type': 'text/csv'}, body: raw)
              : body == null
              ? _client.get(uri)
              : _client.post(
                uri,
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode(body),
              ))
          .timeout(const Duration(seconds: 50));
    } on TimeoutException {
      throw const ApiException('The server took too long to answer. Try again.');
    } on http.ClientException {
      throw const ApiException('Could not reach the server. Check your connection and try again.');
    }
    dynamic data;
    try {
      data = jsonDecode(utf8.decode(r.bodyBytes));
    } on FormatException {
      throw const ApiException('The server sent an unexpected answer. Try again.');
    }
    if (r.statusCode == 200) return data;
    final detail = data is Map ? data['detail'] : null;
    throw ApiException(detail is String ? detail : 'That did not work. Check the inputs.');
  }

  Future<List<Scenario>> scenarios() async => _rows(await _send('scenarios'), Scenario.new);
  Future<Drive> drive(String scenario, int seed) async =>
      Drive(await _send('drives/$scenario/$seed') as Json);
  Future<Explanation> explain(Drive d, String system, int t, int horizon) async => Explanation(
    await _send(
          'drives/${d.scenario}/${d.seed}/explain',
          query: {'system': system, 't': '$t', 'horizon': '$horizon'},
        )
        as Json,
  );
  Future<Json> chart(Json spec, Drive d, int t) async =>
      await _send('chart', body: {'spec': spec, 'scenario': d.scenario, 'seed': d.seed, 't': t})
          as Json;
  Future<Drive> upload(List<int> csv) async => Drive(await _send('telemetry', raw: csv) as Json);
  Future<Json> models() async => await _send('models') as Json;
  Future<Json> health() async => await _send('health') as Json;
  Future<Complaints> complaints(String model, int year, String q) async => Complaints(
    await _send('complaints', query: {'model': model, 'year': '$year', if (q.isNotEmpty) 'q': q})
        as Json,
  );
  String csvUrl(Drive d) => '$_base/api/drives/${d.scenario}/${d.seed}/telemetry.csv';
  String reportUrl(Drive d, int t) => '$_base/api/drives/${d.scenario}/${d.seed}/report.pdf?t=$t';

  Future<Benchmark> benchmark() async => Benchmark(await _send('benchmark') as Json);
  Future<List<Place>> places(String q) async =>
      _rows(await _send('places', query: {'q': q}), Place.fromJson);
  Future<List<Recall>> recalls(String model, int year) async =>
      _rows(await _send('recalls', query: {'model': model, 'year': '$year'}), Recall.new);
  Future<Trip> trip(Place a, Place b, double startSoc, [int departIn = 0]) async => Trip(
    await _send(
          'trip',
          query: {
            'from_lat': '${a.lat}',
            'from_lon': '${a.lon}',
            'from_label': a.label,
            'to_lat': '${b.lat}',
            'to_lon': '${b.lon}',
            'to_label': b.label,
            'start_soc': startSoc.toStringAsFixed(2),
            if (departIn > 0) 'depart_in_hours': '$departIn',
          },
        )
        as Json,
  );

  Future<Json> elements({bool saved = false}) async =>
      await _send('satellites/elements', query: saved ? {'saved': 'true'} : null) as Json;
  Future<Json> outlook(double lat, double lon, int minElevation) async =>
      await _send(
            'satellites/outlook',
            query: {'lat': '$lat', 'lon': '$lon', 'min_elevation': '$minElevation'},
          )
          as Json;
  Future<Json> missions() async => await _send('missions') as Json;
  Future<Mission> mission(String id, int seed) async =>
      Mission(await _send('missions/$id/$seed') as Json);
  Future<Mission> runMission(Json body) async =>
      Mission(await _send('missions/run', body: body) as Json);
  Future<Json> fleetNetwork(String event) async =>
      await _send('fleet/network', query: {'event': event}) as Json;
  Future<Json> connectivity() async => await _send('connectivity/report') as Json;
  Future<CopilotReply> ask(List<Json> messages, Json vehicle) async =>
      CopilotReply(await _send('copilot', body: {'messages': messages, ...vehicle}) as Json);
}
