import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme.dart';

/// A small charting kit for this app: stacked panes sharing one x axis (bar index), each with its own y scale.
/// Drag or tap to move a crosshair across all panes; [PaneChart.info] renders the readout for the picked bar above
/// the chart (no floating tooltip to cover the data on a small screen).

sealed class Mark {
  const Mark();
}

class LineMark extends Mark {
  const LineMark(this.values, this.color, {this.width = 1.75, this.dashed = false, this.area = false});
  final List<double?> values;
  final Color color;
  final double width;
  final bool dashed;
  final bool area; // fill down to zero (or the pane bottom when zero is out of range)
}

class CandleMark extends Mark {
  const CandleMark(this.open, this.high, this.low, this.close);
  final List<double?> open, high, low, close;
}

class BarMark extends Mark {
  const BarMark(this.values, this.colorOf);
  final List<double?> values;
  final Color Function(int i) colorOf;
}

class HLineMark extends Mark {
  const HLineMark(this.y, this.color, {this.label, this.dashed = true});
  final double y;
  final Color color;
  final String? label;
  final bool dashed;
}

class BandMark extends Mark {
  const BandMark(this.y1, this.y2, this.color);
  final double y1, y2;
  final Color color;
}

class VLineMark extends Mark {
  const VLineMark(this.index, this.color, {this.label});
  final int index;
  final Color color;
  final String? label;
}

class DotMark extends Mark {
  const DotMark(this.index, this.y, this.color, {this.label});
  final int index;
  final double y;
  final Color color;
  final String? label;
}

class Pane {
  const Pane({
    required this.height,
    required this.marks,
    this.min,
    this.max,
    this.format,
    this.includeZero = false,
    this.ticks,
  });
  final double height;
  final List<Mark> marks;
  final double? min, max; // fixed range; otherwise fitted to the marks
  final String Function(double v)? format;
  final bool includeZero;
  final List<double>? ticks; // axis labels at these values instead of four even steps
}

class PaneChart extends StatefulWidget {
  const PaneChart({super.key, required this.labels, required this.panes, this.info, this.axisWidth = 52});
  final List<String> labels; // x label (date) per bar
  final List<Pane> panes;
  final Widget Function(int index)? info;
  final double axisWidth;
  @override
  State<PaneChart> createState() => _PaneChartState();
}

class _PaneChartState extends State<PaneChart> {
  int? _sel;

  void _pick(Offset local, double width) {
    final n = widget.labels.length;
    if (n == 0) return;
    final plotW = width - widget.axisWidth;
    final i = ((local.dx / plotW) * n).floor().clamp(0, n - 1);
    if (i != _sel) setState(() => _sel = i);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final n = widget.labels.length;
    final sel = _sel ?? (n - 1);
    final total = widget.panes.fold<double>(0, (s, x) => s + x.height) + 22;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.info != null && n > 0) Padding(padding: const EdgeInsets.only(bottom: 6), child: widget.info!(sel)),
        LayoutBuilder(
          builder: (context, c) {
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _pick(d.localPosition, c.maxWidth),
              onHorizontalDragStart: (d) => _pick(d.localPosition, c.maxWidth),
              onHorizontalDragUpdate: (d) => _pick(d.localPosition, c.maxWidth),
              child: CustomPaint(
                size: Size(c.maxWidth, total),
                painter: _Painter(
                  widget.labels,
                  widget.panes,
                  _sel,
                  p,
                  widget.axisWidth,
                  DefaultTextStyle.of(context).style.fontFamily,
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _Painter extends CustomPainter {
  _Painter(this.labels, this.panes, this.sel, this.p, this.axisW, this.font);
  final List<String> labels;
  final List<Pane> panes;
  final int? sel;
  final Palette p;
  final double axisW;
  final String? font;

  TextPainter _text(String s, Color c, {double size = 10.5, FontWeight? weight}) => TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(color: c, fontSize: size, fontFamily: font, fontWeight: weight),
    ),
    textDirection: TextDirection.ltr,
  )..layout();

  (double, double) _range(Pane pane) {
    var lo = double.infinity, hi = -double.infinity;
    void add(double? v) {
      if (v == null || !v.isFinite) return;
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }

    for (final m in pane.marks) {
      switch (m) {
        case LineMark(:final values):
          values.forEach(add);
        case CandleMark(:final high, :final low):
          high.forEach(add);
          low.forEach(add);
        case BarMark(:final values):
          values.forEach(add);
          add(0);
        case HLineMark(:final y):
          add(y);
        case BandMark(:final y1, :final y2):
          add(y1);
          add(y2);
        case DotMark(:final y):
          add(y);
        case VLineMark():
          break;
      }
    }
    if (pane.includeZero) add(0);
    if (!lo.isFinite) return (0, 1);
    if (pane.min != null) lo = pane.min!;
    if (pane.max != null) hi = pane.max!;
    if (pane.min == null || pane.max == null) {
      final pad = (hi - lo) == 0 ? (hi.abs() * 0.02 + 1) : (hi - lo) * 0.06;
      if (pane.min == null) lo -= pad;
      if (pane.max == null) hi += pad;
    }
    return (lo, hi);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final n = labels.length;
    if (n == 0) return;
    final plotW = size.width - axisW;
    final step = plotW / n;
    double xc(int i) => (i + 0.5) * step;
    final gridPaint = Paint()
      ..color = p.grid
      ..strokeWidth = 1;
    var top = 0.0;

    for (final pane in panes) {
      final (lo, hi) = _range(pane);
      final h = pane.height;
      final y0 = top + 6, y1 = top + h - 4;
      double yv(double v) => y1 - (v - lo) / (hi - lo) * (y1 - y0);
      final fmt = pane.format ?? (v) => v.toStringAsFixed(2);

      // grid + axis labels (right side)
      for (final v in pane.ticks ?? [for (var k = 0; k <= 3; k++) lo + (hi - lo) * (k + 0.5) / 4]) {
        final y = yv(v);
        canvas.drawLine(Offset(0, y), Offset(plotW, y), gridPaint);
        final tp = _text(fmt(v), p.muted);
        tp.paint(canvas, Offset(plotW + 4, y - tp.height / 2));
      }

      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, top, plotW, h));
      for (final m in pane.marks) {
        switch (m) {
          case BandMark(:final y1, :final y2, :final color):
            canvas.drawRect(
              Rect.fromLTRB(0, yv(math.max(y1, y2)), plotW, yv(math.min(y1, y2))),
              Paint()..color = color.withValues(alpha: 0.14),
            );
          case BarMark(:final values, :final colorOf):
            final base = yv(lo <= 0 && hi >= 0 ? 0 : lo);
            final w = math.max(1.0, step * 0.72);
            for (var i = 0; i < n && i < values.length; i++) {
              final v = values[i];
              if (v == null) continue;
              final y = yv(v);
              canvas.drawRect(
                Rect.fromLTRB(xc(i) - w / 2, math.min(y, base), xc(i) + w / 2, math.max(y, base)),
                Paint()..color = colorOf(i),
              );
            }
          case CandleMark(:final open, :final high, :final low, :final close):
            final w = math.max(1.5, step * 0.7);
            for (var i = 0; i < n && i < close.length; i++) {
              final o = open[i], hh = high[i], l = low[i], c = close[i];
              if (o == null || hh == null || l == null || c == null) continue;
              final up = c >= o;
              final col = up ? p.good : p.bad;
              final line = Paint()
                ..color = col
                ..strokeWidth = 1;
              canvas.drawLine(Offset(xc(i), yv(hh)), Offset(xc(i), yv(l)), line);
              final r = Rect.fromLTRB(xc(i) - w / 2, yv(math.max(o, c)), xc(i) + w / 2, yv(math.min(o, c)) + 0.8);
              if (up) {
                canvas.drawRect(r, Paint()..color = p.surface);
                canvas.drawRect(r, line..style = PaintingStyle.stroke);
              } else {
                canvas.drawRect(r, Paint()..color = col);
              }
            }
          case LineMark(:final values, :final color, :final width, :final dashed, :final area):
            final path = Path();
            var started = false;
            int? firstI, lastI;
            for (var i = 0; i < n && i < values.length; i++) {
              final v = values[i];
              if (v == null || !v.isFinite) continue;
              final pt = Offset(xc(i), yv(v));
              if (!started) {
                path.moveTo(pt.dx, pt.dy);
                started = true;
                firstI = i;
              } else {
                path.lineTo(pt.dx, pt.dy);
              }
              lastI = i;
            }
            if (!started) break;
            if (area) {
              final base = yv(lo <= 0 && hi >= 0 ? 0 : lo);
              final fill = Path.from(path)
                ..lineTo(xc(lastI!), base)
                ..lineTo(xc(firstI!), base)
                ..close();
              canvas.drawPath(fill, Paint()..color = color.withValues(alpha: 0.12));
            }
            final paint = Paint()
              ..color = color
              ..strokeWidth = width
              ..style = PaintingStyle.stroke
              ..strokeJoin = StrokeJoin.round
              ..strokeCap = StrokeCap.round;
            canvas.drawPath(dashed ? _dash(path, 5, 3) : path, paint);
          case HLineMark(:final y, :final color, :final label, :final dashed):
            final py = yv(y);
            final path = Path()
              ..moveTo(0, py)
              ..lineTo(plotW, py);
            canvas.drawPath(
              dashed ? _dash(path, 5, 3) : path,
              Paint()
                ..color = color
                ..strokeWidth = 1.1
                ..style = PaintingStyle.stroke,
            );
            if (label != null) _text(label, color, weight: FontWeight.w600).paint(canvas, Offset(4, py - 14));
          case VLineMark(:final index, :final color, :final label):
            if (index < 0 || index >= n) break;
            final path = Path()
              ..moveTo(xc(index), top)
              ..lineTo(xc(index), top + h);
            canvas.drawPath(
              _dash(path, 3, 3),
              Paint()
                ..color = color
                ..strokeWidth = 1
                ..style = PaintingStyle.stroke,
            );
            if (label != null) _text(label, color).paint(canvas, Offset(xc(index) + 3, top + 2));
          case DotMark(:final index, :final y, :final color, :final label):
            if (index < 0 || index >= n) break;
            final c = Offset(xc(index), yv(y));
            canvas.drawCircle(c, 5, Paint()..color = p.surface);
            canvas.drawCircle(c, 3.6, Paint()..color = color);
            if (label != null) _text(label, color, weight: FontWeight.w600).paint(canvas, c + const Offset(-6, 6));
        }
      }
      canvas.restore();
      top += h;
    }

    // x labels: first, middle, last
    for (final i in {0, n ~/ 2, n - 1}) {
      final tp = _text(labels[i], p.muted);
      final x = (xc(i) - tp.width / 2).clamp(0.0, plotW - tp.width);
      tp.paint(canvas, Offset(x, top + 5));
    }
    canvas.drawLine(Offset(0, top), Offset(plotW, top), Paint()..color = p.baseline);

    if (sel != null && sel! < n) {
      canvas.drawLine(
        Offset(xc(sel!), 0),
        Offset(xc(sel!), top),
        Paint()
          ..color = p.text2.withValues(alpha: 0.6)
          ..strokeWidth = 1,
      );
    }
  }

  Path _dash(Path src, double on, double off) {
    final out = Path();
    for (final m in src.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        out.addPath(m.extractPath(d, math.min(d + on, m.length)), Offset.zero);
        d += on + off;
      }
    }
    return out;
  }

  @override
  bool shouldRepaint(_Painter old) => old.sel != sel || old.panes != panes || old.labels != labels || old.p != p;
}

/// Key for a legend: a colored line (dashed when [dashed]) beside its label.
class LegendItem {
  const LegendItem(this.label, this.color, {this.dashed = false});
  final String label;
  final Color color;
  final bool dashed;
}

class ChartLegend extends StatelessWidget {
  const ChartLegend(this.items, {super.key});
  final List<LegendItem> items;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Wrap(
      spacing: 12,
      runSpacing: 4,
      children: [
        for (final it in items)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CustomPaint(size: const Size(18, 10), painter: _KeyPainter(it.color, it.dashed)),
              const SizedBox(width: 5),
              Flexible(
                child: Text(it.label, style: TextStyle(fontSize: 12, color: context.pal.text2)),
              ),
            ],
          ),
      ],
    ),
  );
}

class _KeyPainter extends CustomPainter {
  _KeyPainter(this.color, this.dashed);
  final Color color;
  final bool dashed;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    if (dashed) {
      canvas.drawLine(Offset(1, size.height / 2), Offset(7, size.height / 2), paint);
      canvas.drawLine(Offset(11, size.height / 2), Offset(17, size.height / 2), paint);
    } else {
      canvas.drawLine(Offset(1, size.height / 2), Offset(17, size.height / 2), paint);
    }
  }

  @override
  bool shouldRepaint(_KeyPainter old) => old.color != color || old.dashed != dashed;
}

/// Readout row for the picked bar: date, then label/value pairs.
class ChartInfo extends StatelessWidget {
  const ChartInfo(this.date, this.items, {super.key});
  final String date;
  final List<(String, String, Color?)> items;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Wrap(
      spacing: 12,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          date,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.text),
        ),
        for (final (k, v, c) in items)
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '$k ',
                  style: TextStyle(color: p.text2),
                ),
                TextSpan(
                  text: v,
                  style: TextStyle(color: c ?? p.text, fontWeight: FontWeight.w600),
                ),
              ],
            ),
            style: const TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]),
          ),
      ],
    );
  }
}

/// Inline trend line, green when up over the window, red when down.
class Sparkline extends StatelessWidget {
  const Sparkline(this.values, {super.key, this.width = 96, this.height = 30});
  final List<double> values;
  final double width, height;
  @override
  Widget build(BuildContext context) {
    if (values.length < 2) return SizedBox(width: width, height: height);
    final up = values.last >= values.first;
    return CustomPaint(
      size: Size(width, height),
      painter: _SparkPainter(values, up ? context.pal.good : context.pal.bad),
    );
  }
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.v, this.color);
  final List<double> v;
  final Color color;
  @override
  void paint(Canvas canvas, Size s) {
    final lo = v.reduce(math.min), hi = v.reduce(math.max), span = (hi - lo) == 0 ? 1 : hi - lo;
    final path = Path();
    for (var i = 0; i < v.length; i++) {
      final x = 2 + i / (v.length - 1) * (s.width - 4);
      final y = s.height - 2 - (v[i] - lo) / span * (s.height - 4);
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 1.6
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) => old.v != v || old.color != color;
}
