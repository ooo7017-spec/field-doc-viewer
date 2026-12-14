import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart' show Color, Offset, Rect, Size;
import 'package:pdf/pdf.dart' as pp;
import 'package:pdfrx/pdfrx.dart' as rx;

import '../models/annotation.dart';
import '../models/memo_shape.dart';
import '../widgets/memo_painter.dart';
import 'image_decode.dart';
import 'local_fs.dart';
import 'pdf_passwords.dart';
import 'pdf_edit/pdf_core.dart';
import 'pdf_edit/pdf_file.dart';
import 'pdf_edit/pdf_update.dart';

/// 원본은 그대로 두고, 메모를 합친 새 파일(사본)의 내용을 만든다.
///
/// PDF: 메모를 오픈소스 pdf 부품으로 "덧그림 PDF"에 그린 뒤, 원본 페이지 위에 얹어
/// 원본 끝에 덧붙인다(증분 저장). 원본의 선·글자는 그대로(벡터) 남는다.
class CopyExporter {
  /// 글자 메모용 한글 글꼴. 쓴 글자만 골라 PDF 안에 넣어서 어느 기기에서 열어도 똑같이 보인다.
  static const _fontAsset = 'assets/fonts/NanumGothic-Bold.ttf';
  static Uint8List? _fontBytes;

  /// PDF 원본 + 메모 → 새 PDF 바이트.
  static Future<Uint8List> pdfWithMemo(String sourcePath, DocumentMemo memo) async {
    final bytes = await LocalFs.readBytes(sourcePath);
    _fontBytes ??= (await rootBundle.load(_fontAsset)).buffer.asUint8List();
    PdfFile file;
    try {
      file = PdfFile.parse(bytes);
    } on PdfEncryptedException {
      // 암호 걸린 PDF: 잠금을 푼 사본에 메모를 합친다.
      // 열기 암호가 있으면 뷰어에서 맞혀 둔 암호를 쓴다 (권한만 잠긴 PDF는 암호 없이 됨)
      file = PdfFile.parse(await _removeSecurity(bytes, PdfPasswords.of(sourcePath)));
    }
    return mergeMemo(file, memo, _fontBytes!);
  }

  static Future<Uint8List> _removeSecurity(Uint8List bytes, String? password) async {
    final doc = await rx.PdfDocument.openData(bytes, passwordProvider: rx.createSimplePasswordProvider(password));
    try {
      return await doc.encodePdf(removeSecurity: true);
    } finally {
      await doc.dispose();
    }
  }

  /// 읽어 둔 PDF에 메모를 합친다 (테스트에서도 씀).
  static Future<Uint8List> mergeMemo(PdfFile file, DocumentMemo memo, Uint8List fontBytes) async {
    final pages = file.pages();
    final targets = [for (final i in memo.annotatedPages) if (i < pages.length) i];
    if (targets.isEmpty) return file.bytes;

    // 1) 덧그림 PDF: 메모 페이지마다 한 장 + 핀마다 핀 모양 한 장
    final ov = pp.PdfDocument(compress: true);
    final font = pp.PdfTtfFont(ov, ByteData.sublistView(fontBytes));
    final plan = <(int pageIndex, List<PinNote> pins)>[];
    for (final i in targets) {
      final info = pages[i];
      final vs = info.visualSize;
      final size = Size(vs.w, vs.h);
      final pm = memo.pageIfAny(i)!;
      final page = pp.PdfPage(ov, pageFormat: pp.PdfPageFormat(size.width, size.height));
      final g = page.getGraphics();
      final d = _Draw(g, size, font);
      for (final sh in pm.shapes) {
        d.shape(sh);
      }
      for (final s in pm.strokes) {
        d.stroke(s);
      }
      for (final m in pm.measures) {
        d.measure(m, pm.scale);
      }
      for (final n in pm.notes) {
        d.note(n);
      }
      for (final pin in pm.pins) {
        d.pin(Offset(pin.position.dx * size.width, pin.position.dy * size.height), _pinSize(size), pin);
      }
      for (final pin in pm.pins) {
        // 주석 모양: 흰 테두리가 잘리지 않게 핀보다 조금 크게
        final ps = _pinSize(size), box = ps * _pinBox;
        final pp2 = pp.PdfPage(ov, pageFormat: pp.PdfPageFormat(box, box));
        _Draw(pp2.getGraphics(), Size(box, box), font).pin(Offset(box / 2, box / 2), ps, pin);
      }
      plan.add((i, pm.pins));
    }
    final overlay = PdfFile.parse(await ov.save());
    final ovPages = OverlayPage.read(overlay);

    // 2) 원본 끝에 덧붙이기
    final up = PdfIncrementalUpdate(file);
    final copier = PdfObjectCopier(overlay, up);
    var k = 0;
    for (final (i, pins) in plan) {
      final info = pages[i];
      final form = ovPages[k++].addAsForm(copier);
      final vs = info.visualSize;
      final m = info.visualToPage;
      final annots = <PdfRef>[];
      // 핀 메모는 PC의 PDF 프로그램(Acrobat 등)에서도 핀을 누르면 내용이 보이도록
      // 동그라미 주석을 핀 자리에 겹치고, 주석 모양을 핀 그림(번호 포함)으로 넣는다.
      for (final pin in pins) {
        final ps = _pinSize(Size(vs.w, vs.h)) * _pinBox;
        final ap = ovPages[k++].addAsForm(copier, matrix: _rotationMatrix(info.rotate, ps));
        final u = pin.position.dx * vs.w, v = vs.h - pin.position.dy * vs.h;
        final x = m[0] * u + m[2] * v + m[4], y = m[1] * u + m[3] * v + m[5];
        final c = _rgb(pin.color);
        annots.add(up.add(<String, Object?>{
          'Type': const PdfName('Annot'),
          'Subtype': const PdfName('Circle'),
          'Rect': [x - ps / 2, y - ps / 2, x + ps / 2, y + ps / 2],
          'Contents': PdfString.text('[${pin.number}] ${pin.text}'),
          'T': PdfString.text('현장 문서'),
          'Subj': PdfString.text('위치 메모 ${pin.number}'),
          'NM': PdfString.ascii('fdv-pin-$i-${pin.number}'),
          'M': PdfString.ascii('D:${DateFormat('yyyyMMddHHmmss').format(pin.createdAt)}'),
          'C': c,
          'IC': c,
          'F': 4,
          'P': info.ref,
          'BS': {'W': 0},
          'AP': {'N': ap},
        }));
      }
      stampPage(up, info, form, annots);
    }
    return up.save();
  }

  /// 핀 모양(정사각형 d×d)을 회전된 페이지에서도 똑바로 보이게
  static List<double>? _rotationMatrix(int rotate, double d) => switch (rotate) {
        90 => [0, 1, -1, 0, d, 0],
        180 => [-1, 0, 0, -1, d, d],
        270 => [0, -1, 1, 0, 0, d],
        _ => null,
      };

  static double _pinSize(Size size) => (size.width * 0.03).clamp(10.0, 40.0);
  static const _pinBox = 1.15;

  static List<double> _rgb(Color c) => [_r(c.r), _r(c.g), _r(c.b)];
  static double _r(double v) => (v * 1000).round() / 1000;

  /// 사진 + 메모 → 새 PNG 바이트 (원본 해상도 유지).
  static Future<Uint8List> imageWithMemo(String sourcePath, DocumentMemo memo) async {
    final data = await ImageDecode.displayable(sourcePath, await LocalFs.readBytes(sourcePath));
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

/// 덧그림 PDF에 메모 그리기. 좌표는 화면처럼 왼쪽 위가 원점, PDF는 왼쪽 아래가 원점이라 뒤집는다.
class _Draw {
  _Draw(this.g, this.size, this.font);
  final pp.PdfGraphics g;
  final Size size;
  final pp.PdfTtfFont font;

  double _y(double y) => size.height - y;
  Offset _p(Offset n) => Offset(n.dx * size.width, n.dy * size.height);

  static pp.PdfColor _c(Color c) => pp.PdfColor(c.r, c.g, c.b);
  static const _white = pp.PdfColor(1, 1, 1);

  void _moveTo(Offset o) => g.moveTo(o.dx, _y(o.dy));
  void _lineTo(Offset o) => g.lineTo(o.dx, _y(o.dy));

  void _rect(double x, double y, double w, double h) => g.drawRect(x, _y(y + h), w, h);

  void _alpha(double a, void Function() draw) {
    g.saveContext();
    g.setGraphicState(pp.PdfGraphicState(opacity: a));
    draw();
    g.restoreContext();
  }

  void stroke(Stroke s) {
    if (s.points.isEmpty) return;
    final pts = s.points.map(_p).toList();
    if (pts.length == 1) pts.add(pts.first + const Offset(0.01, 0.01));
    void draw() {
      g
        ..setStrokeColor(_c(s.color))
        ..setLineWidth(s.width * size.width)
        ..setLineCap(s.highlighter ? pp.PdfLineCap.square : pp.PdfLineCap.round)
        ..setLineJoin(pp.PdfLineJoin.round);
      _moveTo(pts.first);
      for (final p in pts.skip(1)) {
        _lineTo(p);
      }
      g.strokePath();
    }

    s.highlighter ? _alpha(0.35, draw) : draw();
  }

  void _poly(List<Offset> pts) {
    _moveTo(pts.first);
    for (final p in pts.skip(1)) {
      _lineTo(p);
    }
    g.closePath();
  }

  void shape(ShapeNote sh) {
    final a = _p(sh.a), b = _p(sh.b);
    final w = sh.width * size.width;
    final col = _c(sh.color);
    final fill = sh.fill;
    void stroke() => g
      ..setStrokeColor(col)
      ..setLineWidth(w)
      ..setLineCap(pp.PdfLineCap.round)
      ..setLineJoin(pp.PdfLineJoin.round);
    void filled(void Function() path) {
      if (fill == null) return;
      _alpha(fill.a, () {
        g.setFillColor(_c(fill));
        path();
        g.fillPath();
      });
    }

    switch (sh.kind) {
      case ShapeKind.line:
        stroke();
        _moveTo(a);
        _lineTo(b);
        g.strokePath();
      case ShapeKind.arrow:
        final head = arrowHead(a, b, w);
        stroke();
        _moveTo(a);
        _lineTo((head[1] + head[2]) / 2);
        g.strokePath();
        g.setFillColor(col);
        _poly(head);
        g.fillPath();
      case ShapeKind.ellipse:
        final r = Rect.fromPoints(a, b);
        void oval() => g.drawEllipse(r.center.dx, _y(r.center.dy), r.width / 2, r.height / 2);
        filled(oval);
        stroke();
        oval();
        g.strokePath();
      case ShapeKind.rect:
      case ShapeKind.triangle:
        final pts = shapePolygon(sh.kind, a, b)!;
        filled(() => _poly(pts));
        stroke();
        _poly(pts);
        g.strokePath();
    }
  }

  void measure(Measure m, PageScale? scale) {
    final pts = m.points.map(_p).toList();
    if (pts.length < 2) return;
    final lw = (size.width * 0.0022).clamp(0.6, 4.0);
    final col = _c(m.color);
    g
      ..setStrokeColor(col)
      ..setFillColor(col)
      ..setLineWidth(lw)
      ..setLineCap(pp.PdfLineCap.round)
      ..setLineJoin(pp.PdfLineJoin.round);
    if (m.kind == MeasureKind.area) {
      void poly() {
        _moveTo(pts.first);
        for (final p in pts.skip(1)) {
          _lineTo(p);
        }
        g.closePath();
      }

      _alpha(0.15, () {
        poly();
        g.fillPath();
      });
      poly();
      g.strokePath();
    } else {
      _moveTo(pts[0]);
      _lineTo(pts[1]);
      final d = pts[1] - pts[0];
      if (d.distance > 0) {
        final n = Offset(-d.dy, d.dx) / d.distance * lw * 5;
        _moveTo(pts[0] - n);
        _lineTo(pts[0] + n);
        _moveTo(pts[1] - n);
        _lineTo(pts[1] + n);
      }
      g.strokePath();
    }
    final text = MeasureMath.label(m, size.height / size.width, scale);
    final fs = (size.width * 0.016).clamp(5.0, 60.0);
    final tw = font.stringMetrics(text).width * fs;
    final th = (font.ascent - font.descent) * fs;
    final pad = fs * 0.3;
    final a = _p(MeasureMath.labelAnchor(m));
    final bw = tw + pad * 2, bh = th + pad;
    g
      ..setFillColor(_white)
      ..setStrokeColor(col)
      ..setLineWidth((fs * 0.08).clamp(0.3, 2.0));
    _rect(a.dx - bw / 2, a.dy - bh / 2, bw, bh);
    g.fillAndStrokePath();
    _text(text, fs, a.dx - tw / 2, a.dy, col, centerY: true);
  }

  void note(TextNote n) {
    final fs = n.fontSize * size.width;
    final maxW = TextNote.maxWidth * size.width;
    final pad = fs * 0.35;
    final lineH = fs * 1.3;
    final lines = _wrap(n.text, fs, maxW);
    final w = lines.map((l) => font.stringMetrics(l).width * fs).fold(0.0, (a, b) => a > b ? a : b);
    final o = _p(n.position);
    g
      ..setFillColor(const pp.PdfColor(1, 248 / 255, 225 / 255))
      ..setStrokeColor(_c(n.color))
      ..setLineWidth((size.width * 0.0025).clamp(0.5, 3.0));
    _rect(o.dx, o.dy, w + pad * 2, lines.length * lineH + pad * 2);
    g.fillAndStrokePath();
    for (var i = 0; i < lines.length; i++) {
      // 줄 가운데에 글자 가운데를 맞춤 (화면의 줄 높이 1.3과 같게)
      _text(lines[i], fs, o.dx + pad, o.dy + pad + lineH * (i + 0.5), _c(n.color), centerY: true);
    }
  }

  void pin(Offset c, double d, PinNote pin) {
    g
      ..setFillColor(_c(pin.color))
      ..setStrokeColor(_white)
      ..setLineWidth(d * 0.1);
    g.drawEllipse(c.dx, _y(c.dy), d / 2, d / 2);
    g.fillAndStrokePath();
    final t = '${pin.number}';
    final fs = d * 0.55;
    _text(t, fs, c.dx - font.stringMetrics(t).width * fs / 2, c.dy, _white, centerY: true);
  }

  /// [y]가 글자 가운데 높이(centerY) 또는 맨 위
  void _text(String s, double fs, double x, double y, pp.PdfColor color, {bool centerY = false}) {
    if (s.isEmpty) return;
    final base = centerY ? y + (font.ascent + font.descent) / 2 * fs : y + font.ascent * fs;
    g.setFillColor(color);
    g.drawString(font, fs, s, x, _y(base));
  }

  /// 줄바꿈: 띄어쓰기 기준, 한 단어가 너무 길면 글자 단위로
  List<String> _wrap(String text, double fs, double maxW) {
    double width(String s) => font.stringMetrics(s).width * fs;
    final out = <String>[];
    for (final para in text.split('\n')) {
      var line = '';
      for (final word in para.split(' ')) {
        final cand = line.isEmpty ? word : '$line $word';
        if (width(cand) <= maxW) {
          line = cand;
          continue;
        }
        if (line.isNotEmpty) out.add(line);
        line = '';
        var w = word;
        while (width(w) > maxW && w.length > 1) {
          var k = w.length - 1;
          while (k > 1 && width(w.substring(0, k)) > maxW) {
            k--;
          }
          out.add(w.substring(0, k));
          w = w.substring(k);
        }
        line = w;
      }
      out.add(line);
    }
    return out;
  }
}
