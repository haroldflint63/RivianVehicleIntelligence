import 'package:flutter/material.dart';

import '../api.dart';
import '../theme.dart';

/// Finds a city as you type. Hands back null until a suggestion is chosen.
class PlaceField extends StatelessWidget {
  const PlaceField(this.api, this.label, this.initial, this.width, this.onPicked, {super.key});
  final double width;
  final Api api;
  final String label;
  final Place? initial;
  final ValueChanged<Place?> onPicked;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    var latest = '';
    return SizedBox(
      width: width,
      child: Autocomplete<Place>(
        initialValue: TextEditingValue(text: initial?.label ?? ''),
        optionsBuilder: (value) async {
          final q = latest = value.text.trim();
          if (q.length < 2) return const [];
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (q != latest) return const [];
          try {
            return await api.places(q);
          } on ApiException {
            return const [];
          }
        },
        onSelected: onPicked,
        fieldViewBuilder:
            (context, text, focus, submit) => TextField(
              controller: text,
              focusNode: focus,
              decoration: InputDecoration(labelText: label, hintText: 'City'),
              // Typing invalidates the earlier pick until a suggestion is chosen.
              onChanged: (_) => onPicked(null),
              onSubmitted: (_) => submit(),
            ),
        optionsViewBuilder:
            (context, pick, options) => Align(
              alignment: Alignment.topLeft,
              child: Material(
                color: p.card,
                elevation: 6,
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: width,
                  child: ListView(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    children: [
                      for (final o in options)
                        ListTile(dense: true, title: Text(o.label), onTap: () => pick(o)),
                    ],
                  ),
                ),
              ),
            ),
      ),
    );
  }
}
