import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/common.dart';

class RecallsPage extends StatefulWidget {
  const RecallsPage(this.api, {super.key});
  final Api api;

  @override
  State<RecallsPage> createState() => _RecallsPageState();
}

class _RecallsPageState extends State<RecallsPage> {
  String _model = 'R1T';
  int _year = 2022;
  late Future<List<Recall>> _data = widget.api.recalls(_model, _year);

  void _load() => setState(() => _data = widget.api.recalls(_model, _year));

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    return PageBody(
      title: 'Safety recalls',
      lead:
          'Live from NHTSA, the US road safety agency. A recall may cover only some trucks, so '
          'check your VIN at nhtsa.gov/recalls.',
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            DropdownMenu<String>(
              width: 140,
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
              width: 140,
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
          ],
        ),
        const SizedBox(height: 16),
        FutureBuilder(
          future: _data,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Loading('Asking NHTSA');
            }
            if (snap.hasError) return ErrorNotice('${snap.error}', onRetry: _load);
            final rows = snap.data!;
            if (rows.isEmpty) {
              return Panel(child: Text('NHTSA lists no recalls for the $_year $_model.'));
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${rows.length} ${rows.length == 1 ? 'recall' : 'recalls'} for the $_year $_model',
                  style: text.titleLarge,
                ),
                const SizedBox(height: 12),
                Material(
                  color: p.card,
                  borderRadius: BorderRadius.circular(10),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (final (i, r) in rows.indexed) ...[
                        if (i > 0) const Divider(),
                        _RecallTile(r, key: ValueKey(r.campaign)),
                      ],
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _RecallTile extends StatelessWidget {
  const _RecallTile(this.r, {super.key});
  final Recall r;

  /// NHTSA writes components in capitals, split by colons.
  static String _tidy(String s) {
    final part = s.split(':').take(2).join(', ').toLowerCase();
    return part.isEmpty ? 'Unspecified' : part[0].toUpperCase() + part.substring(1);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    Widget part(String title, String body) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [Text(title, style: text.titleMedium), Text(body)],
      ),
    );
    return ExpansionTile(
      shape: const Border(),
      iconColor: p.ink,
      collapsedIconColor: p.inkSoft,
      tilePadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
      childrenPadding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      title: Text(_tidy(r.component), style: text.titleMedium),
      subtitle: Text(
        '${r.campaign}, reported ${r.date}'
        '${r.overTheAir ? ', fixed by software update' : ''}'
        '${r.doNotDrive ? ', do not drive' : ''}',
        style: text.bodySmall!.copyWith(color: r.doNotDrive ? p.critical : p.inkSoft),
      ),
      children: [
        part('What is wrong', r.summary),
        part('Why it matters', r.consequence),
        part('The fix', r.remedy),
      ],
    );
  }
}
