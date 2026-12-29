import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vehicle_intelligence/api.dart';
import 'package:vehicle_intelligence/mission.dart';

Json _file(String name) => jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Json;

void main() {
  late List<Json> sent;
  Api api({bool Function()? down}) => Api(
    base: 'http://test',
    client: MockClient((r) async {
      if (down?.call() ?? false) return http.Response('{"detail":"Down."}', 503);
      if (r.method == 'POST') sent.add(jsonDecode(r.body) as Json);
      final file = r.url.path.endsWith('/missions') ? 'missions' : 'mission';
      return http.Response.bytes(utf8.encode(jsonEncode(_file(file))), 200);
    }),
  );
  setUp(() => sent = []);

  test('the demo tells all twelve steps, in order, from what the run did', () {
    final m = Mission(_file('mission'));
    final steps = demoSteps(m);
    expect(steps, hasLength(12));
    for (var i = 1; i < steps.length; i++) {
      expect(steps[i].t, greaterThanOrEqualTo(steps[i - 1].t));
    }
    // The alert really was raised while the truck had no connection, and really was delivered.
    final stored = steps.firstWhere((s) => s.title == 'Critical telemetry stored');
    expect(m.connected[stored.t], 0);
    expect(m.result.criticalDelivered, m.result.criticalCreated);
  });

  test('a step that did not happen is left out', () {
    final json = _file('mission');
    json['events'] = [
      for (final e in json['events'] as List)
        if ((e as Json)['kind'] != 'outage' && e['kind'] != 'sync') e,
    ];
    final titles = [for (final s in demoSteps(Mission(json))) s.title];
    expect(titles, isNot(contains('Temporary outage')));
    expect(titles, isNot(contains('Reconnected and synchronized')));
    expect(titles.last, 'Final report');
  });

  test(
    'breaking something keeps the rest of the run and carries on from the same moment',
    () async {
      final c = MissionController(api(), 'demo');
      addTearDown(c.dispose);
      await c.openPreset();
      expect(c.request['mission'], {'base': 'demo', 'seed': 74, 'preset': true});
      c.seek(200);
      await c.change({
        'network_faults': [
          {'kind': 'packet_loss', 'at': 202, 'duration': 60},
        ],
      });
      expect(sent.single['base'], 'demo');
      expect(sent.single['seed'], 74);
      expect((sent.single['vehicle_fault'] as Json)['fault'], 'motor_cooling');
      expect(c.t, 200);
      expect(c.playing, isTrue);
      expect((c.request['mission'] as Json)['preset'], isNull);
    },
  );

  test('skip visits each step, and the end offers a replay', () async {
    final c = MissionController(api(), 'demo');
    addTearDown(c.dispose);
    await c.openPreset();
    final seen = <int>{c.step};
    for (var i = 0; i < 20 && !c.finished; i++) {
      c.skip();
      seen.add(c.step);
    }
    expect(seen, hasLength(12));
    expect(c.finished, isTrue);
    c.play();
    expect(c.t, 0);
  });

  test('a server problem is reported and can be retried', () async {
    var down = true;
    final c = MissionController(api(down: () => down), 'demo');
    addTearDown(c.dispose);
    await c.openPreset();
    expect(c.error, 'Down.');
    expect(c.loading, isFalse);
    down = false;
    await c.openPreset();
    expect(c.error, isNull);
    expect(c.mission, isNotNull);
  });
}
