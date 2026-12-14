import 'dart:ui' show PointMode;

import 'package:material_ui/material_ui.dart';

import '../models/annotation.dart';
import '../models/memo_shape.dart';
import 'measure_draft.dart';

/// 페이지 위에 메모(선, 형광펜, 글자)를 그린다.
/// 화면 표시와 사진 사본 만들기에 같이 쓴다.
class MemoPainter extends CustomPainter {
  MemoPainter(this.memo, {this.active, this.activeShape, this.draft, this.draftColor = const Color(0xFFD63B1F), super.repaint});

  final PageMemo? memo;
  final Stroke? active;
  final ShapeNote? activeShape;
  final MeasureDraft? draft;
  final Color draftColor;

  @override
  void paint(Canvas canvas, Size size) {
    paintMemo(canvas, size, memo, active: active, activeShape: activeShape);
    final d = draft;
    if (d != null && d.points.isNotEmpty) paintDraft(canvas, size, d, draftColor, memo?.scale);
  }

  @override
  bool shouldRepaint(covariant MemoPainter old) => true;
}

void paintMemo(Canvas canvas, Size size, PageMemo? memo, {Stroke? active, ShapeNote? activeShape, bool withPins = false}) {
  for (final sh in [...?memo?.shapes, ?activeShape]) {
    paintShapeNote(canvas, size, sh);
  }
  final strokes = [...?memo?.strokes, ?active];
  for (final s in strokes) {
    _paintStroke(canvas, size, s);
  }
  for (final m in memo?.measures ?? const <Measure>[]) {
    paintMeasure(canvas, size, m, memo?.scale);
  }
  for (final n in memo?.notes ?? const <TextNote>[]) {
    paintNote(canvas, size, n);
  }
  // 화면에서는 핀을 누를 수 있는 위젯으로 따로 그린다. 사진 사본에만 직접 그린다.
  if (withPins) {
    for (final p in memo?.pins ?? const <PinNote>[]) {
      paintPin(canvas, size, p);
    }
  }
}

void paintPin(Canvas canvas, Size size, PinNote pin) {
  final d = (size.width * 0.03).clamp(14.0, 120.0);
  final c = Offset(pin.position.dx * size.width, pin.position.dy * size.height);
  canvas.drawCircle(c, d / 2, Paint()..color = pin.color);
  canvas.drawCircle(
    c,
    d / 2,
    Paint()
      ..color = const Color(0xFFFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = d * 0.1,
  );
  final tp = TextPainter(
    text: TextSpan(
      text: '${pin.number}',
      style: TextStyle(color: const Color(0xFFFFFFFF), fontSize: d * 0.55, fontWeight: FontWeight.w800),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
}

void _paintStroke(Canvas canvas, Size size, Stroke s) {
  if (s.points.isEmpty) return;
  final paint = Paint()
    ..color = s.highlighter ? s.color.withValues(alpha: 0.35) : s.color
    ..strokeWidth = s.width * size.width
    ..style = PaintingStyle.stroke
    ..strokeCap = s.highlighter ? StrokeCap.square : StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final pts = s.points.map((o) => Offset(o.dx * size.width, o.dy * size.height)).toList();
  if (pts.length == 1) {
    canvas.drawPoints(PointMode.points, pts, paint);
    return;
  }
  final path = Path()..moveTo(pts.first.dx, pts.first.dy);
  for (final q in pts.skip(1)) {
    path.lineTo(q.dx, q.dy);
  }
  canvas.drawPath(path, paint);
}

void paintNote(Canvas canvas, Size size, TextNote n) {
  final tp = TextPainter(
    text: TextSpan(
      text: n.text,
      style: TextStyle(
        color: n.color,
        fontSize: n.fontSize * size.width,
        fontWeight: FontWeight.w600,
        height: 1.3,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: TextNote.maxWidth * size.width);
  final origin = Offset(n.position.dx * size.width, n.position.dy * size.height);
  final pad = n.fontSize * size.width * 0.35;
  final box = Rect.fromLTWH(origin.dx, origin.dy, tp.width + pad * 2, tp.height + pad * 2);
  canvas.drawRRect(
    RRect.fromRectAndRadius(box, Radius.circular(pad)),
    Paint()..color = const Color(0xF2FFF8E1),
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(box, Radius.circular(pad)),
    Paint()
      ..color = n.color
      ..style = PaintingStyle.stroke
      ..strokeWidth = (size.width * 0.0025).clamp(1.0, 6.0),
  );
  tp.paint(canvas, origin + Offset(pad, pad));
}

double _lineWidth(Size size) => (size.width * 0.0022).clamp(1.2, 8.0);

/// 치수 하나 그리기: 치수선(양 끝 눈금) / 기울기선 / 면적 구역 + 값 글자
void paintMeasure(Canvas canvas, Size size, Measure m, PageScale? scale) {
  final pts = m.points.map((o) => Offset(o.dx * size.width, o.dy * size.height)).toList();
  if (pts.length < 2) return;
  final lw = _lineWidth(size);
  final line = Paint()
    ..color = m.color
    ..strokeWidth = lw
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  if (m.kind == MeasureKind.area) {
    final path = Path()..addPolygon(pts, true);
    canvas.drawPath(path, Paint()..color = m.color.withValues(alpha: 0.15));
    canvas.drawPath(path, line);
  } else {
    canvas.drawLine(pts[0], pts[1], line);
    _ticks(canvas, pts[0], pts[1], lw * 5, line);
  }
  final aspect = size.height / size.width;
  final a = MeasureMath.labelAnchor(m);
  paintMeasureLabel(canvas, size, Offset(a.dx * size.width, a.dy * size.height), MeasureMath.label(m, aspect, scale), m.color);
}

/// 선 양 끝의 짧은 수직 눈금 (치수선 모양)
void _ticks(Canvas canvas, Offset a, Offset b, double len, Paint p) {
  final d = b - a;
  if (d.distance == 0) return;
  final n = Offset(-d.dy, d.dx) / d.distance * len;
  canvas.drawLine(a - n, a + n, p);
  canvas.drawLine(b - n, b + n, p);
}

void paintMeasureLabel(Canvas canvas, Size size, Offset center, String text, Color color) {
  final fs = (size.width * 0.016).clamp(10.0, 120.0);
  final tp = TextPainter(
    text: TextSpan(text: text, style: TextStyle(color: color, fontSize: fs, fontWeight: FontWeight.w800)),
    textDirection: TextDirection.ltr,
  )..layout();
  final pad = fs * 0.3;
  final box = Rect.fromCenter(center: center, width: tp.width + pad * 2, height: tp.height + pad);
  canvas.drawRRect(RRect.fromRectAndRadius(box, Radius.circular(pad)), Paint()..color = const Color(0xF2FFFFFF));
  canvas.drawRRect(
    RRect.fromRectAndRadius(box, Radius.circular(pad)),
    Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = (fs * 0.08).clamp(0.8, 4.0),
  );
  tp.paint(canvas, Offset(box.left + pad, box.top + pad / 2));
}

/// 찍고 있는 점들 (확정 전)
void paintDraft(Canvas canvas, Size size, MeasureDraft d, Color color, PageScale? scale) {
  final c = d.mode == MeasureMode.calibrate ? const Color(0xFFF08C00) : color;
  final pts = d.points.map((o) => Offset(o.dx * size.width, o.dy * size.height)).toList();
  final lw = _lineWidth(size);
  final line = Paint()
    ..color = c
    ..strokeWidth = lw
    ..style = PaintingStyle.stroke;
  for (var i = 1; i < pts.length; i++) {
    canvas.drawLine(pts[i - 1], pts[i], line);
  }
  if (d.mode == MeasureMode.area && pts.length >= 3) {
    canvas.drawLine(pts.last, pts.first, line..color = c.withValues(alpha: 0.4));
    line.color = c;
  }
  for (final p in pts) {
    canvas.drawCircle(p, lw * 2.2, Paint()..color = c);
  }
  // 손가락에 가려도 위치가 보이도록 마지막 점에 긴 십자선
  if (d.dragging) {
    final p = pts.last;
    final r = size.width * 0.08;
    final cross = Paint()
      ..color = c
      ..strokeWidth = lw * 0.6;
    canvas.drawLine(p - Offset(r, 0), p + Offset(r, 0), cross);
    canvas.drawLine(p - Offset(0, r), p + Offset(0, r), cross);
  }
  // 거리·기울기는 찍는 동안 값을 미리 보여준다
  if (pts.length == 2 && d.mode != MeasureMode.area && d.mode != MeasureMode.calibrate) {
    final m = Measure(kind: d.mode.kind!, points: d.points, color: c);
    paintMeasureLabel(canvas, size, (pts[0] + pts[1]) / 2, MeasureMath.label(m, size.height / size.width, scale), c);
  }
}

void paintShapeNote(Canvas canvas, Size size, ShapeNote sh) {
  Offset px(Offset o) => Offset(o.dx * size.width, o.dy * size.height);
  paintShape(canvas, sh.kind, px(sh.a), px(sh.b), sh.color, sh.fill, sh.width * size.width);
}
