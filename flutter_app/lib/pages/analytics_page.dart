import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../drive_controller.dart';
import '../platform/platform.dart';
import '../theme.dart';
import '../widgets/chart_view.dart';
import '../widgets/common.dart';
import '../widgets/playback.dart';

const signalNames = {
  'speed': 'Speed',
  'power': 'Power',
  'current': 'Battery current',
  'voltage': 'Battery voltage',
  'charge': 'Charge',
  'range': 'Estimated range',
  'motor_temp': 'Motor temperature',
  'motor_expected': 'Expected motor temp',
  'pack_temp': 'Battery temperature',
  'outside_temp': 'Outside temperature',
  'grade': 'Road grade',
  'tire_fl': 'Front left tire',
  'tire_fr': 'Front right tire',
  'tire_rl': 'Rear left tire',
  'tire_rr': 'Rear right tire',
};

const _kinds = {
  'line': ('Over time', Icons.show_chart, 'Up to six readings on a shared timeline.'),
  'scatter': ('Two readings', Icons.scatter_plot_outlined, 'The second reading against the first.'),
  'histogram': ('Spread', Icons.bar_chart, 'How many seconds were spent at each value.'),
  'correlation': (
    'Correlation',
    Icons.grid_on,
    'Which readings move together. 1 is in step, -1 is opposite, 0 is unrelated.',
  ),
  'compare_drives': (
    'Compare drives',
    Icons.compare_arrows,
    'Whole drives side by side. With no reading chosen, this compares energy use.',
  ),
};

/// Chart any recorded reading, compare drives, and move data in and out.
class AnalyticsPage extends StatefulWidget {
  const AnalyticsPage(this.controller, this.api, {super.key, required this.ask});
  final DriveController controller;
  final Api api;
  final void Function(String) ask;

  @override
  State<AnalyticsPage> createState() => _AnalyticsPageState();
}

class _AnalyticsPageState extends State<AnalyticsPage> {
  String _kind = 'line';
  final Map<String, List<String>> _signals = {
    'line': ['motor_expected', 'motor_temp', 'speed'],
    'scatter': ['speed', 'power'],
    'histogram': ['speed'],
    'correlation': ['speed', 'power', 'voltage', 'motor_temp', 'charge'],
    'compare_drives': [],
  };
  List<String> _drives = ['city', 'highway', 'mountain_climb', 'winter_drive', 'extreme_heat'];
  double? _minutes;
  Json? _chart;
  String? _error;
  String? _fileError;
  bool _busy = false;
  Drive? _shown;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onDrive);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onDrive());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onDrive);
    super.dispose();
  }

  void _onDrive() {
    final d = widget.controller.drive;
    if (d != null && !identical(d, _shown) && mounted) {
      _shown = d;
      unawaited(_draw());
    }
  }

  Future<void> _draw() async {
    final d = widget.controller.drive;
    if (d == null || d.uploaded) return;
    setState(() => _busy = true);
    try {
      final chart = await widget.api.chart(
        {
          'kind': _kind,
          'signals': _signals[_kind],
          if (_minutes != null) 'last_minutes': _minutes,
          if (_kind == 'compare_drives') 'drives': _drives,
        },
        d,
        d.length - 1,
      );
      if (mounted) {
        setState(() {
          _chart = chart;
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  void _set(VoidCallback change) {
    setState(change);
    unawaited(_draw());
  }

  void _toggle(String id) => _set(() {
    final list = _signals[_kind]!;
    if (list.remove(id)) return;
    // Two readings make a scatter plot and one makes a histogram, so the oldest gives way.
    final most = switch (_kind) {
      'scatter' => 2,
      'histogram' || 'compare_drives' => 1,
      _ => 6,
    };
    if (list.length >= most) list.removeAt(0);
    list.add(id);
  });

  Future<void> _import() async {
    final file = await pickFile('.csv,text/csv');
    if (file == null) return;
    try {
      await widget.controller.upload(file.$2);
      if (mounted) setState(() => _fileError = null);
    } on ApiException catch (e) {
      if (mounted) setState(() => _fileError = '${file.$1}: ${e.message}');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      final d = c.drive;
      final p = Palette.of(context);
      final text = Theme.of(context).textTheme;
      return PageBody(
        title: 'Historical analytics',
        lead: 'Chart any reading from the whole drive, or ask the copilot for a chart in words.',
        children: [
          if (c.scenarios.isNotEmpty) DrivePicker(c),
          const SizedBox(height: 16),
          Panel(
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: () => unawaited(_import()),
                  icon: const Icon(Icons.upload_file_outlined, size: 18),
                  label: const Text('Open a CSV file'),
                ),
                if (d != null && !d.uploaded)
                  OutlinedButton.icon(
                    onPressed: () => openDownload(widget.api.csvUrl(d)),
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: const Text('Save this drive as CSV'),
                  ),
                Text(
                  'A saved drive shows the format to use. Files are checked, analyzed and not kept.',
                  style: text.bodySmall!.copyWith(color: p.inkSoft),
                ),
              ],
            ),
          ),
          if (_fileError != null) ...[const SizedBox(height: 12), ErrorNotice(_fileError!)],
          const SizedBox(height: 16),
          if (d == null)
            const Loading('Loading the drive')
          else if (d.uploaded)
            Panel(
              child: Text(
                'Your file has ${d.length} seconds of driving and raised '
                '${d.events.where((e) => e.severity != 'info').length} alerts. See Overview, '
                'Live drive and Diagnostics for the results. The chart builder works with '
                'simulated drives.',
              ),
            )
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final k in _kinds.entries)
                  ChoiceChip(
                    avatar: Icon(
                      k.value.$2,
                      size: 17,
                      color: k.key == _kind ? Colors.white : p.inkSoft,
                    ),
                    label: Text(k.value.$1),
                    selected: k.key == _kind,
                    showCheckmark: false,
                    selectedColor: p.primary,
                    backgroundColor: p.card,
                    side: BorderSide(color: p.line),
                    labelStyle: TextStyle(
                      fontFamily: 'Barlow',
                      fontWeight: FontWeight.w500,
                      color: k.key == _kind ? Colors.white : p.ink,
                    ),
                    onSelected: (_) => _set(() => _kind = k.key),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(_kinds[_kind]!.$3, style: text.bodySmall!.copyWith(color: p.inkSoft)),
            const SizedBox(height: 16),
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_error != null)
                    Text(_error!, style: TextStyle(color: p.criticalText))
                  else if (_chart == null)
                    const SizedBox(height: 220)
                  else
                    AnimatedOpacity(
                      duration: motion(context, 150),
                      opacity: _busy ? 0.5 : 1,
                      child: ChartView(_chart!),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _Chips('Readings', signalNames, _signals[_kind]!.toSet(), _toggle),
            if (_kind == 'compare_drives') ...[
              const SizedBox(height: 16),
              _Chips(
                'Drives',
                {for (final s in c.scenarios) s.id: s.name},
                _drives.toSet(),
                (id) => _set(
                  () =>
                      _drives =
                          _drives.contains(id)
                              ? [..._drives.where((x) => x != id)]
                              : [..._drives.skip(_drives.length >= 6 ? 1 : 0), id],
                ),
              ),
            ] else ...[
              const SizedBox(height: 16),
              Text('Zoom', style: text.titleMedium),
              const SizedBox(height: 8),
              SegmentedButton<double?>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: null, label: Text('Whole drive')),
                  ButtonSegment(value: 5, label: Text('Last 5 min')),
                  ButtonSegment(value: 2, label: Text('Last 2 min')),
                ],
                selected: {_minutes},
                onSelectionChanged: (v) => _set(() => _minutes = v.first),
              ),
            ],
            const SectionTitle('Or ask in words'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final q in const [
                  'Graph motor temperature against speed.',
                  'Show battery voltage over the last five minutes.',
                  'Compare highway and city energy use in a chart.',
                ])
                  OutlinedButton(onPressed: () => widget.ask(q), child: Text(q)),
              ],
            ),
          ],
        ],
      );
    },
  );
}

class _Chips extends StatelessWidget {
  const _Chips(this.title, this.names, this.on, this.onTap);
  final String title;
  final Map<String, String> names;
  final Set<String> on;
  final void Function(String) onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final e in names.entries)
              FilterChip(
                label: Text(e.value),
                selected: on.contains(e.key),
                selectedColor: p.raised,
                backgroundColor: p.card,
                checkmarkColor: p.good,
                side: BorderSide(color: on.contains(e.key) ? p.good : p.line),
                labelStyle: TextStyle(fontFamily: 'Barlow', color: p.ink),
                onSelected: (_) => onTap(e.key),
              ),
          ],
        ),
      ],
    );
  }
}
