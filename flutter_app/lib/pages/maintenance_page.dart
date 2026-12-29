import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../api.dart';
import '../drive_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/line_chart.dart';
import '../widgets/playback.dart';

/// Early warnings from the trained models, and the reasons behind each one.
class MaintenancePage extends StatefulWidget {
  const MaintenancePage(this.controller, this.api, {super.key});
  final DriveController controller;
  final Api api;

  @override
  State<MaintenancePage> createState() => _MaintenancePageState();
}

class _MaintenancePageState extends State<MaintenancePage> {
  String _system = 'cooling';
  int _horizon = 60;
  bool _picked = false;
  Explanation? _why;
  String? _error;
  String _asked = '';

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_refresh);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_refresh);
    super.dispose();
  }

  /// The system most worth looking at, unless the viewer has chosen one.
  void _choose(Drive d, int i) {
    if (_picked) return;
    double weight(SystemInsight s) => s.risk[60]![i] ?? 2;
    final systems = d.insights.systems.where((s) => s.risk.isNotEmpty);
    final top = systems.reduce((a, b) => weight(b) > weight(a) ? b : a);
    if (weight(top) > 0.05) _system = top.id;
  }

  void _refresh() {
    final c = widget.controller;
    final d = c.drive;
    if (!mounted || d == null || d.uploaded || !c.onScreen) return;
    final i = d.insights.at(c.t);
    if (i == null) return;
    _choose(d, i);
    // While playing, a new explanation every 15 s of driving is enough to follow.
    final t = c.playing ? d.insights.t[i] ~/ 15 * 15 : d.insights.t[i];
    final key = '${d.scenario} ${d.seed} $_system $t $_horizon';
    if (key == _asked) return;
    _asked = key;
    unawaited(
      widget.api
          .explain(d, _system, t, _horizon)
          .then(
            (e) {
              if (mounted && key == _asked) {
                setState(() {
                  _why = e;
                  _error = null;
                });
              }
            },
            onError: (Object e) {
              if (mounted && key == _asked) setState(() => _error = '$e');
            },
          ),
    );
  }

  void _set(VoidCallback change) {
    setState(change);
    _refresh();
  }

  @override
  Widget build(BuildContext context) => DriveScaffold(
    controller: widget.controller,
    title: 'Predictive maintenance',
    lead:
        'Machine learning estimates how likely an alarm is soon. It never raises or silences an '
        'alarm itself.',
    builder: (context, d) {
      final c = widget.controller;
      final p = Palette.of(context);
      final i = d.insights.at(c.t);
      final systems = d.insights.systems.where((s) => s.risk.isNotEmpty).toList();
      final s = d.insights.system(_system);
      return [
        Columns(
          minWidth: 200,
          max: 3,
          children: [
            for (final x in systems)
              _SystemCard(
                x,
                c.t,
                i,
                _horizon,
                selected: x.id == _system,
                onTap:
                    () => _set(() {
                      _system = x.id;
                      _picked = true;
                    }),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 16,
                runSpacing: 8,
                children: [
                  Text('${s.name} alarm risk', style: Theme.of(context).textTheme.titleLarge),
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 30, label: Text('30 s')),
                      ButtonSegment(value: 60, label: Text('60 s')),
                      ButtonSegment(value: 120, label: Text('2 min')),
                    ],
                    selected: {_horizon},
                    onSelectionChanged: (v) => _set(() => _horizon = v.first),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (i == null)
                const Text('Forecasts start after three minutes of driving.')
              else
                LineChart(
                  title: 'Chance of an alarm within the time above',
                  height: 170,
                  x: [for (final t in d.insights.t) t.toDouble()],
                  visible: i + 1,
                  minY: 0,
                  maxY: 1,
                  threshold: 0.5,
                  thresholdLabel: 'Early warning',
                  formatX: (v) => clock(v.round()),
                  formatY: (v) => '${(v * 100).round()}%',
                  marks: [
                    if (s.alarmT != null && s.alarmT! <= c.t)
                      ChartMark(max(0, d.insights.t.indexWhere((t) => t >= s.alarmT!)), p.critical),
                  ],
                  series: [
                    // Once the alarm fires the risk is no longer a forecast, so it holds at 100%.
                    ChartSeries('Risk', [for (final v in s.risk[_horizon]!) v ?? 1], p.expected),
                  ],
                ),
              if (i != null) ...[const SizedBox(height: 10), Text(_story(s, d, i))],
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (d.uploaded)
          const Panel(child: Text('Detailed reasons are only available for simulated drives.'))
        else if (_error != null)
          ErrorNotice(
            _error!,
            onRetry: () {
              _asked = '';
              _refresh();
            },
          )
        else if (_why != null)
          _Why(_why!),
        const SizedBox(height: 16),
        if (i != null) _MotorForecast(d, c.t, i),
        const SizedBox(height: 16),
        Text(
          'These models learned from simulated drives only, where faults are always one of four '
          'kinds. Remaining useful life is not estimated, because no simulated part wears out '
          'over months of use.',
          style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft),
        ),
      ];
    },
  );

  String _story(SystemInsight s, Drive d, int i) {
    final risks = s.risk[_horizon]!;
    var warned = -1;
    for (var k = 0; k <= i; k++) {
      if ((risks[k] ?? 0) >= 0.5) {
        warned = k;
        break;
      }
    }
    final alarm = s.alarmT;
    final fired = alarm != null && alarm <= widget.controller.t;
    if (fired && warned >= 0) {
      return 'The early warning came at ${clock(d.insights.t[warned])}, '
          '${clock(alarm - d.insights.t[warned])} before the physics alarm at ${clock(alarm)}.';
    }
    if (fired) return 'The physics alarm fired at ${clock(alarm)} with no early warning.';
    if (warned >= 0) {
      return 'Early warning since ${clock(d.insights.t[warned])}. No alarm yet, so this may '
          'still turn out to be nothing.';
    }
    return 'No early warning on this drive so far.';
  }
}

class _SystemCard extends StatelessWidget {
  const _SystemCard(
    this.s,
    this.t,
    this.i,
    this.horizon, {
    required this.selected,
    required this.onTap,
  });
  final SystemInsight s;
  final int t, horizon;
  final int? i;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final risk = i == null ? null : s.risk[horizon]![i!];
    final active = s.alarmT != null && s.alarmT! <= t;
    final (value, note, color) =
        i == null
            ? ('–', 'Learning this truck', p.inkSoft)
            : active || risk == null
            ? ('Active', 'Alarm at ${clock(s.alarmT ?? t)}', p.critical)
            : risk >= 0.5
            ? ('${(risk * 100).round()}%', 'Early warning', p.warning)
            : (risk < 0.01 ? '<1%' : '${(risk * 100).round()}%', 'No warning', p.good);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: p.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: selected ? p.good : p.line, width: 1.5),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.name, style: text.titleMedium),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w600,
                    fontFeatures: tabular,
                  ),
                ),
                Row(
                  children: [
                    Icon(
                      active
                          ? Icons.error
                          : (risk ?? 0) >= 0.5
                          ? Icons.warning_rounded
                          : Icons.check_circle,
                      size: 16,
                      color: color,
                    ),
                    const SizedBox(width: 6),
                    Text(note, style: text.bodySmall),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Why extends StatelessWidget {
  const _Why(this.e);
  final Explanation e;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final top = e.contributions.map((c) => c.effect.abs()).fold<double>(0.5, max);
    String number(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';
    return Columns(
      minWidth: 320,
      max: 2,
      children: [
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('What drives this forecast', style: text.titleLarge),
              const SizedBox(height: 4),
              Text(
                e.risk == null
                    ? e.note ?? ''
                    : 'At ${clock(e.t)}, when the risk was ${(e.risk! * 100).round()}%. Bars to '
                        'the right raise it, bars to the left lower it.',
                style: text.bodySmall!.copyWith(color: p.inkSoft),
              ),
              const SizedBox(height: 14),
              for (final c in e.contributions)
                Tooltip(
                  message:
                      'SHAP value ${c.effect.toStringAsFixed(2)}: how far this reading moved the '
                      'forecast from a typical moment, in log-odds.',
                  child: MergeSemantics(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(child: Text(c.label)),
                              Text(
                                '${number(c.value)} ${c.unit}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: tabular,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          _Diverging(c.effect / top, p),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                e.confirmed ? 'Confirmed by physics' : 'How sure is it?',
                style: text.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(
                e.confirmed
                    ? e.evidence ?? ''
                    : e.risk == null
                    ? 'No forecast yet.'
                    : e.observed == null
                    ? 'There were too few similar test cases to say.'
                    : 'When the model gave a risk near ${(e.risk! * 100).round()}% on test drives, an alarm followed '
                        '${(e.observed! * 100).round()}% of the time (${e.observedCount} cases).',
              ),
              const SizedBox(height: 16),
              Text('What else could it be?', style: text.titleMedium),
              for (final a in e.alternatives)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.help_outline, size: 17, color: p.inkSoft),
                      const SizedBox(width: 8),
                      Expanded(child: Text(a)),
                    ],
                  ),
                ),
              const SizedBox(height: 16),
              Text('Next step', style: text.titleMedium),
              const SizedBox(height: 4),
              Text(e.nextStep),
            ],
          ),
        ),
      ],
    );
  }
}

/// A bar from the centre line: right raises the risk, left lowers it.
class _Diverging extends StatelessWidget {
  const _Diverging(this.share, this.p);
  final double share;
  final Palette p;

  @override
  Widget build(BuildContext context) {
    Widget half(bool right) => Expanded(
      child: Align(
        alignment: right ? Alignment.centerLeft : Alignment.centerRight,
        child: FractionallySizedBox(
          widthFactor: right == share > 0 ? share.abs().clamp(0.01, 1) : 0,
          child: Container(
            height: 10,
            decoration: BoxDecoration(
              color: right ? p.measured : p.expected,
              borderRadius: BorderRadius.horizontal(
                left: Radius.circular(right ? 0 : 4),
                right: Radius.circular(right ? 4 : 0),
              ),
            ),
          ),
        ),
      ),
    );
    return Row(
      children: [half(false), Container(width: 1.5, height: 16, color: p.inkSoft), half(true)],
    );
  }
}

class _MotorForecast extends StatelessWidget {
  const _MotorForecast(this.d, this.t, this.i);
  final Drive d;
  final int t, i;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Motor temperature forecast', style: text.titleLarge),
          const SizedBox(height: 4),
          Text(
            'On test drives, 90% of forecasts were within the margin shown.',
            style: text.bodySmall!.copyWith(color: p.inkSoft),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 36,
            runSpacing: 14,
            children: [
              for (final (label, value, margin) in [
                ('Now', d.motor[t], null),
                for (final e in d.insights.forecast.entries)
                  ('In ${e.key} s', e.value.$1[i], e.value.$2),
              ])
                MergeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label, style: TextStyle(color: p.inkSoft)),
                      Text(
                        '${value.round()} °F',
                        style: text.titleLarge!.copyWith(fontFeatures: tabular),
                      ),
                      Text(
                        margin == null ? 'Measured' : '± ${margin.toStringAsFixed(1)}',
                        style: text.bodySmall!.copyWith(color: p.inkSoft),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
