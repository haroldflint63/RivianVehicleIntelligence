import 'dart:math';

import '../api.dart';

enum PartStatus { good, warning, critical, none }

/// One selectable part of the truck, and exactly which simulated readings describe it.
class TwinPart {
  const TwinPart(this.id, this.name, this.fault, this.note);
  final String id, name;

  /// The fault that lights this part up, or null when no detector covers it.
  final String? fault;
  final String note;
}

const twinParts = [
  TwinPart('battery', 'Battery pack', 'pack_resistance', 'Voltage under load reveals weak cells.'),
  TwinPart(
    'front_motor',
    'Front motor',
    'motor_cooling',
    'The simulator models one temperature for both motors.',
  ),
  TwinPart(
    'rear_motor',
    'Rear motor',
    'motor_cooling',
    'The simulator models one temperature for both motors.',
  ),
  TwinPart(
    'cooling',
    'Cooling system',
    'motor_cooling',
    'Judged by how well the motors shed heat.',
  ),
  TwinPart('tire_fl', 'Front left tire', 'tire_leak', 'Compared with the other three tires.'),
  TwinPart('tire_fr', 'Front right tire', 'tire_leak', 'Compared with the other three tires.'),
  TwinPart('tire_rl', 'Rear left tire', 'tire_leak', 'Compared with the other three tires.'),
  TwinPart('tire_rr', 'Rear right tire', 'tire_leak', 'Compared with the other three tires.'),
  TwinPart('regen', 'Regenerative braking', null, 'Braking returns energy to the battery.'),
  TwinPart('charge_port', 'Charging port', null, 'Not simulated, so there is nothing to show.'),
  TwinPart('suspension', 'Suspension', null, 'Not simulated, so there is nothing to show.'),
];

const _tires = ['tire_fl', 'tire_fr', 'tire_rl', 'tire_rr'];
const _titles = ['front left', 'front right', 'rear left', 'rear right'];

/// The state of the truck at one moment, ready for the 3D or 2D drawing.
class TwinState {
  TwinState(this.drive, this.t)
    : _events = [
        for (final e in drive.events)
          if (e.t <= t) e,
      ];
  final Drive drive;
  final int t;
  final List<VehicleEvent> _events;

  VehicleEvent? alert(TwinPart p) {
    if (p.fault == null) return null;
    for (final e in _events) {
      if (e.fault != p.fault) continue;
      final tire = _tires.indexOf(p.id);
      if (tire < 0 || e.title.contains(_titles[tire])) return e;
    }
    return null;
  }

  PartStatus status(TwinPart p) {
    if (p.id == 'charge_port' || p.id == 'suspension') return PartStatus.none;
    final a = alert(p);
    if (a == null) return _forecast(p) ? PartStatus.warning : PartStatus.good;
    return a.severity == 'critical' ? PartStatus.critical : PartStatus.warning;
  }

  /// Yellow before the alarm, when the forecast says one is more likely than not.
  bool _forecast(TwinPart p) => switch (drive.insights.warning(drive.insights.at(t))?.id) {
    'cooling' => p.id == 'cooling',
    'battery' => p.id == 'battery',
    'tire' =>
      _tires.contains(p.id) &&
          drive.tires[_tires.indexOf(p.id)][t] == drive.tires.map((x) => x[t]).reduce(min),
    _ => false,
  };

  List<(String, String)> readings(TwinPart p) {
    String f(double v, String unit, [int digits = 0]) => '${v.toStringAsFixed(digits)} $unit';
    final tire = _tires.indexOf(p.id);
    if (tire >= 0) {
      final psi = drive.tires[tire];
      return [('Pressure', f(psi[t], 'psi', 1)), ('At the start', f(psi[0], 'psi', 1))];
    }
    final gap = drive.motor[t] - drive.motorExpected[t];
    return switch (p.id) {
      'battery' => [
        ('Charge', f(drive.soc[t] * 100, '%')),
        ('Voltage', f(drive.voltage[t], 'V')),
        ('Temperature', f(drive.pack[t], '°F')),
        ('Power', f(drive.power[t], 'kW')),
      ],
      'front_motor' || 'rear_motor' => [
        ('Temperature', f(drive.motor[t], '°F')),
        ('Expected', f(drive.motorExpected[t], '°F')),
      ],
      'cooling' => [('Motor above expected', f(gap, '°F')), ('Outside', f(drive.outside[t], '°F'))],
      'regen' => [('Returning now', drive.power[t] < 0 ? f(-drive.power[t], 'kW') : 'Nothing')],
      _ => const [],
    };
  }

  /// Share of the way from cool to the limit, for the parts with a temperature.
  Map<String, double> get heat {
    double share(double f, double cool, double hot) => ((f - cool) / (hot - cool)).clamp(0, 1);
    final motor = share(drive.motor[t], 70, 266); // the simulated motor's power limit
    final pack = share(drive.pack[t], 32, 130);
    return {'front_motor': motor, 'rear_motor': motor, 'battery': pack};
  }
}
