import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/chart_view.dart';
import '../widgets/common.dart';
import 'accuracy_page.dart';

/// Measured results for both halves of the system: the physics alarms and the early warnings.
class ModelsPage extends StatefulWidget {
  const ModelsPage(this.api, {super.key});
  final Api api;

  @override
  State<ModelsPage> createState() => _ModelsPageState();
}

class _ModelsPageState extends State<ModelsPage> {
  late Future<Json> _models = widget.api.models();
  late Future<Benchmark> _benchmark = widget.api.benchmark();
  bool _early = false;

  @override
  Widget build(BuildContext context) => PageBody(
    title: 'Model performance',
    lead:
        'The simulator knows exactly what it broke and when, so every result can be graded. All '
        'scores come from drives that were never used for tuning.',
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: false, label: Text('Physics alarms')),
            ButtonSegment(value: true, label: Text('Early warnings (ML)')),
          ],
          selected: {_early},
          onSelectionChanged: (v) => setState(() => _early = v.first),
        ),
      ),
      const SizedBox(height: 20),
      if (_early)
        FutureBuilder(
          future: _models,
          builder:
              (context, snap) =>
                  snap.hasError
                      ? ErrorNotice(
                        '${snap.error}',
                        onRetry: () => setState(() => _models = widget.api.models()),
                      )
                      : snap.hasData
                      ? _Experiments(snap.data!)
                      : const Loading('Loading results'),
        )
      else
        FutureBuilder(
          future: _benchmark,
          builder:
              (context, snap) =>
                  snap.hasError
                      ? ErrorNotice(
                        '${snap.error}',
                        onRetry: () => setState(() => _benchmark = widget.api.benchmark()),
                      )
                      : snap.hasData
                      ? BenchmarkResults(snap.data!)
                      : const Loading('Loading results'),
        ),
    ],
  );
}

class _Experiments extends StatefulWidget {
  const _Experiments(this.report);
  final Json report;

  @override
  State<_Experiments> createState() => _ExperimentsState();
}

class _ExperimentsState extends State<_Experiments> {
  static const _systems = {'cooling': 'Motor cooling', 'tire': 'Tires', 'battery': 'Battery'};
  String _system = 'battery';
  int _horizon = 60;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final soft = text.bodyMedium!.copyWith(color: p.inkSoft);
    final r = widget.report;
    final a = ((r['alarms'] as Json)[_system] as Json)['$_horizon'] as Json;
    final models = (a['models'] as Json).cast<String, dynamic>();
    final app = a['in_app'] as Json;
    final drives = r['drives'] as Json;
    final labels = r['labels'] as Json;
    final best = models.entries.reduce(
      (x, y) => ((y.value as Json)['pr_auc'] as num) > ((x.value as Json)['pr_auc'] as num) ? y : x,
    );
    String two(Object? v) => (v! as num).toStringAsFixed(2);
    String pct(Object? v) => '${((v! as num) * 100).round()}%';
    final cm = (app['confusion'] as List).cast<List<dynamic>>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Text(
            'Four methods tried to predict each physics alarm before it fired. They learned from '
            '${drives['train']} drives, were calibrated on ${drives['calibration']} and scored on '
            '${drives['test']} others, each a different simulated truck.',
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: [
                for (final e in _systems.entries) ButtonSegment(value: e.key, label: Text(e.value)),
              ],
              selected: {_system},
              onSelectionChanged: (v) => setState(() => _system = v.first),
            ),
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 30, label: Text('30 s')),
                ButtonSegment(value: 60, label: Text('60 s')),
                ButtonSegment(value: 120, label: Text('2 min')),
              ],
              selected: {_horizon},
              onSelectionChanged: (v) => setState(() => _horizon = v.first),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Columns(
          minWidth: 300,
          max: 2,
          children: [
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Which method ranks risk best?', style: text.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'Average precision (PR-AUC), where 1 is perfect. Guessing would score '
                    '${two(a['positive_share'])}.',
                    style: text.bodySmall!.copyWith(color: p.inkSoft),
                  ),
                  const SizedBox(height: 12),
                  RankedBars([
                    for (final m in models.entries)
                      (
                        m.key,
                        ((m.value as Json)['pr_auc'] as num).toDouble(),
                        ((m.value as Json)['pr_auc'] as num).toStringAsFixed(3),
                      ),
                  ]),
                  Text(
                    best.key == 'XGBoost'
                        ? 'XGBoost is best here, and is the one the app uses.'
                        : '${best.key} is slightly better here. The app uses XGBoost throughout, '
                            'because it leads where prediction is hardest.',
                    style: text.bodySmall,
                  ),
                ],
              ),
            ),
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('What the app does with it', style: text.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'It warns once an alarm is more likely than not.',
                    style: text.bodySmall!.copyWith(color: p.inkSoft),
                  ),
                  const SizedBox(height: 12),
                  for (final (label, value) in [
                    (
                      'Warned before the alarm',
                      '${app['warned_early']} of ${app['alarmed_drives']}',
                    ),
                    ('Typical head start', '${(app['median_lead_s'] as num?)?.round() ?? '–'} s'),
                    ('False warnings per hour', '${app['false_warnings_per_hour']}'),
                    (
                      'Faults caught that physics missed',
                      '${app['warned_when_physics_stayed_silent']} of '
                          '${(app['faulty_drives'] as int) - (app['alarmed_drives'] as int)}',
                    ),
                  ])
                    MergeSemantics(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          children: [
                            Expanded(child: Text(label)),
                            Text(
                              value,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontFeatures: tabular,
                              ),
                            ),
                          ],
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
                  Text('Can the percentages be trusted?', style: text.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'Good percentages match what really happened. Each row is a group of similar '
                    'forecasts.',
                    style: text.bodySmall!.copyWith(color: p.inkSoft),
                  ),
                  const SizedBox(height: 10),
                  DataRowLine(const ['Forecast', 'Happened', 'Moments'], head: true),
                  for (final b in (a['reliability'] as List).cast<Json>())
                    DataRowLine([pct(b['predicted']), pct(b['observed']), '${b['n']}']),
                ],
              ),
            ),
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('What it pays attention to', style: text.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'Average effect of each reading on the forecast (mean SHAP value).',
                    style: text.bodySmall!.copyWith(color: p.inkSoft),
                  ),
                  const SizedBox(height: 12),
                  RankedBars([
                    for (final e in (a['importance'] as Json).entries.take(5))
                      (
                        labels[e.key] as String? ?? e.key,
                        (e.value as num).toDouble(),
                        two(e.value),
                      ),
                  ]),
                ],
              ),
            ),
          ],
        ),
        const SectionTitle('Every score'),
        Panel(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingTextStyle: TextStyle(fontFamily: 'Barlow', fontSize: 13, color: p.inkSoft),
              dataTextStyle: TextStyle(
                fontFamily: 'Barlow',
                fontSize: 15,
                color: p.ink,
                fontFeatures: tabular,
              ),
              columnSpacing: 26,
              columns: [
                for (final (label, tip) in const [
                  ('Method', ''),
                  ('PR-AUC', 'Ranking quality when alarms are rare. 1 is perfect.'),
                  ('ROC-AUC', 'Chance a risky moment outranks a safe one.'),
                  ('Precision', 'Share of warned moments that were followed by an alarm.'),
                  ('Recall', 'Share of moments before an alarm that were warned about.'),
                  ('F1', 'Balance of precision and recall.'),
                  ('Head start', 'Median time between the warning and the alarm.'),
                  ('False / hour', 'Wrong warnings per hour of driving.'),
                ])
                  DataColumn(label: Text(label), tooltip: tip.isEmpty ? null : tip),
              ],
              rows: [
                for (final (name, m) in [
                  ...models.entries.map((e) => (e.key, e.value as Json)),
                  ('XGBoost, as used in the app', app),
                ])
                  DataRow(
                    cells: [
                      DataCell(Text(name)),
                      for (final k in ['pr_auc', 'roc_auc', 'precision', 'recall', 'f1'])
                        DataCell(Text(two(m[k]))),
                      DataCell(
                        Text(
                          m['median_lead_s'] == null
                              ? '–'
                              : '${(m['median_lead_s'] as num).round()} s',
                        ),
                      ),
                      DataCell(Text('${m['false_warnings_per_hour']}')),
                    ],
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'The first four rows each use the most sensitive setting that stayed near '
          '${r['false_warning_budget_per_hour']} false warnings an hour on the calibration drives.',
          style: text.bodySmall!.copyWith(color: p.inkSoft),
        ),
        const SizedBox(height: 16),
        Columns(
          minWidth: 300,
          max: 2,
          children: [
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Right and wrong, moment by moment', style: text.titleMedium),
                  const SizedBox(height: 10),
                  const DataRowLine(['', 'Warned', 'Stayed quiet'], head: true),
                  DataRowLine(['Alarm followed', '${cm[1][1]}', '${cm[1][0]}']),
                  DataRowLine(['No alarm', '${cm[0][1]}', '${cm[0][0]}']),
                ],
              ),
            ),
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Forecast error, on average', style: text.titleMedium),
                  const SizedBox(height: 10),
                  const DataRowLine(['Forecast', 'XGBoost', 'No change'], head: true),
                  for (final (key, label) in const [
                    ('temp_30', 'Motor in 30 s'),
                    ('temp_60', 'Motor in 60 s'),
                    ('temp_120', 'Motor in 2 min'),
                    ('power_120', 'Power, next 2 min'),
                  ])
                    if ((r['forecasts'] as Json)[key] case {
                      'unit': final String unit,
                      'models': {
                        'XGBoost': {'mae': final num ours},
                        'Assume no change': {'mae': final num naive},
                      },
                    })
                      DataRowLine([label, '$ours $unit', '$naive $unit']),
                ],
              ),
            ),
          ],
        ),
        const SectionTitle('What this does not prove'),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Text(
            'Everything here was learned from and tested on simulated drives, with four kinds of '
            'fault. A real truck fails in more ways, so these scores would be lower on the road. '
            'For slow leaks and cooling faults, a simple trend line is nearly as good as XGBoost. '
            'The gain is mostly in battery faults, where the signal is noisy.',
            style: soft,
          ),
        ),
      ],
    );
  }
}

/// A small table row: name on the left, numbers on the right.
class DataRowLine extends StatelessWidget {
  const DataRowLine(this.cells, {super.key, this.head = false});
  final List<String> cells;
  final bool head;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            for (final (i, c) in cells.indexed)
              Expanded(
                flex: i == 0 ? 4 : 3,
                child: Text(
                  c,
                  textAlign: i == 0 ? TextAlign.left : TextAlign.right,
                  style: TextStyle(
                    fontSize: head ? 13 : 15,
                    color: head ? p.inkSoft : p.ink,
                    fontFeatures: tabular,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
