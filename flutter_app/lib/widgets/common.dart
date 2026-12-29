import 'package:flutter/material.dart';

import '../theme.dart';

/// Scrolling page with a readable maximum width.
class PageBody extends StatelessWidget {
  const PageBody({
    super.key,
    required this.title,
    this.lead,
    this.trailing,
    required this.children,
  });
  final String title;
  final String? lead;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final wide = MediaQuery.sizeOf(context).width >= 700;
    return SingleChildScrollView(
      controller: PrimaryScrollController.maybeOf(context),
      padding: EdgeInsets.fromLTRB(wide ? 32 : 16, wide ? 28 : 18, wide ? 32 : 16, 96),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1120),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(header: true, child: Text(title, style: text.headlineMedium)),
                  ),
                  if (trailing != null) trailing!,
                ],
              ),
              if (lead != null) ...[
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: Text(
                    lead!,
                    style: text.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
                  ),
                ),
              ],
              const SizedBox(height: 22),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.padding = const EdgeInsets.all(18)});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(10)),
      child: child,
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 30, bottom: 12),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleLarge),
    ),
  );
}

/// Lays children out in equal columns, dropping to fewer when space is tight.
class Columns extends StatelessWidget {
  const Columns({super.key, required this.minWidth, this.max = 4, required this.children});
  final double minWidth;
  final int max;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      const gap = 12.0;
      var n = ((box.maxWidth + gap) / (minWidth + gap)).floor().clamp(1, max);
      // Two rows of two look better than three and a leftover.
      if (n == 3 && children.length == 4) n = 2;
      final width = (box.maxWidth - gap * (n - 1)) / n;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final c in children) SizedBox(width: width - 0.01, child: c)],
      );
    },
  );
}

class Reading extends StatelessWidget {
  const Reading({super.key, required this.label, required this.value, this.unit = '', this.note});
  final String label, value, unit;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: text.bodySmall!.copyWith(color: p.inkSoft)),
            const SizedBox(height: 2),
            Text.rich(
              TextSpan(
                text: value,
                style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                  fontFeatures: tabular,
                ),
                children: [
                  TextSpan(text: ' $unit', style: TextStyle(fontSize: 15, color: p.inkSoft)),
                ],
              ),
              maxLines: 1,
            ),
            if (note != null)
              Text(note!, style: text.bodySmall!.copyWith(color: p.inkSoft), maxLines: 2),
          ],
        ),
      ),
    );
  }
}

class ErrorNotice extends StatelessWidget {
  const ErrorNotice(this.message, {super.key, this.onRetry});
  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      liveRegion: true,
      child: Panel(
        child: Row(
          children: [
            Icon(Icons.cloud_off_outlined, color: p.critical),
            const SizedBox(width: 12),
            Expanded(child: Text(message)),
            if (onRetry != null) ...[
              const SizedBox(width: 12),
              OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
            ],
          ],
        ),
      ),
    );
  }
}

class Loading extends StatelessWidget {
  const Loading(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 48),
    child: Column(
      children: [
        const SizedBox.square(dimension: 26, child: CircularProgressIndicator(strokeWidth: 2.5)),
        const SizedBox(height: 14),
        Text(label, style: TextStyle(color: Palette.of(context).inkSoft)),
      ],
    ),
  );
}
