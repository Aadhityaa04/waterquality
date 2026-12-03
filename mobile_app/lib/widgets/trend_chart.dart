import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../theme.dart';

/// One point of a time series.
class TrendPoint {
  final DateTime t;
  final double v;
  const TrendPoint(this.t, this.v);
}

/// Smooth line chart with dot markers, light grid and an optional shaded healthy band.
/// No chart library: drawn with a CustomPainter so it follows the app palette exactly.
class TrendChart extends StatelessWidget {
  final List<TrendPoint> points;
  final int digits;
  final double height;
  final double? bandMin, bandMax;
  final Color? color;

  const TrendChart({
    super.key,
    required this.points,
    this.digits = 2,
    this.height = 200,
    this.bandMin,
    this.bandMax,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final label = Theme.of(context).textTheme.labelSmall!.copyWith(color: p.inkSoft);
    if (points.length < 2) {
      return SizedBox(height: height, child: Center(child: Text('Not enough readings for a chart yet', style: label)));
    }
    final sorted = [...points]..sort((a, b) => a.t.compareTo(b.t));
    final span = sorted.last.t.difference(sorted.first.t);
    final fmt = span.inHours < 24 ? DateFormat('HH:mm') : (span.inDays < 7 ? DateFormat('E') : DateFormat('d MMM'));
    return Semantics(
      label: 'Trend chart, ${sorted.length} readings',
      child: SizedBox(
        height: height,
        child: CustomPaint(
          size: Size.infinite,
          painter: _TrendPainter(sorted, color ?? p.teal, p, label, digits, fmt, bandMin, bandMax),
        ),
      ),
    );
  }
}

class _TrendPainter extends CustomPainter {
  final List<TrendPoint> pts;
  final Color color;
  final AppPalette p;
  final TextStyle textStyle;
  final int digits;
  final DateFormat fmt;
  final double? bandMin, bandMax;

  _TrendPainter(this.pts, this.color, this.p, this.textStyle, this.digits, this.fmt, this.bandMin, this.bandMax);

  @override
  void paint(Canvas canvas, Size size) {
    const left = 40.0, bottom = 22.0, top = 8.0, right = 6.0;
    final w = size.width - left - right, h = size.height - top - bottom;

    var lo = pts.map((e) => e.v).reduce(math.min);
    var hi = pts.map((e) => e.v).reduce(math.max);
    if (hi - lo < 1e-9) { lo -= 1; hi += 1; }
    final pad = (hi - lo) * 0.15;
    lo -= pad; hi += pad;
    final t0 = pts.first.t.millisecondsSinceEpoch.toDouble();
    final t1 = math.max(pts.last.t.millisecondsSinceEpoch.toDouble(), t0 + 1);

    double y(double v) => top + (1 - (v - lo) / (hi - lo)) * h;
    Offset at(TrendPoint e) => Offset(left + (e.t.millisecondsSinceEpoch - t0) / (t1 - t0) * w, y(e.v));

    // Healthy band.
    if (bandMin != null || bandMax != null) {
      final yTop = y(math.min(bandMax ?? hi, hi)).clamp(top, top + h);
      final yBot = y(math.max(bandMin ?? lo, lo)).clamp(top, top + h);
      if (yBot > yTop) {
        canvas.drawRect(Rect.fromLTRB(left, yTop, left + w, yBot), Paint()..color = p.green.withValues(alpha: 0.08));
      }
    }

    // Grid + y labels.
    final grid = Paint()..color = p.line..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final gy = top + h * i / 4;
      canvas.drawLine(Offset(left, gy), Offset(left + w, gy), grid);
      _text(canvas, (hi - (hi - lo) * i / 4).toStringAsFixed(digits), Offset(0, gy - 7), left - 6, TextAlign.right);
    }
    // x labels: start, middle, end.
    for (final f in const [0.0, 0.5, 1.0]) {
      final t = DateTime.fromMillisecondsSinceEpoch((t0 + (t1 - t0) * f).round());
      final x = left + w * f;
      _text(canvas, fmt.format(t), Offset((x - 30).clamp(left, left + w - 60), top + h + 6), 60,
          f == 0 ? TextAlign.left : (f == 1 ? TextAlign.right : TextAlign.center));
    }

    // Smooth curve (Catmull-Rom converted to cubic Béziers).
    final o = pts.map(at).toList();
    final path = Path()..moveTo(o.first.dx, o.first.dy);
    for (var i = 0; i < o.length - 1; i++) {
      final p0 = i == 0 ? o[i] : o[i - 1];
      final p1 = o[i], p2 = o[i + 1];
      final p3 = i + 2 < o.length ? o[i + 2] : p2;
      final c1 = p1 + (p2 - p0) / 6;
      final c2 = p2 - (p3 - p1) / 6;
      path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p2.dx, p2.dy);
    }

    // Soft fill under the line.
    final fill = Path.from(path)
      ..lineTo(o.last.dx, top + h)
      ..lineTo(o.first.dx, top + h)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.22), color.withValues(alpha: 0.0)],
        ).createShader(Rect.fromLTWH(left, top, w, h)),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 2.4
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    // Dot markers (ringed) when there are few enough points to see them.
    if (o.length <= 40) {
      final ring = Paint()..color = p.card;
      final dot = Paint()..color = color;
      for (final e in o) {
        canvas.drawCircle(e, 4.2, ring);
        canvas.drawCircle(e, 2.8, dot);
      }
    } else {
      canvas.drawCircle(o.last, 4.2, Paint()..color = p.card);
      canvas.drawCircle(o.last, 2.8, Paint()..color = color);
    }
  }

  void _text(Canvas canvas, String s, Offset o, double width, TextAlign align) {
    final tp = TextPainter(text: TextSpan(text: s, style: textStyle), textAlign: align, textDirection: TextDirection.ltr)
      ..layout(minWidth: width, maxWidth: width);
    tp.paint(canvas, o);
  }

  @override
  bool shouldRepaint(covariant _TrendPainter old) => old.pts != pts || old.color != color || old.p != p;
}

/// Rounded vertical bars (e.g. daily averages), last bar highlighted.
class BarStrip extends StatelessWidget {
  final List<double?> values;
  final List<String> labels;
  final double height;
  const BarStrip({super.key, required this.values, required this.labels, this.height = 120});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final present = values.whereType<double>();
    final hi = present.isEmpty ? 1.0 : present.reduce(math.max);
    final lo = present.isEmpty ? 0.0 : present.reduce(math.min);
    final range = (hi - lo).abs() < 1e-9 ? 1.0 : hi - lo;
    return SizedBox(
      height: height,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < values.length; i++)
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: FractionallySizedBox(
                      heightFactor: values[i] == null ? 0.06 : 0.25 + 0.75 * (values[i]! - lo) / range,
                      child: Container(
                        width: 14,
                        decoration: BoxDecoration(
                          color: values[i] == null
                              ? p.line
                              : (i == values.length - 1 ? p.teal : p.teal.withValues(alpha: 0.45)),
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(labels[i], style: Theme.of(context).textTheme.labelSmall?.copyWith(color: p.inkSoft)),
              ]),
            ),
        ],
      ),
    );
  }
}
