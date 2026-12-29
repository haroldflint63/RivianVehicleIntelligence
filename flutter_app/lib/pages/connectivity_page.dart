import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../live_controller.dart';
import '../theme.dart';
import '../widgets/chart_view.dart';
import '../widgets/common.dart';
import '../widgets/line_chart.dart';
import '../widgets/mission_view.dart';

double _n(Object? v) => (v! as num).toDouble();

int _rank(List<int> sorted, double q) => sorted[(q * (sorted.length - 1)).round()];

/// How well the connection side works, with measured and simulated numbers kept apart.
class ConnectivityPage extends StatefulWidget {
  const ConnectivityPage(this.api, this.live, {super.key});
  final Api api;
  final LiveController live;

  @override
  State<ConnectivityPage> createState() => _ConnectivityPageState();
}

class _ConnectivityPageState extends State<ConnectivityPage> {
  late Future<Json> _report = widget.api.connectivity();

  @override
  Widget build(BuildContext context) => PageBody(
    title: 'Connectivity Analytics',
    lead: 'What was measured, what was simulated, and how often the outage prediction is right.',
    children: [
      _Measured(widget.api, widget.live),
      FutureBuilder(
        future: _report,
        builder:
            (context, snap) =>
                snap.hasError
                    ? Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: ErrorNotice(
                        '${snap.error}',
                        onRetry: () => setState(() => _report = widget.api.connectivity()),
                      ),
                    )
                    : snap.hasData
                    ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _Load(snap.data!['load'] as Json?),
                        _Policies(snap.data!['policies'] as Json),
                        _Prediction(snap.data!['outage_model'] as Json),
                      ],
                    )
                    : const Padding(
                      padding: EdgeInsets.only(top: 16),
                      child: Loading('Loading results'),
                    ),
      ),
    ],
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.chip);
  final String title;
  final Widget chip;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: SectionTitle(title)),
      Padding(padding: const EdgeInsets.only(top: 16), child: chip),
    ],
  );
}

/// Timed in this browser, just now.
class _Measured extends StatefulWidget {
  const _Measured(this.api, this.live);
  final Api api;
  final LiveController live;

  @override
  State<_Measured> createState() => _MeasuredState();
}

class _MeasuredState extends State<_Measured> {
  static const _tries = 12;
  List<int> _times = [];
  bool _busy = false;
  Timer? _first;
  String? _error;

  @override
  void initState() {
    super.initState();
    // The first moments of a page are busy, and would be timed as if the server were slow.
    _first = Timer(const Duration(seconds: 2), () => unawaited(_measure()));
  }

  @override
  void dispose() {
    _first?.cancel();
    super.dispose();
  }

  Future<void> _measure() async {
    setState(() {
      _busy = true;
      _error = null;
      _times = [];
    });
    try {
      for (var i = 0; i < _tries; i++) {
        final watch = Stopwatch()..start();
        await widget.api.health();
        if (!mounted) return;
        setState(() => _times = [..._times, watch.elapsedMilliseconds]);
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.live,
    builder: (context, _) {
      final live = widget.live;
      final api = [..._times]..sort();
      final pings = [...live.pings]..sort();
      final since = live.since;
      final open = since == null ? 0.0 : DateTime.now().difference(since).inMilliseconds / 1000;
      final status = switch (live.status) {
        LiveStatus.live => 'Connected',
        LiveStatus.connecting => 'Connecting',
        LiveStatus.reconnecting => 'Reconnecting',
        LiveStatus.offline => 'Offline',
        LiveStatus.finished => 'Finished',
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Measured from this browser',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              const SourceChip(
                'Measured now',
                real: true,
                tip: 'Timed on your device over your own connection, including the network.',
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_error != null) ...[ErrorNotice(_error!), const SizedBox(height: 12)],
          Columns(
            minWidth: 170,
            children: [
              Reading(
                label: 'API answer, typical',
                value: api.isEmpty ? '–' : '${_rank(api, 0.5)}',
                unit: 'ms',
                note: '${api.length} of $_tries requests',
              ),
              Reading(
                label: 'API answer, slowest 5%',
                value: api.length < _tries ? '–' : '${_rank(api, 0.95)}',
                unit: 'ms',
                note: 'P95 of $_tries requests',
              ),
              Reading(
                label: 'WebSocket round trip',
                value: pings.isEmpty ? '–' : '${_rank(pings, 0.5)}',
                unit: 'ms',
                note:
                    pings.isEmpty
                        ? status
                        : '$status, ${pings.length} ${pings.length == 1 ? 'ping' : 'pings'}',
              ),
              Reading(
                label: 'Live frames',
                value: open < 3 ? '–' : (live.frames / open).toStringAsFixed(1),
                unit: 'per s',
                note: '12 trucks in each, ${live.reconnects} reconnects',
              ),
            ],
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : () => unawaited(_measure()),
              icon: const Icon(Icons.speed_outlined, size: 18),
              label: Text(_busy ? 'Measuring' : 'Measure again'),
            ),
          ),
        ],
      );
    },
  );
}

class _Load extends StatelessWidget {
  const _Load(this.report);
  final Json? report;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = report;
    if (r == null) return const SizedBox();
    final runs = (r['runs'] as List).cast<Json>();
    final e = r['environment'] as Json;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Heading(
          'MQTT load test',
          SourceChip(
            'Measured',
            real: true,
            tip: 'Real messages through a real broker and database on one machine.',
          ),
        ),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DataGrid(
                const ['Vehicles', 'Messages', 'Per second', 'Lost', 'P50', 'P95', 'P99'],
                [
                  for (final x in runs)
                    [
                      '${x['vehicles']}',
                      '${x['sent']}',
                      '${_n(x['messages_per_s']).round()}',
                      '${x['lost']}',
                      for (final q in const ['p50', 'p95', 'p99'])
                        '${_n((x['latency_ms_always_connected'] as Json)[q]).round()} ms',
                    ],
                ],
                phone: const [0, 3, 4, 5, 6],
              ),
              const SizedBox(height: 10),
              Text(
                'From sending a reading to its confirmation after the database commit. '
                '${e['machine']}, ${e['cpus']} processors, ${e['broker']}, '
                '${(r['measured_at'] as String).split('T').first}. One truck in ten was cut off for '
                'three seconds; the times are for the others. Trucks, broker and database shared '
                'one machine, so no real network is included.',
                style: TextStyle(fontSize: 13, color: p.inkSoft),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Policies extends StatelessWidget {
  const _Policies(this.r);
  final Json r;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final rows = (r['policies'] as List).cast<Json>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(
          'Choosing a link',
          SourceChip(
            'Simulated',
            tip: '${r['drives']} simulated drives over ${r['missions']} roads.',
          ),
        ),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${r['drives']} drives, each repeated with four ways to choose',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              DataGrid(
                const [
                  'Way of choosing',
                  'Mean time offline',
                  'Never offline',
                  'Alert wait',
                  'Radio power',
                  'Lost',
                ],
                [
                  for (final x in rows)
                    [
                      x['name'] as String,
                      waitTime(_n(x['offline_s'])),
                      '${x['drives_never_offline']} drives',
                      waitTime(_n(x['critical_longest_wait_s'])),
                      '${_n(x['average_watts']).round()} W',
                      '${x['dropped']}',
                    ],
                ],
                strong: rows.length - 1,
              ),
              const SizedBox(height: 10),
              Text(
                'The satellite does most of the work. Prediction adds a little: it shortened the '
                'time offline on ${r['prediction_helped']} drives and lengthened it on '
                '${r['prediction_hurt']}. It costs power, because the terminal is on more often.',
                style: TextStyle(fontSize: 13, color: p.inkSoft),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Prediction extends StatefulWidget {
  const _Prediction(this.r);
  final Json r;

  @override
  State<_Prediction> createState() => _PredictionState();
}

class _PredictionState extends State<_Prediction> {
  bool _unseen = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final soft = text.bodySmall!.copyWith(color: p.inkSoft);
    final r = widget.r;
    final app = r['in_app'] as Json;
    final roads = r['roads'] as Json;
    final models = r[_unseen ? 'unseen_road' : 'models'] as Json;
    final cm = (app['confusion'] as List).cast<List<dynamic>>();
    final bins = (r['reliability'] as List).cast<Json>();
    final importance = (r['importance'] as Json).entries.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Heading(
          'Predicting a lost connection',
          SourceChip('Simulated', tip: 'Trained and scored on simulated roads only.'),
        ),
        Columns(
          minWidth: 170,
          children: [
            Reading(
              label: 'Outages announced',
              value: '${app['outages_announced']}',
              unit: 'of ${app['outages']}',
              note: 'Within the minute before',
            ),
            Reading(
              label: 'Warning time',
              value: '${_n(app['median_lead_s']).round()}',
              unit: 's',
              note: 'Typical, before the loss',
            ),
            Reading(
              label: 'False warnings',
              value: _n(app['false_warnings_per_hour']).toStringAsFixed(1),
              unit: 'per hour',
              note: 'At the 50% setting in use',
            ),
            Reading(
              label: 'Precision',
              value: pct(_n(app['precision'])),
              note: 'Recall ${pct(_n(app['recall']))}, F1 ${_n(app['f1']).toStringAsFixed(2)}',
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          'Recall counts every second of the minute before a loss. The model often speaks up only '
          'in the last 20 seconds, so it misses many of those seconds but few of the outages.',
          style: soft,
        ),
        const SizedBox(height: 12),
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
                  Text('Four ways to predict', style: text.titleMedium),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(value: false, label: Text('${roads['test']} test roads')),
                      const ButtonSegment(value: true, label: Text('Unseen canyon')),
                    ],
                    selected: {_unseen},
                    onSelectionChanged: (v) => setState(() => _unseen = v.first),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              DataGrid(
                const ['Method', 'PR-AUC', 'Precision', 'Recall', 'F1', 'False per hour', 'Lead'],
                [
                  for (final e in models.entries)
                    [
                      e.key,
                      _n((e.value as Json)['pr_auc']).toStringAsFixed(2),
                      _n((e.value as Json)['precision']).toStringAsFixed(2),
                      _n((e.value as Json)['recall']).toStringAsFixed(2),
                      _n((e.value as Json)['f1']).toStringAsFixed(2),
                      _n((e.value as Json)['false_warnings_per_hour']).toStringAsFixed(1),
                      '${_n((e.value as Json)['median_lead_s']).round()} s',
                    ],
                ],
                strong: models.length - 1,
              ),
              const SizedBox(height: 10),
              Text(
                'The app uses XGBoost, but it is only slightly better than logistic regression. '
                'Each method was tuned to at most ${_n(r['false_warning_budget_per_hour']).round()} '
                'false warnings an hour on ${roads['calibration']} separate roads. All of them '
                'learned from ${roads['train']} others.',
                style: soft,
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
                title: 'When it says 60%, does it happen 60% of the time?',
                height: 210,
                x: [for (final b in bins) _n(b['predicted'])],
                formatX: pct,
                formatY: pct,
                minY: 0,
                maxY: 1,
                series: [
                  ChartSeries('Observed', [for (final b in bins) _n(b['observed'])], p.measured),
                  ChartSeries(
                    'Perfect',
                    [for (final b in bins) _n(b['predicted'])],
                    p.inkSoft,
                    width: 1,
                  ),
                ],
              ),
            ),
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('What it looks at', style: text.titleMedium),
                  const SizedBox(height: 10),
                  RankedBars([
                    for (final e in importance.take(6))
                      (e.key, _n(e.value), _n(e.value).toStringAsFixed(2)),
                  ]),
                  Text('Average effect on the prediction, in log-odds.', style: soft),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Every second of the test roads', style: text.titleMedium),
              DataGrid(
                const ['', 'No warning', 'Warning'],
                [
                  ['Cellular held', '${cm[0][0]}', '${cm[0][1]}'],
                  ['Lost within 60 s', '${cm[1][0]}', '${cm[1][1]}'],
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'All of this is simulation. Real radio is messier, so expect worse results on a '
                'real road until the model is trained on real drives.',
                style: soft,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
