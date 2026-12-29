import 'package:flutter/material.dart';

import '../api.dart';
import '../platform/platform.dart';
import '../settings.dart';
import '../theme.dart';
import '../widgets/common.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage(this.settings, this.api, {super.key});
  final AppSettings settings;
  final Api api;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late Future<Json> _health = widget.api.health();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final s = widget.settings;
    return ListenableBuilder(
      listenable: s,
      builder:
          (context, _) => PageBody(
            title: 'Settings',
            lead: 'Saved in this browser only. There is no account.',
            children: [
              Columns(
                minWidth: 300,
                max: 2,
                children: [
                  Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Appearance', style: text.titleMedium),
                        const SizedBox(height: 12),
                        SegmentedButton<ThemeMode>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: ThemeMode.dark, label: Text('Dark')),
                            ButtonSegment(value: ThemeMode.light, label: Text('Light')),
                            ButtonSegment(value: ThemeMode.system, label: Text('Automatic')),
                          ],
                          selected: {s.theme},
                          onSelectionChanged: (v) => s.setTheme(v.first),
                        ),
                      ],
                    ),
                  ),
                  Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Copilot answers', style: text.titleMedium),
                        const SizedBox(height: 12),
                        SegmentedButton<bool>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: false, label: Text('Plain')),
                            ButtonSegment(value: true, label: Text('Engineer')),
                          ],
                          selected: {s.engineer},
                          onSelectionChanged: (v) => s.setEngineer(v.first),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          s.engineer
                              ? 'Technical terms, residuals and thresholds.'
                              : 'Everyday words, for someone who just drives the truck.',
                          style: text.bodySmall!.copyWith(color: p.inkSoft),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SectionTitle('Where the data comes from'),
              Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const _Source(
                      'Truck telemetry, faults and weather during a drive',
                      'A physics simulator in this project. No real truck is connected.',
                    ),
                    const _Source(
                      'Routes, elevation and trip weather',
                      'OSRM on OpenStreetMap roads, and Open-Meteo forecasts.',
                      real: true,
                    ),
                    const _Source('Recalls and complaints', 'NHTSA public records.', real: true),
                    FutureBuilder(
                      future: _health,
                      builder: (context, snap) {
                        if (snap.hasError) {
                          return ErrorNotice(
                            'Could not check the server. ${snap.error}',
                            onRetry: () => setState(() => _health = widget.api.health()),
                          );
                        }
                        final h = snap.data;
                        return Column(
                          children: [
                            _Source(
                              'Fast chargers',
                              h == null
                                  ? 'Checking'
                                  : '${h['chargers']} US stations from the Department of Energy, '
                                      'as of ${h['charger_data_updated']}.',
                              real: true,
                            ),
                            _Source(
                              'Copilot',
                              h == null
                                  ? 'Checking'
                                  : h['copilot_model'] == true
                                  ? 'An open model running on Groq. The key stays on the server.'
                                  : 'No AI key is set, so answers come straight from the data.',
                              real: true,
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SectionTitle('Privacy'),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Text(
                  'Questions go to this server and then to Groq to be answered. They are not saved '
                  'here. Files you open are analyzed and discarded. '
                  '${canListen ? 'The microphone is used only while you hold a voice question open, '
                          'and your browser may send that audio to its maker to turn it into text.' : 'This browser has no speech recognition, so voice questions are hidden.'}',
                ),
              ),
              const SectionTitle('About'),
              const Text(
                'An independent student project. Not affiliated with or endorsed by Rivian.',
              ),
            ],
          ),
    );
  }
}

class _Source extends StatelessWidget {
  const _Source(this.title, this.detail, {this.real = false});
  final String title, detail;
  final bool real;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 104,
            child: Align(
              alignment: Alignment.topLeft,
              child: SourceChip(real ? 'Real' : 'Simulated', real: real),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                Text(detail, style: TextStyle(color: Palette.of(context).inkSoft)),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
