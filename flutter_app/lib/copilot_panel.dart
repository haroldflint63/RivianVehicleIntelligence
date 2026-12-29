import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'drive_controller.dart' show clock;
import 'platform/platform.dart';
import 'settings.dart';
import 'theme.dart';
import 'widgets/chart_view.dart';

class ChatTurn {
  ChatTurn.user(this.text, this.about) : fromUser = true, reply = null;
  ChatTurn.answer(CopilotReply this.reply, this.about) : fromUser = false, text = reply.text;
  final bool fromUser;
  final String text;

  /// The truck or drive this was about.
  final CopilotContext about;
  final CopilotReply? reply;
}

/// The vehicle a question is about.
class CopilotContext {
  const CopilotContext(this.label, this.at, this.request, this.alertSince);
  final String label;

  /// Seconds into the drive.
  final int at;

  /// The first alert raised on this vehicle after [at], if there has been one.
  final VehicleEvent? Function() alertSince;

  /// Identifies the vehicle and moment. The server recomputes the readings itself.
  final Json request;
}

class CopilotController extends ChangeNotifier {
  CopilotController(this._api, this._context, this.settings);
  final Api _api;
  final AppSettings settings;
  final CopilotContext? Function() _context;
  final List<ChatTurn> turns = [];
  bool busy = false;
  String? error;
  bool _disposed = false;

  /// Call when an alert is raised, so older answers can say they are out of date.
  void refresh() => notifyListeners();

  /// Why the vehicle on screen cannot be asked about, if it cannot.
  String? Function()? blocked;

  /// Moves the app when a voice command names a page. Returns true if it did.
  bool Function(String text)? command;

  void clear() {
    if (busy) return;
    turns.clear();
    error = null;
    quiet();
    notifyListeners();
  }

  Future<void> ask(String question) async {
    if (busy || question.trim().isEmpty) return;
    if (blocked?.call() case final String why) {
      error = why;
      notifyListeners();
      return;
    }
    final d = _context();
    if (d == null) {
      error = 'The vehicle data has not loaded yet. Ask again in a moment.';
      notifyListeners();
      return;
    }
    turns.add(ChatTurn.user(question.trim(), d));
    await _send(d);
  }

  Future<void> retry() async {
    final d = _context();
    if (busy || d == null || turns.isEmpty) return;
    // The viewer may have switched trucks since, so the question moves with them.
    turns.add(ChatTurn.user(turns.removeLast().text, d));
    await _send(d);
  }

  Future<void> _send(CopilotContext d) async {
    busy = true;
    error = null;
    notifyListeners();
    // Leave out other trucks, or an old answer about one could be taken as true of this one.
    final same = turns.where((t) => t.about.label == d.label).toList();
    final recent = same.length > 9 ? same.sublist(same.length - 9) : same;
    try {
      final reply = await _api.ask(
        [
          for (final t in recent)
            {
              'role': t.fromUser ? 'user' : 'assistant',
              'content': t.text.length > 1200 ? t.text.substring(0, 1200) : t.text,
            },
        ],
        {...d.request, 'engineer': settings.engineer},
      );
      turns.add(ChatTurn.answer(reply, d));
    } on ApiException catch (e) {
      error = e.message;
    }
    busy = false;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Questions worth asking on each page.
const _suggestions = {
  'satellites': [
    'Which satellites can the truck see right now?',
    'What happens if cellular fails?',
    'Compare how the fleet stays connected.',
  ],
  'network': ['Compare how the fleet stays connected.', 'Which truck needs attention first?'],
  'connectivity': [
    'How accurate is the outage prediction?',
    'Compare how the fleet stays connected.',
  ],
  'demo': [
    'Why did the truck switch links?',
    'What would happen with cellular only?',
    'Chart the signal and the waiting messages.',
  ],
  'lab': [
    'Explain what happened in this run.',
    'What if the satellite link fails now?',
    'Chart the signal and the waiting messages.',
  ],
  'diagnostics': [
    'What evidence supports this alert?',
    'Could a sensor be wrong instead of the part?',
    'Is it safe to keep driving?',
  ],
  'maintenance': [
    'What is most likely to need service?',
    'Why is the risk what it is right now?',
    'How accurate are these forecasts?',
  ],
  'trip': [
    'Can I make it from San Francisco to Truckee, CA?',
    'What is the weather in Truckee, CA for the next 12 hours?',
    'How far can I go at 75 mph when it is 10 °F?',
  ],
  'reliability': [
    'Any 2022 R1T recalls about seat belts?',
    'What do 2023 R1S owners complain about?',
  ],
  'analytics': [
    'Graph motor temperature against speed.',
    'Show battery voltage over the last five minutes.',
    'Compare highway and city energy use in a chart.',
  ],
  'models': [
    'How accurate are the fault detectors?',
    'How early does the model warn about battery faults?',
  ],
  '': [
    'Is anything wrong with the truck?',
    'Compare motor temperature with vehicle speed in a chart.',
    'Can I make it from San Francisco to Truckee, CA?',
    'Any 2022 R1T recalls about seat belts?',
  ],
};

const _toolNames = {
  'get_vehicle_status': 'vehicle sensors',
  'estimate_range': 'range model',
  'plan_trip': 'trip planner',
  'search_recalls': 'NHTSA recalls',
  'get_history': 'drive history',
  'predict_risk': 'risk model',
  'make_chart': 'drive history',
  'compare_drives': 'drive comparison',
  'search_complaints': 'NHTSA complaints',
  'get_forecast': 'Open-Meteo forecast',
  'model_performance': 'test results',
  'get_satellites': 'satellite orbits',
  'get_connection': 'connection state',
  'what_if_link_fails': 'link failure simulation',
  'compare_fleet_connections': 'fleet comparison',
  'rank_fleet_health': 'fleet health',
  'chart_connection': 'connection history',
};

class CopilotPanel extends StatefulWidget {
  const CopilotPanel(this.controller, {super.key, this.page = '', this.onClose});
  final CopilotController controller;

  /// The page being viewed, which decides the suggested questions.
  final String page;
  final VoidCallback? onClose;

  @override
  State<CopilotPanel> createState() => _CopilotPanelState();
}

class _CopilotPanelState extends State<CopilotPanel> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_toEnd);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_toEnd);
    _stop?.call();
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  });

  void Function()? _stop;
  String? _voiceProblem;

  void _listen() {
    if (_stop != null) return _stop!();
    quiet();
    setState(() {
      _voiceProblem = null;
      _stop = listen(
        (heard) {
          if (!mounted) return;
          if (widget.controller.command?.call(heard) ?? false) return;
          _ask(heard);
        },
        (problem) {
          if (!mounted) return;
          setState(() {
            _stop = null;
            _voiceProblem = problem.isEmpty ? null : problem;
          });
        },
      );
    });
  }

  void _ask(String q) {
    if (widget.controller.busy) return;
    _input.clear();
    unawaited(widget.controller.ask(q));
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.controller, widget.controller.settings]),
      builder: (context, _) {
        final c = widget.controller;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 8, 12),
              child: Row(
                children: [
                  Expanded(child: Text('Copilot', style: text.titleLarge)),
                  Tooltip(
                    message:
                        c.settings.engineer
                            ? 'Answers use technical terms'
                            : 'Answers use everyday words',
                    child: TextButton(
                      onPressed: () => c.settings.setEngineer(!c.settings.engineer),
                      child: Text(c.settings.engineer ? 'Engineer' : 'Plain'),
                    ),
                  ),
                  if (c.turns.isNotEmpty)
                    IconButton(
                      tooltip: 'New chat',
                      onPressed: c.busy ? null : c.clear,
                      icon: const Icon(Icons.add_comment_outlined, size: 20),
                    ),
                  if (widget.onClose != null)
                    IconButton(
                      tooltip: 'Close',
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close),
                    ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                children: [
                  if (c.turns.isEmpty) ...[
                    Text(
                      'Ask about the truck on screen, a real trip or official recalls. Every number in an '
                      'answer is checked against its source.',
                      style: text.bodyMedium!.copyWith(color: p.inkSoft),
                    ),
                    const SizedBox(height: 16),
                    for (final s in _suggestions[widget.page] ?? _suggestions['']!)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: OutlinedButton(
                          onPressed: () => _ask(s),
                          style: OutlinedButton.styleFrom(
                            alignment: Alignment.centerLeft,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          ),
                          child: Text(s),
                        ),
                      ),
                  ],
                  for (final t in c.turns) _Turn(t),
                  if (c.busy)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Text('Checking the data…', style: TextStyle(color: p.inkSoft)),
                    ),
                  if (c.error != null) ...[
                    Text(c.error!, style: TextStyle(color: p.criticalText)),
                    const SizedBox(height: 8),
                    if (c.turns.isNotEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton(onPressed: c.retry, child: const Text('Try again')),
                      ),
                  ],
                ],
              ),
            ),
            if (_stop != null || _voiceProblem != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    _voiceProblem ?? 'Listening. Ask a question or name a page to open.',
                    style: TextStyle(
                      fontSize: 13.5,
                      color: _voiceProblem == null ? p.inkSoft : p.criticalText,
                    ),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: TextField(
                controller: _input,
                focusNode: _focus,
                maxLength: 400,
                textInputAction: TextInputAction.send,
                onSubmitted: _ask,
                decoration: InputDecoration(
                  hintText: 'Ask a question',
                  counterText: '',
                  fillColor: p.page,
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (canListen)
                        IconButton(
                          tooltip: _stop == null ? 'Ask by voice' : 'Stop listening',
                          onPressed: _listen,
                          icon: Icon(
                            _stop == null ? Icons.mic_none : Icons.stop_circle_outlined,
                            size: 20,
                            color: _stop == null ? null : p.accent,
                          ),
                        ),
                      IconButton(
                        tooltip: 'Send',
                        onPressed: () => _ask(_input.text),
                        icon: const Icon(Icons.arrow_upward, size: 20),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Turn extends StatelessWidget {
  const _Turn(this.turn);
  final ChatTurn turn;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final r = turn.reply;
    if (r == null) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(left: 36, top: 8, bottom: 12),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(color: p.line, borderRadius: BorderRadius.circular(10)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(turn.text),
              Text(
                '${turn.about.label} at ${clock(turn.about.at)}',
                style: TextStyle(fontSize: 12.5, color: p.inkSoft),
              ),
            ],
          ),
        ),
      );
    }
    final newer = turn.about.alertSince();
    final sources = {for (final t in r.tools) _toolNames[t] ?? t}.join(', ');
    final (icon, color, note) = switch (r) {
      _ when r.model == null => (
        Icons.info_outline,
        p.inkSoft,
        'AI is unavailable right now. This comes straight from the vehicle data.',
      ),
      _ when !r.verified => (
        Icons.warning_amber_rounded,
        p.warning,
        'Some numbers here could not be matched to a source.',
      ),
      _ when sources.isEmpty => (
        Icons.info_outline,
        p.inkSoft,
        'Only the active alert list was used.',
      ),
      _ => (Icons.check, p.good, 'Numbers match: $sources'),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(liveRegion: true, child: SelectableText(turn.text)),
          if (r.chart != null)
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 6),
              child: ChartView(r.chart!, compact: true),
            ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(icon, size: 15, color: color),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(note, style: TextStyle(fontSize: 13, color: p.inkSoft, height: 1.35)),
              ),
              if (kIsWeb)
                IconButton(
                  tooltip: 'Read aloud',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => speak(turn.text),
                  icon: Icon(Icons.volume_up_outlined, size: 17, color: p.inkSoft),
                ),
            ],
          ),
          if (newer != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Semantics(
                liveRegion: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(severityIcon(newer.severity), size: 16, color: p.severity(newer.severity)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Out of date. New alert at ${clock(newer.t)}: ${newer.title}.',
                        style: const TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
