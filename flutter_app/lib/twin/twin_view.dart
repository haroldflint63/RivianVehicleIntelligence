import 'dart:convert';

import 'package:flutter/material.dart';

import '../platform/platform.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/truck_diagram.dart';
import 'components.dart';

/// The truck in 3D where the browser allows it, and as a drawing where it does not. The chips
/// below select the same parts, so nothing depends on being able to click a 3D model.
class TwinView extends StatefulWidget {
  const TwinView({
    super.key,
    required this.state,
    required this.selected,
    required this.onSelect,
    this.height = 340,
  });
  final TwinState state;
  final String? selected;
  final ValueChanged<String?> onSelect;
  final double height;

  @override
  State<TwinView> createState() => _TwinViewState();
}

class _TwinViewState extends State<TwinView> {
  TwinHandle? _twin;
  bool _failed = false;
  bool _xray = true, _exploded = false, _thermal = false, _flow = true;
  String _sent = '';
  Widget? _host;

  @override
  void initState() {
    super.initState();
    _host = twinWidget(
      onReady: (h) {
        if (!mounted) return;
        setState(() {
          _twin = h;
          _failed = h == null;
        });
        _push();
      },
      onSelect: (id) => widget.onSelect(id.isEmpty ? null : id),
    );
  }

  @override
  void didUpdateWidget(TwinView old) {
    super.didUpdateWidget(old);
    _push();
  }

  void _push() {
    if (_twin == null) return;
    final s = widget.state;
    final json = jsonEncode({
      'status': {for (final p in twinParts) p.id: s.status(p).name},
      'heat': s.heat.map((k, v) => MapEntry(k, (v * 50).round() / 50)),
      'power': s.drive.power[s.t].round(),
      'speed': s.drive.speed[s.t].round(),
      'xray': _xray,
      'exploded': _exploded,
      'thermal': _thermal,
      'flow': _flow,
      'selected': widget.selected,
      'still': MediaQuery.disableAnimationsOf(context),
    });
    if (json == _sent) return;
    _sent = json;
    _twin!.update(json);
  }

  Widget _drawing() {
    final s = widget.state;
    final low = [
      for (final (i, id) in const ['tire_fl', 'tire_fr', 'tire_rl', 'tire_rr'].indexed)
        if (s.status(twinParts.firstWhere((p) => p.id == id)) != PartStatus.good) i,
    ];
    return Center(
      child: TruckDiagram(
        psi: [for (final tire in s.drive.tires) tire[s.t]],
        lowTire: low.firstOrNull,
        motorAlert: s.status(twinParts[1]) == PartStatus.critical,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final flat = _host == null || _failed;
    void set(VoidCallback change) {
      setState(change);
      _push();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: widget.height,
          child: Semantics(
            label: 'Truck diagram. Use the part buttons below to select a part.',
            child:
                flat
                    ? _drawing()
                    : Stack(
                      fit: StackFit.expand,
                      children: [
                        _host!,
                        Align(
                          alignment: Alignment.topRight,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Zoom in',
                                onPressed: () => _twin?.zoom(0.82),
                                icon: const Icon(Icons.zoom_in),
                              ),
                              IconButton(
                                tooltip: 'Zoom out',
                                onPressed: () => _twin?.zoom(1.22),
                                icon: const Icon(Icons.zoom_out),
                              ),
                              IconButton(
                                tooltip: 'Reset the view',
                                onPressed: () {
                                  widget.onSelect(null);
                                  _twin?.reset();
                                },
                                icon: const Icon(Icons.center_focus_strong_outlined),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
          ),
        ),
        if (flat && _host != null)
          Text(
            '3D is not available in this browser, so this is the 2D view.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: p.inkSoft),
          ),
        if (!flat) ...[
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              _Mode('X-ray', _xray, () => set(() => _xray = !_xray)),
              _Mode('Exploded', _exploded, () => set(() => _exploded = !_exploded)),
              _Mode('Heat', _thermal, () => set(() => _thermal = !_thermal)),
              _Mode('Energy flow', _flow, () => set(() => _flow = !_flow)),
            ],
          ),
          if (_thermal)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Blue is cool and red is at the limit. Only the motors and battery have a '
                'temperature in the simulation.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: p.inkSoft),
              ),
            ),
        ],
      ],
    );
  }
}

class _Mode extends StatelessWidget {
  const _Mode(this.label, this.on, this.onTap);
  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FilterChip(
    label: Text(label),
    selected: on,
    showCheckmark: false,
    selectedColor: Palette.of(context).primary,
    labelStyle: TextStyle(
      fontFamily: 'Barlow',
      fontSize: 13.5,
      fontWeight: FontWeight.w500,
      color: on ? Colors.white : Palette.of(context).ink,
    ),
    side: BorderSide(color: on ? Colors.transparent : Palette.of(context).line),
    backgroundColor: Palette.of(context).card,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    onSelected: (_) => onTap(),
  );
}

/// Keyboard and screen-reader friendly way to pick a part.
class PartPicker extends StatelessWidget {
  const PartPicker({
    super.key,
    required this.state,
    required this.selected,
    required this.onSelect,
  });
  final TwinState state;
  final String? selected;
  final ValueChanged<String?> onSelect;

  static (IconData, Color, String) look(PartStatus s, Palette p) => switch (s) {
    PartStatus.good => (Icons.check_circle, p.good, 'healthy'),
    PartStatus.warning => (Icons.warning_rounded, p.warning, 'warning'),
    PartStatus.critical => (Icons.error, p.critical, 'critical'),
    PartStatus.none => (Icons.remove_circle_outline, p.inkSoft, 'not simulated'),
  };

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final part in twinParts)
          Builder(
            builder: (context) {
              final (icon, color, word) = look(state.status(part), p);
              final on = part.id == selected;
              return Semantics(
                button: true,
                selected: on,
                label: '${part.name}, $word',
                excludeSemantics: true,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    backgroundColor: on ? p.raised : p.card,
                    side: BorderSide(color: on ? p.good : p.line),
                  ),
                  onPressed: () => onSelect(on ? null : part.id),
                  icon: Icon(icon, size: 16, color: color),
                  label: Text(part.name, style: const TextStyle(fontSize: 13.5)),
                ),
              );
            },
          ),
      ],
    );
  }
}

/// Readings and any alert for the selected part.
class PartDetail extends StatelessWidget {
  const PartDetail({super.key, required this.state, required this.partId});
  final TwinState state;
  final String partId;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final part = twinParts.firstWhere((x) => x.id == partId);
    final (icon, color, word) = PartPicker.look(state.status(part), p);
    final alert = state.alert(part);
    final sizes = text.bodySmall!.copyWith(color: p.inkSoft);
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text(part.name, style: text.titleMedium)),
              Text(word[0].toUpperCase() + word.substring(1), style: sizes),
            ],
          ),
          if (alert != null) ...[
            const SizedBox(height: 8),
            Text(alert.title, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(alert.detail),
          ],
          for (final (label, value) in state.readings(part))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Expanded(child: Text(label, style: TextStyle(color: p.inkSoft))),
                  Text(
                    value,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: tabular),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 10),
          Text(part.note, style: sizes),
        ],
      ),
    );
  }
}
