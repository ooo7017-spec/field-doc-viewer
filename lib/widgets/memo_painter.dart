import 'dart:ui' show PointMode;

import 'package:material_ui/material_ui.dart';

import '../models/annotation.dart';

/// 페이지 위에 메모(선, 형광펜, 글자)를 그린다.
/// 화면 표시와 사진 사본 만들기에 같이 쓴다.
class MemoPainter extends CustomPainter {
  MemoPainter(this.memo, {this.active, super.repaint});

  final PageMemo? memo;
  final Stroke? active;

  @override
  void paint(Canvas canvas, Size size) {
    paintMemo(canvas, size, memo, active: active);
  }

  @override
  bool shouldRepaint(covariant MemoPainter old) => true;
}

void paintMemo(Canvas canvas, Size size, PageMemo? memo, {Stroke? active}) {
  final strokes = [...?memo?.strokes, ?active];
  for (final s in strokes) {
    _paintStroke(canvas, size, s);
  }
  for (final n in memo?.notes ?? const <TextNote>[]) {
    paintNote(canvas, size, n);
  }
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
