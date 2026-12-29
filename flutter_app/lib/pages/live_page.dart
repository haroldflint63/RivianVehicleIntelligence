import 'package:flutter/material.dart';

import '../api.dart';
import '../drive_controller.dart';
import '../live_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/line_chart.dart';
import '../widgets/truck_diagram.dart';

const _faults = {
  'motor_cooling': ('Coolant pump', Icons.thermostat_outlined),
  'tire_leak': ('Tire', Icons.tire_repair_outlined),
  'pack_resistance': ('Battery', Icons.battery_alert_outlined),
  'motor_temp_sensor': ('Sensor', Icons.sensors_off_outlined),
};

const _broke = {
  'motor_cooling': 'coolant pump failure',
  'tire_leak': 'tire leak',
  'pack_resistance': 'battery fault',
  'motor_temp_sensor': 'sensor fault',
};

class LivePage extends StatelessWidget {
  const LivePage(this.controller, {super.key});
  final LiveController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller;
      return PageBody(
        title: 'Live fleet',
        trailing: _Connection(c),
        lead: 'Twelve simulated trucks, streaming now. Break something and see if it gets caught.',
        children: [
          if (c.status == LiveStatus.offline) ...[
            ErrorNotice(
              'The live stream is unavailable. Your network may block it. The Drive page works '
              'without it.',
              onRetry: c.retry,
            ),
            const SizedBox(height: 14),
          ],
          if (c.status == LiveStatus.finished) ...[_Finished(c), const SizedBox(height: 14)],
          if (c.trucks.isEmpty)
            if (c.status != LiveStatus.offline)
              const Loading('Connecting to the fleet')
            else
              const SizedBox()
          else
            LayoutBuilder(
              builder: (context, box) {
                final detail = _Detail(c, c.truck!);
                final list = _TruckList(c);
                if (box.maxWidth < 760) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [detail, const SectionTitle('All trucks'), list],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 292, child: list),
                    const SizedBox(width: 14),
                    Expanded(child: detail),
                  ],
                );
              },
            ),
        ],
      );
    },
  );
}

class _Connection extends StatelessWidget {
  const _Connection(this.c);
  final LiveController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final (label, color) = switch (c.status) {
      LiveStatus.live => ('Live', p.good),
      LiveStatus.connecting => ('Connecting', p.inkSoft),
      LiveStatus.reconnecting => ('Reconnecting', p.warning),
      LiveStatus.offline => ('Offline', p.critical),
      LiveStatus.finished => ('Finished', p.inkSoft),
    };
    return Semantics(
      liveRegion: true,
      label: 'Stream: $label',
      child: ExcludeSemantics(
        child: Tooltip(
          message:
              'WebSocket, 10 times real speed. Reconnected ${c.reconnects} '
              '${c.reconnects == 1 ? 'time' : 'times'}.',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (c.status == LiveStatus.live && c.latencyMs != null)
                Text(
                  '  ${c.latencyMs} ms',
                  style: TextStyle(color: p.inkSoft, fontFeatures: tabular),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Finished extends StatelessWidget {
  const _Finished(this.c);
  final LiveController c;

  @override
  Widget build(BuildContext context) => Panel(
    child: Row(
      children: [
        const Expanded(child: Text('This hour of driving is over.')),
        FilledButton(onPressed: c.restart, child: const Text('Start again')),
      ],
    ),
  );
}

class _TruckList extends StatelessWidget {
  const _TruckList(this.c);
  final LiveController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final n = c.alerts;
    return Panel(
      padding: const EdgeInsets.all(6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: Text(
              n == 0 ? 'All ${c.trucks.length} healthy' : '$n of ${c.trucks.length} need attention',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          for (final x in c.trucks)
            _TruckRow(
              x,
              selected: x.index == c.selected,
              onTap: () {
                c.select(x.index);
                // On a phone the details are above the list.
                if (MediaQuery.sizeOf(context).width < 800) {
                  PrimaryScrollController.maybeOf(context)?.animateTo(
                    0,
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOut,
                  );
                }
              },
              palette: p,
            ),
        ],
      ),
    );
  }
}

class _TruckRow extends StatelessWidget {
  const _TruckRow(this.x, {required this.selected, required this.onTap, required this.palette});
  final LiveTruck x;
  final bool selected;
  final VoidCallback onTap;
  final Palette palette;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final a = x.alert;
    final now = x.now;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? p.line : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(
                  a == null ? Icons.check_circle_outline : severityIcon(a.severity),
                  size: 19,
                  color: a == null ? p.good : p.severity(a.severity),
                  semanticLabel: a == null ? 'Healthy' : 'Needs attention',
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        x.name,
                        style: const TextStyle(fontWeight: FontWeight.w600, height: 1.3),
                      ),
                      Text(
                        a?.title ?? x.route,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, height: 1.3, color: p.inkSoft),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (now != null)
                  Text(
                    '${now.speed.round()} mph',
                    style: TextStyle(fontSize: 13, color: p.inkSoft, fontFeatures: tabular),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail(this.c, this.x);
  final LiveController c;
  final LiveTruck x;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final now = x.now!;
    final a = x.alert;
    final color = a == null ? p.good : p.severity(a.severity);
    final leaking = a?.fault == 'tire_leak';
    final low = now.tires.indexed.reduce((m, e) => e.$2 < m.$2 ? e : m).$1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Color.alphaBlend(color.withValues(alpha: a == null ? 0 : 0.13), p.card),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                a == null
                    ? '${x.name}, ${x.route.toLowerCase()}'
                    : '${x.name}, alert raised at ${clock(a.t)}',
                style: TextStyle(color: p.inkSoft),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Icon(
                    a == null ? Icons.check_circle_outline : severityIcon(a.severity),
                    color: color,
                    size: 26,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(a?.title ?? 'No faults detected', style: text.titleLarge),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(a == null ? 'Nothing has crossed its alarm limit.' : '${a.detail} ${a.action}'),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _Break(c, x),
        const SizedBox(height: 12),
        Columns(
          minWidth: 104,
          children: [
            Reading(label: 'Speed', value: '${now.speed.round()}', unit: 'mph'),
            Reading(label: 'Charge', value: '${now.charge.round()}', unit: '%'),
            Reading(label: 'Range', value: '${now.range.round()}', unit: 'mi'),
            Reading(label: 'Motor', value: '${now.motor.round()}', unit: '°F'),
          ],
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, box) {
            final chart = Panel(
              child: LineChart(
                title: 'Motor temperature',
                height: 158,
                x: [for (final s in x.samples) s.t.toDouble()],
                formatX: (v) => clock(v.round()),
                formatY: (v) => '${v.round()}°',
                minSpan: 60,
                marks: [
                  for (final e in x.events)
                    if (e.fault == 'motor_cooling' || e.fault == 'motor_temp_sensor')
                      for (final i in [x.samples.indexWhere((s) => s.t >= e.t)])
                        if (i > 0) ChartMark(i, p.severity(e.severity)),
                ],
                series: [
                  ChartSeries('Expected', [for (final s in x.samples) s.motorExpected], p.expected),
                  ChartSeries('Measured', [for (final s in x.samples) s.motor], p.measured),
                ],
              ),
            );
            final truck = Panel(
              padding: const EdgeInsets.all(14),
              child: TruckDiagram(
                psi: now.tires,
                lowTire: leaking ? low : null,
                motorAlert: a?.fault == 'motor_cooling',
              ),
            );
            if (box.maxWidth < 500) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [chart, const SizedBox(height: 12), truck],
              );
            }
            return Row(
              children: [
                Expanded(child: chart),
                const SizedBox(width: 12),
                SizedBox(width: 238, child: truck),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// Buttons to break a part, then the time it took to notice.
class _Break extends StatelessWidget {
  const _Break(this.c, this.x);
  final LiveController c;
  final LiveTruck x;

  String _progress() {
    final what = _broke[x.fault] ?? 'fault';
    final who = x.byViewer ? 'You started a $what' : 'A scheduled $what started';
    final VehicleEvent? hit = x.caught;
    if (hit != null) {
      final took = hit.t - x.faultAt!;
      return '$who at ${clock(x.faultAt!)}. Caught ${took <= 1 ? 'within a second' : 'after ${clock(took)} of driving'}.';
    }
    return '$who ${clock(c.t - x.faultAt!)} ago. Not caught yet.';
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    // A scheduled fault stays secret until it starts.
    final started = x.fault != null && c.t >= x.faultAt!;
    final ready = c.status == LiveStatus.live && x.fault == null && !x.requested;
    return Panel(
      child:
          started
              ? Row(
                children: [
                  Icon(
                    x.caught == null ? Icons.hourglass_empty : Icons.task_alt,
                    size: 20,
                    color: x.caught == null ? null : Palette.of(context).good,
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(_progress())),
                ],
              )
              : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Break something', style: text.titleMedium),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final f in _faults.entries)
                        OutlinedButton.icon(
                          onPressed: ready ? () => c.inject(f.key) : null,
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          icon: Icon(f.value.$2, size: 18),
                          label: Text(f.value.$1),
                        ),
                    ],
                  ),
                ],
              ),
    );
  }
}
