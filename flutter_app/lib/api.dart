import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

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
      events = _rows(j['events'], VehicleEvent.new);

  final String scenario, name, summary, fault;
  final int seed;
  final int? onset;
  final List<double> speed, power, soc, range, motor, motorExpected, outside, voltage;
  final List<List<double>> tires;
  final List<VehicleEvent> events;
  int get length => speed.length;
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

class Trip {
  Trip(Json j)
    : origin = j['origin'] as String,
      destination = j['destination'] as String,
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
      chargersUpdated = j['charger_data_updated'] as String,
      drivers = {for (final e in (j['energy_drivers_kwh'] as Json).entries) e.key: _d(e.value)},
      stops = _rows(j['stops'], ChargeStop.new),
      profile = _rows(j['profile'], ProfilePoint.new);
  final String origin, destination, chargersUpdated;
  final bool feasible;
  final double miles, kwh, arrive, arriveLow, arriveHigh, reserve, confidence;
  final int driveMinutes, chargeMinutes, whPerMile, coldestF, warmestF, climbFt;
  final Map<String, double> drivers;
  final List<ChargeStop> stops;
  final List<ProfilePoint> profile;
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
      tools = (j['tools'] as List).cast<String>();
  final String text;
  final bool verified;
  final String? model;
  final List<String> tools;
}

class Api {
  Api({http.Client? client, String base = const String.fromEnvironment('API_BASE')})
    : _client = client ?? http.Client(),
      _base = base;
  final http.Client _client;
  final String _base;

  Future<dynamic> _send(String path, {Json? body, Map<String, String>? query}) async {
    final uri =
        Uri.base
            .resolve('$_base/api/$path')
            .replace(queryParameters: query, fragment: '')
            .removeFragment();
    http.Response r;
    try {
      r = await (body == null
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
  Future<Benchmark> benchmark() async => Benchmark(await _send('benchmark') as Json);
  Future<List<Place>> places(String q) async =>
      _rows(await _send('places', query: {'q': q}), Place.fromJson);
  Future<List<Recall>> recalls(String model, int year) async =>
      _rows(await _send('recalls', query: {'model': model, 'year': '$year'}), Recall.new);
  Future<Trip> trip(Place a, Place b, double startSoc) async => Trip(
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
          },
        )
        as Json,
  );
  Future<CopilotReply> ask(List<Json> messages, String scenario, int seed, int t) async =>
      CopilotReply(
        await _send(
              'copilot',
              body: {'messages': messages, 'scenario': scenario, 'seed': seed, 't': t},
            )
            as Json,
      );
}
