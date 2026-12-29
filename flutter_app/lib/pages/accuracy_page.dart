import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/common.dart';

class AccuracyPage extends StatefulWidget {
  const AccuracyPage(this.api, {super.key});
  final Api api;

  @override
  State<AccuracyPage> createState() => _AccuracyPageState();
}

class _AccuracyPageState extends State<AccuracyPage> {
  late Future<Benchmark> _data = widget.api.benchmark();

  @override
  Widget build(BuildContext context) => PageBody(
    title: 'How accurate is it?',
    lead:
        'The simulator knows exactly what it broke and when, so every detector can be graded. '
        'These drives were never used for tuning.',
    children: [
      FutureBuilder(
        future: _data,
        builder: (context, snap) {
          if (snap.hasError) {
            return ErrorNotice(
              '${snap.error}',
              onRetry: () => setState(() => _data = widget.api.benchmark()),
            );
          }
          if (!snap.hasData) return const Loading('Loading results');
          return _Results(snap.data!);
        },
      ),
    ],
  );
}

class _Results extends StatelessWidget {
  const _Results(this.b);
  final Benchmark b;

  static String _pct(int a, int n) => '${(a / n * 100).round()}%';

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final ours = b.physics, old = b.baseline;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Columns(
          minWidth: 300,
          max: 2,
          children: [
            _Compare(
              'Faults correctly named',
              'Out of ${ours.faults} broken drives',
              _pct(ours.identified, ours.faults),
              _pct(old.identified, old.faults),
              ours.identified / ours.faults,
              old.identified / old.faults,
            ),
            _Compare(
              'False alarms per hour',
              'Lower is better',
              '${ours.falseAlarmsPerHour}',
              '${old.falseAlarmsPerHour}',
              ours.falseAlarmsPerHour / old.falseAlarmsPerHour,
              1,
            ),
          ],
        ),
        const SizedBox(height: 16),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: const Text(
            'The first version of this project flagged any sudden change in motor temperature. '
            'It alarmed on every healthy drive and could only ever blame the motor. The current '
            'version models the motor, battery and tires, and alarms when a sensor disagrees '
            'with the model.',
          ),
        ),
        const SectionTitle('Current detectors, by drive'),
        Panel(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              _row(context, const ['Drive', 'Named', 'False alarms', 'Typical delay'], head: true),
              for (final s in ours.scenarios) ...[
                const Divider(),
                _row(context, [
                  s.name,
                  s.faulty ? '${s.identified} of ${s.drives}' : 'healthy',
                  '${s.falseAlarmDrives} of ${s.drives}',
                  switch (s.delay) {
                    null => '',
                    < 1 => 'instant',
                    < 90 => '${s.delay!.round()} s',
                    _ => '${(s.delay! / 60).toStringAsFixed(1)} min',
                  },
                ]),
              ],
            ],
          ),
        ),
        const SectionTitle('The trade-off for cooling faults'),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: const Text(
            'A more sensitive alarm finds milder cooling faults but bothers healthy drivers. '
            'The marked setting is the one in use. Drivers learn to ignore alarms that are '
            'often wrong, so it favors fewer false alarms.',
          ),
        ),
        const SizedBox(height: 12),
        Panel(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              _row(context, const [
                'Tolerated gap',
                'Faults found',
                'False alarms / h',
              ], head: true),
              for (final o in b.points) ...[
                const Divider(),
                _row(context, [
                  '${(o.slack * 9 / 5).toStringAsFixed(1)} °F${o.slack == 5 ? '  (in use)' : ''}',
                  _pct(o.identified, o.faults),
                  '${o.falseAlarmsPerHour}',
                ], bold: o.slack == 5),
              ],
            ],
          ),
        ),
        const SectionTitle('What this does not prove'),
        Text(
          'All of this is simulated. The simulated trucks vary from the model the detectors use, '
          'and the sensors are noisy, but both share the same physics equations. Real vehicle '
          'data would be harder, and these thresholds would need retuning.',
          style: text.bodyMedium!.copyWith(color: p.inkSoft),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, List<String> cells, {bool head = false, bool bold = false}) {
    final p = Palette.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return MergeSemantics(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: narrow ? 12 : 18, vertical: 10),
        child: Row(
          children: [
            for (final (i, c) in cells.indexed)
              Expanded(
                flex: i == 0 ? 5 : 3,
                child: Text(
                  c,
                  textAlign: i == 0 ? TextAlign.left : TextAlign.right,
                  style: TextStyle(
                    fontSize: head || narrow ? 13 : 15,
                    color: head ? p.inkSoft : p.ink,
                    fontWeight: bold ? FontWeight.w600 : null,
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

class _Compare extends StatelessWidget {
  const _Compare(this.title, this.note, this.now, this.before, this.nowShare, this.beforeShare);
  final String title, note, now, before;
  final double nowShare, beforeShare;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    Widget bar(String label, String value, double share, Color color) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(label)),
                Text(value, style: text.titleLarge!.copyWith(fontFeatures: tabular)),
              ],
            ),
            const SizedBox(height: 4),
            FractionallySizedBox(
              widthFactor: share.clamp(0.006, 1.0),
              child: Container(
                height: 12,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: text.titleMedium),
          Text(note, style: text.bodySmall!.copyWith(color: p.inkSoft)),
          bar('Current version', now, nowShare, p.expected),
          bar('First version', before, beforeShare, p.inkSoft),
        ],
      ),
    );
  }
}
