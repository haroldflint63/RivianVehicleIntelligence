import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/line_chart.dart';
import '../widgets/place_field.dart';

String _pct(double v) => '${(v * 100).round()}%';
String _hours(int minutes) =>
    minutes < 60 ? '$minutes min' : '${minutes ~/ 60} h ${minutes % 60} min';

String _thousands(int n) => '$n'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');

/// The source data mixes 'Electrify America' with 'RIVIAN_ADVENTURE'.
String _network(String s) =>
    s.contains('_') || s == s.toUpperCase() && s.length > 5
        ? s.split('_').map((w) => w.isEmpty ? w : w[0] + w.substring(1).toLowerCase()).join(' ')
        : s;

class TripPage extends StatefulWidget {
  const TripPage(this.api, {super.key});
  final Api api;

  @override
  State<TripPage> createState() => _TripPageState();
}

class _TripPageState extends State<TripPage> {
  Place? _from = const Place(37.77493, -122.41942, 'San Francisco, California');
  Place? _to = const Place(39.32796, -120.18325, 'Truckee, California');
  double _start = 0.7;
  int _departIn = 0;
  Trip? _trip;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_plan());
  }

  Future<void> _plan() async {
    final a = _from, b = _to;
    if (a == null || b == null) {
      setState(() => _error = 'Pick both places from the suggestions.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final t = await widget.api.trip(a, b, _start, _departIn);
      if (mounted) setState(() => _trip = t);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _trip = null;
        });
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => PageBody(
    title: 'Trip planner',
    lead:
        'Real roads, hills, weather and fast chargers. The answer includes how sure it is, '
        'because wind and driving style are never certain.',
    children: [
      Panel(
        child: LayoutBuilder(
          builder: (context, box) {
            // Full-width fields on a phone, one row on a desktop.
            final field = box.maxWidth < 520 ? box.maxWidth : 230.0;
            return Wrap(
              spacing: 14,
              runSpacing: 14,
              crossAxisAlignment: WrapCrossAlignment.end,
              children: [
                PlaceField(widget.api, 'From', _from, field, (p) => _from = p),
                PlaceField(widget.api, 'To', _to, field, (p) => _to = p),
                SizedBox(
                  width: field == 230 ? 180 : field,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Starting charge ${_pct(_start)}'),
                      Slider(
                        value: _start,
                        min: 0.2,
                        max: 1,
                        divisions: 16,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        semanticFormatterCallback: _pct,
                        onChanged: (v) => setState(() => _start = v),
                      ),
                    ],
                  ),
                ),
                DropdownMenu<int>(
                  width: field == 230 ? 170 : field,
                  label: const Text('Leaving'),
                  initialSelection: _departIn,
                  requestFocusOnTap: false,
                  onSelected: (v) => _departIn = v ?? 0,
                  dropdownMenuEntries: const [
                    DropdownMenuEntry(value: 0, label: 'Now'),
                    DropdownMenuEntry(value: 6, label: 'In 6 hours'),
                    DropdownMenuEntry(value: 12, label: 'In 12 hours'),
                    DropdownMenuEntry(value: 24, label: 'Tomorrow'),
                    DropdownMenuEntry(value: 48, label: 'In 2 days'),
                  ],
                ),
                FilledButton(
                  onPressed: _busy ? null : () => unawaited(_plan()),
                  child: Text(_busy ? 'Planning…' : 'Plan trip'),
                ),
              ],
            );
          },
        ),
      ),
      const SizedBox(height: 14),
      if (_error != null)
        ErrorNotice(_error!)
      else if (_trip == null)
        const Loading('Reading the road, the hills and the weather')
      else
        AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: _busy ? 0.45 : 1,
          child: _Options(_trip!, key: ValueKey(_trip)),
        ),
    ],
  );
}

/// Several ways to make the same trip, then the details of the chosen one.
class _Options extends StatefulWidget {
  const _Options(this.trip, {super.key});
  final Trip trip;

  @override
  State<_Options> createState() => _OptionsState();
}

class _OptionsState extends State<_Options> {
  int _chosen = 0;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final options = widget.trip.options;
    String key(TripOption o) =>
        '${o.totalMinutes} ${o.kwh} ${[for (final s in o.stops) '${s.name}${s.depart}']}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Columns(
          minWidth: 190,
          children: [
            for (final (i, o) in options.indexed)
              Semantics(
                button: true,
                selected: i == _chosen,
                child: Material(
                  color: p.card,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: i == _chosen ? p.good : p.line, width: 1.5),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => setState(() => _chosen = i),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(o.name, style: text.titleMedium),
                          Text(
                            i > 0 && key(o) == key(options.first) ? 'Same as fastest' : o.note,
                            style: text.bodySmall!.copyWith(color: p.inkSoft),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            o.feasible ? _hours(o.totalMinutes) : 'Not possible',
                            style: text.titleLarge!.copyWith(fontFeatures: tabular),
                          ),
                          Text(
                            o.feasible
                                ? '${o.stops.length} ${o.stops.length == 1 ? 'stop' : 'stops'}, '
                                    '${o.kwh.round()} kWh, arrive ${_pct(o.arrive)}'
                                : 'Needs more charge',
                            style: text.bodySmall,
                          ),
                          if (o.signal.known)
                            Text(
                              o.signal.offlineMinutes == 0
                                  ? 'Likely connected throughout'
                                  : 'About ${o.signal.offlineMinutes} min offline',
                              style: text.bodySmall!.copyWith(color: p.inkSoft),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        _Result(widget.trip, options[_chosen]),
      ],
    );
  }
}

class _Result extends StatelessWidget {
  const _Result(this.trip, this.t);
  final Trip trip;
  final TripOption t;

  String get _headline {
    if (!t.feasible) return 'Not possible from this charge';
    final n = t.stops.length;
    final stops = switch (n) {
      0 => 'no charging',
      1 => 'one stop',
      _ => '$n stops',
    };
    return 'Yes, with $stops';
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final profile = t.profile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Panel(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    t.feasible ? Icons.check_circle_outline : Icons.error_outline,
                    color: t.feasible ? p.good : p.critical,
                    size: 28,
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(_headline, style: text.headlineMedium)),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                t.feasible
                    ? 'You arrive in ${trip.destination} with about ${_pct(t.arrive)}, most likely '
                        'between ${_pct(t.arriveLow)} and ${_pct(t.arriveHigh)}. In '
                        '${_pct(t.confidence)} of simulated trips the truck never drops below '
                        'the ${_pct(t.reserve)} reserve.'
                    : 'No set of nearby fast chargers keeps ${_pct(t.reserve)} in reserve. Start '
                        'with more charge, or choose a closer stop.',
                style: text.bodyLarge,
              ),
              if (trip.severe case final String event when t.feasible) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: p.critical, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'The battery can do it, but there is a ${event.toLowerCase()} on this route. '
                        'Read the alerts before you leave.',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ],
              if (t.why.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'How this option was chosen: ${t.why}',
                  style: text.bodySmall!.copyWith(color: p.inkSoft),
                ),
              ],
            ],
          ),
        ),
        _Conditions(trip),
        const SizedBox(height: 12),
        Columns(
          minWidth: 150,
          children: [
            Reading(
              label: 'Distance',
              value: '${t.miles.round()}',
              unit: 'mi',
              note: '${_thousands(t.climbFt)} ft of climbing',
            ),
            Reading(label: 'Driving', value: _hours(t.driveMinutes), note: 'Without traffic'),
            Reading(
              label: 'Charging',
              value: _hours(t.chargeMinutes),
              note: t.stops.isEmpty ? 'None needed' : 'About \$${t.cost.round()}, estimated',
            ),
            Reading(
              label: 'Energy',
              value: '${t.kwh.round()}',
              unit: 'kWh',
              note: '${t.whPerMile} Wh per mile',
            ),
          ],
        ),
        const SizedBox(height: 12),
        Columns(
          minWidth: 340,
          max: 2,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox(height: 330, child: _RouteMap(trip, t)),
            ),
            if (t.feasible)
              Panel(
                child: LineChart(
                  title: 'Charge along the way',
                  height: 226,
                  x: [for (final q in profile) q.mile],
                  formatX: (v) => '${v.round()} mi',
                  formatY: (v) => _pct(v),
                  minY: 0,
                  maxY: 1,
                  low: [for (final q in profile) q.low],
                  high: [for (final q in profile) q.high],
                  bandLabel: 'Likely',
                  threshold: t.reserve,
                  thresholdLabel: 'Reserve',
                  series: [
                    ChartSeries('Expected', [for (final q in profile) q.soc], p.expected),
                  ],
                ),
              )
            else
              Panel(child: _Drivers(t)),
          ],
        ),
        if (t.signal.known) ...[const SectionTitle('Staying connected'), _Signal(t.signal)],
        if (t.stops.isNotEmpty) ...[
          const SectionTitle('Charging stops'),
          Panel(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (final (i, s) in t.stops.indexed) ...[
                  if (i > 0) const Divider(),
                  Padding(
                    padding: const EdgeInsets.all(18),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _Number(i + 1),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(s.name, style: text.titleMedium),
                              Text('${s.city}, mile ${s.mile.round()}'),
                              Text(
                                '${_network(s.network)}, ${s.kw.round()} kW, '
                                '${s.ports} plugs',
                                style: text.bodySmall!.copyWith(color: p.inkSoft),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text('${s.minutes} min', style: text.titleMedium),
                            Text(
                              '${_pct(s.arrive)} to ${_pct(s.depart)}',
                              style: text.bodySmall!.copyWith(color: p.inkSoft),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (t.feasible) ...[const SectionTitle('Where the energy goes'), Panel(child: _Drivers(t))],
        const SizedBox(height: 16),
        Text(
          'Forecast for each point at the time you would reach it: ${t.coldestF == t.warmestF ? '${t.coldestF}' : '${t.coldestF} to ${t.warmestF}'} °F. Charger list from the US Department of Energy, '
          '${trip.chargersUpdated}. Cost assumes \$${trip.pricePerKwh.toStringAsFixed(2)} per kWh, because '
          'networks do not publish an open price feed. Traffic and live charger status are not '
          'included, so check before you leave.',
          style: text.bodySmall!.copyWith(color: p.inkSoft),
        ),
      ],
    );
  }
}

/// Weather alerts and closures on the road, or an honest note that they could not be checked.
class _Conditions extends StatelessWidget {
  const _Conditions(this.trip);
  final Trip trip;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final c = trip.conditions;
    if (c.isEmpty) return const SizedBox();
    final alerts = ((c['alerts'] as List?) ?? const []).cast<Json>();
    final closures = c['closures'] as Json?;
    final items = ((closures?['items'] as List?) ?? const []).cast<Json>();
    Widget row(IconData icon, Color color, String title, String detail) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text.rich(
              TextSpan(
                text: title,
                style: const TextStyle(fontWeight: FontWeight.w600),
                children: [
                  TextSpan(
                    text: detail.isEmpty ? '' : '. $detail',
                    style: const TextStyle(fontWeight: FontWeight.w400),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('On the road now', style: text.titleMedium)),
                const SourceChip(
                  'Live',
                  real: true,
                  tip: 'US National Weather Service and Caltrans, checked for this trip.',
                ),
              ],
            ),
            const SizedBox(height: 10),
            for (final a in alerts.take(4))
              row(
                Icons.thunderstorm_outlined,
                a['severity'] == 'Extreme' || a['severity'] == 'Severe' ? p.critical : p.warning,
                '${a['event']}',
                '${a['area'] ?? ''}',
              ),
            if (alerts.isEmpty)
              c['alerts_source'] == 'live'
                  ? row(Icons.check_circle_outline, p.good, 'No weather alerts on the route', '')
                  : row(
                    Icons.help_outline,
                    p.inkSoft,
                    'Weather alerts could not be checked',
                    'The weather service did not answer.',
                  ),
            for (final x in items.take(4))
              row(
                Icons.construction,
                x['full'] == true ? p.critical : p.warning,
                '${x['route']}${x['full'] == true ? ' closed' : ': lanes closed'}',
                '${x['work']}, near ${x['near']}',
              ),
            if (items.isEmpty)
              c['closures_source'] != 'live'
                  ? row(
                    Icons.help_outline,
                    p.inkSoft,
                    'Closures could not be checked',
                    'Caltrans did not answer.',
                  )
                  : closures == null
                  ? row(
                    Icons.help_outline,
                    p.inkSoft,
                    'Closures not checked',
                    'Only California publishes them in a form used here.',
                  )
                  : row(
                    Icons.check_circle_outline,
                    p.good,
                    'No closures reported on the route',
                    '',
                  ),
          ],
        ),
      ),
    );
  }
}

class _Signal extends StatelessWidget {
  const _Signal(this.s);
  final TripSignal s;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.offlineMinutes == 0
                      ? 'Probably connected the whole way'
                      : 'Probably offline for about ${s.offlineMinutes} min',
                  style: text.titleMedium,
                ),
              ),
              const SourceChip(
                'Estimate',
                tip:
                    'Cellular is guessed from hills and the distance to towns with fast chargers, '
                    'because no carrier publishes free coverage data. Satellite view is calculated '
                    'from orbits and says nothing about service.',
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 34,
            child: CustomPaint(painter: _SignalStrip(s.zones, p), size: Size.infinite),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Start', style: TextStyle(fontSize: 13, color: p.inkSoft)),
              Text('Arrival', style: TextStyle(fontSize: 13, color: p.inkSoft)),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Top: cellular, ${s.weakMinutes == 0 ? 'never weak for long' : 'weak for about ${s.weakMinutes} min'}. Bottom: a satellite above 25° for '
            '${_pct(s.satelliteShare)} of the drive.',
            style: text.bodySmall!.copyWith(color: p.inkSoft),
          ),
        ],
      ),
    );
  }
}

class _SignalStrip extends CustomPainter {
  _SignalStrip(this.zones, this.p);
  final List<SignalZone> zones;
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    if (zones.isEmpty) return;
    final w = size.width / zones.length;
    for (final (i, z) in zones.indexed) {
      canvas
        ..drawRect(
          Rect.fromLTWH(i * w, 0, w + 0.5, 15),
          Paint()..color = p.expected.withValues(alpha: 0.12 + 0.88 * z.cellular.clamp(0, 1)),
        )
        ..drawRect(
          Rect.fromLTWH(i * w, 19, w + 0.5, 15),
          Paint()..color = z.satellites > 0 ? p.satellite : p.line,
        );
    }
  }

  @override
  bool shouldRepaint(_SignalStrip old) => old.zones != zones || old.p != p;
}

class _Number extends StatelessWidget {
  const _Number(this.n);
  final int n;

  @override
  Widget build(BuildContext context) => Container(
    width: 26,
    height: 26,
    alignment: Alignment.center,
    decoration: const BoxDecoration(color: Color(0xFF191C1A), shape: BoxShape.circle),
    child: Text(
      '$n',
      style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
    ),
  );
}

class _Drivers extends StatelessWidget {
  const _Drivers(this.t);
  final TripOption t;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    const names = {
      'flat_mild_calm': 'Flat road, mild and calm',
      'hills': 'Hills',
      'temperature': 'Temperature',
      'wind': 'Wind',
    };
    final top = t.drivers.values.fold<double>(1, (a, b) => b.abs() > a ? b.abs() : a);
    return Column(
      children: [
        for (final e in t.drivers.entries)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: MergeSemantics(
              child: Row(
                children: [
                  SizedBox(width: 172, child: Text(names[e.key] ?? e.key)),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: (e.value.abs() / top).clamp(0.004, 1.0),
                        child: Container(
                          height: 14,
                          decoration: BoxDecoration(
                            color: e.value < 0 ? p.good : p.expected,
                            borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)),
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 104,
                    child: Text(
                      e.key == 'flat_mild_calm'
                          ? '${e.value} kWh'
                          : e.value < 0
                          ? 'saves ${-e.value} kWh'
                          : '+${e.value} kWh',
                      textAlign: TextAlign.right,
                      style: const TextStyle(fontFeatures: tabular),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _RouteMap extends StatelessWidget {
  const _RouteMap(this.trip, this.t);
  final Trip trip;
  final TripOption t;

  @override
  Widget build(BuildContext context) {
    final line = [for (final q in t.profile) LatLng(q.lat, q.lon)];
    return Semantics(
      label: 'Map of the route from ${trip.origin} to ${trip.destination}',
      child: FlutterMap(
        key: ValueKey('${trip.origin}${trip.destination}${t.id}'),
        options: MapOptions(
          initialCameraFit: CameraFit.bounds(
            bounds: LatLngBounds.fromPoints(line),
            padding: const EdgeInsets.all(36),
          ),
          interactionOptions: const InteractionOptions(
            // Leaves the scroll wheel to the page.
            flags: InteractiveFlag.drag | InteractiveFlag.pinchZoom | InteractiveFlag.doubleTapZoom,
          ),
        ),
        children: [
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'dev.vehicleintelligence.demo',
          ),
          PolylineLayer(
            polylines: [
              Polyline(
                points: line,
                strokeWidth: 5,
                color: const Color(0xFF1B64BE),
                borderStrokeWidth: 2,
                borderColor: Colors.white,
              ),
            ],
          ),
          MarkerLayer(
            markers: [
              for (final end in [line.first, line.last])
                Marker(
                  point: end,
                  width: 16,
                  height: 16,
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(color: const Color(0xFF191C1A), width: 4),
                    ),
                  ),
                ),
              for (final (i, s) in t.stops.indexed)
                Marker(point: LatLng(s.lat, s.lon), width: 28, height: 28, child: _Number(i + 1)),
            ],
          ),
          const SimpleAttributionWidget(
            source: Text('OpenStreetMap contributors', style: TextStyle(color: Colors.black)),
            backgroundColor: Color(0xCCFFFFFF),
          ),
        ],
      ),
    );
  }
}
