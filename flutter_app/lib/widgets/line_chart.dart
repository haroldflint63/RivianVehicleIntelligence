import 'dart:math';

import 'package:flutter/material.dart';

import '../theme.dart';

class ChartSeries {
  const ChartSeries(this.label, this.values, this.color, {this.width = 2});

  /// Empty hides the series from the legend, for context lines.
  final String label;
  final List<double> values;
  final Color color;
  final double width;
}

class ChartMark {
  const ChartMark(this.index, this.color);
  final int index;
  final Color color;
}

/// One-axis line chart with an optional range band and a tooltip on hover or drag.
class LineChart extends StatefulWidget {
  const LineChart({
    super.key,
    required this.title,
    required this.series,
    required this.x,
    required this.formatX,
    required this.formatY,
    this.visible,
    this.minY,
    this.maxY,
    this.minSpan = 1,
    this.low,
    this.high,
    this.bandLabel,
    this.threshold,
    this.thresholdLabel,
    this.marks = const [],
    this.height = 180,
    this.cursor,
  });

  /// Shared between charts so hovering one shows the same moment on all of them.
  final ValueNotifier<int?>? cursor;

  final String title;
  final List<ChartSeries> series;
  final List<double> x;
  final String Function(double) formatX, formatY;

  /// How many points to draw. The x axis always spans all of them.
  final int? visible;
  final double? minY, maxY, threshold;
  final double minSpan, height;
  final List<double>? low, high;
  final String? bandLabel, thresholdLabel;
  final List<ChartMark> marks;

  @override
  State<LineChart> createState() => _LineChartState();
}

class _LineChartState extends State<LineChart> {
  static const _left = 44.0;
  late final ValueNotifier<int?> _own = ValueNotifier(null);
  ValueNotifier<int?> get _cursor => widget.cursor ?? _own;

  @override
  void dispose() {
    _own.dispose();
    super.dispose();
  }

  int get _count => widget.visible ?? widget.x.length;

  void _pick(double dx, double width) {
    final x = widget.x;
    final at = x.first + ((dx - _left) / (width - _left)).clamp(0.0, 1.0) * (x.last - x.first);
    var best = 0;
    for (var i = 0; i < _count; i++) {
      if ((x[i] - at).abs() < (x[best] - at).abs()) best = i;
    }
    _cursor.value = best;
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder(valueListenable: _cursor, builder: (context, at, _) => _chart(at));

  Widget _chart(int? picked) {
    final p = Palette.of(context);
    final text = Theme.of(context).textTheme;
    final hover = picked == null ? null : min(picked, _count - 1);
    final at = hover ?? _count - 1;
    final legend = [
      for (final s in widget.series)
        if (s.label.isNotEmpty) (s.label, s.color, widget.formatY(s.values[at]), true),
      if (widget.bandLabel != null)
        (
          widget.bandLabel!,
          widget.series.first.color.withValues(alpha: 0.35),
          '${widget.formatY(widget.low![at])} to ${widget.formatY(widget.high![at])}',
          false,
        ),
    ];
    return Semantics(
      label:
          '${widget.title}. At ${widget.formatX(widget.x[at])}: '
          '${legend.map((l) => '${l.$1} ${l.$3}').join(', ')}.',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(widget.title, style: text.titleMedium)),
                Text(
                  hover == null ? '' : widget.formatX(widget.x[at]),
                  style: text.bodySmall!.copyWith(color: p.inkSoft, fontFeatures: tabular),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 16,
              runSpacing: 2,
              children: [
                for (final (label, color, value, isLine) in legend)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(width: 12, height: isLine ? 3 : 10, color: color),
                      const SizedBox(width: 6),
                      Text('$label ', style: text.bodySmall!.copyWith(color: p.inkSoft)),
                      Text(
                        value,
                        style: text.bodySmall!.copyWith(
                          fontWeight: FontWeight.w600,
                          fontFeatures: tabular,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder:
                  (context, box) => MouseRegion(
                    onHover: (e) => _pick(e.localPosition.dx, box.maxWidth),
                    onExit: (_) => _cursor.value = null,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (e) => _pick(e.localPosition.dx, box.maxWidth),
                      onHorizontalDragUpdate: (e) => _pick(e.localPosition.dx, box.maxWidth),
                      onHorizontalDragEnd: (_) => _cursor.value = null,
                      child: CustomPaint(
                        size: Size(box.maxWidth, widget.height),
                        painter: _ChartPainter(widget, p, _count, hover, _left),
                      ),
                    ),
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.c, this.p, this.count, this.hover, this.left);
  final LineChart c;
  final Palette p;
  final int count;
  final int? hover;
  final double left;

  /// Round tick step: 1, 2, 2.5 or 5 times a power of ten.
  static double _step(double span) {
    final raw = span / 3;
    final mag = pow(10, (log(raw) / ln10).floor()).toDouble();
    return mag * [1.0, 2.0, 2.5, 5.0, 10.0].firstWhere((m) => m * mag >= raw);
  }

  @override
  void paint(Canvas canvas, Size size) {
    const bottom = 20.0;
    // Scale to the whole series so the axis does not jump during playback.
    final all = [...c.series.expand((s) => s.values), ...?c.low, ...?c.high];
    var lo = c.minY ?? all.reduce(min), hi = c.maxY ?? all.reduce(max);
    if (hi - lo < c.minSpan) {
      final mid = (hi + lo) / 2;
      lo = mid - c.minSpan / 2;
      hi = mid + c.minSpan / 2;
    }
    final step = _step(hi - lo);
    if (c.minY == null) lo = (lo / step).floor() * step;
    if (c.maxY == null) hi = (hi / step).ceil() * step;
    final x0 = c.x.first, x1 = c.x.last;
    final plotH = size.height - bottom;
    double px(double x) => left + (x - x0) / max(x1 - x0, 1e-9) * (size.width - left);
    double py(double y) => 4 + (1 - (y - lo) / (hi - lo)) * (plotH - 4);

    void label(String s, Offset at, {bool right = false, Color? color}) {
      final tp = TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(
            fontFamily: 'Barlow',
            fontSize: 12,
            color: color ?? p.inkSoft,
            fontFeatures: tabular,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final dx = right ? at.dx - tp.width : at.dx.clamp(0.0, size.width - tp.width);
      tp.paint(canvas, Offset(dx, at.dy - tp.height / 2));
    }

    final grid =
        Paint()
          ..color = p.line
          ..strokeWidth = 1;
    for (var y = (lo / step).ceil() * step; y <= hi + step * 0.01; y += step) {
      canvas.drawLine(Offset(left, py(y)), Offset(size.width, py(y)), grid);
      label(c.formatY(y), Offset(left - 8, py(y)), right: true);
    }
    final ticks = size.width < 420 ? 3 : 4;
    for (var i = 0; i <= ticks; i++) {
      final x = x0 + (x1 - x0) * i / ticks;
      final half = i == 0 ? 0.0 : 14.0;
      label(c.formatX(x), Offset(px(x) - half, size.height - 7));
    }

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(left, 0, size.width, plotH + 1));
    if (c.low != null && c.high != null) {
      final band = Path()..moveTo(px(c.x[0]), py(c.high![0]));
      for (var i = 1; i < count; i++) {
        band.lineTo(px(c.x[i]), py(c.high![i]));
      }
      for (var i = count - 1; i >= 0; i--) {
        band.lineTo(px(c.x[i]), py(c.low![i]));
      }
      canvas.drawPath(band..close(), Paint()..color = c.series.first.color.withValues(alpha: 0.22));
    }
    for (final m in c.marks) {
      if (m.index >= count) continue;
      final x = px(c.x[m.index]);
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, plotH),
        Paint()
          ..color = m.color
          ..strokeWidth = 1.5,
      );
    }
    for (final s in c.series) {
      final path = Path()..moveTo(px(c.x[0]), py(s.values[0]));
      for (var i = 1; i < count; i++) {
        path.lineTo(px(c.x[i]), py(s.values[i]));
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = s.color
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = s.width,
      );
    }
    canvas.restore();

    if (c.threshold != null) {
      final y = py(c.threshold!);
      final dash =
          Paint()
            ..color = p.inkSoft
            ..strokeWidth = 1;
      for (var x = left; x < size.width; x += 8) {
        canvas.drawLine(Offset(x, y), Offset(min(x + 4, size.width), y), dash);
      }
      if (c.thresholdLabel != null) label(c.thresholdLabel!, Offset(left + 6, y - 9));
    }

    final at = hover ?? (count < c.x.length ? count - 1 : null);
    if (at == null) return;
    if (hover != null) {
      canvas.drawLine(Offset(px(c.x[at]), 0), Offset(px(c.x[at]), plotH), grid..color = p.inkSoft);
    }
    for (final s in c.series) {
      if (s.width < 2) continue;
      final o = Offset(px(c.x[at]), py(s.values[at]));
      canvas.drawCircle(o, 6, Paint()..color = p.card);
      canvas.drawCircle(o, 4, Paint()..color = s.color);
    }
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.count != count || old.hover != hover || old.c != c || old.p != p;
}
