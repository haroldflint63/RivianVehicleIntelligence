import 'package:flutter/material.dart';

import '../api.dart';
import '../mission.dart';
import '../theme.dart';
import 'globe_view.dart';

/// The globe at the moment a mission is showing, with a line to the satellite in use. Missions use
/// saved orbits and a fixed date, so a replay always shows the same sky.
class MissionGlobe extends StatefulWidget {
  const MissionGlobe(this.api, this.c, {super.key, required this.height});
  final Api api;
  final MissionController c;
  final double height;

  @override
  State<MissionGlobe> createState() => _MissionGlobeState();
}

class _MissionGlobeState extends State<MissionGlobe> {
  late final Future<Json> _elements = widget.api.elements(saved: true);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final m = widget.c.mission!;
    final t = widget.c.t;
    final serving = m.serving[t];
    final linked = m.active[t] == satelliteLink;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FutureBuilder(
          future: _elements,
          builder:
              (context, snap) =>
                  snap.hasData
                      ? GlobeView(
                        elements: snap.data!['csv'] as String,
                        // A few hundredths of a degree is nothing on a globe, so do not resend.
                        vehicles: [((m.lat[t] * 20).round() / 20, (m.lon[t] * 20).round() / 20)],
                        height: widget.height,
                        minElevation: m.minElevation.round(),
                        flat: MediaQuery.sizeOf(context).width < 700,
                        playing: false,
                        orbits: false,
                        near: true,
                        time: DateTime.fromMillisecondsSinceEpoch(((m.epoch + t) * 1000).round()),
                        serving: linked ? serving ?? '' : '',
                      )
                      : SizedBox(
                        height: widget.height,
                        child: Center(
                          child: Text(
                            snap.hasError ? 'The orbit data did not load.' : 'Loading orbits',
                            style: TextStyle(color: p.inkSoft),
                          ),
                        ),
                      ),
        ),
        const SizedBox(height: 8),
        Text(
          linked && serving != null
              ? 'Simulated link through $serving, ${m.range[t]?.round()} km away and '
                  '${m.elevation[t]?.round()}° up.'
              : '${m.satellites[t]} satellites are above ${m.minElevation.round()}°. None is in use.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: p.inkSoft, fontFeatures: tabular),
        ),
      ],
    );
  }
}
