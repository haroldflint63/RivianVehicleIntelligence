import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/chart_view.dart';
import '../widgets/common.dart';
import 'recalls_page.dart';

/// Real-world records for real trucks: official recalls and unverified owner complaints.
class ReliabilityPage extends StatefulWidget {
  const ReliabilityPage(this.api, {super.key});
  final Api api;

  @override
  State<ReliabilityPage> createState() => _ReliabilityPageState();
}

class _ReliabilityPageState extends State<ReliabilityPage> {
  String _model = 'R1T';
  int _year = 2022;
  String _query = '';
  bool _complaints = false;
  Timer? _typing;
  late Future<List<Recall>> _recalls = widget.api.recalls(_model, _year);
  Future<(Complaints, Complaints)>? _filed;

  void _load() => setState(() {
    _recalls = widget.api.recalls(_model, _year);
    _filed = null;
    if (_complaints) _file();
  });

  /// The chosen model first, then the other one for comparison.
  void _file() {
    final other = _model == 'R1T' ? 'R1S' : 'R1T';
    _filed = (
      widget.api.complaints(_model, _year, _query),
      widget.api.complaints(other, _year, _query),
    ).wait.onError<ParallelWaitError<Object?, Object?>>(
      (e, _) =>
          throw ((e.errors as (AsyncError?, AsyncError?)).$1 ??
                  (e.errors as (AsyncError?, AsyncError?)).$2)!
              .error,
    );
  }

  @override
  void dispose() {
    _typing?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageBody(
    title: 'Vehicle reliability',
    lead:
        'Public records for real Rivian trucks, live from NHTSA, the US road safety agency. '
        'Nothing here is about the simulated truck.',
    trailing: const SourceChip('Real data', real: true),
    children: [
      Wrap(
        spacing: 12,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('Recalls')),
              ButtonSegment(value: true, label: Text('Owner complaints')),
            ],
            selected: {_complaints},
            onSelectionChanged:
                (v) => setState(() {
                  _complaints = v.first;
                  if (_complaints && _filed == null) _file();
                }),
          ),
          DropdownMenu<String>(
            width: 120,
            label: const Text('Model'),
            initialSelection: _model,
            requestFocusOnTap: false,
            onSelected: (v) {
              _model = v ?? _model;
              _load();
            },
            dropdownMenuEntries: const [
              DropdownMenuEntry(value: 'R1T', label: 'R1T'),
              DropdownMenuEntry(value: 'R1S', label: 'R1S'),
            ],
          ),
          DropdownMenu<int>(
            width: 120,
            label: const Text('Year'),
            initialSelection: _year,
            requestFocusOnTap: false,
            onSelected: (v) {
              _year = v ?? _year;
              _load();
            },
            dropdownMenuEntries: [
              for (var y = 2022; y <= 2026; y++) DropdownMenuEntry(value: y, label: '$y'),
            ],
          ),
          if (_complaints)
            SizedBox(
              width: 220,
              child: TextField(
                maxLength: 60,
                decoration: const InputDecoration(
                  labelText: 'Search complaints',
                  counterText: '',
                  prefixIcon: Icon(Icons.search, size: 20),
                ),
                onChanged: (v) {
                  _typing?.cancel();
                  _typing = Timer(const Duration(milliseconds: 500), () {
                    if (!mounted) return;
                    setState(() {
                      _query = v.trim();
                      _file();
                    });
                  });
                },
              ),
            ),
        ],
      ),
      const SizedBox(height: 20),
      if (_complaints)
        FutureBuilder(
          future: _filed,
          builder:
              (context, snap) =>
                  snap.connectionState != ConnectionState.done
                      ? const Loading('Asking NHTSA')
                      : snap.hasError
                      ? ErrorNotice('${snap.error}', onRetry: () => setState(_file))
                      : _ComplaintResults(snap.data!.$1, snap.data!.$2, _model, _year, _query),
        )
      else
        RecallResults(_recalls, _model, _year, onRetry: _load),
    ],
  );
}

class _ComplaintResults extends StatefulWidget {
  const _ComplaintResults(this.ours, this.other, this.model, this.year, this.query);
  final Complaints ours, other;
  final String model, query;
  final int year;

  @override
  State<_ComplaintResults> createState() => _ComplaintResultsState();
}

class _ComplaintResultsState extends State<_ComplaintResults> {
  int _shown = 8;

  static String _month(String key) {
    const names = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    final parts = key.split('-');
    final m = parts.length < 2 ? null : int.tryParse(parts[1]);
    return m == null || m < 1 || m > 12 ? key : '${names[m - 1]} ${parts[0]}';
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final c = widget.ours;
    final otherModel = widget.model == 'R1T' ? 'R1S' : 'R1T';
    final matching = widget.query.isEmpty ? '' : ' mentioning “${widget.query}”';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Panel(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 20, color: p.accent),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'Owners wrote these reports. NHTSA has not verified them, so a complaint is not '
                  'proof of a defect. The counts are not failure rates either: a model with more '
                  'trucks on the road collects more complaints.',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (c.total == 0)
          Panel(
            child: Text(
              'NHTSA lists no complaints for the ${widget.year} ${widget.model}$matching.',
            ),
          )
        else ...[
          Text(
            '${c.total} ${c.total == 1 ? 'complaint' : 'complaints'} for the ${widget.year} '
            '${widget.model}$matching',
            style: text.titleLarge,
          ),
          Text(
            '${c.crashes} mention a crash and ${c.fires} a fire. The ${widget.year} $otherModel '
            'has ${widget.other.total}.',
            style: TextStyle(color: p.inkSoft),
          ),
          const SizedBox(height: 14),
          Columns(
            minWidth: 300,
            max: 2,
            children: [
              Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('What owners report', style: text.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      '${widget.model} count, with the $otherModel in brackets. One report can '
                      'name several parts.',
                      style: text.bodySmall!.copyWith(color: p.inkSoft),
                    ),
                    const SizedBox(height: 12),
                    RankedBars([
                      for (final e in c.byGroup.entries.take(7))
                        (
                          e.key,
                          e.value.toDouble(),
                          '${e.value} (${widget.other.byGroup[e.key] ?? 0})',
                        ),
                    ]),
                  ],
                ),
              ),
              Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('When they were filed', style: text.titleMedium),
                    const SizedBox(height: 16),
                    _Months(c.byMonth, _month),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Material(
            color: p.card,
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (i, r) in c.rows.take(_shown).indexed) ...[
                  if (i > 0) const Divider(),
                  ExpansionTile(
                    key: ValueKey(r.id),
                    shape: const Border(),
                    iconColor: p.ink,
                    collapsedIconColor: p.inkSoft,
                    tilePadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
                    childrenPadding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                    expandedCrossAxisAlignment: CrossAxisAlignment.start,
                    title: Text(r.groups.join(', '), style: text.titleMedium),
                    subtitle: Text(
                      'Filed ${r.filed}${r.crash ? ', crash reported' : ''}'
                      '${r.fire ? ', fire reported' : ''}',
                      style: text.bodySmall!.copyWith(color: p.inkSoft),
                    ),
                    children: [SelectableText(r.summary)],
                  ),
                ],
              ],
            ),
          ),
          if (_shown < c.rows.length)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(
                  onPressed: () => setState(() => _shown += 20),
                  child: const Text('Show more'),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _Months extends StatelessWidget {
  const _Months(this.counts, this.name);
  final Map<String, int> counts;
  final String Function(String) name;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // Quiet months count too, or gaps in the record would look like steady filing.
    final keys = counts.keys.toList()..sort();
    final months = <String>[];
    for (var d = DateTime.parse('${keys.first}-01'); ; d = DateTime(d.year, d.month + 1)) {
      final key = '${d.year}-${d.month.toString().padLeft(2, '0')}';
      months.add(key);
      if (key.compareTo(keys.last) >= 0) break;
    }
    final top = counts.values.reduce((a, b) => a > b ? a : b);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 150,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final m in months)
                Expanded(
                  child: Tooltip(
                    message: '${name(m)}: ${counts[m] ?? 0}',
                    child: Semantics(
                      label: '${name(m)}: ${counts[m] ?? 0}',
                      child: Container(
                        color: Colors.transparent,
                        height: 150,
                        alignment: Alignment.bottomCenter,
                        child: Container(
                          height: 2 + 146 * (counts[m] ?? 0) / top,
                          margin: const EdgeInsets.symmetric(horizontal: 1),
                          decoration: BoxDecoration(
                            color: counts[m] == null ? p.line : p.expected,
                            borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        DefaultTextStyle.merge(
          style: TextStyle(fontSize: 13, color: p.inkSoft),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [Text(name(months.first)), if (months.length > 1) Text(name(months.last))],
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Busiest month: $top',
          style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft),
        ),
      ],
    );
  }
}
