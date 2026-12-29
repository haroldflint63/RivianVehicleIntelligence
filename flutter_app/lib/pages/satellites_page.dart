import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/globe_view.dart';
import '../widgets/mission_view.dart';
import '../widgets/place_field.dart';

/// Simulated trucks parked around the country, as places to look at the sky from.
const _trucks = [
  Place(34.206, -118.200, 'Los Angeles, CA'),
  Place(39.310, -120.530, 'Donner Pass, CA'),
  Place(47.606, -122.332, 'Seattle, WA'),
  Place(39.739, -104.990, 'Denver, CO'),
  Place(40.514, -88.990, 'Normal, IL'),
  Place(30.267, -97.743, 'Austin, TX'),
];

String _compass(double degrees) =>
    const ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'][((degrees + 22.5) % 360 ~/ 45)];

String _time(DateTime t, {bool seconds = false}) {
  final x = t.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(x.hour)}:${two(x.minute)}${seconds ? ':${two(x.second)}' : ''}';
}

/// Which Amazon Leo satellites are above a truck, now or at any time nearby.
class SatellitesPage extends StatefulWidget {
  const SatellitesPage(this.api, {super.key});
  final Api api;

  @override
  State<SatellitesPage> createState() => _SatellitesPageState();
}

class _SatellitesPageState extends State<SatellitesPage> {
  late Future<Json> _elements = widget.api.elements();
  late Future<Json> _outlook;
  Place _from = _trucks.first;
  int _angle = 25, _selected = 0;
  double _dragging = 25;
  bool? _flat;
  bool _playing = true, _orbits = true, _only = false;
  int _speed = 1;
  DateTime? _seek;
  String _filter = '';
  final _report = ValueNotifier<SkyReport?>(null);
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    _load();
    // The server keeps the orbits for two hours. A page left open picks up the next set.
    _refresh = Timer.periodic(const Duration(hours: 2), (_) => _reload());
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _report.dispose();
    super.dispose();
  }

  void _load() => _outlook = widget.api.outlook(_from.lat, _from.lon, _angle);

  void _reload() => setState(() {
    _elements = widget.api.elements();
    _load();
  });

  void _look(Place place) => setState(() {
    _from = place;
    _load();
  });

  void _go(DateTime time) => setState(() => _seek = time);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final flat = _flat ?? width < 700;
    return PageBody(
      title: 'Satellite Intelligence',
      lead: 'Where the Amazon Leo satellites are, and which ones a truck could see from the road.',
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            PlaceField(widget.api, 'Look up from', _from, min(290, width - 32), (place) {
              if (place != null) _look(place);
            }, key: ValueKey(_from.label)),
            FutureBuilder(
              future: _elements,
              builder: (context, snap) => snap.hasData ? _Freshness(snap.data!) : const SizedBox(),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Simulated trucks', style: TextStyle(fontSize: 13, color: p.inkSoft)),
            for (final x in _trucks)
              ChoiceChip(
                label: Text(x.label),
                selected: x.label == _from.label,
                showCheckmark: false,
                onSelected: (_) => _look(x),
              ),
          ],
        ),
        const SizedBox(height: 16),
        FutureBuilder(
          future: _elements,
          builder:
              (context, snap) =>
                  snap.hasError
                      ? ErrorNotice('${snap.error}', onRetry: _reload)
                      : snap.hasData
                      ? _sky(snap.data!, flat)
                      : const Loading('Loading orbits'),
        ),
        const SizedBox(height: 16),
        const _Notice(),
        const SectionTitle('Next three hours'),
        FutureBuilder(
          future: _outlook,
          builder:
              (context, snap) =>
                  snap.hasError
                      ? ErrorNotice('${snap.error}', onRetry: () => setState(_load))
                      : snap.hasData
                      ? _Outlook(
                        snap.data!,
                        refreshing: snap.connectionState != ConnectionState.done,
                        onPass: (id, at) {
                          setState(() => _selected = id);
                          _go(at);
                        },
                      )
                      : const Loading('Working out passes'),
        ),
      ],
    );
  }

  Widget _sky(Json elements, bool flat) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= 760;
      final others = _trucks.where((x) => x.label != _from.label);
      final globe = Panel(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            GlobeView(
              elements: elements['csv'] as String,
              vehicles: [(_from.lat, _from.lon), for (final x in others) (x.lat, x.lon)],
              height: wide ? 470 : 280,
              minElevation: _angle,
              selected: _selected,
              flat: flat,
              playing: _playing,
              speed: _speed,
              time: _seek,
              orbits: _orbits,
              visibleOnly: _only,
              filter: _filter,
              onSelect: (id) => setState(() => _selected = id),
              onReport: (r) => _report.value = r,
            ),
            const SizedBox(height: 8),
            const _Legend(),
            const SizedBox(height: 6),
            _clockBar(),
            if (!wide) ...[const SizedBox(height: 8), _options(flat)],
          ],
        ),
      );
      final side = ValueListenableBuilder(
        valueListenable: _report,
        builder:
            (context, r, _) => _InView(
              r,
              angle: _angle,
              selected: _selected,
              onSelect: (id) => setState(() => _selected = id == _selected ? 0 : id),
            ),
      );
      return wide
          ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: globe),
              const SizedBox(width: 16),
              SizedBox(
                width: 292,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [side, const SizedBox(height: 12), Panel(child: _options(flat))],
                ),
              ),
            ],
          )
          : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [globe, const SizedBox(height: 12), side],
          );
    },
  );

  Widget _clockBar() {
    final p = Palette.of(context);
    return ValueListenableBuilder(
      valueListenable: _report,
      builder: (context, r, _) {
        final now = DateTime.now();
        final at = r?.time ?? now;
        final minutes = at.difference(now).inSeconds / 60;
        final live = minutes.abs() < 0.5;
        return Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            IconButton(
              tooltip: _playing ? 'Pause the clock' : 'Run the clock',
              onPressed: () => setState(() => _playing = !_playing),
              icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
            ),
            SizedBox(
              width: 230,
              child: Slider(
                value: minutes.clamp(-180, 180),
                min: -180,
                max: 180,
                semanticFormatterCallback: (v) => '${v.round()} minutes from now',
                onChanged: (v) => _go(now.add(Duration(seconds: (v * 60).round()))),
              ),
            ),
            SizedBox(
              width: 116,
              child: Text(
                live ? '${_time(at, seconds: true)} now' : _time(at, seconds: true),
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontFeatures: tabular,
                  color: live ? p.ink : p.warning,
                ),
              ),
            ),
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 1, label: Text('1×'), tooltip: 'Real speed'),
                ButtonSegment(value: 60, label: Text('60×'), tooltip: 'A minute each second'),
                ButtonSegment(value: 300, label: Text('300×'), tooltip: 'Five minutes each second'),
              ],
              selected: {_speed},
              onSelectionChanged:
                  (v) => setState(() {
                    _speed = v.first;
                    _playing = true;
                  }),
            ),
            TextButton(
              onPressed:
                  live && _speed == 1
                      ? null
                      : () => setState(() {
                        _speed = 1;
                        _playing = true;
                        _seek = DateTime.now();
                      }),
              child: const Text('Back to now'),
            ),
          ],
        );
      },
    );
  }

  Widget _options(bool flat) {
    Widget chip(String label, bool on, VoidCallback tap) => FilterChip(
      label: Text(label),
      selected: on,
      showCheckmark: false,
      onSelected: (_) => setState(tap),
    );
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        chip('Flat map', flat, () => _flat = !flat),
        chip('Orbits', _orbits, () => _orbits = !_orbits),
        chip('Only satellites in view', _only, () => _only = !_only),
        SizedBox(
          width: 190,
          child: TextField(
            onChanged: (v) => setState(() => _filter = v),
            decoration: const InputDecoration(
              hintText: 'Filter by name',
              prefixIcon: Icon(Icons.search, size: 19),
            ),
          ),
        ),
        Tooltip(
          message:
              'How high above the horizon a satellite must be. 25° is an assumption here. '
              'Amazon has not published a figure for vehicles.',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Lowest angle ${_dragging.round()}°'),
              SizedBox(
                width: 130,
                child: Slider(
                  value: _dragging,
                  min: 5,
                  max: 65,
                  divisions: 12,
                  semanticFormatterCallback: (v) => 'Lowest angle ${v.round()} degrees',
                  onChanged: (v) => setState(() => _dragging = v),
                  onChangeEnd:
                      (v) => setState(() {
                        _angle = v.round();
                        _load();
                      }),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Freshness extends StatelessWidget {
  const _Freshness(this.elements);
  final Json elements;

  @override
  Widget build(BuildContext context) {
    final f = elements['freshness'] as Json;
    final saved = f['source'] == 'snapshot';
    final age = (f['median_age_hours'] as num).toDouble();
    final old = age < 48 ? '${age.round()} hours' : '${(age / 24).round()} days';
    return SourceChip(
      saved ? 'Saved orbits, $old old' : 'CelesTrak orbits, $old old',
      real: true,
      tip:
          '${saved ? 'CelesTrak could not be reached, so these are the orbits saved with the project. ' : ''}'
          'Positions are calculated from published orbits with SGP4, not measured. The error grows '
          'by a few kilometres for each day of age.',
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget item(Color color, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(fontSize: 13, color: p.inkSoft)),
      ],
    );
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 16,
      runSpacing: 4,
      children: [
        item(p.good, 'Truck, with the area it can see'),
        item(p.satellite, 'Satellite in view'),
        item(p.accent, 'Selected'),
        item(p.inkSoft, 'Out of view'),
      ],
    );
  }
}

/// The one thing people must not take away wrongly from this page.
class _Notice extends StatelessWidget {
  const _Notice();

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Panel(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 20, color: p.satellite),
          const SizedBox(width: 12),
          const Expanded(
            child: Text(
              'In view is not the same as in service. This page works out where satellites are from '
              'public orbits. It does not know where Amazon offers service, which satellites '
              'carry traffic, or whether a hill or tunnel is in the way. This project has no '
              'connection to Amazon or Rivian.',
            ),
          ),
        ],
      ),
    );
  }
}

class _InView extends StatelessWidget {
  const _InView(this.report, {required this.angle, required this.selected, required this.onSelect});
  final SkyReport? report;
  final int angle, selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final r = report;
    final chosen = r?.selected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                r == null ? 'In view' : '${r.counts.first} in view above $angle°',
                style: text.titleMedium,
              ),
              const SizedBox(height: 10),
              Center(
                child: Semantics(
                  label: 'Sky chart. The list below has the same satellites.',
                  child: CustomPaint(
                    size: const Size(190, 190),
                    painter: _SkyChart(r?.inView ?? const [], angle, selected, p),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              if (r != null && r.inView.isEmpty)
                Text('No satellite is high enough right now.', style: TextStyle(color: p.inkSoft)),
              for (final s in (r?.inView ?? const <SkyObject>[]).take(6))
                Material(
                  color: s.id == selected ? p.raised : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => onSelect(s.id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              s.name,
                              style: const TextStyle(fontWeight: FontWeight.w500),
                            ),
                          ),
                          Text(
                            '${s.elevation.round()}° ${_compass(s.azimuth)}',
                            style: TextStyle(color: p.inkSoft, fontFeatures: tabular),
                          ),
                          SizedBox(
                            width: 74,
                            child: Text(
                              '${s.range.round()} km',
                              textAlign: TextAlign.right,
                              style: const TextStyle(fontFeatures: tabular),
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
        if (chosen != null) ...[
          const SizedBox(height: 12),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.satellite_alt_outlined, size: 18, color: p.satellite),
                    const SizedBox(width: 8),
                    Expanded(child: Text(chosen.name, style: text.titleMedium)),
                    IconButton(
                      tooltip: 'Clear the selection',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => onSelect(selected),
                      icon: const Icon(Icons.close, size: 18),
                    ),
                  ],
                ),
                for (final (label, value) in [
                  ('Catalog number', '${chosen.id}'),
                  ('Altitude', '${chosen.altitude.round()} km'),
                  ('Speed', '${chosen.speed.toStringAsFixed(2)} km/s'),
                  (
                    'Above',
                    '${chosen.lat.abs().toStringAsFixed(1)}° ${chosen.lat < 0 ? 'S' : 'N'}, '
                        '${chosen.lon.abs().toStringAsFixed(1)}° ${chosen.lon < 0 ? 'W' : 'E'}',
                  ),
                  (
                    'From the truck',
                    chosen.elevation < 0
                        ? 'Below the horizon'
                        : '${chosen.elevation.round()}° up, ${_compass(chosen.azimuth)}',
                  ),
                  ('Distance', '${chosen.range.round()} km'),
                  ('Status', chosen.operating ? 'Operating altitude' : 'Still climbing'),
                ])
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        Expanded(child: Text(label, style: TextStyle(color: p.inkSoft))),
                        Text(value, style: const TextStyle(fontFeatures: tabular)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// The sky as seen lying on your back: straight up in the middle, the horizon at the edge.
class _SkyChart extends CustomPainter {
  _SkyChart(this.sats, this.angle, this.selected, this.p);
  final List<SkyObject> sats;
  final int angle, selected;
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 14;
    double at(num elevation) => r * (90 - elevation) / 90;
    final line =
        Paint()
          ..style = PaintingStyle.stroke
          ..color = p.line;
    canvas
      ..drawCircle(c, at(angle), Paint()..color = p.satellite.withValues(alpha: 0.1))
      ..drawCircle(c, r, line)
      ..drawCircle(c, at(60), line)
      ..drawCircle(c, at(angle), line..color = p.satellite.withValues(alpha: 0.7))
      ..drawLine(c - Offset(r, 0), c + Offset(r, 0), line..color = p.line)
      ..drawLine(c - Offset(0, r), c + Offset(0, r), line);
    for (final (label, offset) in [
      ('N', Offset(0, -r - 7)),
      ('E', Offset(r + 7, 0)),
      ('S', Offset(0, r + 7)),
      ('W', Offset(-r - 7, 0)),
    ]) {
      final t = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(fontFamily: 'Barlow', fontSize: 12, color: p.inkSoft),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      t.paint(canvas, c + offset - Offset(t.width / 2, t.height / 2));
    }
    for (final s in sats) {
      final a = s.azimuth * pi / 180;
      final spot = c + Offset(sin(a), -cos(a)) * at(s.elevation);
      canvas
        ..drawCircle(spot, 7, Paint()..color = p.card)
        ..drawCircle(spot, 5, Paint()..color = s.id == selected ? p.accent : p.satellite);
    }
  }

  @override
  bool shouldRepaint(_SkyChart old) => true;
}

class _Outlook extends StatelessWidget {
  const _Outlook(this.o, {required this.refreshing, required this.onPass});
  final Json o;
  final bool refreshing;
  final void Function(int id, DateTime at) onPass;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final start = DateTime.parse(o['start'] as String);
    final hours = (o['hours'] as num).toDouble();
    final gaps = (o['gaps'] as List).cast<Json>();
    final passes = (o['passes'] as List).cast<Json>();
    final next = o['next_gap'] as Json?;
    DateTime at(Json j, String k) => DateTime.parse(j[k] as String);
    double minutes(Json g) => at(g, 'end').difference(at(g, 'start')).inSeconds / 60;
    final upcoming = passes.where((x) => x['starts_before'] != true).take(8).toList();
    return AnimatedOpacity(
      opacity: refreshing ? 0.5 : 1,
      duration: motion(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Columns(
            minWidth: 170,
            children: [
              Reading(
                label: 'Tracked',
                value: '${o['tracked']}',
                note: '${o['at_operating_altitude']} at operating altitude',
              ),
              Reading(
                label: 'Passes',
                value: '${passes.length}',
                note: 'Above ${(o['min_elevation'] as num).round()}°',
              ),
              Reading(
                label: 'Time with one in view',
                value: pct((o['covered_share'] as num).toDouble()),
                note: 'By geometry alone',
              ),
              Reading(
                label: 'Next gap',
                value: next == null ? 'None' : _time(at(next, 'start')),
                note:
                    next == null
                        ? 'Always one in view'
                        : 'Lasts ${waitTime(minutes(next) * 60)}, predicted',
              ),
            ],
          ),
          const SizedBox(height: 12),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('When a satellite is in view', style: text.titleMedium),
                const SizedBox(height: 12),
                Semantics(
                  label: '${gaps.length} predicted gaps in the next ${hours.round()} hours.',
                  child: SizedBox(
                    height: 22,
                    child: CustomPaint(
                      painter: _GapBar([
                        for (final g in gaps)
                          (
                            at(g, 'start').difference(start).inSeconds / (hours * 3600),
                            at(g, 'end').difference(start).inSeconds / (hours * 3600),
                          ),
                      ], p),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (var i = 0; i <= 3; i++)
                      Text(
                        i == 0
                            ? 'Now'
                            : _time(start.add(Duration(minutes: (hours * 20 * i).round()))),
                        style: TextStyle(fontSize: 13, color: p.inkSoft, fontFeatures: tabular),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  gaps.isEmpty
                      ? 'At least one satellite stays in view the whole time.'
                      : '${gaps.length} predicted ${gaps.length == 1 ? 'gap' : 'gaps'}, shown empty. '
                          'The longest lasts ${waitTime(gaps.map(minutes).reduce(max) * 60)}.',
                  style: text.bodySmall!.copyWith(color: p.inkSoft),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Next passes', style: text.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Choose one to jump to its highest point on the globe. Times are yours, local.',
                  style: text.bodySmall!.copyWith(color: p.inkSoft),
                ),
                const SizedBox(height: 8),
                if (upcoming.isEmpty) const Text('No passes in the next three hours.'),
                for (final (i, x) in upcoming.indexed) ...[
                  if (i > 0) const Divider(),
                  InkWell(
                    onTap: () => onPass(x['norad_id'] as int, at(x, 'peak')),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              x['name'] as String,
                              style: const TextStyle(fontWeight: FontWeight.w500),
                            ),
                          ),
                          Text(
                            '${_time(at(x, 'rise'))} to ${_time(at(x, 'set'))}',
                            style: const TextStyle(fontFeatures: tabular),
                          ),
                          SizedBox(
                            width: 92,
                            child: Text(
                              'peak ${(x['peak_elevation'] as num).round()}°',
                              textAlign: TextAlign.right,
                              style: TextStyle(color: p.inkSoft, fontFeatures: tabular),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _GapBar extends CustomPainter {
  _GapBar(this.gaps, this.p);
  final List<(double, double)> gaps;
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    const round = Radius.circular(4);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, round),
      Paint()..color = p.satellite,
    );
    for (final (a, b) in gaps) {
      final r = Rect.fromLTRB(
        a * size.width,
        0,
        max(b * size.width, a * size.width + 2),
        size.height,
      );
      canvas
        ..drawRect(r, Paint()..color = p.card)
        ..drawRect(
          r.deflate(0.75),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = p.critical,
        );
    }
  }

  @override
  bool shouldRepaint(_GapBar old) => old.gaps != gaps || old.p != p;
}
