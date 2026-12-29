import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'copilot_panel.dart';
import 'drive_controller.dart';
import 'live_controller.dart';
import 'pages/accuracy_page.dart';
import 'pages/drive_page.dart';
import 'pages/live_page.dart';
import 'pages/recalls_page.dart';
import 'pages/trip_page.dart';
import 'theme.dart';

const _pages = [
  ('live', 'Live', Icons.podcasts_outlined),
  ('drive', 'Drive', Icons.speed_outlined),
  ('trip', 'Trip', Icons.route_outlined),
  ('accuracy', 'Accuracy', Icons.fact_check_outlined),
  ('recalls', 'Recalls', Icons.assignment_late_outlined),
];

class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.api,
    required this.onToggleTheme,
    this.initialPath = '/',
    this.live,
  });
  final Api api;
  final String initialPath;

  /// Replaced in tests.
  final LiveController? live;
  final VoidCallback onToggleTheme;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  late final LiveController _live = widget.live ?? LiveController();
  late final AppLifecycleListener _lifecycle;
  bool _shown = true;
  late final DriveController _drive = DriveController(widget.api);
  late final CopilotController _copilot = CopilotController(widget.api, _context);
  late int _index;
  late final Set<int> _opened;

  @override
  void initState() {
    super.initState();
    final path = widget.initialPath.replaceAll('/', '');
    _index = _pages.indexWhere((p) => p.$1 == path);
    if (_index < 0) _index = 0;
    _opened = {_index};
    _drive.onScreen = _index == 1;
    unawaited(_drive.start());
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _shown = state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
        _live.setVisible(_shown && _index == 0);
      },
    );
    _live
      ..addListener(_checkAlerts)
      ..setVisible(_index == 0);
    _drive.addListener(_checkAlerts);
  }

  /// What the copilot should talk about: the selected live truck, or the drive being replayed.
  CopilotContext? _context() {
    final truck = _live.truck;
    if (_index == 0 && truck != null) {
      final asked = _live.t;
      return CopilotContext(truck.name, asked, {
        'truck': truck.index,
        't': asked - 1,
        'injections': _live.injections,
      }, () => truck.events.where((e) => e.severity != 'info' && e.t > asked).firstOrNull);
    }
    final d = _drive.drive;
    if (d == null) return null;
    final asked = _drive.t;
    return CopilotContext(
      '${d.name} drive',
      asked,
      {'scenario': d.scenario, 'seed': d.seed, 't': asked},
      () =>
          identical(d, _drive.drive)
              ? _drive.events.where((e) => e.severity != 'info' && e.t > asked).firstOrNull
              : null,
    );
  }

  int _raised = 0;
  void _checkAlerts() {
    final n = _drive.events.length + _live.trucks.fold<int>(0, (sum, x) => sum + x.events.length);
    if (n == _raised) return;
    _raised = n;
    _copilot.refresh();
  }

  @override
  void dispose() {
    _copilot.dispose();
    _drive.dispose();
    _lifecycle.dispose();
    _live.dispose();
    super.dispose();
  }

  void _go(int i) {
    setState(() {
      _index = i;
      _opened.add(i);
    });
    _live.setVisible(_shown && i == 0);
    _drive.onScreen = i == 1;
    unawaited(SystemNavigator.routeInformationUpdated(uri: Uri(path: '/${_pages[i].$1}')));
  }

  void _openCopilot() {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Palette.of(context).card,
        builder:
            (context) => Padding(
              padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
              child: FractionallySizedBox(
                heightFactor: 0.85,
                child: CopilotPanel(_copilot, onClose: () => Navigator.pop(context)),
              ),
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final rail = width >= 800;
    final docked = width >= 1240;
    final content = IndexedStack(
      index: _index,
      children: [
        for (final (i, page)
            in [
              LivePage(_live),
              DrivePage(_drive),
              TripPage(widget.api),
              AccuracyPage(widget.api),
              RecallsPage(widget.api),
            ].indexed)
          _opened.contains(i) ? _PageScroll(child: page) : const SizedBox(),
      ],
    );
    final theme = IconButton(
      tooltip: 'Switch light or dark',
      onPressed: widget.onToggleTheme,
      icon: const Icon(Icons.contrast),
    );
    return Scaffold(
      appBar:
          rail
              ? null
              : AppBar(
                backgroundColor: p.page,
                surfaceTintColor: Colors.transparent,
                title: const _Brand(),
                actions: [
                  OutlinedButton(onPressed: _openCopilot, child: const Text('Ask copilot')),
                  const SizedBox(width: 4),
                  theme,
                  const SizedBox(width: 4),
                ],
              ),
      body: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (rail)
              Container(
                width: 188,
                decoration: BoxDecoration(border: Border(right: BorderSide(color: p.line))),
                padding: const EdgeInsets.fromLTRB(12, 24, 12, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Padding(padding: EdgeInsets.only(left: 10), child: _Brand()),
                    const SizedBox(height: 26),
                    for (final (i, (_, label, icon)) in _pages.indexed)
                      _RailItem(label, icon, selected: i == _index, onTap: () => _go(i)),
                    if (!docked) ...[
                      const SizedBox(height: 12),
                      OutlinedButton(onPressed: _openCopilot, child: const Text('Ask copilot')),
                    ],
                    const Spacer(),
                    Align(alignment: Alignment.centerLeft, child: theme),
                    Padding(
                      padding: const EdgeInsets.only(left: 10, top: 8),
                      child: Text(
                        'Simulated vehicle. Independent project, not affiliated with Rivian.',
                        style: TextStyle(fontSize: 12, height: 1.4, color: p.inkSoft),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(child: content),
            if (docked)
              Container(
                width: 348,
                decoration: BoxDecoration(
                  color: p.card,
                  border: Border(left: BorderSide(color: p.line)),
                ),
                child: CopilotPanel(_copilot),
              ),
          ],
        ),
      ),
      bottomNavigationBar:
          rail
              ? null
              : NavigationBar(
                selectedIndex: _index,
                onDestinationSelected: _go,
                destinations: [
                  for (final (_, label, icon) in _pages)
                    NavigationDestination(icon: Icon(icon), label: label),
                ],
              ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand();
  @override
  Widget build(BuildContext context) => const Text(
    'Vehicle\u00A0Intelligence',
    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
  );
}

class _RailItem extends StatelessWidget {
  const _RailItem(this.label, this.icon, {required this.selected, required this.onTap});
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: selected ? p.line : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: selected ? p.ink : p.inkSoft),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: selected ? p.ink : p.inkSoft,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Gives each page its own scroll position, since all pages stay alive.
class _PageScroll extends StatefulWidget {
  const _PageScroll({required this.child});
  final Widget child;

  @override
  State<_PageScroll> createState() => _PageScrollState();
}

class _PageScrollState extends State<_PageScroll> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      PrimaryScrollController(controller: _controller, child: widget.child);
}
