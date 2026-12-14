import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// 메모 도형 종류
enum ShapeKind { line, arrow, rect, triangle, ellipse }

extension ShapeKindLabel on ShapeKind {
  String get label => switch (this) {
        ShapeKind.line => '선',
        ShapeKind.arrow => '화살표',
        ShapeKind.rect => '사각형',
        ShapeKind.triangle => '삼각형',
        ShapeKind.ellipse => '원',
      };

  IconData get icon => switch (this) {
        ShapeKind.line => Icons.horizontal_rule,
        ShapeKind.arrow => Icons.north_east,
        ShapeKind.rect => Icons.crop_square,
        ShapeKind.triangle => Icons.change_history,
        ShapeKind.ellipse => Icons.circle_outlined,
      };

  /// 채우기를 쓸 수 있는 도형인지
  bool get fillable => this == ShapeKind.rect || this == ShapeKind.triangle || this == ShapeKind.ellipse;
}

/// 선 두께 단계 (화면 기준 px). 저장할 때는 각 화면의 단위로 바꿔 넣는다.
const shapeWidthsPx = [1.5, 3.0, 5.0, 8.0];
const shapeWidthLabels = ['얇게', '보통', '굵게', '아주 굵게'];

/// 채우기 기본 투명도 (밑의 도면이 비쳐 보이게)
const shapeFillAlpha = 0.35;

/// 화면 좌표의 두 점(끌기 시작·끝)으로 도형 꼭짓점들. 선·화살표는 2점, 원은 null.
List<Offset>? shapePolygon(ShapeKind k, Offset a, Offset b) {
  final r = Rect.fromPoints(a, b);
  switch (k) {
    case ShapeKind.line:
    case ShapeKind.arrow:
      return [a, b];
    case ShapeKind.rect:
      return [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];
    case ShapeKind.triangle:
      return [Offset(r.center.dx, r.top), r.bottomRight, r.bottomLeft];
    case ShapeKind.ellipse:
      return null;
  }
}

/// 화살표 머리 세모 (끝점 b 쪽)
List<Offset> arrowHead(Offset a, Offset b, double width) {
  final d = b - a;
  final len = d.distance;
  if (len == 0) return [b, b, b];
  final u = d / len;
  final n = Offset(-u.dy, u.dx);
  final h = math.min(math.max(width * 4, 10.0), len * 0.6);
  final base = b - u * h;
  return [b, base + n * h * 0.45, base - n * h * 0.45];
}

/// 화면 좌표로 도형 그리기
void paintShape(Canvas canvas, ShapeKind k, Offset a, Offset b, Color stroke, Color? fill, double widthPx) {
  final line = Paint()
    ..color = stroke
    ..style = PaintingStyle.stroke
    ..strokeWidth = widthPx
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final fillPaint = fill == null ? null : (Paint()..color = fill);
  switch (k) {
    case ShapeKind.line:
      canvas.drawLine(a, b, line);
    case ShapeKind.arrow:
      final head = arrowHead(a, b, widthPx);
      final base = (head[1] + head[2]) / 2;
      canvas.drawLine(a, base, line);
      canvas.drawPath(Path()..addPolygon(head, true), Paint()..color = stroke);
    case ShapeKind.ellipse:
      final r = Rect.fromPoints(a, b);
      if (fillPaint != null) canvas.drawOval(r, fillPaint);
      canvas.drawOval(r, line);
    case ShapeKind.rect:
    case ShapeKind.triangle:
      final path = Path()..addPolygon(shapePolygon(k, a, b)!, true);
      if (fillPaint != null) canvas.drawPath(path, fillPaint);
      canvas.drawPath(path, line);
  }
}

/// 화면 점 [p]와 도형 테두리 사이 거리 (지우개용). 채운 도형은 안쪽도 0.
double shapeDistance(ShapeKind k, Offset a, Offset b, Offset p, {bool filled = false}) {
  if (k == ShapeKind.ellipse) {
    final r = Rect.fromPoints(a, b);
    final rx = math.max(r.width / 2, 1e-6), ry = math.max(r.height / 2, 1e-6);
    final q = p - r.center;
    final t = math.sqrt((q.dx * q.dx) / (rx * rx) + (q.dy * q.dy) / (ry * ry));
    if (filled && t <= 1) return 0;
    return (t - 1).abs() * math.min(rx, ry);
  }
  final pts = shapePolygon(k, a, b)!;
  final closed = pts.length > 2;
  if (filled && closed && _inside(pts, p)) return 0;
  var d = double.infinity;
  for (var i = 0; i < pts.length - (closed ? 0 : 1); i++) {
    d = math.min(d, _segDist(p, pts[i], pts[(i + 1) % pts.length]));
  }
  return d;
}

double _segDist(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 == 0) return (p - a).distance;
  final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2).clamp(0.0, 1.0);
  return (p - (a + ab * t)).distance;
}

bool _inside(List<Offset> poly, Offset p) {
  var c = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final a = poly[i], b = poly[j];
    if ((a.dy > p.dy) != (b.dy > p.dy) && p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) c = !c;
  }
  return c;
}
