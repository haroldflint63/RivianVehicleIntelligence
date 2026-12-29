import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';

import '../api.dart';
import '../drive_controller.dart' show clock;
import '../mission.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/line_chart.dart';
import '../widgets/mission_view.dart';

class _Truck {
  _Truck(Json j)
    : name = j['name'] as String,
      place = j['place'] as String,
      active = (j['active'] as List).cast<int>(),
      connected = (j['connected'] as List).cast<int>(),
      waiting = (j['waiting'] as List).cast<int>(),
      result = DeliveryResult(j['result'] as Json),
      shadow = j['shadow'] as Json;
  final String name, place;
  final List<int> active, connected, waiting;
  final DeliveryResult result;
  final Json shadow;
}

/// The same ten minutes for twelve trucks at once: who is connected, over what, and what is
/// still waiting to be sent.
class NetworkPage extends StatefulWidget {
  const NetworkPage(this.api, {super.key});
  final Api api;

  @override
  State<NetworkPage> createState() => _NetworkPageState();
}

class _NetworkPageState extends State<NetworkPage> with SingleTickerProviderStateMixin {
  String _event = 'broker';
  late Future<Json> _data = widget.api.fleetNetwork(_event);
  int _selected = 0;

  /// Position in the ten minutes. The pace is the same for people who turn animations off,
  /// because this only ever moves after they press play.
  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 40),
    animationBehavior: AnimationBehavior.preserve,
    value: 0.72,
  );

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  void _load(String event) => setState(() {
    _event = event;
    _data = widget.api.fleetNetwork(event);
  });

  void _toggle() => setState(() {
    if (_clock.isAnimating) {
      _clock.stop();
    } else {
      unawaited(_clock.forward(from: _clock.value >= 1 ? 0 : null));
    }
  });

  @override
  Widget build(BuildContext context) => PageBody(
    title: 'Network Operations',
    lead:
        'How twelve trucks stay connected through the same trouble, and what waits when they cannot.',
    children: [
      FutureBuilder(
        future: _data,
        builder:
            (context, snap) =>
                snap.hasError
                    ? ErrorNotice('${snap.error}', onRetry: () => _load(_event))
                    : snap.hasData
                    ? _content(snap.data!)
                    : const Loading('Loading the fleet'),
      ),
      const SectionTitle('How a reading gets home'),
      const _Path(),
    ],
  );

  Widget _content(Json data) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final events = (data['events'] as Json).cast<String, String>();
    final trucks = [for (final t in data['trucks'] as List) _Truck(t as Json)];
    final step = data['step_s'] as int;
    final seconds = data['seconds'] as int;
    final faults = (data['faults'] as List).cast<Json>();
    final n = trucks.first.active.length;
    final created = trucks.fold<int>(0, (s, t) => s + t.result.created);
    final arrived = trucks.fold<int>(0, (s, t) => s + t.result.delivered);
    final totals = [
      for (var i = 0; i < n; i++) trucks.fold<int>(0, (sum, t) => sum + t.waiting[i]).toDouble(),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownMenu<String>(
              width: min(330, MediaQuery.sizeOf(context).width - 32),
              label: const Text('What goes wrong'),
              initialSelection: _event,
              requestFocusOnTap: false,
              onSelected: (e) => e == null ? null : _load(e),
              dropdownMenuEntries: [
                for (final e in events.entries) DropdownMenuEntry(value: e.key, label: e.value),
              ],
            ),
            const SourceChip(
              'Simulated',
              tip:
                  'Twelve simulated trucks on seven kinds of road. The delivery protocol is the '
                  'same code that runs against a real MQTT broker.',
            ),
          ],
        ),
        const SizedBox(height: 16),
        AnimatedBuilder(
          animation: _clock,
          builder: (context, _) {
            final i = (_clock.value * (n - 1)).round();
            final online = trucks.where((t) => t.connected[i] == 1).length;
            final satellite = trucks.where((t) => t.active[i] == satelliteLink).length;
            final waiting = totals[i].round();
            final running = faults.where(
              (f) =>
                  (f['at'] as int) <= i * step &&
                  i * step < (f['at'] as int) + (f['duration'] as int),
            );
            final truck = trucks[_selected];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  padding: const EdgeInsets.fromLTRB(8, 4, 16, 4),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: _clock.isAnimating ? 'Pause' : 'Play',
                        onPressed: _toggle,
                        icon: Icon(_clock.isAnimating ? Icons.pause : Icons.play_arrow),
                      ),
                      Expanded(
                        child: Slider(
                          value: _clock.value,
                          semanticFormatterCallback: (v) => clock((v * seconds).round()),
                          onChanged: (v) {
                            _clock.value = v;
                            setState(() {});
                          },
                        ),
                      ),
                      Text(
                        '${clock(i * step)} / ${clock(seconds)}',
                        style: TextStyle(fontSize: 13, color: p.inkSoft, fontFeatures: tabular),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Columns(
                  minWidth: 170,
                  children: [
                    Reading(
                      label: 'Reaching the cloud',
                      value: '$online',
                      unit: 'of ${trucks.length}',
                      note: running.isEmpty ? 'No fault active' : data['title'] as String,
                    ),
                    Reading(
                      label: 'On a satellite link',
                      value: '$satellite',
                      unit: satellite == 1 ? 'truck' : 'trucks',
                      note: '${trucks.where((t) => t.active[i] < 0).length} with no link at all',
                    ),
                    Reading(
                      label: 'Messages waiting',
                      value: '$waiting',
                      note: 'Stored on the trucks',
                    ),
                    Reading(
                      label: 'Lost by the end',
                      value: '${trucks.fold<int>(0, (s, t) => s + t.result.dropped)}',
                      note:
                          '$arrived of $created arrived, '
                          '${trucks.fold<int>(0, (s, t) => s + t.result.waitingAtEnd)} still waiting',
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Panel(
                  padding: const EdgeInsets.fromLTRB(10, 14, 10, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Wrap(
                          spacing: 16,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text('Every truck, minute by minute', style: text.titleMedium),
                            _Key(p.expected, 'Cellular or Wi-Fi'),
                            _Key(p.satellite, 'Satellite'),
                            _Key(p.critical, 'No link'),
                            _Key(p.warning, 'Linked, but the cloud is not answering'),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final (k, t) in trucks.indexed)
                        _TruckRow(
                          t,
                          i,
                          selected: k == _selected,
                          onTap: () => setState(() => _selected = k),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Columns(
                  minWidth: 340,
                  max: 2,
                  children: [
                    Panel(
                      child: LineChart(
                        title: 'Messages waiting across the fleet',
                        height: 200,
                        x: [for (var k = 0; k < n; k++) (k * step).toDouble()],
                        formatX: (v) => clock(v.round()),
                        formatY: (v) => '${v.round()}',
                        minY: 0,
                        minSpan: 10,
                        visible: i + 1,
                        series: [ChartSeries('Waiting', totals, p.expected)],
                      ),
                    ),
                    _Detail(truck),
                  ],
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _Key extends StatelessWidget {
  const _Key(this.color, this.label);
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 14,
        height: 8,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
      ),
      const SizedBox(width: 6),
      Flexible(
        child: Text(label, style: TextStyle(fontSize: 13, color: Palette.of(context).inkSoft)),
      ),
    ],
  );
}

class _TruckRow extends StatelessWidget {
  const _TruckRow(this.t, this.i, {required this.selected, required this.onTap});
  final _Truck t;
  final int i;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final linked = t.active[i] >= 0, online = t.connected[i] == 1;
    final waiting = t.waiting[i];
    final status =
        !linked
            ? 'No link'
            : !online
            ? 'No answer'
            : waiting > 10
            ? 'Catching up'
            : 'In sync';
    final color =
        !linked
            ? p.criticalText
            : !online || waiting > 10
            ? p.warning
            : p.good;
    final narrow = MediaQuery.sizeOf(context).width < 700;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? p.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            child: Row(
              children: [
                SizedBox(
                  width: narrow ? 74 : 230,
                  child: Text(
                    narrow ? t.name : '${t.name}, ${t.place.split(',').first}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(child: SizedBox(height: 14, child: CustomPaint(painter: _Strip(t, i, p)))),
                const SizedBox(width: 10),
                SizedBox(
                  width: 84,
                  child: Text(
                    status,
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: color),
                  ),
                ),
                SizedBox(
                  width: narrow ? 32 : 84,
                  child: Text(
                    narrow ? '$waiting' : '$waiting waiting',
                    textAlign: TextAlign.right,
                    style: TextStyle(fontSize: 13, color: p.inkSoft, fontFeatures: tabular),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Strip extends CustomPainter {
  _Strip(this.t, this.i, this.p);
  final _Truck t;
  final int i;
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(4)));
    canvas.drawRect(Offset.zero & size, Paint()..color = p.line);
    final w = size.width / t.active.length;
    Color color(int k) =>
        t.active[k] < 0
            ? p.critical
            : t.connected[k] == 0
            ? p.warning
            : t.active[k] == satelliteLink
            ? p.satellite
            : p.expected;
    var from = 0;
    for (var k = 1; k <= i + 1; k++) {
      if (k <= i && color(k) == color(from)) continue;
      canvas.drawRect(Rect.fromLTRB(from * w, 0, k * w, size.height), Paint()..color = color(from));
      from = k;
    }
  }

  @override
  bool shouldRepaint(_Strip old) => old.i != i || old.t != t || old.p != p;
}

class _Detail extends StatelessWidget {
  const _Detail(this.t);
  final _Truck t;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = t.result;
    final soft = TextStyle(fontSize: 13, color: p.inkSoft);
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('${t.name} over the ten minutes', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          for (final (label, value) in [
            ('Delivered', '${r.delivered} of ${r.created}'),
            ('Offline', waitTime(r.offline)),
            ('Most stored at once', '${r.peakWaiting} messages'),
            ('Sent again', '${r.resent}'),
            ('Repeats ignored', '${r.duplicates}'),
            ('Arrived out of order', '${r.outOfOrder}'),
          ])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(child: Text(label, style: TextStyle(color: p.inkSoft))),
                  Text(value, style: const TextStyle(fontFeatures: tabular)),
                ],
              ),
            ),
          const Divider(height: 22),
          Text('Device shadow at the end, version ${t.shadow['version']}', style: soft),
          const SizedBox(height: 6),
          SelectableText(
            const JsonEncoder.withIndent('  ').convert(t.shadow['state']),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.4),
          ),
        ],
      ),
    );
  }
}

class _Path extends StatelessWidget {
  const _Path();

  static const _steps = [
    (
      Icons.electric_car_outlined,
      'Truck',
      'Numbers every message and stores it until the cloud confirms it. Alerts jump the queue.',
    ),
    (
      Icons.hub_outlined,
      'MQTT broker',
      'Mosquitto on your own computer, or AWS IoT Core with certificates. The topics are the same.',
    ),
    (
      Icons.storage_outlined,
      'Ingest worker',
      'Drops repeats, spots gaps and saves to a database. Only then does it confirm.',
    ),
    (
      Icons.sync_outlined,
      'Device shadow',
      'The last known state, so settings changed while a truck is offline reach it later.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Columns(
          minWidth: 220,
          children: [
            for (final (icon, name, what) in _steps)
              Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(icon, color: p.good),
                    const SizedBox(height: 8),
                    Text(name, style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(what, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          'This public site runs the protocol inside the simulation. The broker, trucks and ingest '
          'worker run with one Docker Compose command from the repository.',
          style: TextStyle(fontSize: 13, color: p.inkSoft),
        ),
      ],
    );
  }
}
