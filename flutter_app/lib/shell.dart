import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'copilot_panel.dart';
import 'drive_controller.dart';
import 'live_controller.dart';
import 'mission.dart';
import 'pages/analytics_page.dart';
import 'pages/connectivity_page.dart';
import 'pages/demo_page.dart';
import 'pages/diagnostics_page.dart';
import 'pages/drive_page.dart';
import 'pages/lab_page.dart';
import 'pages/live_page.dart';
import 'pages/maintenance_page.dart';
import 'pages/models_page.dart';
import 'pages/network_page.dart';
import 'pages/overview_page.dart';
import 'pages/reliability_page.dart';
import 'pages/satellites_page.dart';
import 'pages/settings_page.dart';
import 'pages/trip_page.dart';
import 'settings.dart';
import 'theme.dart';

class _Page {
  const _Page(
    this.id,
    this.label,
    this.icon, {
    this.group,
    this.usesDrive = false,
    this.usesLive = false,
    this.words = const [],
  });
  final String id, label;

  /// Heading above this page in the menu. Set on the first page of each group.
  final String? group;
  final IconData icon;

  /// The replayed drive keeps moving while this page is open.
  final bool usesDrive;

  /// The live stream stays connected while this page is open.
  final bool usesLive;

  /// What someone might call this page out loud.
  final List<String> words;
}

const _pages = [
  _Page(
    'overview',
    'Overview',
    Icons.dashboard_outlined,
    group: 'Vehicle',
    usesDrive: true,
    words: ['overview', 'home'],
  ),
  _Page('drive', 'Live drive', Icons.speed_outlined, usesDrive: true, words: ['drive']),
  _Page(
    'diagnostics',
    'Diagnostics',
    Icons.build_outlined,
    usesDrive: true,
    words: ['diagnostic', 'diagnostics'],
  ),
  _Page(
    'maintenance',
    'Maintenance',
    Icons.event_available_outlined,
    usesDrive: true,
    words: ['maintenance'],
  ),
  _Page('trip', 'Trip planner', Icons.route_outlined, words: ['trip planner', 'trip']),
  _Page(
    'live',
    'Live fleet',
    Icons.podcasts_outlined,
    group: 'Fleet and network',
    usesLive: true,
    words: ['live fleet', 'fleet'],
  ),
  _Page(
    'satellites',
    'Satellite Intelligence',
    Icons.satellite_alt_outlined,
    words: ['satellite intelligence', 'satellites', 'globe'],
  ),
  _Page(
    'network',
    'Network Operations',
    Icons.hub_outlined,
    words: ['network operations', 'network'],
  ),
  _Page(
    'connectivity',
    'Connectivity Analytics',
    Icons.network_check,
    usesLive: true,
    words: ['connectivity analytics', 'connectivity'],
  ),
  _Page(
    'demo',
    'Engineering demo',
    Icons.play_circle_outline,
    group: 'Try it',
    words: ['engineering demo', 'demo'],
  ),
  _Page(
    'lab',
    'Simulation Lab',
    Icons.science_outlined,
    words: ['simulation lab', 'lab', 'simulation'],
  ),
  _Page('analytics', 'Analytics', Icons.query_stats, group: 'Evidence', words: ['analytics']),
  _Page(
    'models',
    'Model performance',
    Icons.fact_check_outlined,
    words: ['model performance', 'models'],
  ),
  _Page(
    'reliability',
    'Reliability',
    Icons.assignment_late_outlined,
    words: ['reliability', 'recalls', 'complaints'],
  ),
  _Page('settings', 'Settings', Icons.settings_outlined, words: ['settings']),
];

/// Addresses used by earlier versions.
const _renamed = {'recalls': 'reliability', 'accuracy': 'models'};

/// The page a spoken command asks for, such as "open the trip planner".
String? pageCommand(String heard) {
  final m = RegExp(
    r'^(?:please )?(?:open|show|go to|take me to|switch to) (?:me )?(?:the |my )?(.+?)(?: page| tab)?[.!]?$',
  ).firstMatch(heard.toLowerCase().trim());
  if (m == null) return null;
  return _pages.where((p) => p.words.contains(m[1])).firstOrNull?.id;
}

class Shell extends StatefulWidget {
  const Shell({
    super.key,
    required this.api,
    required this.settings,
    this.initialPath = '/',
    this.live,
  });
  final Api api;
  final AppSettings settings;
  final String initialPath;

  /// Replaced in tests.
  final LiveController? live;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  late final LiveController _live = widget.live ?? LiveController();
  late final AppLifecycleListener _lifecycle;
  bool _shown = true;
  late final DriveController _drive = DriveController(widget.api);
  late final MissionController _demo = MissionController(widget.api, 'demo');
  late final MissionController _lab = MissionController(widget.api, 'yosemite');
  late final CopilotController _copilot = CopilotController(widget.api, _context, widget.settings);
  late String _page;
  late final Set<String> _opened;

  _Page get _current => _pages.firstWhere((p) => p.id == _page);

  @override
  void initState() {
    super.initState();
    final path = widget.initialPath.replaceAll('/', '');
    final id = _renamed[path] ?? path;
    _page = _pages.any((p) => p.id == id) ? id : _pages.first.id;
    _opened = {_page};
    _drive.onScreen = _current.usesDrive;
    unawaited(_drive.start());
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _shown = state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
        _live.setVisible(_shown && _current.usesLive);
      },
    );
    _live
      ..addListener(_checkAlerts)
      ..setVisible(_current.usesLive);
    _drive.addListener(_checkAlerts);
    _copilot
      ..blocked =
          (() =>
              _page != 'live' && _mission == null && (_drive.drive?.uploaded ?? false)
                  ? 'The copilot can only read simulated drives, and your file is not kept on the '
                      'server. Choose a simulated drive to ask about it.'
                  : null)
      ..command = (heard) {
        final id = pageCommand(heard);
        if (id != null) _go(id);
        return id != null;
      };
  }

  /// The connected mission on screen, if there is one.
  MissionController? get _mission {
    final c = switch (_page) {
      'demo' => _demo,
      'lab' => _lab,
      _ => null,
    };
    return c?.mission == null ? null : c;
  }

  /// What the copilot should talk about: the mission or live truck on screen, or the drive being
  /// replayed.
  CopilotContext? _context() {
    if (_mission case final c?) {
      return CopilotContext(c.mission!.name, c.t, c.request, () => null);
    }
    final truck = _live.truck;
    if (_page == 'live' && truck != null) {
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
    _demo.dispose();
    _lab.dispose();
    _drive.dispose();
    _lifecycle.dispose();
    _live.dispose();
    super.dispose();
  }

  void _go(String id) {
    setState(() {
      _page = id;
      _opened.add(id);
    });
    _live.setVisible(_shown && _current.usesLive);
    _drive.onScreen = _current.usesDrive;
    _demo.onScreen = id == 'demo';
    _lab.onScreen = id == 'lab';
    unawaited(SystemNavigator.routeInformationUpdated(uri: Uri(path: '/$id')));
  }

  void _runDemo() {
    _go('demo');
    if (_demo.mission == null) {
      unawaited(_demo.openPreset(start: true));
    } else {
      _demo.restart();
    }
  }

  /// Docked beside the page on a wide screen, over it on a small one.
  bool get _docks => MediaQuery.sizeOf(context).width >= 1240;

  void _ask(String question) {
    unawaited(_copilot.ask(question));
    _openCopilot();
  }

  void _openCopilot() {
    if (_docks) {
      if (!widget.settings.copilotOpen) widget.settings.toggleCopilot();
      return;
    }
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
                child: CopilotPanel(_copilot, page: _page, onClose: () => Navigator.pop(context)),
              ),
            ),
      ),
    );
  }

  void _openMore() {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Palette.of(context).card,
        builder:
            (context) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 16, 12, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final p in _pages) ...[
                    if (p.group != null) _GroupTitle(p.group!),
                    if (!_tabs.contains(p.id))
                      _RailItem(
                        p.label,
                        p.icon,
                        selected: p.id == _page,
                        onTap: () {
                          Navigator.pop(context);
                          _go(p.id);
                        },
                      ),
                  ],
                ],
              ),
            ),
      ),
    );
  }

  /// The pages with their own tab on a phone. The rest are under More.
  static const _tabs = ['overview', 'live', 'diagnostics', 'trip'];

  Widget _build(String id) => switch (id) {
    'overview' => OverviewPage(_drive, widget.api, go: _go, ask: _ask, runDemo: _runDemo),
    'live' => LivePage(_live),
    'drive' => DrivePage(_drive),
    'diagnostics' => DiagnosticsPage(_drive),
    'maintenance' => MaintenancePage(_drive, widget.api),
    'trip' => TripPage(widget.api),
    'satellites' => SatellitesPage(widget.api),
    'network' => NetworkPage(widget.api),
    'connectivity' => ConnectivityPage(widget.api, _live),
    'demo' => DemoPage(_demo, widget.api, go: _go, ask: _ask),
    'lab' => LabPage(_lab, ask: _ask),
    'reliability' => ReliabilityPage(widget.api),
    'analytics' => AnalyticsPage(_drive, widget.api, ask: _ask),
    'models' => ModelsPage(widget.api),
    _ => SettingsPage(widget.settings, widget.api),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.settings,
    builder: (context, _) {
      final p = Palette.of(context);
      final screen = MediaQuery.sizeOf(context);
      final rail = screen.width >= 800;
      final wide = widget.settings.wideSidebar && screen.width >= 1000;
      final docked = _docks && widget.settings.copilotOpen;
      final content = IndexedStack(
        index: _pages.indexOf(_current),
        children: [
          for (final x in _pages)
            _opened.contains(x.id)
                // Hidden pages stop animating, so only the open one costs anything.
                ? TickerMode(
                  enabled: x.id == _page,
                  child: _PageScroll(key: ValueKey(x.id), child: _build(x.id)),
                )
                : const SizedBox(),
        ],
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
                    const SizedBox(width: 12),
                  ],
                ),
        body: SafeArea(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (rail)
                _Sidebar(
                  wide: wide,
                  canWiden: screen.width >= 1000,
                  page: _page,
                  go: _go,
                  onToggle: widget.settings.toggleSidebar,
                  onAsk: docked ? null : _openCopilot,
                ),
              Expanded(child: content),
              if (docked)
                Container(
                  width: 348,
                  decoration: BoxDecoration(
                    color: p.card,
                    border: Border(left: BorderSide(color: p.line)),
                  ),
                  child: CopilotPanel(
                    _copilot,
                    page: _page,
                    onClose: widget.settings.toggleCopilot,
                  ),
                ),
            ],
          ),
        ),
        bottomNavigationBar:
            rail
                ? null
                : NavigationBar(
                  selectedIndex: _tabs.contains(_page) ? _tabs.indexOf(_page) : _tabs.length,
                  onDestinationSelected: (i) => i < _tabs.length ? _go(_tabs[i]) : _openMore(),
                  destinations: [
                    for (final (id, label) in const [
                      ('overview', 'Overview'),
                      ('live', 'Fleet'),
                      ('diagnostics', 'Diagnose'),
                      ('trip', 'Trip'),
                    ])
                      NavigationDestination(
                        icon: Icon(_pages.firstWhere((x) => x.id == id).icon),
                        label: label,
                      ),
                    const NavigationDestination(icon: Icon(Icons.menu), label: 'More'),
                  ],
                ),
      );
    },
  );
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.wide,
    required this.canWiden,
    required this.page,
    required this.go,
    required this.onToggle,
    required this.onAsk,
  });
  final bool wide, canWiden;
  final String page;
  final void Function(String) go;
  final VoidCallback onToggle;

  /// Null while the copilot is already showing.
  final VoidCallback? onAsk;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return AnimatedContainer(
      duration: motion(context, 180),
      curve: Curves.easeOut,
      width: wide ? 226 : 68,
      decoration: BoxDecoration(border: Border(right: BorderSide(color: p.line))),
      child: LayoutBuilder(
        builder: (context, box) {
          // Labels appear only once there is room, so nothing overflows part way.
          final labels = box.maxWidth > 190;
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 20, 12, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight - 36),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: 30,
                        child:
                            labels
                                ? const Padding(padding: EdgeInsets.only(left: 10), child: _Brand())
                                : Icon(Icons.electric_car, color: p.good),
                      ),
                      const SizedBox(height: 18),
                      for (final x in _pages) ...[
                        if (x.group != null)
                          labels
                              ? _GroupTitle(x.group!)
                              : x.id == _pages.first.id
                              ? const SizedBox()
                              : const Divider(height: 17),
                        _RailItem(
                          x.label,
                          x.icon,
                          selected: x.id == page,
                          labelled: labels,
                          onTap: () => go(x.id),
                        ),
                      ],
                      if (onAsk != null) ...[
                        const SizedBox(height: 10),
                        if (labels)
                          OutlinedButton(onPressed: onAsk, child: const Text('Ask copilot'))
                        else
                          IconButton(
                            tooltip: 'Ask copilot',
                            onPressed: onAsk,
                            icon: const Icon(Icons.chat_bubble_outline, size: 20),
                          ),
                      ],
                    ],
                  ),
                  Column(
                    crossAxisAlignment:
                        labels ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                    children: [
                      const SizedBox(height: 16),
                      if (canWiden)
                        IconButton(
                          tooltip: wide ? 'Collapse menu' : 'Expand menu',
                          onPressed: onToggle,
                          icon: Icon(
                            wide
                                ? Icons.keyboard_double_arrow_left
                                : Icons.keyboard_double_arrow_right,
                            size: 20,
                          ),
                        ),
                      if (labels)
                        Padding(
                          padding: const EdgeInsets.only(left: 10, top: 8),
                          child: Text(
                            'Simulated vehicles. Independent project, not affiliated with Rivian or Amazon.',
                            style: TextStyle(fontSize: 12, height: 1.4, color: p.inkSoft),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _GroupTitle extends StatelessWidget {
  const _GroupTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 12, 10, 5),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Semantics(
        header: true,
        child: Text(text, style: TextStyle(fontSize: 12.5, color: Palette.of(context).inkSoft)),
      ),
    ),
  );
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
  const _RailItem(
    this.label,
    this.icon, {
    required this.selected,
    required this.onTap,
    this.labelled = true,
  });
  final String label;
  final IconData icon;
  final bool selected, labelled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final item = Material(
      color: selected ? p.raised : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: labelled ? 10 : 0, vertical: 9),
          child: Row(
            mainAxisAlignment: labelled ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              Icon(icon, size: 20, color: selected ? p.good : p.inkSoft),
              if (labelled) ...[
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
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Semantics(
        selected: selected,
        button: true,
        label: labelled ? null : label,
        child: labelled ? item : Tooltip(message: label, excludeFromSemantics: true, child: item),
      ),
    );
  }
}

/// Gives each page its own scroll position, since all pages stay alive.
class _PageScroll extends StatefulWidget {
  const _PageScroll({super.key, required this.child});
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
