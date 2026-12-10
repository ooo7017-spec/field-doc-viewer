import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart' show Color, Offset, Rect, Size;
import 'package:syncfusion_flutter_pdf/pdf.dart';

import '../models/annotation.dart';
import '../widgets/memo_painter.dart';

/// 원본은 그대로 두고, 메모를 합친 새 파일(사본)의 내용을 만든다.
class CopyExporter {
  /// 글자 메모용 한글 글꼴. PDF 안에 포함시켜서 어느 기기에서 열어도 똑같이 보인다.
  static const _fontAsset = 'assets/fonts/NanumGothic-Bold.ttf';
  static Uint8List? _fontBytes;

  /// PDF 원본 + 메모 → 새 PDF 바이트.
  /// 원본의 글자·선은 그대로 유지되고(벡터), 메모가 그 위에 덧그려진다.
  static Future<Uint8List> pdfWithMemo(String sourcePath, DocumentMemo memo) async {
    final bytes = await File(sourcePath).readAsBytes();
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
        for (final s in pm.strokes) {
          _drawStroke(g, size, s);
        }
        for (final n in pm.notes) {
          _drawNote(g, size, n);
        }
        g.restore();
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
    final data = await File(sourcePath).readAsBytes();
    final codec = await ui.instantiateImageCodec(data);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    final size = Size(img.width.toDouble(), img.height.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImage(img, Offset.zero, ui.Paint());
    paintMemo(canvas, size, memo.pageIfAny(0));
    final out = await recorder.endRecording().toImage(img.width, img.height);
    final png = await out.toByteData(format: ui.ImageByteFormat.png);
    return png!.buffer.asUint8List();
  }
}
