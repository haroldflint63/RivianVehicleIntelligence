import 'package:flutter/material.dart';

import '../api.dart';
import '../drive_controller.dart';
import '../theme.dart';
import '../twin/components.dart';
import '../twin/twin_view.dart';
import '../widgets/common.dart';
import '../widgets/line_chart.dart';
import '../widgets/playback.dart';

/// What each deterministic check sees, and how close it is to raising an alarm.
class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage(this.controller, {super.key});
  final DriveController controller;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  String? _picked;
  VehicleEvent? _followed;

  static const _partFor = {
    'motor_cooling': 'cooling',
    'motor_temp_sensor': 'front_motor',
    'pack_resistance': 'battery',
    'pack_overheat': 'battery',
  };
  static const _tires = {
    'front left': 'tire_fl',
    'front right': 'tire_fr',
    'rear left': 'tire_rl',
    'rear right': 'tire_rr',
  };

  /// Shows the part behind a new alert, until the viewer picks something else.
  String? _part(DriveController c) {
    final a = c.alert;
    if (a?.t != _followed?.t || a?.code != _followed?.code) {
      _followed = a;
      _picked =
          a == null
              ? null
              : _partFor[a.fault] ??
                  _tires.entries.where((e) => a.title.contains(e.key)).firstOrNull?.value;
    }
    return _picked;
  }

  @override
  Widget build(BuildContext context) => DriveScaffold(
    controller: widget.controller,
    title: 'Vehicle diagnostics',
    lead:
        'Each check compares a sensor with what physics says it should read. These checks raise '
        'the alerts. No AI is involved.',
    builder: (context, d) {
      final c = widget.controller;
      final state = TwinState(d, c.t);
      final part = _part(c);
      final i = d.insights.at(c.t);
      void pick(String? id) => setState(() => _picked = id);
      return [
        LayoutBuilder(
          builder: (context, box) {
            final twin = Panel(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 14),
              child: TwinView(
                state: state,
                selected: part,
                onSelect: pick,
                height: box.maxWidth < 760 ? 230 : 300,
              ),
            );
            final detail = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (part != null) ...[
                  PartDetail(state: state, partId: part),
                  const SizedBox(height: 16),
                ],
                _Alerts(c),
              ],
            );
            if (box.maxWidth < 760) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [twin, const SizedBox(height: 16), detail],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 8, child: twin),
                const SizedBox(width: 16),
                Expanded(flex: 5, child: detail),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        PartPicker(state: state, selected: part, onSelect: pick),
        const SectionTitle('How close is each check to an alarm?'),
        Columns(
          minWidth: 300,
          max: 2,
          children: [
            _Check(
              d,
              c.t,
              i,
              'cooling',
              'Motor against expected temperature',
              'Heat above the expected temperature adds up over time. Brief spikes are forgiven, '
                  'a steady rise is not.',
              [
                ChartSeries('Expected', d.motorExpected, Palette.of(context).expected),
                ChartSeries('Measured', d.motor, Palette.of(context).measured),
              ],
              '°F',
              40,
            ),
            _Check(
              d,
              c.t,
              i,
              'tire',
              'Tire pressures',
              'Each tire is compared with the other three, so warming up does not hide a leak.',
              [
                for (final (k, name)
                    in const ['Front left', 'Front right', 'Rear left', 'Rear right'].indexed)
                  ChartSeries(
                    name,
                    d.tires[k],
                    [
                      Palette.of(context).expected,
                      Palette.of(context).measured,
                      Palette.of(context).good,
                      Palette.of(context).inkSoft,
                    ][k],
                  ),
              ],
              'psi',
              12,
            ),
            _Check(
              d,
              c.t,
              i,
              'battery',
              'Battery voltage',
              'Voltage should sag a known amount under load. Sagging more means higher resistance.',
              [ChartSeries('Pack', d.voltage, Palette.of(context).expected)],
              'V',
              20,
            ),
            _SensorCheck(d, c.t),
          ],
        ),
      ];
    },
  );
}

/// Everything raised so far, newest first. Selecting one jumps to that moment.
class _Alerts extends StatelessWidget {
  const _Alerts(this.c);
  final DriveController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final events = c.events.reversed.toList();
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Alerts on this drive', style: text.titleMedium),
          const SizedBox(height: 6),
          if (events.isEmpty)
            Text(
              'None so far. Select a part to see its readings.',
              style: TextStyle(color: p.inkSoft),
            ),
          for (final e in events)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => c.seek(e.t),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(severityIcon(e.severity), size: 19, color: p.severity(e.severity)),
                    const SizedBox(width: 10),
                    Expanded(child: Text(e.title)),
                    Text(clock(e.t), style: TextStyle(color: p.inkSoft, fontFeatures: tabular)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Check extends StatelessWidget {
  const _Check(
    this.d,
    this.t,
    this.i,
    this.system,
    this.title,
    this.how,
    this.series,
    this.unit,
    this.minSpan,
  );
  final Drive d;
  final int t;
  final int? i;
  final String system, title, how, unit;
  final List<ChartSeries> series;
  final double minSpan;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final s = d.insights.system(system);
    final active = s.alarmT != null && s.alarmT! <= t;
    final margin = i == null ? null : s.margin[i!];
    final color =
        active
            ? p.critical
            : (margin ?? 0) > 0.6
            ? p.warning
            : p.good;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(s.name, style: text.titleLarge)),
              Text(
                active
                    ? 'Alarm at ${clock(s.alarmT!)}'
                    : margin == null
                    ? 'Learning'
                    : '${(margin * 100).round()}% of the way',
                style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: tabular),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Semantics(
            label: '${s.name} alarm margin used',
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: active ? 1 : margin ?? 0,
                minHeight: 8,
                color: color,
                backgroundColor: p.line,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(how, style: text.bodySmall!.copyWith(color: p.inkSoft)),
          const SizedBox(height: 14),
          LineChart(
            title: title,
            height: 150,
            x: [for (var k = 0; k < d.length; k++) k.toDouble()],
            visible: t + 1,
            formatX: (v) => clock(v.round()),
            formatY: (v) => '${v.round()}${unit == '°F' ? '°' : ''}',
            minSpan: minSpan,
            marks: [
              if (active)
                ChartMark(
                  s.alarmT!,
                  p.severity(
                    d.events.firstWhere((e) => e.t == s.alarmT && e.severity != 'info').severity,
                  ),
                ),
            ],
            series: series,
          ),
        ],
      ),
    );
  }
}

class _SensorCheck extends StatelessWidget {
  const _SensorCheck(this.d, this.t);
  final Drive d;
  final int t;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final hit = d.events.where((e) => e.fault == 'motor_temp_sensor' && e.t <= t).firstOrNull;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('Temperature sensor', style: text.titleLarge)),
              Text(
                hit == null ? 'Believable' : 'Unreliable since ${clock(hit.t)}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'A motor this heavy cannot jump more than 14 °F in one second. When a reading does, '
            'the sensor is blamed instead of the motor, and that reading is ignored.',
            style: text.bodySmall!.copyWith(color: p.inkSoft),
          ),
          if (hit != null) ...[const SizedBox(height: 12), Text(hit.detail)],
        ],
      ),
    );
  }
}
