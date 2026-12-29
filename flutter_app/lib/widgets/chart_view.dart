import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../api.dart';
import '../drive_controller.dart';
import '../platform/platform.dart';
import '../theme.dart';
import 'line_chart.dart';

/// Colours for up to six lines, in a fixed order.
const _lineDark = [0xFF338CED, 0xFFE76624, 0xFF2FB183, 0xFFC98500, 0xFFD55181, 0xFF9085E9];
const _lineLight = [0xFF257DE0, 0xFFD9541A, 0xFF1B8F6A, 0xFFA66F00, 0xFFC2477A, 0xFF5B4BC4];

/// What readings with the same unit have in common.
const _groups = {'°F': 'Temperatures', 'psi': 'Tire pressures', '%': 'Percentages'};

String _num(double v) =>
    v.abs() >= 100 || v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(1);

/// Draws any chart the server can describe, with CSV and image export.
class ChartView extends StatefulWidget {
  const ChartView(this.chart, {super.key, this.compact = false});
  final Json chart;
  final bool compact;

  @override
  State<ChartView> createState() => _ChartViewState();
}

class _ChartViewState extends State<ChartView> {
  final _picture = GlobalKey();
  final _cursor = ValueNotifier<int?>(null);

  Json get c => widget.chart;
  String get _title => c['title'] as String;
  Json get _signals => c['signals'] as Json;
  String _label(String id) => (_signals[id] as Json)['label'] as String;
  String _unit(String id) => (_signals[id] as Json)['unit'] as String;

  @override
  void dispose() {
    _cursor.dispose();
    super.dispose();
  }

  String _csv() {
    final rows = <List<Object?>>[];
    switch (c['kind']) {
      case 'line':
        final series = c['series'] as Json;
        rows.add(['t', for (final id in series.keys) '${_label(id)} (${_unit(id)})']);
        for (final (i, t) in (c['x'] as List).indexed) {
          rows.add([t, for (final v in series.values) (v as List)[i]]);
        }
      case 'scatter':
        rows.add([for (final id in _signals.keys.take(2)) '${_label(id)} (${_unit(id)})']);
        rows.addAll((c['points'] as List).cast<List<Object?>>());
      case 'compare_drives':
        rows.add(['Drive', '$_title (${c['unit']})']);
        for (final b in (c['bars'] as List).cast<Json>()) {
          rows.add([b['label'], b['value']]);
        }
      case 'histogram':
        rows.add(['From', 'Seconds']);
        for (final (i, n) in (c['counts'] as List).indexed) {
          rows.add([(c['low'] as num) + i * (c['bin_width'] as num), n]);
        }
      case 'correlation':
        rows.add(['', for (final id in _signals.keys) _label(id)]);
        for (final (i, id) in _signals.keys.indexed) {
          rows.add([_label(id), ...(c['matrix'] as List)[i] as List]);
        }
    }
    String cell(Object? v) => '${v ?? ''}'.contains(',') ? '"$v"' : '${v ?? ''}';
    return rows.map((r) => r.map(cell).join(',')).join('\n');
  }

  String get _file => _title.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-');

  Future<void> _savePicture() async {
    final box = _picture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await box.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes != null) download('$_file.png', bytes.buffer.asUint8List(), 'image/png');
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RepaintBoundary(
          key: _picture,
          child: ColoredBox(
            color: p.card,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (c['kind'] != 'line') ...[
                  Text(_title, style: text.titleMedium),
                  const SizedBox(height: 10),
                ],
                switch (c['kind']) {
                  'line' => _lines(p),
                  'scatter' => _scatter(p),
                  'histogram' => _bars(p, [
                    for (final (i, n) in (c['counts'] as List).cast<int>().indexed)
                      (
                        _num(_low + i * _width),
                        n.toDouble(),
                        '${_num(_low + i * _width)} to ${_num(_low + (i + 1) * _width)} '
                            '${_unit(_signals.keys.first)}: $n seconds',
                      ),
                  ]),
                  'compare_drives' => _ranked(p),
                  _ => _matrix(p),
                },
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            TextButton(
              onPressed: () => download('$_file.csv', utf8.encode(_csv()), 'text/csv'),
              child: const Text('Save data'),
            ),
            TextButton(onPressed: _savePicture, child: const Text('Save image')),
          ],
        ),
      ],
    );
  }

  double get _low => (c['low'] as num).toDouble();
  double get _width => (c['bin_width'] as num).toDouble();

  /// One chart per unit, lined up on the same time axis. Two units never share an axis.
  Widget _lines(Palette p) {
    final colors = p.page == Palette.dark.page ? _lineDark : _lineLight;
    final x = [for (final v in c['x'] as List) (v as num).toDouble()];
    final series = c['series'] as Json;
    final byUnit = <String, List<String>>{};
    for (final id in series.keys) {
      byUnit.putIfAbsent(_unit(id), () => []).add(id);
    }
    return Column(
      children: [
        for (final (k, e) in byUnit.entries.indexed) ...[
          if (k > 0) const SizedBox(height: 18),
          LineChart(
            title:
                '${e.value.length == 1 ? _label(e.value.first) : _groups[e.key] ?? 'Readings'} (${e.key})',
            x: x,
            height: widget.compact ? 130 : 190,
            cursor: _cursor,
            formatX: (v) => clock(v.round()),
            formatY: _num,
            minSpan: 2,
            marks: [
              for (final ev in (c['events'] as List).cast<Json>())
                ChartMark(
                  max(0, x.indexWhere((v) => v >= (ev['t'] as num))),
                  p.severity(ev['severity'] as String),
                ),
            ],
            series: [
              for (final id in e.value)
                ChartSeries(_label(id), [
                  for (final v in series[id] as List) (v as num).toDouble(),
                ], Color(colors[series.keys.toList().indexOf(id) % colors.length])),
            ],
          ),
        ],
      ],
    );
  }

  Widget _scatter(Palette p) {
    final ids = _signals.keys.toList();
    final r = c['correlation'] as num?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${_label(ids[1])} (${_unit(ids[1])}), up. ${_label(ids[0])} (${_unit(ids[0])}), across.'
          '${r == null ? '' : ' Correlation $r.'}',
          style: TextStyle(fontSize: 13, color: p.inkSoft),
        ),
        const SizedBox(height: 8),
        CustomPaint(
          size: Size(double.infinity, widget.compact ? 170 : 260),
          painter: _ScatterPainter([
            for (final q in c['points'] as List)
              Offset(((q as List)[0] as num).toDouble(), (q[1] as num).toDouble()),
          ], p),
        ),
      ],
    );
  }

  Widget _bars(Palette p, List<(String, double, String)> bars) {
    final top = bars.map((b) => b.$2).fold<double>(1, max);
    return SizedBox(
      height: widget.compact ? 150 : 220,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final (i, (label, value, tip)) in bars.indexed)
            Expanded(
              child: Tooltip(
                message: tip,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: FractionallySizedBox(
                          heightFactor: value / top,
                          child: Container(
                            margin: const EdgeInsets.symmetric(horizontal: 1),
                            decoration: BoxDecoration(
                              color: p.expected,
                              borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      i.isEven ? label : '',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.visible,
                      style: TextStyle(fontSize: 12, color: p.inkSoft),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _ranked(Palette p) => RankedBars([
    for (final b in (c['bars'] as List).cast<Json>())
      (
        b['label'] as String,
        (b['value'] as num).toDouble(),
        '${_num((b['value'] as num).toDouble())} ${c['unit']}',
      ),
  ]);

  Widget _matrix(Palette p) {
    final ids = _signals.keys.toList();
    final rows = c['matrix'] as List;
    // Blue for falling together, orange for opposite, and the card colour for no link.
    Color cell(num? v) =>
        v == null
            ? p.raised
            : Color.lerp(p.raised, v < 0 ? p.measured : p.expected, v.abs().toDouble() * 0.85)!;
    return Column(
      children: [
        for (final (i, id) in ids.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(
              children: [
                SizedBox(
                  width: widget.compact ? 96 : 170,
                  child: Text(
                    '${i + 1}. ${_label(id)}',
                    maxLines: 2,
                    style: const TextStyle(fontSize: 13, height: 1.2),
                  ),
                ),
                for (final (j, v) in (rows[i] as List).cast<num?>().indexed)
                  Expanded(
                    child: Tooltip(
                      message:
                          '${_label(id)} and ${_label(ids[j]).toLowerCase()}: '
                          '${v ?? 'one of them never changes'}',
                      child: Container(
                        height: 40,
                        margin: const EdgeInsets.only(left: 2),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: cell(v),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          v == null ? '–' : v.toStringAsFixed(widget.compact ? 1 : 2),
                          style: TextStyle(
                            fontSize: 13,
                            fontFeatures: tabular,
                            color: (v?.abs() ?? 0) > 0.55 ? Colors.white : p.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        Row(
          children: [
            SizedBox(width: widget.compact ? 96 : 170),
            for (var j = 0; j < ids.length; j++)
              Expanded(
                child: Text(
                  '${j + 1}',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: p.inkSoft),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Horizontal bars with the name and value written out.
class RankedBars extends StatelessWidget {
  const RankedBars(this.bars, {super.key, this.color});
  final List<(String, double, String)> bars;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final top = bars.map((b) => b.$2).fold<double>(1e-9, max);
    return Column(
      children: [
        for (final (label, value, shown) in bars)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(label)),
                      Text(
                        shown,
                        style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: tabular),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  FractionallySizedBox(
                    widthFactor: (value / top).clamp(0.005, 1.0),
                    child: Container(
                      height: 10,
                      decoration: BoxDecoration(
                        color: color ?? p.expected,
                        borderRadius: const BorderRadius.horizontal(right: Radius.circular(4)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _ScatterPainter extends CustomPainter {
  _ScatterPainter(this.points, this.p);
  final List<Offset> points;
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    const left = 44.0, bottom = 20.0;
    var box = Rect.fromPoints(points.first, points.first);
    for (final q in points) {
      box = box.expandToInclude(Rect.fromPoints(q, q));
    }
    final w = max(box.width, 1.0), h = max(box.height, 1.0);
    Offset at(Offset q) => Offset(
      left + 6 + (q.dx - box.left) / w * (size.width - left - 12),
      6 + (1 - (q.dy - box.top) / h) * (size.height - bottom - 12),
    );
    void label(String s, Offset o, {bool right = false}) {
      final tp = TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(fontFamily: 'Barlow', fontSize: 12, color: p.inkSoft),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(right ? o.dx - tp.width : o.dx - tp.width / 2, o.dy - tp.height / 2));
    }

    final grid = Paint()..color = p.line;
    for (var i = 0; i <= 3; i++) {
      final y = 6 + (size.height - bottom - 12) * i / 3;
      canvas.drawLine(Offset(left, y), Offset(size.width, y), grid);
      label(_num(box.bottom - h * i / 3), Offset(left - 8, y), right: true);
      final x = left + 20 + (size.width - left - 40) * i / 3;
      label(
        _num(box.left + w * (x - left - 6) / (size.width - left - 12)),
        Offset(x, size.height - 7),
      );
    }
    final dot = Paint()..color = p.expected.withValues(alpha: 0.55);
    for (final q in points) {
      canvas.drawCircle(at(q), 3.5, dot);
    }
  }

  @override
  bool shouldRepaint(_ScatterPainter old) => old.points != points || old.p != p;
}
