import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';
import '../widgets/common.dart';

class RecallResults extends StatelessWidget {
  const RecallResults(this.data, this.model, this.year, {super.key, required this.onRetry});
  final Future<List<Recall>> data;
  final String model;
  final int year;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    return FutureBuilder(
      future: data,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Loading('Asking NHTSA');
        }
        if (snap.hasError) return ErrorNotice('${snap.error}', onRetry: onRetry);
        final rows = snap.data!;
        if (rows.isEmpty) {
          return Panel(child: Text('NHTSA lists no recalls for the $year $model.'));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${rows.length} ${rows.length == 1 ? 'recall' : 'recalls'} for the $year $model',
              style: text.titleLarge,
            ),
            Text(
              'A recall may cover only some trucks. Check your VIN at nhtsa.gov/recalls.',
              style: TextStyle(color: p.inkSoft),
            ),
            const SizedBox(height: 12),
            Material(
              color: p.card,
              borderRadius: BorderRadius.circular(14),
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
        style: text.bodySmall!.copyWith(color: r.doNotDrive ? p.criticalText : p.inkSoft),
      ),
      children: [
        part('What is wrong', r.summary),
        part('Why it matters', r.consequence),
        part('The fix', r.remedy),
      ],
    );
  }
}
