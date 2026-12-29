import 'dart:convert';

import 'package:flutter/material.dart';

import '../api.dart';
import '../platform/platform.dart';
import '../theme.dart';

/// A satellite as the globe sees it from the main vehicle.
class SkyObject {
  SkyObject(Json j)
    : name = j['name'] as String,
      id = j['id'] as int,
      lat = _d(j['lat']),
      lon = _d(j['lon']),
      altitude = _d(j['altitude']),
      speed = _d(j['speed']),
      operating = j['operating'] as bool? ?? true,
      elevation = _d(j['elevation'] ?? 0),
      azimuth = _d(j['azimuth'] ?? 0),
      range = _d(j['range'] ?? 0);
  static double _d(dynamic v) => (v as num).toDouble();
  final String name;
  final int id;
  final bool operating;

  /// Kilometres, km per second and degrees.
  final double lat, lon, altitude, speed, elevation, azimuth, range;
}

/// What the globe worked out at one moment.
class SkyReport {
  SkyReport(Json j)
    : time = DateTime.fromMillisecondsSinceEpoch((j['time'] as num).round()),
      flat = j['flat'] as bool,
      inView = [for (final s in j['view'] as List) SkyObject(s as Json)],
      counts = [for (final n in j['counts'] as List) (n as num).round()],
      selected = j['selected'] == null ? null : SkyObject(j['selected'] as Json);
  final DateTime time;
  final bool flat;
  final List<SkyObject> inView;
  final List<int> counts;
  final SkyObject? selected;
}

/// The Earth with satellites and vehicles. Orbits are worked out in the browser, so time can be
/// moved freely without asking the server. The lists beside it carry the same information.
class GlobeView extends StatefulWidget {
  const GlobeView({
    super.key,
    required this.elements,
    required this.vehicles,
    required this.height,
    this.minElevation = 25,
    this.selected = 0,
    this.flat = false,
    this.playing = true,
    this.speed = 1,
    this.time,
    this.serving,
    this.orbits = true,
    this.visibleOnly = false,
    this.near = false,
    this.filter = '',
    this.onSelect,
    this.onReport,
  });

  /// Orbital elements as CSV.
  final String elements;

  /// The first one is the vehicle whose view of the sky is reported.
  final List<(double lat, double lon)> vehicles;
  final double height;
  final int minElevation, selected;
  final bool flat, playing, orbits, visibleOnly;

  /// Start closer to the vehicle.
  final bool near;
  final num speed;

  /// Moves the clock whenever it changes.
  final DateTime? time;

  /// Draw a line to this satellite only. Null draws one to each satellite in view.
  final String? serving;
  final String filter;
  final ValueChanged<int>? onSelect;
  final ValueChanged<SkyReport>? onReport;

  @override
  State<GlobeView> createState() => _GlobeViewState();
}

class _GlobeViewState extends State<GlobeView> {
  GlobeHandle? _globe;
  Widget? _host;
  bool _failed = false;
  Json _sent = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _host ??= globeWidget(
      options: jsonEncode({..._state(), 'vehicles': null}),
      onReady: (g) {
        if (!mounted) return;
        setState(() {
          _globe = g;
          _failed = g == null;
        });
        _sent = {};
        _globe?.load(widget.elements);
        _push();
      },
      onSelect: (id) => widget.onSelect?.call(id),
      onReport: (json) => widget.onReport?.call(SkyReport(jsonDecode(json) as Json)),
    );
    _push();
  }

  @override
  void didUpdateWidget(GlobeView old) {
    super.didUpdateWidget(old);
    if (old.elements != widget.elements) _globe?.load(widget.elements);
    _push();
  }

  Json _state() => {
    'flat': widget.flat,
    'dark': Theme.of(context).brightness == Brightness.dark,
    'playing': widget.playing,
    'speed': widget.speed,
    'minElevation': widget.minElevation,
    'selected': widget.selected,
    'orbits': widget.orbits,
    'visibleOnly': widget.visibleOnly,
    'near': widget.near,
    'filter': widget.filter,
    'still': MediaQuery.disableAnimationsOf(context),
    if (widget.serving != null) 'serving': widget.serving,
    if (widget.time != null) 'time': widget.time!.millisecondsSinceEpoch,
    'vehicles': [
      for (final (lat, lon) in widget.vehicles) {'lat': lat, 'lon': lon},
    ],
  };

  /// Sends only what changed, because resending the time would hold the clock still.
  void _push() {
    if (_globe == null) return;
    final now = _state();
    final next = {
      for (final e in now.entries)
        if (jsonEncode(_sent[e.key]) != jsonEncode(e.value)) e.key: e.value,
    };
    _sent = now;
    if (next.isNotEmpty) _globe!.update(jsonEncode(next));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SizedBox(
      height: widget.height,
      child: Semantics(
        label: 'Map of satellites and vehicles. The lists on this page show the same information.',
        child:
            _host == null || _failed
                ? Center(
                  child: Text(
                    'The globe could not start in this browser. The lists on this page still work.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: p.inkSoft),
                  ),
                )
                : Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(borderRadius: BorderRadius.circular(14), child: _host),
                    Align(
                      alignment: Alignment.topRight,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Zoom in',
                            onPressed: () => _globe?.zoom(0.8),
                            icon: const Icon(Icons.zoom_in),
                          ),
                          IconButton(
                            tooltip: 'Zoom out',
                            onPressed: () => _globe?.zoom(1.25),
                            icon: const Icon(Icons.zoom_out),
                          ),
                          IconButton(
                            tooltip: 'Back to the vehicle',
                            onPressed: () => _globe?.reset(),
                            icon: const Icon(Icons.center_focus_strong_outlined),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
      ),
    );
  }
}
