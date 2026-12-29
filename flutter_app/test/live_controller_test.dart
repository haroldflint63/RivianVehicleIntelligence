import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicle_intelligence/live_controller.dart';

import 'fake_socket.dart';

void main() {
  late FakeServer server;
  late LiveController c;

  void live(void Function(FakeAsync) body) => fakeAsync((async) {
    server = FakeServer();
    c = LiveController(url: Uri.parse('ws://test'), connect: server.connect)..setVisible(true);
    server.last.send(hello());
    async.flushMicrotasks();
    body(async);
    c.dispose();
  });

  test('after a drop it resumes from the last frame with the added faults', () {
    live((async) {
      c.inject('tire_leak');
      server.last
        ..send({'type': 'injected', 'truck': 0, 'fault': 'tire_leak', 'at': 241})
        ..send(frame(245))
        ..drop();
      async.flushMicrotasks();
      expect(c.status, LiveStatus.reconnecting);
      async.elapse(const Duration(seconds: 1));
      expect(server.sockets, hasLength(2));
      expect(server.last.sent.first, {
        'type': 'start',
        'v': 1,
        'resume_from': 245,
        'injections': [
          {'truck': 0, 'fault': 'tire_leak', 'at': 241},
        ],
      });
      server.last
        ..send(hello(resumed: true, t: 245))
        ..send(frame(250));
      async.flushMicrotasks();
      expect(c.status, LiveStatus.live);
      expect(c.trucks.first.samples.map((s) => s.t), [240, 245, 250]);
    });
  });

  test('a repeated frame does not add its alert twice', () {
    live((async) {
      final f = frame(245, events: [alert(1, 243, 'tire_leak')]);
      server.last
        ..send(f)
        ..send(f);
      async.flushMicrotasks();
      expect(c.trucks[1].events, hasLength(1));
      expect(c.alerts, 1);
    });
  });

  test('a handover moves to a new connection at once', () {
    live((async) {
      server.last.send({'type': 'handover'});
      async.flushMicrotasks();
      expect(server.sockets, hasLength(2));
      expect(server.sockets.first.closed, isTrue);
      expect(server.last.sent.first['resume_from'], 240);
    });
  });

  test('it stops retrying after repeated failures, then recovers on request', () {
    live((async) {
      for (var i = 0; i < 6; i++) {
        server.last.drop();
        async.elapse(const Duration(seconds: 30));
      }
      expect(c.status, LiveStatus.offline);
      final tries = server.sockets.length;
      async.elapse(const Duration(minutes: 5));
      expect(server.sockets, hasLength(tries));
      c.retry();
      server.last.send(hello(resumed: true));
      async.flushMicrotasks();
      expect(c.status, LiveStatus.live);
    });
  });

  test('a hidden page keeps no connection and does not retry', () {
    live((async) {
      c.setVisible(false);
      expect(server.last.closed, isTrue);
      async.elapse(const Duration(minutes: 5));
      expect(server.sockets, hasLength(1));
    });
  });

  test('a rejected fault can be tried again', () {
    live((async) {
      c.inject('tire_leak');
      c.inject('tire_leak');
      expect(server.last.sent.where((m) => m['type'] == 'inject'), hasLength(1));
      server.last.send({'type': 'rejected', 'truck': 0, 'reason': 'x'});
      async.flushMicrotasks();
      c.inject('tire_leak');
      expect(server.last.sent.where((m) => m['type'] == 'inject'), hasLength(2));
    });
  });
}
