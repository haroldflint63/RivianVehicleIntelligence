import 'dart:math';

import 'package:flutter/material.dart';

import '../drive_controller.dart' show clock;
import '../mission.dart';
import '../theme.dart';
import 'common.dart';

String pct(double v) => '${(v * 100).round()}%';

String waitTime(num seconds) =>
    seconds < 1
        ? '${(seconds * 1000).round()} ms'
        : seconds < 90
        ? '${seconds.round()} s'
        : clock(seconds.round());

/// Play, pause, restart, skip and scrub, with a mark for every event so far.
class MissionBar extends StatelessWidget {
  const MissionBar(this.c, {super.key, this.skip = false});
  final MissionController c;

  /// Offer a jump to the next step of the demo.
  final bool skip;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final m = c.mission!;
    final last = m.seconds - 1;
    final narrow = MediaQuery.sizeOf(context).width < 520;
    return Panel(
      padding: const EdgeInsets.fromLTRB(8, 4, 12, 4),
      child: Row(
        children: [
          IconButton(
            tooltip:
                c.playing
                    ? 'Pause'
                    : c.finished
                    ? 'Replay'
                    : 'Play',
            onPressed: c.playing ? c.pause : c.play,
            icon: Icon(
              c.playing
                  ? Icons.pause
                  : c.finished
                  ? Icons.replay
                  : Icons.play_arrow,
            ),
          ),
          if (!narrow)
            IconButton(
              tooltip: 'Restart',
              onPressed: c.restart,
              icon: const Icon(Icons.first_page, size: 22),
            ),
          if (skip)
            IconButton(
              tooltip: 'Skip to the next step',
              onPressed: c.finished ? null : c.skip,
              icon: const Icon(Icons.skip_next_outlined, size: 22),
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
                Positioned.fill(
                  child: IgnorePointer(
                    child: LayoutBuilder(
                      builder:
                          (context, box) => Stack(
                            children: [
                              for (final e in c.events)
                                if (e.severity != 'info')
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
                  for (final s in const [1, 10, 30]) PopupMenuItem(value: s, child: Text('$s×')),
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

/// One row per link: how strong its signal is, and a solid bar while it carries the data.
class LinkLanes extends StatelessWidget {
  const LinkLanes(this.m, this.t, {super.key, this.onSeek});
  final Mission m;
  final int t;
  final ValueChanged<int>? onSeek;

  static const _label = 92.0, _row = 38.0, _offline = 24.0;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final height = _row * m.links.length + _offline;
    final now = m.active[t];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('Which link carries the data', style: text.titleMedium)),
            const SourceChip(
              'Simulated',
              tip: 'Signals come from a model of the road, not a phone.',
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Shaded: signal strength. Solid: the link in use.',
          style: text.bodySmall!.copyWith(color: p.inkSoft),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: height,
          child: Row(
            children: [
              SizedBox(
                width: _label,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (i, l) in m.links.indexed)
                      SizedBox(
                        height: _row,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            i == satelliteLink ? 'Satellite' : l.name,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: i == now ? FontWeight.w600 : FontWeight.w400,
                              color: i == now ? p.ink : p.inkSoft,
                            ),
                          ),
                        ),
                      ),
                    SizedBox(
                      height: _offline,
                      child: Text(
                        'Offline',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: now < 0 ? FontWeight.w600 : FontWeight.w400,
                          color: now < 0 ? p.criticalText : p.inkSoft,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Semantics(
                  label:
                      'At ${clock(t)}, '
                      '${now < 0 ? 'no link is connected' : '${m.links[now].name} is in use'}.',
                  child: LayoutBuilder(
                    builder: (context, box) {
                      void seek(double x) =>
                          onSeek?.call((x / box.maxWidth * (m.seconds - 1)).round());
                      return GestureDetector(
                        onTapDown: (d) => seek(d.localPosition.dx),
                        onHorizontalDragUpdate: (d) => seek(d.localPosition.dx),
                        child: CustomPaint(
                          size: Size(box.maxWidth, height),
                          painter: _Lanes(m, t, p),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Lanes extends CustomPainter {
  _Lanes(this.m, this.t, this.p);
  final Mission m;
  final int t;
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    const row = LinkLanes._row;
    double x(num s) => s / (m.seconds - 1) * size.width;
    final future = x(t);
    for (final (i, link) in m.links.indexed) {
      final color = i == satelliteLink ? p.satellite : p.expected;
      final base = row * (i + 1) - 10;
      final area = Path()..moveTo(0, base);
      for (var s = 0; s <= t; s += 2) {
        area.lineTo(x(s), base - link.signal[s] * (row - 14));
      }
      area
        ..lineTo(future, base)
        ..close();
      canvas
        ..drawPath(area, Paint()..color = color.withValues(alpha: 0.24))
        ..drawLine(Offset(0, base), Offset(size.width, base), Paint()..color = p.line);
      _bars(canvas, x, (s) => m.active[s] == i, base, 5, color);
    }
    _bars(canvas, x, (s) => m.active[s] < 0, size.height - 13, 7, p.critical);
    canvas.drawLine(
      Offset(future, 0),
      Offset(future, size.height),
      Paint()
        ..color = p.ink
        ..strokeWidth = 1.5,
    );
  }

  void _bars(
    Canvas canvas,
    double Function(num) x,
    bool Function(int) on,
    double y,
    double thick,
    Color color,
  ) {
    int? from;
    for (var s = 0; s <= t + 1; s++) {
      final active = s <= t && on(s);
      if (active) from ??= s;
      if (!active && from != null) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(x(from), y - thick / 2, max(x(s - 1), x(from) + 2), y + thick / 2),
            const Radius.circular(3),
          ),
          Paint()..color = color,
        );
        from = null;
      }
    }
  }

  @override
  bool shouldRepaint(_Lanes old) => old.t != t || old.m != m || old.p != p;
}

/// The state of the connection at one moment, in four numbers.
class MissionReadings extends StatelessWidget {
  const MissionReadings(this.m, this.t, {super.key, this.columns = 4});
  final Mission m;
  final int t, columns;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final i = m.active[t];
    final link = i < 0 ? null : m.links[i];
    final latency = link?.latency[t];
    final risk = m.risk[t];
    final gap = (m.motor[t] - m.motorExpected[t]).round();
    Widget tile(String label, String value, String note, {IconData? icon, Color? color}) =>
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: panelDecoration(p, tint: color),
          child: MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: 16, color: color ?? p.inkSoft),
                      const SizedBox(width: 6),
                    ],
                    Flexible(child: Text(label, style: TextStyle(fontSize: 13, color: p.inkSoft))),
                  ],
                ),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 21,
                    height: 1.35,
                    fontWeight: FontWeight.w600,
                    fontFeatures: tabular,
                  ),
                ),
                Text(
                  note,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: p.inkSoft, fontFeatures: tabular),
                ),
              ],
            ),
          ),
        );
    return Columns(
      minWidth: 150,
      max: columns,
      children: [
        tile(
          'Connected over',
          link == null ? 'Nothing' : (i == satelliteLink ? 'Satellite' : link.name),
          link == null
              ? 'Telemetry is being stored'
              : '${latency?.round() ?? '–'} ms, ${link.mbps[t].round()} Mbps',
          icon:
              link == null
                  ? Icons.signal_cellular_off
                  : i == satelliteLink
                  ? Icons.satellite_alt_outlined
                  : Icons.cell_tower,
          color:
              link == null
                  ? p.critical
                  : i == satelliteLink
                  ? p.satellite
                  : null,
        ),
        tile(
          'Waiting to send',
          '${m.waiting[t]}',
          '${m.delivered[t]} messages delivered',
          icon: Icons.inventory_2_outlined,
          color: m.waiting[t] > 20 ? p.warning : null,
        ),
        tile(
          'Cellular loss in 60 s',
          risk == null ? 'Lost' : pct(risk),
          risk == null ? 'No cellular signal now' : 'Predicted by the model',
          icon: Icons.insights_outlined,
          color: risk != null && risk >= 0.5 ? p.warning : null,
        ),
        tile(
          'Motor',
          '${m.motor[t].round()} °F',
          gap.abs() < 4 ? 'As expected' : '${gap > 0 ? '+' : ''}$gap °F from expected',
          icon: Icons.thermostat_outlined,
          color: gap >= 20 ? p.critical : (gap >= 8 ? p.warning : null),
        ),
      ],
    );
  }
}

const _sources = {
  'scripted': 'Injected',
  'physics': 'Physics check',
  'model': 'Prediction',
  'orbit': 'Orbit calculation',
  'simulated': 'Simulated network',
};

/// Newest first, so the latest event is always in sight.
class MissionEvents extends StatelessWidget {
  const MissionEvents(this.c, {super.key, this.limit = 6});
  final MissionController c;
  final int limit;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final events = c.events.reversed.take(limit).toList();
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Event timeline', style: text.titleMedium),
          const SizedBox(height: 10),
          if (events.isEmpty) Text('Nothing has happened yet.', style: TextStyle(color: p.inkSoft)),
          for (final (i, e) in events.indexed) ...[
            if (i > 0) const Divider(height: 18),
            InkWell(
              onTap: () => c.seek(e.t),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 40,
                    child: Text(
                      clock(e.t),
                      style: TextStyle(fontSize: 13, color: p.inkSoft, fontFeatures: tabular),
                    ),
                  ),
                  Icon(severityIcon(e.severity), size: 18, color: p.severity(e.severity)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                        if (e.detail.isNotEmpty) Text(e.detail, style: text.bodySmall),
                        Text(
                          _sources[e.source] ?? e.source,
                          style: TextStyle(fontSize: 12, color: p.inkSoft),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A plain table that scrolls sideways when it has to.
class DataGrid extends StatefulWidget {
  const DataGrid(this.head, this.rows, {super.key, this.strong, this.phone});
  final List<String> head;
  final List<List<String>> rows;

  /// The row to emphasise.
  final int? strong;

  /// The columns to keep when there is little room. Without it, the table scrolls sideways.
  final List<int>? phone;

  @override
  State<DataGrid> createState() => _DataGridState();
}

class _DataGridState extends State<DataGrid> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget cell(String s, {bool header = false, bool first = false, bool bold = false}) => Padding(
      padding: EdgeInsets.fromLTRB(first ? 0 : 14, 9, 0, 9),
      child: Text(
        s,
        textAlign: first ? TextAlign.left : TextAlign.right,
        style: TextStyle(
          fontSize: header ? 13 : 14.5,
          color: header ? p.inkSoft : p.ink,
          fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
          fontFeatures: tabular,
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final full = 150 + 74.0 * (widget.head.length - 1);
        final short = widget.phone != null && box.maxWidth < full;
        final columns = short ? widget.phone! : [for (var i = 0; i < widget.head.length; i++) i];
        final scrolls = !short && box.maxWidth < full;
        return Scrollbar(
          controller: _scroll,
          thumbVisibility: scrolls, // otherwise nothing says there is more to the right
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.only(bottom: scrolls ? 10 : 0),
            child: SizedBox(
              width: scrolls ? full : box.maxWidth,
              child: Table(
                columnWidths: {0: FlexColumnWidth(short ? 1.2 : 1.9)},
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                border: TableBorder(horizontalInside: BorderSide(color: p.line)),
                children: [
                  TableRow(
                    children: [
                      for (final i in columns) cell(widget.head[i], header: true, first: i == 0),
                    ],
                  ),
                  for (final (r, row) in widget.rows.indexed)
                    TableRow(
                      children: [
                        for (final i in columns)
                          cell(row[i], first: i == 0, bold: i == 0 || r == widget.strong),
                      ],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// How the same drive goes with four ways of choosing a link.
class PolicyComparison extends StatelessWidget {
  const PolicyComparison(this.m, {super.key});
  final Mission m;

  @override
  Widget build(BuildContext context) => DataGrid(
    const [
      'Way of choosing',
      'Offline',
      'Longest alert wait',
      'Most stored',
      'Delivered',
      'Radio power',
    ],
    [
      for (final r in m.comparison)
        [
          r.name,
          waitTime(r.offline),
          r.criticalCreated == 0 ? '–' : waitTime(r.criticalWait),
          '${r.peakWaiting}',
          '${r.delivered} of ${r.created}',
          '${r.watts.round()} W',
        ],
    ],
    strong: m.comparison.length - 1,
  );
}

/// What the run achieved, counted from its messages.
class MissionReport extends StatelessWidget {
  const MissionReport(this.m, {super.key});
  final Mission m;

  @override
  Widget build(BuildContext context) {
    final r = m.result;
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Columns(
          minWidth: 160,
          children: [
            Reading(
              label: 'Delivered',
              value: '${r.delivered}',
              unit: 'of ${r.created}',
              note:
                  r.waitingAtEnd > 0
                      ? '${r.waitingAtEnd} still waiting'
                      : r.dropped > 0
                      ? '${r.dropped} dropped'
                      : 'Nothing lost',
            ),
            Reading(
              label: 'Offline',
              value: waitTime(r.offline),
              note: '${waitTime(m.comparison.first.offline)} with cellular only',
            ),
            Reading(
              label: 'Caught up after',
              value: r.recovery == null ? '–' : waitTime(r.recovery!),
              note: 'Up to ${r.peakWaiting} messages stored',
            ),
            Reading(
              label: 'Critical alerts',
              value: '${r.criticalDelivered}',
              unit: 'of ${r.criticalCreated}',
              note:
                  r.criticalCreated == 0
                      ? 'None were raised'
                      : 'Longest wait ${waitTime(r.criticalWait)}',
            ),
          ],
        ),
        const SizedBox(height: 12),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Same drive, four ways to choose a link',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              PolicyComparison(m),
              const SizedBox(height: 10),
              Text(
                'Counted from the messages in this simulated run. ${r.duplicates} repeats were '
                'ignored, ${r.outOfOrder} arrived out of order and ${r.resent} were sent again.',
                style: TextStyle(fontSize: 13, color: p.inkSoft),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
