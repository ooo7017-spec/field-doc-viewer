import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart' show Color, Offset, Rect, Size;
import 'package:syncfusion_flutter_pdf/pdf.dart';

import '../models/annotation.dart';
import '../models/memo_shape.dart';
import 'local_fs.dart';
import '../widgets/memo_painter.dart';

/// 원본은 그대로 두고, 메모를 합친 새 파일(사본)의 내용을 만든다.
class CopyExporter {
  /// 글자 메모용 한글 글꼴. PDF 안에 포함시켜서 어느 기기에서 열어도 똑같이 보인다.
  static const _fontAsset = 'assets/fonts/NanumGothic-Bold.ttf';
  static Uint8List? _fontBytes;

  /// PDF 원본 + 메모 → 새 PDF 바이트.
  /// 원본의 글자·선은 그대로 유지되고(벡터), 메모가 그 위에 덧그려진다.
  static Future<Uint8List> pdfWithMemo(String sourcePath, DocumentMemo memo) async {
    final bytes = await LocalFs.readBytes(sourcePath);
    _fontBytes ??= (await rootBundle.load(_fontAsset)).buffer.asUint8List();
    final doc = PdfDocument(inputBytes: bytes);
    try {
      for (final index in memo.annotatedPages) {
        if (index >= doc.pages.count) continue;
        final page = doc.pages[index];
        final pm = memo.pageIfAny(index)!;
        final size = _visualSize(page);
        final g = page.graphics;
        g.save();
        _applyRotation(g, page, size);
        for (final sh in pm.shapes) {
          _drawShape(g, size, sh);
        }
        for (final s in pm.strokes) {
          _drawStroke(g, size, s);
        }
        for (final m in pm.measures) {
          _drawMeasure(g, size, m, pm.scale);
        }
        for (final n in pm.notes) {
          _drawNote(g, size, n);
        }
        for (final pin in pm.pins) {
          _drawPinMarker(g, size, pin);
        }
        g.restore();
        // 핀 메모는 PC의 PDF 프로그램(Acrobat 등)에서도 핀 번호를 누르면 내용이 보이도록
        // 동그라미 주석을 핀 자리에 정확히 겹치고, 주석 모양을 핀 그림(번호 포함)으로 넣는다.
        // (스티커 메모 주석은 규격상 확대해도 크기가 그대로라 핀과 어긋나므로 동그라미 주석을 쓴다)
        for (final pin in pm.pins) {
          final v = Offset(pin.position.dx * size.width, pin.position.dy * size.height);
          final u = _visualToPage(v, page.rotation, size);
          final d = _pinSize(size);
          final annot = PdfEllipseAnnotation(
            Rect.fromCenter(center: u, width: d, height: d),
            '[${pin.number}] ${pin.text}',
            author: '현장 문서',
            subject: '위치 메모 ${pin.number}',
            color: _c(pin.color),
            innerColor: _c(pin.color),
            modifiedDate: pin.createdAt,
            setAppearance: true,
          );
          annot.appearance.normal = PdfTemplate(d, d);
          final tg = annot.appearance.normal.graphics!;
          _applyRotation(tg, page, Size(d, d));
          _drawPinShape(tg, Offset(d / 2, d / 2), d, pin);
          page.annotations.add(annot);
        }
      }
      return Uint8List.fromList(await doc.save());
    } finally {
      doc.dispose();
    }
  }

  /// 화면에 보이는 방향 기준의 페이지 크기.
  static Size _visualSize(PdfPage page) {
    final s = page.size;
    final r = page.rotation;
    final swapped = r == PdfPageRotateAngle.rotateAngle90 || r == PdfPageRotateAngle.rotateAngle270;
    return swapped ? Size(s.height, s.width) : s;
  }

  /// 회전된 페이지(도면 PDF에 흔함)에서도 화면에서 그린 위치와 맞도록 좌표계를 돌린다.
  static void _applyRotation(PdfGraphics g, PdfPage page, Size visual) {
    switch (page.rotation) {
      case PdfPageRotateAngle.rotateAngle90:
        g.translateTransform(0, visual.width);
        g.rotateTransform(-90);
      case PdfPageRotateAngle.rotateAngle180:
        g.translateTransform(visual.width, visual.height);
        g.rotateTransform(-180);
      case PdfPageRotateAngle.rotateAngle270:
        g.translateTransform(visual.height, 0);
        g.rotateTransform(-270);
      default:
        break;
    }
  }

  /// 화면 방향 좌표 → 회전 전 페이지 좌표 (주석 위치용)
  static Offset _visualToPage(Offset v, PdfPageRotateAngle r, Size visual) {
    switch (r) {
      case PdfPageRotateAngle.rotateAngle90:
        return Offset(v.dy, visual.width - v.dx);
      case PdfPageRotateAngle.rotateAngle180:
        return Offset(visual.width - v.dx, visual.height - v.dy);
      case PdfPageRotateAngle.rotateAngle270:
        return Offset(visual.height - v.dy, v.dx);
      default:
        return v;
    }
  }

  static double _pinSize(Size size) => (size.width * 0.03).clamp(10.0, 40.0);

  static void _drawPinMarker(PdfGraphics g, Size size, PinNote pin) {
    final c = Offset(pin.position.dx * size.width, pin.position.dy * size.height);
    _drawPinShape(g, c, _pinSize(size), pin);
  }

  /// 번호가 적힌 동그라미. 페이지와 주석 모양에 같이 쓴다.
  static void _drawPinShape(PdfGraphics g, Offset c, double d, PinNote pin) {
    final circle = Rect.fromCenter(center: c, width: d, height: d);
    g.drawEllipse(circle, pen: PdfPen(PdfColor(255, 255, 255), width: d * 0.1), brush: PdfSolidBrush(_c(pin.color)));
    final font = PdfTrueTypeFont(_fontBytes!, d * 0.55);
    g.drawString(
      '${pin.number}',
      font,
      brush: PdfSolidBrush(PdfColor(255, 255, 255)),
      bounds: circle,
      format: PdfStringFormat(alignment: PdfTextAlignment.center, lineAlignment: PdfVerticalAlignment.middle),
    );
  }

  static PdfColor _c(Color c) => PdfColor(
        (c.r * 255).round(),
        (c.g * 255).round(),
        (c.b * 255).round(),
      );

  static void _drawStroke(PdfGraphics g, Size size, Stroke s) {
    if (s.points.isEmpty) return;
    final pen = PdfPen(
      _c(s.color),
      width: s.width * size.width,
      lineCap: s.highlighter ? PdfLineCap.square : PdfLineCap.round,
      lineJoin: PdfLineJoin.round,
    );
    final pts = s.points.map((o) => Offset(o.dx * size.width, o.dy * size.height)).toList();
    if (pts.length == 1) pts.add(pts.first + const Offset(0.01, 0.01));
    final path = PdfPath();
    for (var i = 1; i < pts.length; i++) {
      path.addLine(pts[i - 1], pts[i]);
    }
    if (s.highlighter) {
      g.save();
      g.setTransparency(0.35);
      g.drawPath(path, pen: pen);
      g.restore();
    } else {
      g.drawPath(path, pen: pen);
    }
  }

  static void _drawMeasure(PdfGraphics g, Size size, Measure m, PageScale? scale) {
    final pts = m.points.map((o) => Offset(o.dx * size.width, o.dy * size.height)).toList();
    if (pts.length < 2) return;
    final lw = (size.width * 0.0022).clamp(0.6, 4.0);
    final pen = PdfPen(_c(m.color), width: lw, lineCap: PdfLineCap.round, lineJoin: PdfLineJoin.round);
    if (m.kind == MeasureKind.area) {
      g.save();
      g.setTransparency(0.15);
      g.drawPolygon(pts, brush: PdfSolidBrush(_c(m.color)));
      g.restore();
      g.drawPolygon(pts, pen: pen);
    } else {
      g.drawLine(pen, pts[0], pts[1]);
      final d = pts[1] - pts[0];
      if (d.distance > 0) {
        final n = Offset(-d.dy, d.dx) / d.distance * lw * 5;
        g.drawLine(pen, pts[0] - n, pts[0] + n);
        g.drawLine(pen, pts[1] - n, pts[1] + n);
      }
    }
    final text = MeasureMath.label(m, size.height / size.width, scale);
    final fs = (size.width * 0.016).clamp(5.0, 60.0);
    final font = PdfTrueTypeFont(_fontBytes!, fs);
    final t = font.measureString(text);
    final a = MeasureMath.labelAnchor(m);
    final pad = fs * 0.3;
    final box = Rect.fromCenter(
      center: Offset(a.dx * size.width, a.dy * size.height),
      width: t.width + pad * 2,
      height: t.height + pad,
    );
    g.drawRectangle(
      pen: PdfPen(_c(m.color), width: (fs * 0.08).clamp(0.3, 2.0)),
      brush: PdfSolidBrush(PdfColor(255, 255, 255)),
      bounds: box,
    );
    g.drawString(
      text,
      font,
      brush: PdfSolidBrush(_c(m.color)),
      bounds: box,
      format: PdfStringFormat(alignment: PdfTextAlignment.center, lineAlignment: PdfVerticalAlignment.middle),
    );
  }

  static void _drawShape(PdfGraphics g, Size size, ShapeNote sh) {
    Offset px(Offset o) => Offset(o.dx * size.width, o.dy * size.height);
    final a = px(sh.a), b = px(sh.b);
    final w = sh.width * size.width;
    final pen = PdfPen(_c(sh.color), width: w, lineCap: PdfLineCap.round, lineJoin: PdfLineJoin.round);
    final fill = sh.fill;
    void filled(void Function(PdfBrush brush) draw) {
      if (fill == null) return;
      g.save();
      g.setTransparency(fill.a);
      draw(PdfSolidBrush(_c(fill.withValues(alpha: 1))));
      g.restore();
    }

    switch (sh.kind) {
      case ShapeKind.line:
        g.drawLine(pen, a, b);
      case ShapeKind.arrow:
        final head = arrowHead(a, b, w);
        g.drawLine(pen, a, (head[1] + head[2]) / 2);
        g.drawPolygon(head, brush: PdfSolidBrush(_c(sh.color)));
      case ShapeKind.ellipse:
        final r = Rect.fromPoints(a, b);
        filled((br) => g.drawEllipse(r, brush: br));
        g.drawEllipse(r, pen: pen);
      case ShapeKind.rect:
      case ShapeKind.triangle:
        final pts = shapePolygon(sh.kind, a, b)!;
        filled((br) => g.drawPolygon(pts, brush: br));
        g.drawPolygon(pts, pen: pen);
    }
  }

  static void _drawNote(PdfGraphics g, Size size, TextNote n) {
    final fontSize = n.fontSize * size.width;
    final font = PdfTrueTypeFont(_fontBytes!, fontSize);
    final maxW = TextNote.maxWidth * size.width;
    final pad = fontSize * 0.35;
    final measured = font.measureString(n.text, layoutArea: Size(maxW, 0));
    final origin = Offset(n.position.dx * size.width, n.position.dy * size.height);
    final box = Rect.fromLTWH(origin.dx, origin.dy, measured.width + pad * 2, measured.height + pad * 2);
    g.drawRectangle(
      pen: PdfPen(_c(n.color), width: (size.width * 0.0025).clamp(0.5, 3.0)),
      brush: PdfSolidBrush(PdfColor(255, 248, 225)),
      bounds: box,
    );
    g.drawString(
      n.text,
      font,
      brush: PdfSolidBrush(_c(n.color)),
      bounds: Rect.fromLTWH(origin.dx + pad, origin.dy + pad, maxW, measured.height + pad),
    );
  }

  /// 사진 + 메모 → 새 PNG 바이트 (원본 해상도 유지).
  static Future<Uint8List> imageWithMemo(String sourcePath, DocumentMemo memo) async {
    final data = await LocalFs.readBytes(sourcePath);
    final codec = await ui.instantiateImageCodec(data);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    final size = Size(img.width.toDouble(), img.height.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImage(img, Offset.zero, ui.Paint());
    paintMemo(canvas, size, memo.pageIfAny(0), withPins: true);
    final out = await recorder.endRecording().toImage(img.width, img.height);
    final png = await out.toByteData(format: ui.ImageByteFormat.png);
    return png!.buffer.asUint8List();
  }
}
