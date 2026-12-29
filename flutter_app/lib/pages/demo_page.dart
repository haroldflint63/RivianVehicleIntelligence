import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../drive_controller.dart' show clock;
import '../mission.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/mission_globe.dart';
import '../widgets/mission_view.dart';

/// One minute that shows the whole platform: orbits, failover, fault detection and recovery.
class DemoPage extends StatefulWidget {
  const DemoPage(this.controller, this.api, {super.key, required this.go, required this.ask});
  final MissionController controller;
  final Api api;
  final void Function(String page) go;
  final void Function(String question) ask;

  @override
  State<DemoPage> createState() => _DemoPageState();
}

class _DemoPageState extends State<DemoPage> {
  @override
  void initState() {
    super.initState();
    final c = widget.controller;
    if (c.mission == null && !c.loading) unawaited(c.openPreset());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      final m = c.mission;
      return PageBody(
        title: 'Engineering demo',
        lead:
            'One truck, one minute. It loses cellular, moves to a satellite, catches a failing '
            'motor and gets every message home.',
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: m == null ? null : c.restart,
                icon: Icon(c.t == 0 ? Icons.play_arrow : Icons.replay, size: 20),
                label: Text(c.t == 0 ? 'Run Engineering Demo' : 'Run it again'),
              ),
              OutlinedButton.icon(
                onPressed: () => widget.go('lab'),
                icon: const Icon(Icons.science_outlined, size: 18),
                label: const Text('Change it in the Simulation Lab'),
              ),
              const SourceChip(
                'Simulated',
                tip:
                    'The truck, its links and the fault are simulated. Satellite positions are '
                    'calculated from published orbits saved with the project.',
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (c.error != null)
            ErrorNotice(c.error!, onRetry: () => unawaited(c.openPreset()))
          else if (m == null)
            const Loading('Preparing the demo')
          else
            ..._content(c, m),
        ],
      );
    },
  );

  List<Widget> _content(MissionController c, Mission m) {
    final done = c.steps[c.step].title == 'Final report';
    return [
      MissionBar(c, skip: true),
      const SizedBox(height: 16),
      LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 760;
          final globe = Panel(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 14),
            child: MissionGlobe(widget.api, c, height: wide ? 372 : 220),
          );
          final steps = _Steps(c, compact: !wide);
          if (!wide) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [steps, const SizedBox(height: 12), globe],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 326, child: steps),
              const SizedBox(width: 16),
              Expanded(child: globe),
            ],
          );
        },
      ),
      const SizedBox(height: 16),
      MissionReadings(m, c.t),
      if (done) ...[const SectionTitle('Final report'), MissionReport(m)],
      const SizedBox(height: 16),
      Panel(child: LinkLanes(m, c.t, onSeek: c.seek)),
      const SizedBox(height: 16),
      if (c.steps[c.step].title == 'What happened' || done) ...[
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('What happened', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              Text(m.explanation),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed:
                    () => widget.ask('Explain what happened to this truck and its connection.'),
                icon: const Icon(Icons.chat_bubble_outline, size: 17),
                label: const Text('Ask the copilot'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
      ],
      MissionEvents(c),
    ];
  }
}

/// The story so far. On a phone only the current step has its detail.
class _Steps extends StatelessWidget {
  const _Steps(this.c, {required this.compact});
  final MissionController c;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final now = c.step;
    final current = c.steps[now];
    if (compact) {
      return Panel(
        child: Semantics(
          liveRegion: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Step ${now + 1} of ${c.steps.length}',
                style: TextStyle(fontSize: 13, color: p.inkSoft),
              ),
              Text(current.title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(current.detail, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      );
    }
    return Panel(
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, s) in c.steps.indexed)
            Material(
              color: i == now ? p.raised : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => c.seek(s.t),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Icon(
                          i < now
                              ? Icons.check_circle
                              : i == now
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          size: 18,
                          color: i <= now ? p.good : p.inkSoft,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.title,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: i == now ? FontWeight.w600 : FontWeight.w400,
                                color: i <= now ? p.ink : p.inkSoft,
                              ),
                            ),
                            if (i == now && s.title != 'What happened')
                              Text(s.detail, style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        clock(s.t),
                        style: TextStyle(fontSize: 13, color: p.inkSoft, fontFeatures: tabular),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
