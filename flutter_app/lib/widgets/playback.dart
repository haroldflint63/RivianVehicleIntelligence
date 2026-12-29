import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../drive_controller.dart';
import '../theme.dart';
import 'common.dart';

/// Chooses the drive that every analysis page looks at.
class DrivePicker extends StatelessWidget {
  const DrivePicker(this.c, {super.key});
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
          key: ValueKey('${current?.id}${c.drive?.seed}'),
          width: 280,
          label: Text(c.drive?.uploaded ?? false ? 'Showing your file' : 'Drive'),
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
        if (c.drive != null)
          SourceChip(
            c.drive!.uploaded ? 'Your file' : 'Simulated',
            tip:
                c.drive!.uploaded
                    ? 'Readings from the file you chose. It is not stored.'
                    : 'Drive number ${c.drive!.seed} from the physics simulator. The same number '
                        'always gives the same drive.',
          ),
      ],
    );
  }
}

class PlaybackBar extends StatelessWidget {
  const PlaybackBar(this.c, {super.key});
  final DriveController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final d = c.drive!;
    final last = d.length - 1;
    final narrow = MediaQuery.sizeOf(context).width < 520;
    return Panel(
      padding: const EdgeInsets.fromLTRB(8, 4, 12, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: c.playing ? 'Pause' : 'Play',
            onPressed: c.playing ? c.pause : c.play,
            icon: Icon(c.playing ? Icons.pause : Icons.play_arrow),
          ),
          if (!narrow)
            IconButton(
              tooltip: 'Restart the drive',
              onPressed: c.restart,
              icon: const Icon(Icons.replay, size: 21),
            ),
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                Slider(
                  value: c.t.toDouble(),
                  max: last.toDouble(),
                  semanticFormatterCallback: (v) => clock(v.round()),
                  onChanged: (v) => c.seek(v.round()),
                ),
                // Marks on the timeline where alerts have already been raised.
                Positioned.fill(
                  child: IgnorePointer(
                    child: LayoutBuilder(
                      builder:
                          (context, box) => Stack(
                            children: [
                              for (final e in c.events)
                                Positioned(
                                  left: 24 + (box.maxWidth - 48) * e.t / last - 1.5,
                                  top: box.maxHeight / 2 - 10,
                                  child: Container(
                                    width: 3,
                                    height: 20,
                                    decoration: BoxDecoration(
                                      color: p.severity(e.severity),
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                    ),
                  ),
                ),
              ],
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

/// Shared frame for pages about the current drive: loading, errors, picker and playback.
class DriveScaffold extends StatelessWidget {
  const DriveScaffold({
    super.key,
    required this.controller,
    required this.title,
    required this.lead,
    required this.builder,
    this.trailing,
    this.action,
  });
  final DriveController controller;
  final String title, lead;
  final Widget? trailing;

  /// Shown beside the drive picker.
  final Widget? action;
  final List<Widget> Function(BuildContext, Drive) builder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller;
      final d = c.drive;
      return PageBody(
        title: title,
        lead: lead,
        trailing: trailing,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [if (action != null) action!, if (c.scenarios.isNotEmpty) DrivePicker(c)],
          ),
          const SizedBox(height: 16),
          if (c.error != null) ...[
            ErrorNotice(c.error!, onRetry: () => unawaited(c.start())),
            const SizedBox(height: 16),
          ],
          if (d == null)
            if (c.error == null) const Loading('Loading the drive') else const SizedBox()
          else ...[PlaybackBar(c), const SizedBox(height: 16), ...builder(context, d)],
        ],
      );
    },
  );
}
