import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/cad_memo.dart';
import '../models/memo_shape.dart';

/// 도면 좌표 → 화면 좌표: ((x - ox) * s + tx, -(y - oy) * s + ty)
class CadXform {
  const CadXform(this.s, this.tx, this.ty, this.ox, this.oy);
  final double s, tx, ty, ox, oy;

  Offset toScreen(Offset w) => Offset((w.dx - ox) * s + tx, -(w.dy - oy) * s + ty);
  Offset toWorld(Offset p) => Offset((p.dx - tx) / s + ox, (ty - p.dy) / s + oy);
}

/// 치수를 재는 중인 상태 (화면에 미리 보여 줌)
class CadDraft {
  const CadDraft({required this.kind, required this.points, this.aim, this.aimKind, required this.color});
  final CadItemKind kind;
  final List<Offset> points;

  /// 지금 손가락이 가리키는 도면 점 (붙은 점이면 [aimKind]가 있음)
  final Offset? aim;
  final int? aimKind;
  final Color color;
}

class CadMemoPainter extends CustomPainter {
  CadMemoPainter({required this.memo, required this.x, this.draft, this.activeShape, this.pinScale = 1, this.revision = 0});

  /// 그리는 중인 도형
  final CadItem? activeShape;

  final CadMemo memo;
  final CadXform x;
  final CadDraft? draft;

  /// 사본으로 저장할 때 핀·치수 글자를 키우는 배율
  final double pinScale;
  final int revision;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (final e in [...memo.items, ?activeShape]) {
      if (e.kind == CadItemKind.shape && e.shape != null && e.points.length >= 2) {
        paintShape(canvas, e.shape!, x.toScreen(e.points[0]), x.toScreen(e.points[1]), e.color, e.fill,
            math.max(e.size * x.s, 1.0));
      }
    }
    for (final e in memo.items) {
      switch (e.kind) {
        case CadItemKind.shape:
          break;
        case CadItemKind.stroke:
          _stroke(canvas, e);
        case CadItemKind.distance:
        case CadItemKind.area:
          _measure(canvas, e.kind, e.points, e.color, CadMeasure.label(e));
        case CadItemKind.text:
          _text(canvas, e);
        case CadItemKind.pin:
          break;
      }
    }
    for (final e in memo.items) {
      if (e.kind == CadItemKind.pin) drawPin(canvas, x.toScreen(e.points.first), e.number, e.color, pinScale);
    }
    final d = draft;
    if (d != null) _draft(canvas, d);
    canvas.restore();
  }

  void _stroke(Canvas canvas, CadItem e) {
    if (e.points.isEmpty) return;
    final paint = Paint()
      ..color = e.color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = math.max(e.size * x.s, 1.5);
    final path = Path();
    final p0 = x.toScreen(e.points.first);
    path.moveTo(p0.dx, p0.dy);
    if (e.points.length == 1) path.lineTo(p0.dx + 0.1, p0.dy);
    for (final q in e.points.skip(1)) {
      final s = x.toScreen(q);
      path.lineTo(s.dx, s.dy);
    }
    canvas.drawPath(path, paint);
  }

  void _text(Canvas canvas, CadItem e) {
    final fs = (e.size * x.s).clamp(7.0, 400.0);
    final tp = TextPainter(
      text: TextSpan(
        text: e.text,
        style: TextStyle(color: e.color, fontSize: fs, fontWeight: FontWeight.w700, height: 1.2),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: math.max(fs * 20, 60));
    final at = x.toScreen(e.points.first);
    final r = (at & tp.size).inflate(fs * 0.15);
    canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(fs * 0.2)), Paint()..color = const Color(0xCCFFFFFF));
    tp.paint(canvas, at);
  }

  void _measure(Canvas canvas, CadItemKind kind, List<Offset> world, Color color, String label, {bool open = false}) {
    if (world.isEmpty) return;
    final pts = world.map(x.toScreen).toList();
    final w = 2.0 * pinScale;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = w;
    if (kind == CadItemKind.area && pts.length >= 3 && !open) {
      final path = Path()..addPolygon(pts, true);
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.15));
      canvas.drawPath(path, line);
    } else if (pts.length >= 2) {
      canvas.drawPath(Path()..addPolygon(pts, false), line);
    }
    // 끝 표시: 치수선처럼 짧은 사선
    for (final p in pts) {
      final t = 6.0 * pinScale;
      canvas.drawLine(p + Offset(-t, t), p + Offset(t, -t), line);
    }
    if (label.isEmpty || pts.length < 2) return;
    Offset anchor;
    double angle = 0;
    if (kind == CadItemKind.distance) {
      anchor = (pts[0] + pts[1]) / 2;
      angle = math.atan2(pts[1].dy - pts[0].dy, pts[1].dx - pts[0].dx);
      if (angle > math.pi / 2) angle -= math.pi;
      if (angle < -math.pi / 2) angle += math.pi;
    } else {
      var sx = 0.0, sy = 0.0;
      for (final p in pts) {
        sx += p.dx;
        sy += p.dy;
      }
      anchor = Offset(sx / pts.length, sy / pts.length);
    }
    drawLabel(canvas, anchor, label, color, angle: angle, scale: pinScale, above: kind == CadItemKind.distance);
  }

  static void drawLabel(Canvas canvas, Offset at, String text, Color color,
      {double angle = 0, double scale = 1, bool above = false}) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: Colors.white, fontSize: 13 * scale, fontWeight: FontWeight.w700),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.rotate(angle);
    final pad = 4 * scale;
    final dy = above ? -tp.height - pad * 2 - 2 * scale : -tp.height / 2 - pad;
    final r = Rect.fromLTWH(-tp.width / 2 - pad, dy, tp.width + pad * 2, tp.height + pad * 2);
    canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(4 * scale)), Paint()..color = color);
    tp.paint(canvas, Offset(-tp.width / 2, dy + pad));
    canvas.restore();
  }

  static void drawPin(Canvas canvas, Offset tip, int number, Color color, double scale) {
    final r = 12.0 * scale;
    final c = tip - Offset(0, r * 1.9);
    final path = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(c.dx - r * 0.6, c.dy + r * 0.7)
      ..lineTo(c.dx + r * 0.6, c.dy + r * 0.7)
      ..close();
    final fill = Paint()..color = color;
    canvas.drawPath(path, fill);
    canvas.drawCircle(c, r, fill);
    canvas.drawCircle(
        c,
        r,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 * scale);
    final tp = TextPainter(
      text: TextSpan(
        text: '$number',
        style: TextStyle(color: Colors.white, fontSize: 12 * scale, fontWeight: FontWeight.w800),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
  }

  void _draft(Canvas canvas, CadDraft d) {
    final pts = [...d.points, if (d.aim != null) d.aim!];
    String label = '';
    if (d.kind == CadItemKind.distance && pts.length >= 2) {
      label = '${CadMeasure.mm(CadMeasure.length(pts[0], pts[1]))} mm';
    } else if (d.kind == CadItemKind.area && pts.length >= 3) {
      label = '${(CadMeasure.area(pts) / 1e6).toStringAsFixed(2)} m²';
    }
    _measure(canvas, d.kind, pts, d.color, label);
    final aim = d.aim;
    if (aim == null) return;
    final s = x.toScreen(aim);
    final cross = Paint()
      ..color = d.color
      ..strokeWidth = 1;
    canvas.drawLine(s - const Offset(28, 0), s + const Offset(28, 0), cross);
    canvas.drawLine(s - const Offset(0, 28), s + const Offset(0, 28), cross);
    final mark = Paint()
      ..color = const Color(0xFF00C853)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    switch (d.aimKind) {
      case 0: // 끝점: 네모
        canvas.drawRect(Rect.fromCenter(center: s, width: 14, height: 14), mark);
      case 1: // 중점: 세모
        canvas.drawPath(
            Path()
              ..moveTo(s.dx, s.dy - 9)
              ..lineTo(s.dx - 8, s.dy + 6)
              ..lineTo(s.dx + 8, s.dy + 6)
              ..close(),
            mark);
      case 2: // 중심: 동그라미
        canvas.drawCircle(s, 8, mark);
      case 3: // 근처점(선 위): 모래시계
        canvas.drawPath(
            Path()
              ..moveTo(s.dx - 7, s.dy - 7)
              ..lineTo(s.dx + 7, s.dy - 7)
              ..lineTo(s.dx - 7, s.dy + 7)
              ..lineTo(s.dx + 7, s.dy + 7)
              ..close(),
            mark);
      case 4: // 직교로 맞춘 선 위 점: X
        canvas.drawLine(s + const Offset(-7, -7), s + const Offset(7, 7), mark);
        canvas.drawLine(s + const Offset(-7, 7), s + const Offset(7, -7), mark);
      default:
        break;
    }
  }

  @override
  bool shouldRepaint(CadMemoPainter old) =>
      old.revision != revision ||
      old.draft != draft ||
      old.activeShape != activeShape ||
      old.x.s != x.s ||
      old.x.tx != x.tx ||
      old.x.ty != x.ty ||
      old.memo != memo;
}
