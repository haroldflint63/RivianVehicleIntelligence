import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'drive_controller.dart' show clock;
import 'theme.dart';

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
  CopilotController(this._api, this._context);
  final Api _api;
  final CopilotContext? Function() _context;
  final List<ChatTurn> turns = [];
  bool busy = false;
  String? error;
  bool _disposed = false;

  /// Call when an alert is raised, so older answers can say they are out of date.
  void refresh() => notifyListeners();

  Future<void> ask(String question) async {
    final d = _context();
    if (busy || question.trim().isEmpty) return;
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
      final reply = await _api.ask([
        for (final t in recent)
          {
            'role': t.fromUser ? 'user' : 'assistant',
            'content': t.text.length > 1200 ? t.text.substring(0, 1200) : t.text,
          },
      ], d.request);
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

const _suggestions = [
  'Is anything wrong with the truck?',
  'Can I make it from San Francisco to Truckee, CA?',
  'How far can I go at 75 mph when it is 10 °F?',
  'Any 2022 R1T recalls about seat belts?',
];

const _toolNames = {
  'get_vehicle_status': 'vehicle sensors',
  'estimate_range': 'range model',
  'plan_trip': 'trip planner',
  'search_recalls': 'NHTSA recalls',
};

class CopilotPanel extends StatefulWidget {
  const CopilotPanel(this.controller, {super.key, this.onClose});
  final CopilotController controller;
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
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  });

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
      listenable: widget.controller,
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
                    for (final s in _suggestions)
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
                    Text(c.error!, style: TextStyle(color: p.critical)),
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
                  suffixIcon: IconButton(
                    tooltip: 'Send',
                    onPressed: () => _ask(_input.text),
                    icon: const Icon(Icons.arrow_upward, size: 20),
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
