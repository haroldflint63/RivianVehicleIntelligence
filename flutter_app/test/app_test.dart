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

import 'fake_socket.dart';

const _n = 720;
List<double> _flat(double v) => List.filled(_n, v);

final _drive = {
  'scenario': 'cooling_failure',
  'name': 'Motor cooling failure',
  'summary': '',
  'seed': 51,
  'truth': {'fault': 'motor_cooling', 'onset_s': 246},
  'series': {
    'speed_mph': _flat(60),
    'power_kw': _flat(25),
    'soc': _flat(0.7),
    'range_mi': _flat(210),
    'motor_f': _flat(180),
    'motor_expected_f': _flat(150),
    'pack_f': _flat(75),
    'outside_f': _flat(68),
    'voltage': _flat(380),
    'grade_pct': _flat(0),
    'tires': [_flat(48), _flat(48), _flat(47), _flat(48)],
  },
  'events': [
    {
      't': 438,
      'code': 'THERM-01',
      'severity': 'critical',
      'title': 'Motor cooling is failing',
      'detail': 'Hotter than expected.',
      'action': 'Ease off.',
      'fault': 'motor_cooling',
      'evidence': <String, Object>{},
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
    if (r.url.path.contains('/drives/')) return _json(_drive);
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
    expect(find.text('Ease off.'), findsOneWidget);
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
    await _open(tester, _api(routes: {'/recalls': (_) => _json(<Object>[])}));
    await tester.tap(find.text('Recalls'));
    await tester.pump();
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
    await _open(tester, api, page: '/', server: server);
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
    await _open(tester, _api(), page: '/', server: server, size: const Size(360, 740));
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
    await _open(tester, _api(), page: '/', server: server);
    server.last.send(hello());
    await tester.pump();
    await tester.tap(find.text('Accuracy'));
    await tester.pump();
    expect(server.last.closed, isTrue);
    await tester.tap(find.text('Live').first);
    await tester.pump();
    expect(server.sockets, hasLength(2));
    await _close(tester);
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
}
