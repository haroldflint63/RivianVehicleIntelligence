import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../api.dart';
import '../drive_controller.dart';
import '../platform/platform.dart';
import '../theme.dart';
import '../twin/components.dart';
import '../twin/twin_view.dart';
import '../widgets/common.dart';
import '../widgets/playback.dart';

/// The whole truck at a glance. Every card opens the page with the detail behind it.
class OverviewPage extends StatefulWidget {
  const OverviewPage(
    this.controller,
    this.api, {
    super.key,
    required this.go,
    required this.ask,
    required this.runDemo,
  });
  final DriveController controller;
  final Api api;
  final void Function(String page) go;
  final void Function(String question) ask;
  final VoidCallback runDemo;

  @override
  State<OverviewPage> createState() => _OverviewPageState();
}

class _OverviewPageState extends State<OverviewPage> {
  String? _part;

  @override
  Widget build(BuildContext context) => DriveScaffold(
    controller: widget.controller,
    title: 'Overview',
    lead: 'Pick a drive and watch the truck work out what is wrong, often before the alarm.',
    action: FilledButton.icon(
      onPressed: widget.runDemo,
      icon: const Icon(Icons.play_arrow, size: 20),
      label: const Text('Run Engineering Demo'),
    ),
    builder: (context, d) {
      final c = widget.controller;
      final state = TwinState(d, c.t);
      final i = d.insights.at(c.t);
      return [
        LayoutBuilder(
          builder: (context, box) {
            final twin = Panel(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 14),
              child: TwinView(
                state: state,
                selected: _part,
                height: box.maxWidth < 760 ? 220 : 420,
                onSelect: (id) => setState(() => _part = id),
              ),
            );
            final side = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Health(d, i, () => widget.go('diagnostics')),
                const SizedBox(height: 16),
                if (_part != null)
                  PartDetail(state: state, partId: _part!)
                else
                  _Summary(c, d, widget.ask),
                const SizedBox(height: 16),
                _Forecast(d, i, () => widget.go('maintenance')),
              ],
            );
            if (box.maxWidth < 760) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [twin, const SizedBox(height: 16), side],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 8, child: twin),
                const SizedBox(width: 16),
                Expanded(flex: 5, child: side),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        PartPicker(state: state, selected: _part, onSelect: (id) => setState(() => _part = id)),
        const SizedBox(height: 16),
        _Readings(d, c.t, widget.go),
        const SizedBox(height: 16),
        _Recent(c),
        const SizedBox(height: 16),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (!d.uploaded)
              FilledButton.icon(
                onPressed: () => openDownload(widget.api.reportUrl(d, c.t)),
                icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                label: const Text('Download health report'),
              ),
            OutlinedButton(
              onPressed: () => widget.go('analytics'),
              child: const Text('Explore the data'),
            ),
          ],
        ),
      ];
    },
  );
}

class _Health extends StatelessWidget {
  const _Health(this.d, this.i, this.onTap);
  final Drive d;
  final int? i;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final score = i == null ? null : d.insights.health[i!];
    final color =
        score == null
            ? p.inkSoft
            : score >= 80
            ? p.good
            : score >= 50
            ? p.warning
            : p.critical;
    final weakest =
        i == null ? null : d.insights.systems.reduce((a, b) => b.health[i!] < a.health[i!] ? b : a);
    final word =
        score == null
            ? 'Learning this truck'
            : score >= 80 && d.insights.warning(i) != null
            ? 'Healthy for now'
            : score >= 80
            ? 'Healthy'
            : score >= 50
            ? 'Needs attention'
            : 'Act now';
    return LinkPanel(
      onTap: onTap,
      child: Row(
        children: [
          SizedBox.square(
            dimension: 92,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: (score ?? 0).toDouble()),
              duration: motion(context, 500),
              curve: Curves.easeOutCubic,
              builder:
                  (context, v, _) => CustomPaint(
                    painter: _Ring(v / 100, color, p.line),
                    child: Center(
                      child: Text(
                        score == null ? '–' : '${v.round()}',
                        style: const TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w600,
                          fontFeatures: tabular,
                        ),
                      ),
                    ),
                  ),
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Vehicle health', style: TextStyle(color: p.inkSoft)),
                Text(word, style: text.titleLarge),
                Text(
                  weakest == null || score! >= 80
                      ? 'As healthy as its weakest system'
                      : 'Held down by: ${weakest.name.toLowerCase()}',
                  style: text.bodySmall!.copyWith(color: p.inkSoft),
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_right, color: p.inkSoft),
        ],
      ),
    );
  }
}

class _Ring extends CustomPainter {
  _Ring(this.share, this.color, this.track);
  final double share;
  final Color color, track;

  @override
  void paint(Canvas canvas, Size size) {
    final box = (Offset.zero & size).deflate(5);
    final pen =
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8
          ..strokeCap = StrokeCap.round;
    canvas
      ..drawArc(box, 0, 2 * pi, false, pen..color = track)
      ..drawArc(box, -pi / 2, 2 * pi * share, false, pen..color = color);
  }

  @override
  bool shouldRepaint(_Ring old) => old.share != share || old.color != color || old.track != track;
}

class _Summary extends StatelessWidget {
  const _Summary(this.c, this.d, this.ask);
  final DriveController c;
  final Drive d;
  final void Function(String) ask;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final a = c.alert;
    final soon = a == null ? d.insights.warning(d.insights.at(c.t)) : null;
    final more = c.events.where((e) => e.severity != 'info').length - 1;
    return AnimatedContainer(
      duration: motion(context),
      padding: const EdgeInsets.all(18),
      decoration: panelDecoration(
        p,
        tint: a != null ? p.severity(a.severity) : (soon == null ? null : p.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                a != null
                    ? severityIcon(a.severity)
                    : soon != null
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_outline,
                color:
                    a != null
                        ? p.severity(a.severity)
                        : soon != null
                        ? p.warning
                        : p.good,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    a?.title ??
                        (soon == null
                            ? 'No faults detected'
                            : 'Early warning: ${soon.name.toLowerCase()}'),
                    style: text.titleMedium,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            a != null
                ? '${a.detail} ${a.action}'
                : soon != null
                ? 'The forecast expects an alarm within a minute. No fault is confirmed yet.'
                : 'No check is close enough to its limit to raise an alarm.',
          ),
          if (more > 0) ...[
            const SizedBox(height: 6),
            Text(
              'And $more more ${more == 1 ? 'alert' : 'alerts'}, on the Diagnostics page.',
              style: text.bodySmall!.copyWith(color: p.inkSoft),
            ),
          ],
          if (!d.uploaded) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed:
                  () => ask(
                    a == null
                        ? 'Summarize the health of this truck.'
                        : 'Explain this warning in simple terms: ${a.title}',
                  ),
              icon: const Icon(Icons.chat_bubble_outline, size: 17),
              label: Text(a == null ? 'Ask for a summary' : 'Explain this'),
            ),
          ],
        ],
      ),
    );
  }
}

class _Readings extends StatelessWidget {
  const _Readings(this.d, this.t, this.go);
  final Drive d;
  final int t;
  final void Function(String) go;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final psi = [for (final tire in d.tires) tire[t]];
    final use = d.efficiency(t);
    final gap = (d.motor[t] - d.motorExpected[t]).round();
    final power = d.power[t].round();
    Widget tile(String label, String value, String unit, String note, String page) => LinkPanel(
      onTap: () => go(page),
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: text.bodySmall!.copyWith(color: p.inkSoft)),
            Text.rich(
              TextSpan(
                text: value,
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w600,
                  height: 1.3,
                  fontFeatures: tabular,
                ),
                children: [
                  TextSpan(text: ' $unit', style: TextStyle(fontSize: 14, color: p.inkSoft)),
                ],
              ),
              maxLines: 1,
            ),
            Text(
              note,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall!.copyWith(color: p.inkSoft),
            ),
          ],
        ),
      ),
    );
    return Columns(
      minWidth: 150,
      children: [
        tile(
          'Charge',
          '${(d.soc[t] * 100).round()}',
          '%',
          '${d.voltage[t].round()} volts',
          'drive',
        ),
        tile('Range', '${d.range[t].round()}', 'mi', 'At recent use', 'trip'),
        tile(
          'Energy use',
          use == 0 ? '–' : '$use',
          'Wh/mi',
          power < 0 ? 'Regen ${-power} kW' : 'Using $power kW',
          'analytics',
        ),
        tile(
          'Speed',
          '${d.speed[t].round()}',
          'mph',
          'Grade ${d.grade[t].toStringAsFixed(1)}%',
          'drive',
        ),
        tile(
          'Motor',
          '${d.motor[t].round()}',
          '°F',
          gap.abs() < 4 ? 'As expected' : '${gap.abs()}° ${gap > 0 ? 'above' : 'below'} expected',
          'diagnostics',
        ),
        tile(
          'Lowest tire',
          '${psi.reduce(min).round()}',
          'psi',
          'Highest ${psi.reduce(max).round()}',
          'diagnostics',
        ),
        tile('Battery', '${d.pack[t].round()}', '°F', 'Pack temperature', 'diagnostics'),
        tile('Outside', '${d.outside[t].round()}', '°F', 'Simulated weather', 'drive'),
      ],
    );
  }
}

class _Forecast extends StatelessWidget {
  const _Forecast(this.d, this.i, this.onTap);
  final Drive d;
  final int? i;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    return LinkPanel(
      onTap: onTap,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('Alarm risk, next 60 seconds', style: text.titleMedium)),
              Icon(Icons.chevron_right, color: p.inkSoft),
            ],
          ),
          const SizedBox(height: 10),
          if (i == null)
            Text(
              'Forecasts start after three minutes, once the truck has been learned.',
              style: TextStyle(color: p.inkSoft),
            )
          else
            for (final s in d.insights.systems.where((s) => s.risk.isNotEmpty))
              RiskBar(name: s.name, risk: s.risk[60]![i!]),
          const SizedBox(height: 4),
          Text('A forecast, not a diagnosis.', style: text.bodySmall!.copyWith(color: p.inkSoft)),
        ],
      ),
    );
  }
}

/// One system's risk. A null risk means the alarm is already active.
class RiskBar extends StatelessWidget {
  const RiskBar({super.key, required this.name, required this.risk});
  final String name;
  final double? risk;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final high = risk == null || risk! >= 0.5;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: [
            SizedBox(width: 112, child: Text(name)),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: risk ?? 1),
                  duration: motion(context),
                  builder:
                      (context, v, _) => LinearProgressIndicator(
                        value: v,
                        minHeight: 8,
                        backgroundColor: p.line,
                        color:
                            risk == null
                                ? p.critical
                                : high
                                ? p.warning
                                : p.good,
                      ),
                ),
              ),
            ),
            SizedBox(
              width: 92,
              child: Text(
                risk == null
                    ? 'Alarm active'
                    : risk! < 0.01
                    ? 'Under 1%'
                    : '${(risk! * 100).round()}%',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontWeight: high ? FontWeight.w600 : FontWeight.w400,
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

class _Recent extends StatelessWidget {
  const _Recent(this.c);
  final DriveController c;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final others = c.recent.where((r) => r.$1 != c.drive?.scenario || r.$2 != c.drive?.seed);
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Recent drives', style: text.titleMedium),
          const SizedBox(height: 6),
          if (others.isEmpty)
            Text(
              'Drives you open are listed here, on this device only.',
              style: TextStyle(color: p.inkSoft),
            ),
          for (final r in others.take(4))
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => unawaited(c.openRecent(r)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: Row(
                  children: [
                    Icon(Icons.history, size: 18, color: p.inkSoft),
                    const SizedBox(width: 10),
                    Expanded(child: Text(r.$3, overflow: TextOverflow.ellipsis)),
                    Text('No. ${r.$2}', style: text.bodySmall!.copyWith(color: p.inkSoft)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
