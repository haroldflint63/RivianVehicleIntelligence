import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vehicle_intelligence/api.dart';
import 'package:vehicle_intelligence/drive_controller.dart';
import 'package:vehicle_intelligence/live_controller.dart';
import 'package:vehicle_intelligence/main.dart';
import 'package:vehicle_intelligence/shell.dart';

import 'fake_socket.dart';

/// Real answers from the API, written by backend/scripts/app_fixtures.py.
Object _fixture(String name) =>
    jsonDecode(File('test/fixtures/$name.json').readAsStringSync()) as Object;

final _drive = _fixture('drive');

const _elements = {
  'csv': '',
  'freshness': {'source': 'snapshot', 'median_age_hours': 30.0},
};
const _outlook = {
  'start': '2026-12-28T18:00:00Z',
  'hours': 3.0,
  'min_elevation': 25.0,
  'tracked': 451,
  'at_operating_altitude': 387,
  'covered_share': 0.95,
  'next_gap': {'start': '2026-12-28T18:30:00Z', 'end': '2026-12-28T18:39:00Z', 'seconds': 540},
  'gaps': [
    {'start': '2026-12-28T18:30:00Z', 'end': '2026-12-28T18:39:00Z', 'seconds': 540},
  ],
  'passes': [
    {
      'name': 'KUIPER-00043',
      'norad_id': 60001,
      'rise': '2026-12-28T18:05:00Z',
      'peak': '2026-12-28T18:08:00Z',
      'set': '2026-12-28T18:11:00Z',
      'peak_elevation': 71.0,
      'starts_before': false,
    },
  ],
};

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

/// Fake server. [routes] overrides the defaults by the last part of the path.
Api _api({Map<String, http.Response Function(http.Request)> routes = const {}}) => Api(
  base: 'http://test',
  client: MockClient((r) async {
    for (final e in routes.entries) {
      if (r.url.path.contains(e.key)) return e.value(r);
    }
    if (r.url.path.endsWith('/scenarios')) {
      return _json([
        {'id': 'cooling_failure', 'name': 'Motor cooling failure', 'summary': '', 'demo_seed': 51},
      ]);
    }
    if (r.url.path.endsWith('/explain')) return _json(_fixture('explain'));
    if (r.url.path.contains('/drives/')) return _json(_drive);
    if (r.url.path.endsWith('/chart')) return _json(_fixture('chart'));
    if (r.url.path.endsWith('/models')) return _json(_fixture('models'));
    if (r.url.path.endsWith('/benchmark')) return _json(_fixture('benchmark'));
    if (r.url.path.endsWith('/missions')) return _json(_fixture('missions'));
    if (r.url.path.contains('/missions/')) return _json(_fixture('mission'));
    if (r.url.path.endsWith('/fleet/network')) return _json(_fixture('fleet_network'));
    if (r.url.path.endsWith('/connectivity/report')) return _json(_fixture('connectivity'));
    if (r.url.path.endsWith('/elements')) return _json(_elements);
    if (r.url.path.endsWith('/outlook')) return _json(_outlook);
    if (r.url.path.endsWith('/health')) return _json({'ok': true});
    if (r.url.path.endsWith('/telemetry')) {
      return _json({...(_drive as Json), 'scenario': 'upload', 'name': 'Uploaded drive'});
    }
    return _json({'detail': 'Not in this test.'}, 500);
  }),
);

Future<void> _open(
  WidgetTester tester,
  Api api, {
  Size size = const Size(1400, 1000),
  String page = '/drive',
  FakeServer? server,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.defaultRouteNameTestValue = page;
  addTearDown(tester.platformDispatcher.clearDefaultRouteNameTestValue);
  final live = LiveController(
    url: Uri.parse('ws://test'),
    connect: (server ?? FakeServer()).connect,
  );
  await tester.pumpWidget(VehicleApp(api: api, live: live));
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

/// Removes the app so its playback timer stops.
Future<void> _close(WidgetTester tester) => tester.pumpWidget(const SizedBox());

void main() {
  setUpAll(() async {
    // The default test font is much wider than the real one and causes false overflows.
    final font = FontLoader('Barlow');
    for (final weight in ['Regular', 'Medium', 'SemiBold']) {
      final bytes = File('assets/fonts/Barlow-$weight.ttf').readAsBytesSync();
      font.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await font.load();
  });

  testWidgets('alert appears when playback reaches it, not before', (tester) async {
    await _open(tester, _api());
    expect(find.text('No faults detected'), findsOneWidget);
    expect(find.text('Motor cooling is failing'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 110; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Motor cooling is failing'), findsWidgets);
    expect(find.textContaining('coolant'), findsWidgets);
    await _close(tester);
  });

  testWidgets('server trouble shows the reason and can be retried', (tester) async {
    var down = true;
    final api = _api(
      routes: {
        '/scenarios':
            (_) =>
                down
                    ? _json({'detail': 'Down for a moment.'}, 502)
                    : _json([
                      {'id': 'cooling_failure', 'name': 'X', 'summary': '', 'demo_seed': 1},
                    ]),
      },
    );
    await _open(tester, api);
    expect(find.text('Down for a moment.'), findsOneWidget);
    down = false;
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('No faults detected'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('copilot sends the drive position and labels an unverified answer', (tester) async {
    late Json sent;
    final api = _api(
      routes: {
        '/copilot': (r) {
          sent = jsonDecode(r.body) as Json;
          return _json({
            'text': 'You have 987 miles.',
            'verified': false,
            'model': 'm',
            'tools': ['get_vehicle_status'],
          });
        },
      },
    );
    await _open(tester, api);
    await tester.tap(find.text('Is anything wrong with the truck?'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(sent['scenario'], 'cooling_failure');
    expect(sent['seed'], 51);
    expect(sent['t'], greaterThanOrEqualTo(338));
    expect(find.text('You have 987 miles.'), findsOneWidget);
    expect(find.textContaining('could not be matched'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('phone layout fits and opens the copilot sheet', (tester) async {
    await _open(tester, _api(), size: const Size(360, 740));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Ask copilot'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Copilot'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('recalls page reports an empty year plainly', (tester) async {
    // The address used before this page was renamed.
    await _open(tester, _api(routes: {'/recalls': (_) => _json(<Object>[])}), page: '/recalls');
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('no recalls for the 2022 R1T'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('breaking a truck shows the alert and how long it took', (tester) async {
    final server = FakeServer();
    late Json sent;
    final api = _api(
      routes: {
        '/copilot': (r) {
          sent = jsonDecode(r.body) as Json;
          return _json({'text': 'Leak.', 'verified': true, 'model': 'm', 'tools': <String>[]});
        },
      },
    );
    await _open(tester, api, page: '/live', server: server);
    server.last
      ..send(hello())
      ..send(frame(245));
    await tester.pump();
    await tester.pump();
    expect(find.text('All 2 healthy'), findsOneWidget);

    await tester.tap(find.text('Tire'));
    await tester.pump();
    expect(server.last.sent.last, {'type': 'inject', 'truck': 0, 'fault': 'tire_leak'});
    server.last
      ..send({'type': 'injected', 'truck': 0, 'fault': 'tire_leak', 'at': 246})
      ..send(frame(250));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Not caught yet'), findsOneWidget);
    expect(find.text('Tire'), findsNothing);

    server.last.send(frame(280, events: [alert(0, 276, 'tire_leak')]));
    await tester.pump();
    await tester.pump();
    expect(find.text('1 of 2 need attention'), findsOneWidget);
    expect(find.textContaining('Caught after 0:30'), findsOneWidget);

    await tester.tap(find.text('Is anything wrong with the truck?'));
    await tester.pump();
    await tester.pump();
    expect(sent['truck'], 0);
    expect(find.textContaining('Out of date'), findsNothing);
    server.last.send(frame(300, events: [alert(1, 298, 'tire_leak')]));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Out of date'), findsNothing, reason: 'that was another truck');
    server.last.send(frame(305, events: [alert(0, 304, 'motor_cooling')]));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Out of date. New alert at 5:04'), findsOneWidget);
    expect(sent['injections'], [
      {'truck': 0, 'fault': 'tire_leak', 'at': 246},
    ]);
    await _close(tester);
  });

  testWidgets('live page fits a small phone', (tester) async {
    final server = FakeServer();
    await _open(tester, _api(), page: '/live', server: server, size: const Size(360, 740));
    server.last
      ..send(hello())
      ..send(frame(245, events: [alert(0, 243, 'motor_cooling')]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(find.text('Test alert'), findsWidgets);
    await _close(tester);
  });

  testWidgets('leaving the live page closes the stream', (tester) async {
    final server = FakeServer();
    await _open(tester, _api(), page: '/live', server: server);
    server.last.send(hello());
    await tester.pump();
    await tester.tap(find.text('Model performance'));
    await tester.pump();
    expect(server.last.closed, isTrue);
    await tester.tap(find.text('Live fleet').first);
    await tester.pump();
    expect(server.sockets, hasLength(2));
    await _close(tester);
  });

  for (final (page, title) in const [
    ('/', 'Overview'),
    ('/drive', 'Live drive'),
    ('/diagnostics', 'Vehicle diagnostics'),
    ('/maintenance', 'Predictive maintenance'),
    ('/trip', 'Trip planner'),
    ('/analytics', 'Historical analytics'),
    ('/models', 'Model performance'),
    ('/settings', 'Settings'),
  ]) {
    testWidgets('$title fits a phone, a tablet and a wide screen', (tester) async {
      for (final size in const [Size(360, 740), Size(820, 1100), Size(1400, 1000)]) {
        await _open(tester, _api(), page: page, size: size);
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull, reason: '$size');
        expect(find.text(title), findsWidgets);
        await _close(tester);
      }
    });
  }

  testWidgets('overview warns before the alarm without calling it a fault', (tester) async {
    await _open(tester, _api(), page: '/');
    expect(find.text('No faults detected'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 55; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Early warning: motor cooling'), findsOneWidget);
    expect(find.textContaining('No fault is confirmed yet'), findsOneWidget);
    expect(find.text('Motor cooling is failing'), findsNothing);
    await _close(tester);
  });

  testWidgets('maintenance shows the reasons behind a forecast', (tester) async {
    late Map<String, String> asked;
    final api = _api(
      routes: {
        '/explain': (r) {
          asked = r.url.queryParameters;
          return _json(_fixture('explain'));
        },
      },
    );
    await _open(tester, api, page: '/maintenance');
    expect(find.text('What drives this forecast'), findsOneWidget);
    expect(find.text('What else could it be?'), findsOneWidget);
    await tester.tap(find.text('2 min'));
    await tester.pump();
    await tester.pump();
    expect(asked['horizon'], '120');
    await tester.tap(find.text('Tires'));
    await tester.pump();
    await tester.pump();
    expect(asked['system'], 'tire');
    await _close(tester);
  });

  testWidgets('every chart type is requested with allowed readings only', (tester) async {
    final sent = <Json>[];
    final api = _api(
      routes: {
        '/chart': (r) {
          sent.add((jsonDecode(r.body) as Json)['spec'] as Json);
          return _json(_fixture('chart'));
        },
      },
    );
    await _open(tester, api, page: '/analytics');
    for (final kind in ['Two readings', 'Spread', 'Correlation', 'Compare drives']) {
      await tester.tap(find.text(kind));
      await tester.pump();
      await tester.pump();
    }
    expect(sent.map((x) => x['kind']), [
      'line',
      'scatter',
      'histogram',
      'correlation',
      'compare_drives',
    ]);
    expect(sent[1]['signals'], ['speed', 'power']);
    await _close(tester);
  });

  testWidgets('a copilot chart is drawn under the answer', (tester) async {
    final api = _api(
      routes: {
        '/copilot':
            (_) => _json({
              'text': 'Here it is.',
              'verified': true,
              'model': 'm',
              'tools': ['make_chart'],
              'chart': _fixture('chart'),
            }),
      },
    );
    await _open(tester, api, page: '/settings');
    await tester.tap(find.text('Is anything wrong with the truck?'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('Here it is.'), findsOneWidget);
    expect(find.text('Save image'), findsOneWidget);
    expect(find.textContaining('Numbers match: drive history'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('complaints are called unverified and compared with the other model', (tester) async {
    final api = _api(
      routes: {
        '/recalls': (_) => _json(<Object>[]),
        '/complaints':
            (r) => _json({
              'total': r.url.queryParameters['model'] == 'R1T' ? 2 : 1,
              'crashes': 0,
              'fires': 0,
              'by_group': [
                {'name': 'Electrical', 'count': 2},
              ],
              'by_month': [
                {'month': '2023-11', 'count': 1},
                {'month': '2024-02', 'count': 1},
              ],
              'complaints': [
                for (final id in [1, 2])
                  {
                    'id': id,
                    'filed': '2024-02-01',
                    'groups': ['Electrical'],
                    'summary': 'Test report $id',
                    'crash': false,
                    'fire': false,
                  },
              ],
            }),
      },
    );
    await _open(tester, api, page: '/reliability');
    await tester.tap(find.text('Owner complaints'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('2 complaints for the 2022 R1T'), findsOneWidget);
    expect(find.textContaining('has 1.'), findsOneWidget);
    expect(find.textContaining('not proof of a defect'), findsOneWidget);
    expect(find.textContaining('not verified them'), findsOneWidget);
    // Quiet months are drawn too.
    expect(find.byTooltip('December 2023: 0'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('the menu collapses to icons and keeps its labels as tooltips', (tester) async {
    await _open(tester, _api(), page: '/settings');
    await tester.tap(find.byTooltip('Collapse menu'));
    await tester.pumpAndSettle();
    expect(find.text('Trip planner'), findsNothing);
    await tester.tap(find.byTooltip('Trip planner'));
    await tester.pump();
    expect(find.text('Trip planner'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Expand menu'));
    await tester.pump(const Duration(seconds: 1));
    await _close(tester);
  });

  test('spoken page names open pages, and questions stay questions', () {
    expect(pageCommand('Open the trip planner'), 'trip');
    expect(pageCommand('go to diagnostics.'), 'diagnostics');
    expect(pageCommand('Show me the analytics page'), 'analytics');
    expect(pageCommand('Show battery voltage over the last five minutes'), isNull);
    expect(pageCommand('Is anything wrong with the truck?'), isNull);
  });

  test('an uploaded drive is not remembered or sent to the copilot', () async {
    final c = DriveController(_api());
    await c.start();
    final before = c.recent.length;
    await c.upload([1]);
    expect(c.drive!.uploaded, isTrue);
    expect(c.recent, hasLength(before));
    c.dispose();
  });

  test('scrubbing hides alerts that have not happened yet', () async {
    final c = DriveController(_api());
    await c.start();
    c.pause();
    c.seek(500);
    expect(c.alert?.code, 'THERM-01');
    c.seek(100);
    expect(c.alert, isNull);
    c.dispose();
  });

  for (final size in const [Size(1400, 1000), Size(390, 844)]) {
    for (final (page, text) in const [
      ('/satellites', 'Next passes'),
      ('/demo', 'A truck sets off'),
      ('/lab', 'Result of the whole run'),
      ('/network', 'Every truck, minute by minute'),
      ('/connectivity', 'Predicting a lost connection'),
    ]) {
      testWidgets('$page fits a ${size.width.round()} px wide window', (tester) async {
        await _open(tester, _api(), size: size, page: page);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.textContaining(text, skipOffstage: false), findsWidgets);
        expect(tester.takeException(), isNull);
        await _close(tester);
        await tester.pump(const Duration(seconds: 1));
      });
    }
  }

  testWidgets('the overview starts the engineering demo', (tester) async {
    await _open(tester, _api(), page: '/overview');
    await tester.tap(find.text('Run Engineering Demo'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Amazon Leo satellites identified'), findsWidgets);
    expect(find.byTooltip('Pause'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('a pass shows its times and the gap is called predicted', (tester) async {
    await _open(tester, _api(), page: '/satellites', size: const Size(1400, 2400));
    expect(find.text('KUIPER-00043'), findsOneWidget);
    expect(find.textContaining('1 predicted gap'), findsOneWidget);
    expect(find.textContaining('In view is not the same as in service'), findsOneWidget);
    await _close(tester);
  });
}
