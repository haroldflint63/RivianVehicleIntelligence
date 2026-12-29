import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../api.dart';
import '../drive_controller.dart' show clock;
import '../mission.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/mission_view.dart';

/// Break the network or the truck at any moment and see what the platform does about it.
class LabPage extends StatefulWidget {
  const LabPage(this.controller, {super.key, required this.ask});
  final MissionController controller;
  final void Function(String question) ask;

  @override
  State<LabPage> createState() => _LabPageState();
}

class _LabPageState extends State<LabPage> {
  int _duration = 60;

  @override
  void initState() {
    super.initState();
    final c = widget.controller;
    if (c.mission == null && !c.loading) unawaited(c.openPreset());
  }

  static List<Json> _faults(Json settings) =>
      ((settings['network_faults'] as List?) ?? const []).cast<Json>();

  void _inject(String kind) {
    final c = widget.controller;
    unawaited(
      c.change({
        'network_faults': [
          ..._faults(c.settings),
          {'kind': kind, 'at': c.t + 2, 'duration': _duration},
        ],
      }),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      final m = c.mission;
      return PageBody(
        title: 'Simulation Lab',
        lead:
            'Choose a road, then break things while the truck drives. Everything after the fault is '
            'worked out again.',
        children: [
          if (c.missions.isNotEmpty) _Setup(c),
          const SizedBox(height: 16),
          if (c.error != null) ...[
            ErrorNotice(
              c.error!,
              onRetry: m == null ? () => unawaited(c.openPreset()) : () => unawaited(c.change({})),
            ),
            const SizedBox(height: 16),
          ],
          if (m == null)
            if (c.error == null) const Loading('Preparing the mission') else const SizedBox()
          else
            ..._content(c, m),
        ],
      );
    },
  );

  List<Widget> _content(MissionController c, Mission m) {
    final text = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final settings = c.settings;
    final faults = _faults(settings);
    final broken = settings['vehicle_fault'] as Json?;
    final names = {
      for (final f in (c.catalog!['network_faults'] as List).cast<Json>())
        f['id'] as String: f['name'] as String,
    };
    final parts = {
      for (final f in (c.catalog!['vehicle_faults'] as List).cast<Json>())
        f['id'] as String: f['name'] as String,
    };
    // A fault this close to the end would have no time to show.
    final late = c.t > m.seconds - 20;
    final busy = c.loading || late;
    Widget action(String label, IconData icon, VoidCallback? onTap) =>
        OutlinedButton.icon(onPressed: onTap, icon: Icon(icon, size: 17), label: Text(label));
    return [
      MissionBar(c),
      const SizedBox(height: 16),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 16,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Break something now, at ${clock(c.t)}', style: text.titleMedium),
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 30, label: Text('30 s')),
                    ButtonSegment(value: 60, label: Text('1 min')),
                    ButtonSegment(value: 120, label: Text('2 min')),
                  ],
                  selected: {_duration},
                  onSelectionChanged: (v) => setState(() => _duration = v.first),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in names.entries)
                  action(
                    e.value,
                    _icons[e.key] ?? Icons.bolt_outlined,
                    busy || faults.length >= 8 ? null : () => _inject(e.key),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Text('Or break the truck, once per run', style: TextStyle(color: p.inkSoft)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in parts.entries)
                  action(
                    e.value,
                    _icons[e.key] ?? Icons.build_outlined,
                    busy || broken != null
                        ? null
                        : () => unawaited(
                          c.change({
                            'vehicle_fault': {'fault': e.key, 'at': c.t + 2},
                          }),
                        ),
                  ),
              ],
            ),
            if (faults.isNotEmpty || broken != null) ...[
              const Divider(height: 28),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('In this run', style: TextStyle(color: p.inkSoft)),
                  for (final (i, f) in faults.indexed)
                    InputChip(
                      label: Text(
                        '${names[f['kind']]}, ${clock(f['at'] as int)} for ${f['duration']} s',
                      ),
                      deleteButtonTooltipMessage: 'Remove',
                      onDeleted:
                          c.loading
                              ? null
                              : () => unawaited(
                                c.change({
                                  'network_faults': [...faults]..removeAt(i),
                                }),
                              ),
                    ),
                  if (broken != null)
                    InputChip(
                      label: Text('${parts[broken['fault']]}, ${clock(broken['at'] as int)}'),
                      deleteButtonTooltipMessage: 'Remove',
                      onDeleted:
                          c.loading ? null : () => unawaited(c.change({'vehicle_fault': null})),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 16),
      MissionReadings(m, c.t),
      const SizedBox(height: 16),
      LayoutBuilder(
        builder: (context, box) {
          final lanes = Panel(child: LinkLanes(m, c.t, onSeek: c.seek));
          final events = MissionEvents(c, limit: 5);
          return box.maxWidth < 760
              ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [lanes, const SizedBox(height: 16), events],
              )
              : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 6, child: lanes),
                  const SizedBox(width: 16),
                  Expanded(flex: 5, child: events),
                ],
              );
        },
      ),
      const SectionTitle('Result of the whole run'),
      MissionReport(m),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: () => widget.ask('Explain what happened to this truck and its connection.'),
          icon: const Icon(Icons.chat_bubble_outline, size: 17),
          label: const Text('Ask the copilot to explain'),
        ),
      ),
      const SectionTitle('How the truck chooses a link'),
      _Priorities(c, key: ValueKey('${m.base}${settings['policy']}')),
    ];
  }

  static const _icons = {
    'cellular_outage': Icons.signal_cellular_off,
    'satellite_loss': Icons.satellite_alt_outlined,
    'high_latency': Icons.hourglass_bottom,
    'packet_loss': Icons.blur_on,
    'broker_disconnect': Icons.hub_outlined,
    'backend_down': Icons.dns_outlined,
    'gps_loss': Icons.location_off_outlined,
    'motor_cooling': Icons.thermostat_outlined,
    'motor_temp_sensor': Icons.sensors_off_outlined,
    'tire_leak': Icons.tire_repair_outlined,
    'pack_resistance': Icons.battery_alert_outlined,
    'pack_overheat': Icons.local_fire_department_outlined,
  };
}

/// Mission, seed and weather.
class _Setup extends StatelessWidget {
  const _Setup(this.c);
  final MissionController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final m = c.mission;
    final current = c.missions.where((x) => x['id'] == m?.base).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            DropdownMenu<String>(
              key: ValueKey(m?.base),
              width: min(400, MediaQuery.sizeOf(context).width - 32),
              label: const Text('Mission'),
              initialSelection: m?.base,
              requestFocusOnTap: false,
              onSelected: (id) {
                final x = c.missions.firstWhere((x) => x['id'] == id);
                unawaited(c.open(id!, x['seed'] as int, start: true));
              },
              dropdownMenuEntries: [
                for (final x in c.missions)
                  DropdownMenuEntry(value: x['id'] as String, label: x['name'] as String),
              ],
            ),
            if (m != null)
              SizedBox(
                width: 116,
                child: TextFormField(
                  key: ValueKey('seed${m.seed}'),
                  initialValue: '${m.seed}',
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Run number'),
                  onFieldSubmitted: (v) {
                    final seed = int.tryParse(v);
                    if (seed != null && seed >= 0 && seed <= 1000000) {
                      unawaited(c.change({'seed': seed}, restart: true));
                    }
                  },
                ),
              ),
            OutlinedButton.icon(
              onPressed:
                  m == null || c.loading
                      ? null
                      : () =>
                          unawaited(c.change({'seed': Random().nextInt(100000)}, restart: true)),
              icon: const Icon(Icons.shuffle, size: 18),
              label: const Text('Another run'),
            ),
            if (c.changes != null)
              TextButton(
                onPressed:
                    c.loading || current == null
                        ? null
                        : () => unawaited(
                          c.open(current['id'] as String, current['seed'] as int, start: true),
                        ),
                child: const Text('Undo my changes'),
              ),
            const SourceChip(
              'Simulated',
              tip:
                  'The same mission, run number and changes always give exactly the same result, '
                  'message by message.',
            ),
          ],
        ),
        if (current != null) ...[
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Text(
              '${current['summary']} ${current['place']}.',
              style: TextStyle(color: p.inkSoft),
            ),
          ),
        ],
      ],
    );
  }
}

/// What the connection manager values. Changes run when Apply is pressed.
class _Priorities extends StatefulWidget {
  const _Priorities(this.c, {super.key});
  final MissionController c;

  @override
  State<_Priorities> createState() => _PrioritiesState();
}

class _PrioritiesState extends State<_Priorities> {
  static const _names = {
    'reliability': ('Reliability', 'Avoid links that lose messages'),
    'latency': ('Low latency', 'Prefer links that answer quickly'),
    'quality': ('Signal', 'Prefer a strong signal'),
    'bandwidth': ('Bandwidth', 'Prefer fast links'),
    'energy': ('Low power', 'Prefer radios that use little power'),
    'margin': ('Stickiness', 'How much better a link must be before switching'),
  };
  late final Json _policy = {...widget.c.settings['policy'] as Json};
  late double _angle = (widget.c.settings['min_elevation'] as num).toDouble();
  late double _rain = (widget.c.settings['rain'] as num).toDouble();

  Widget _slider(
    String name,
    String note,
    double value,
    double max,
    String shown,
    void Function(double) set, {
    double min = 0,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(child: Text(name, style: const TextStyle(fontWeight: FontWeight.w500))),
          Text(shown, style: const TextStyle(fontFeatures: tabular)),
        ],
      ),
      Slider(
        value: value.clamp(min, max),
        min: min,
        max: max,
        divisions: 20,
        semanticFormatterCallback: (_) => '$name, $shown',
        onChanged: (v) => setState(() => set(v)),
      ),
      Text(note, style: TextStyle(fontSize: 13, color: Palette.of(context).inkSoft)),
    ],
  );

  @override
  Widget build(BuildContext context) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Columns(
          minWidth: 230,
          max: 3,
          children: [
            for (final e in _names.entries)
              _slider(
                e.value.$1,
                e.value.$2,
                (_policy[e.key] as num).toDouble(),
                e.key == 'margin' ? 0.3 : 1,
                (_policy[e.key] as num).toStringAsFixed(2),
                (v) => _policy[e.key] = (v * 1000).round() / 1000,
              ),
            _slider(
              'Lowest satellite angle',
              'A satellite counts once it is this high above the horizon',
              _angle,
              65,
              '${_angle.round()}°',
              (v) => _angle = v.roundToDouble(),
              min: 5,
            ),
            _slider(
              'Rain or snow',
              'Weakens the satellite signal',
              _rain,
              1,
              pct(_rain),
              (v) => _rain = (v * 100).round() / 100,
            ),
          ],
        ),
        const SizedBox(height: 10),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Act on predictions'),
          subtitle: const Text('Warm up the satellite terminal before cellular is lost'),
          value: _policy['predictive'] as bool,
          onChanged: (v) => setState(() => _policy['predictive'] = v),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(
            onPressed:
                widget.c.loading
                    ? null
                    : () => unawaited(
                      widget.c.change({
                        'policy': _policy,
                        'min_elevation': _angle,
                        'rain': _rain,
                      }, restart: true),
                    ),
            child: const Text('Apply and run'),
          ),
        ),
      ],
    ),
  );
}
