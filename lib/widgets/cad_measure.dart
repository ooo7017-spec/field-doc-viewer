import 'package:material_ui/material_ui.dart';

/// 캐드 뷰어 치수 재기 종류
enum CadMeasureKind { distance, area }

extension CadMeasureKindInfo on CadMeasureKind {
  String get label => switch (this) {
        CadMeasureKind.distance => '거리',
        CadMeasureKind.area => '면적',
      };

  String hint(int placed) => switch (this) {
        CadMeasureKind.distance => placed == 0 ? '잴 곳의 시작점을 누르세요' : '끝점을 누르세요',
        CadMeasureKind.area => placed < 3
            ? '구역의 꼭짓점을 차례로 누르세요 ($placed개)'
            : '꼭짓점 $placed개 · 첫 점을 다시 누르거나 [면적 완료]',
      };
}

/// 잰 치수 하나. 점은 그림 좌표(도면 좌표, y 위쪽)라 확대·이동해도 도면에 붙어 있다.
class CadMeasure {
  CadMeasure(this.kind, this.points);
  final CadMeasureKind kind;
  final List<Offset> points;
}

/// 길이 환산: 그림 길이 × [factor] = 실제 길이(도면 단위). [paper]면 배치 용지 위 길이
typedef CadScale = ({double factor, bool paper});

class CadMeasureMath {
  static double length(List<Offset> pts) {
    var s = 0.0;
    for (var i = 1; i < pts.length; i++) {
      s += (pts[i] - pts[i - 1]).distance;
    }
    return s;
  }

  static double area(List<Offset> pts) {
    var s = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final a = pts[i], b = pts[(i + 1) % pts.length];
      s += a.dx * b.dy - b.dx * a.dy;
    }
    return s.abs() / 2;
  }

  /// 도면 단위(보통 mm) 길이 글자. 1,234 mm / 12.5 mm
  static String mm(double v) {
    if (v.abs() < 100) {
      final t = v.toStringAsFixed(v.abs() < 10 ? 2 : 1);
      return '${t.replaceFirst(RegExp(r'\.?0+$'), '')} mm';
    }
    final r = v.round().toString();
    final b = StringBuffer();
    for (var i = 0; i < r.length; i++) {
      if (i > 0 && (r.length - i) % 3 == 0) b.write(',');
      b.write(r[i]);
    }
    return '$b mm';
  }

  static String label(CadMeasure m, CadScale sc) {
    final suffix = sc.paper ? ' (용지)' : '';
    switch (m.kind) {
      case CadMeasureKind.distance:
        return mm(length(m.points) * sc.factor) + suffix;
      case CadMeasureKind.area:
        final m2 = area(m.points) * sc.factor * sc.factor / 1e6;
        return '${m2.toStringAsFixed(m2 < 10 ? 3 : 2)} m²$suffix';
    }
  }
}

/// 잰 치수들과 찍고 있는 점들을 화면에 그린다. 글자·선 굵기는 확대와 상관없이 일정.
class CadMeasurePainter extends CustomPainter {
  CadMeasurePainter({
    required this.measures,
    required this.draft,
    required this.draftKind,
    required this.s,
    required this.tx,
    required this.ty,
    required this.labelOf,
    required this.color,
    this.dragging,
  });

  final List<CadMeasure> measures;
  final List<Offset> draft;
  final CadMeasureKind draftKind;
  final double s, tx, ty;
  final String Function(CadMeasure) labelOf;
  final Color color;

  /// 손가락으로 옮기는 중인 점 (그림 좌표). 손가락에 가려도 보이게 긴 십자선
  final Offset? dragging;

  Offset _toScreen(Offset p) => Offset(p.dx * s + tx, -p.dy * s + ty);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final line = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final dot = Paint()..color = color;

    for (final m in measures) {
      final pts = m.points.map(_toScreen).toList();
      if (pts.length < 2) continue;
      if (m.kind == CadMeasureKind.area) {
        final path = Path()..addPolygon(pts, true);
        canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.18));
        canvas.drawPath(path, line);
        var c = Offset.zero;
        for (final p in pts) {
          c += p;
        }
        _label(canvas, c / pts.length.toDouble(), labelOf(m));
      } else {
        canvas.drawLine(pts[0], pts[1], line);
        _ticks(canvas, pts[0], pts[1], 9, line);
        _label(canvas, (pts[0] + pts[1]) / 2, labelOf(m));
      }
      for (final p in pts) {
        canvas.drawCircle(p, 3.5, dot);
      }
    }

    final d = draft.map(_toScreen).toList();
    for (var i = 1; i < d.length; i++) {
      canvas.drawLine(d[i - 1], d[i], line);
    }
    if (draftKind == CadMeasureKind.area && d.length >= 3) {
      canvas.drawLine(d.last, d.first, Paint()
        ..color = color.withValues(alpha: 0.45)
        ..strokeWidth = 2);
    }
    for (final p in d) {
      canvas.drawCircle(p, 6, Paint()..color = Colors.white);
      canvas.drawCircle(p, 4.5, dot);
    }

    final g = dragging;
    if (g != null) {
      final p = _toScreen(g);
      final cross = Paint()
        ..color = color.withValues(alpha: 0.9)
        ..strokeWidth = 1;
      canvas.drawLine(Offset(0, p.dy), Offset(size.width, p.dy), cross);
      canvas.drawLine(Offset(p.dx, 0), Offset(p.dx, size.height), cross);
    }
    canvas.restore();
  }

  void _ticks(Canvas canvas, Offset a, Offset b, double len, Paint p) {
    final v = b - a;
    if (v.distance == 0) return;
    final n = Offset(-v.dy, v.dx) / v.distance * len;
    canvas.drawLine(a - n, a + n, p);
    canvas.drawLine(b - n, b + n, p);
  }

  void _label(Canvas canvas, Offset center, String text) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(color: Color(0xFF111111), fontSize: 14, fontWeight: FontWeight.w800),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    const pad = 5.0;
    final box = Rect.fromCenter(center: center, width: tp.width + pad * 2, height: tp.height + pad);
    final rr = RRect.fromRectAndRadius(box, const Radius.circular(5));
    canvas.drawRRect(rr, Paint()..color = const Color(0xF2FFFFFF));
    canvas.drawRRect(
      rr,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    tp.paint(canvas, Offset(box.left + pad, box.top + pad / 2));
  }

  @override
  bool shouldRepaint(CadMeasurePainter old) => true;
}
