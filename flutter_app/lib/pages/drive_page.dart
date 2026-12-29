import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../api.dart';
import '../drive_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/line_chart.dart';

const _tireNames = ['Front left', 'Front right', 'Rear left', 'Rear right'];

const _faultNames = {
  'none': 'nothing',
  'motor_cooling': 'a failing motor coolant pump',
  'motor_temp_sensor': 'a faulty motor temperature sensor',
  'tire_leak': 'a slow tire leak',
  'pack_resistance': 'rising battery resistance',
};

class DrivePage extends StatelessWidget {
  const DrivePage(this.controller, {super.key});
  final DriveController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller;
      final d = c.drive;
      return PageBody(
        title: 'Drive monitor',
        lead:
            'Pick a drive and watch the truck work out what is wrong. Each sensor is compared '
            'with what physics says it should read.',
        children: [
          if (c.scenarios.isNotEmpty) _Picker(c),
          const SizedBox(height: 14),
          if (c.error != null)
            ErrorNotice(c.error!, onRetry: () => unawaited(c.start()))
          else if (d == null)
            const Loading('Loading the drive')
          else ...[
            _Status(c),
            const SizedBox(height: 12),
            _Playback(c),
            const SizedBox(height: 12),
            _Readings(c, d),
            const SizedBox(height: 12),
            _Charts(c, d),
            const SectionTitle('Alerts'),
            _Events(c),
            const SectionTitle('Check the answer'),
            // A new key per drive hides the answer again.
            _Truth(c, key: ValueKey('${d.scenario}-${d.seed}')),
          ],
        ],
      );
    },
  );
}

class _Picker extends StatelessWidget {
  const _Picker(this.c);
  final DriveController c;

  @override
  Widget build(BuildContext context) {
    final current = c.scenarios.where((s) => s.id == c.drive?.scenario).firstOrNull;
    return Wrap(
      spacing: 12,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        DropdownMenu<Scenario>(
          key: ValueKey(current?.id),
          width: 280,
          label: const Text('Drive'),
          initialSelection: current,
          requestFocusOnTap: false,
          onSelected: (s) => s == null ? null : unawaited(c.load(s)),
          dropdownMenuEntries: [
            for (final s in c.scenarios) DropdownMenuEntry(value: s, label: s.name),
          ],
        ),
        OutlinedButton.icon(
          onPressed: c.loading ? null : () => unawaited(c.randomDrive()),
          icon: const Icon(Icons.shuffle, size: 18),
          label: const Text('Surprise me'),
        ),
      ],
    );
  }
}

class _Status extends StatelessWidget {
  const _Status(this.c);
  final DriveController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final a = c.alert;
    final color = a == null ? p.good : p.severity(a.severity);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: a == null ? 0.0 : 0.13), p.card),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            a == null ? Icons.check_circle_outline : severityIcon(a.severity),
            color: color,
            size: 30,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(a?.title ?? 'No faults detected', style: text.headlineMedium),
                  const SizedBox(height: 4),
                  Text(a?.action ?? 'Nothing has crossed its alarm limit.', style: text.bodyLarge),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Playback extends StatelessWidget {
  const _Playback(this.c);
  final DriveController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final last = c.drive!.length - 1;
    return Panel(
      padding: const EdgeInsets.fromLTRB(8, 6, 14, 6),
      child: Row(
        children: [
          IconButton(
            tooltip: c.playing ? 'Pause' : 'Play',
            onPressed: c.playing ? c.pause : c.play,
            icon: Icon(c.playing ? Icons.pause : Icons.play_arrow),
          ),
          Expanded(
            child: Slider(
              value: c.t.toDouble(),
              max: last.toDouble(),
              semanticFormatterCallback: (v) => clock(v.round()),
              onChanged: (v) => c.seek(v.round()),
            ),
          ),
          Text(
            '${clock(c.t)} / ${clock(last + 1)}',
            style: TextStyle(fontSize: 13, color: p.inkSoft, fontFeatures: tabular),
          ),
          const SizedBox(width: 6),
          PopupMenuButton<int>(
            tooltip: 'Playback speed',
            initialValue: c.speed,
            onSelected: c.setSpeed,
            itemBuilder:
                (_) => [
                  for (final s in DriveController.speeds)
                    PopupMenuItem(value: s, child: Text('$s×')),
                ],
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Text('${c.speed}×', style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ),
        ],
      ),
    );
  }
}

class _Readings extends StatelessWidget {
  const _Readings(this.c, this.d);
  final DriveController c;
  final Drive d;

  @override
  Widget build(BuildContext context) {
    final t = c.t;
    final power = d.power[t].round();
    return Columns(
      minWidth: 150,
      children: [
        Reading(
          label: 'Speed',
          value: '${d.speed[t].round()}',
          unit: 'mph',
          note: power < 0 ? 'Regen ${-power} kW' : 'Using $power kW',
        ),
        Reading(
          label: 'Charge',
          value: '${(d.soc[t] * 100).round()}',
          unit: '%',
          note: '${d.voltage[t].round()} volts',
        ),
        Reading(
          label: 'Range',
          value: '${d.range[t].round()}',
          unit: 'mi',
          note: 'At recent consumption',
        ),
        Reading(
          label: 'Motor',
          value: '${d.motor[t].round()}',
          unit: '°F',
          note: '${d.outside[t].round()} °F outside',
        ),
      ],
    );
  }
}

class _Charts extends StatelessWidget {
  const _Charts(this.c, this.d);
  final DriveController c;
  final Drive d;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final x = [for (var i = 0; i < d.length; i++) i * d.length / (d.length - 1)];
    String time(double v) => clock(v.round());
    List<ChartMark> marks(String code) => [
      for (final e in c.events)
        if (e.code.startsWith(code)) ChartMark(e.t, p.severity(e.severity)),
    ];
    // Name the lowest tire over the last 30 s; the other three are context.
    double recent(int tire) {
      final from = max(0, c.t - 29);
      return d.tires[tire].sublist(from, c.t + 1).reduce((a, b) => a + b);
    }

    final low = [0, 1, 2, 3].reduce((a, b) => recent(b) < recent(a) ? b : a);
    final others = [0, 1, 2, 3]..remove(low);
    return Columns(
      minWidth: 340,
      max: 2,
      children: [
        Panel(
          child: LineChart(
            title: 'Motor temperature',
            x: x,
            visible: c.t + 1,
            formatX: time,
            formatY: (v) => '${v.round()}°',
            minSpan: 40,
            marks: [...marks('THERM'), ...marks('SENS')],
            series: [
              ChartSeries('Expected', d.motorExpected, p.expected),
              ChartSeries('Measured', d.motor, p.measured),
            ],
          ),
        ),
        Panel(
          child: LineChart(
            title: 'Tire pressure (psi)',
            x: x,
            visible: c.t + 1,
            formatX: time,
            formatY: (v) => v.toStringAsFixed(0),
            minSpan: 12,
            marks: marks('TIRE'),
            series: [
              for (final i in others)
                ChartSeries(
                  i == others.first ? 'Other three' : '',
                  d.tires[i],
                  p.inkSoft,
                  width: 1,
                ),
              ChartSeries('Lowest, ${_tireNames[low].toLowerCase()}', d.tires[low], p.measured),
            ],
          ),
        ),
        Panel(
          child: LineChart(
            title: 'Battery voltage',
            x: x,
            visible: c.t + 1,
            formatX: time,
            formatY: (v) => '${v.round()} V',
            minSpan: 20,
            marks: marks('BATT'),
            series: [ChartSeries('Pack', d.voltage, p.expected)],
          ),
        ),
        Panel(
          child: LineChart(
            title: 'Speed (mph)',
            x: x,
            visible: c.t + 1,
            formatX: time,
            formatY: (v) => '${v.round()}',
            minY: 0,
            series: [ChartSeries('Speed', d.speed, p.expected)],
          ),
        ),
      ],
    );
  }
}

class _Events extends StatelessWidget {
  const _Events(this.c);
  final DriveController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    if (c.events.isEmpty) {
      return Panel(
        child: Text('No alerts yet. Keep the drive playing.', style: TextStyle(color: p.inkSoft)),
      );
    }
    return Panel(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (final (i, e) in c.events.reversed.indexed) ...[
            if (i > 0) const Divider(),
            Padding(
              padding: const EdgeInsets.all(18),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(severityIcon(e.severity), color: p.severity(e.severity), size: 22),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.title, style: text.titleMedium),
                        const SizedBox(height: 4),
                        Text(e.detail),
                        const SizedBox(height: 6),
                        Text(
                          '${e.code} at ${clock(e.t)}',
                          style: text.bodySmall!.copyWith(color: p.inkSoft),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      c.pause();
                      c.seek(e.t);
                    },
                    child: const Text('Go to'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Truth extends StatefulWidget {
  const _Truth(this.c, {super.key});
  final DriveController c;

  @override
  State<_Truth> createState() => _TruthState();
}

class _TruthState extends State<_Truth> {
  bool _shown = false;

  String _answer() {
    final d = widget.c.drive!;
    if (d.onset == null) {
      final wrong = d.events.where((e) => e.fault != 'none');
      return 'Nothing was broken on this drive. ${wrong.isEmpty ? 'The detectors stayed quiet, which is correct.' : 'The detectors raised a false alarm: ${wrong.first.title.toLowerCase()}.'}';
    }
    final start =
        'The simulator introduced ${_faultNames[d.fault] ?? d.fault} at ${clock(d.onset!)}.';
    final hit = d.events.where((e) => e.fault == d.fault).firstOrNull;
    if (hit == null) {
      return '$start The detectors missed it during this drive. Mild faults can stay below the alarm level.';
    }
    final wait = hit.t - d.onset!;
    return '$start The detectors named it ${wait <= 1 ? 'immediately' : '${clock(wait)} later'}, at ${clock(hit.t)}.';
  }

  @override
  Widget build(BuildContext context) => Panel(
    child: Row(
      children: [
        Expanded(
          child: Text(
            _shown
                ? _answer()
                : 'The simulator knows what it broke and when. The detectors never see this.',
          ),
        ),
        if (!_shown) ...[
          const SizedBox(width: 12),
          OutlinedButton(
            onPressed: () => setState(() => _shown = true),
            child: const Text('Show answer'),
          ),
        ],
      ],
    ),
  );
}
