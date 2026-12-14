import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart' show Colors, Offset, Size;
import 'package:pdf/pdf.dart' as pp;

import '../cad/cad_render.dart';
import '../models/cad_memo.dart';
import '../widgets/cad_memo_painter.dart';

/// 캐드 도면 화면 + 메모를 PDF 사본으로 만든다. 원본 DWG는 읽기만 한다.
class CadExporter {
  static const _fontAsset = 'assets/fonts/NanumGothic-Bold.ttf';

  /// [x]: 지금 화면의 도면→화면 변환, [viewSize]: 화면 크기.
  /// 흰 바탕 도면 그림 위에 메모를 그려 한 장으로 만들고, 핀 메모 내용은 다음 페이지에 목록으로 넣는다.
  static Future<Uint8List> pdf({
    required CadDoc doc,
    required Set<String> hiddenLayers,
    required int block,
    required CadXform x,
    required Size viewSize,
    required CadMemo memo,
    required String title,
    int longSide = 4096,
  }) async {
    final r = CadRenderer(doc, dark: false, hiddenLayers: hiddenLayers);
    try {
      final pic = r.topPicture(block, x.ox, x.oy);
      final k = longSide / math.max(viewSize.width, viewSize.height);
      final w = (viewSize.width * k).round(), h = (viewSize.height * k).round();
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec);
      canvas.scale(k);
      canvas.drawRect(Offset.zero & viewSize, ui.Paint()..color = Colors.white);
      canvas.save();
      canvas.clipRect(Offset.zero & viewSize);
      canvas.translate(x.tx, x.ty);
      canvas.scale(x.s, -x.s);
      canvas.drawPicture(pic);
      canvas.restore();
      CadMemoPainter(memo: memo, x: x).paint(canvas, viewSize);
      final image = await rec.endRecording().toImage(w, h);
      final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      if (rgba == null) throw Exception('화면을 그림으로 만들지 못했어요');

      final fontBytes = (await rootBundle.load(_fontAsset)).buffer.asUint8List();
      final pdf = pp.PdfDocument(compress: true);
      // A3 긴 변(1190pt)에 맞춘 페이지
      final pw = w >= h ? 1190.0 : 1190.0 * w / h;
      final ph = w >= h ? 1190.0 * h / w : 1190.0;
      final page = pp.PdfPage(pdf, pageFormat: pp.PdfPageFormat(pw, ph));
      final img = pp.PdfImage(pdf, image: rgba.buffer.asUint8List(), width: w, height: h);
      page.getGraphics().drawImage(img, 0, 0, pw, ph);

      final pins = memo.items.where((e) => e.kind == CadItemKind.pin).toList()
        ..sort((a, b) => a.number.compareTo(b.number));
      final measures = memo.items.where((e) => e.kind == CadItemKind.distance || e.kind == CadItemKind.area).toList();
      final notes = memo.items.where((e) => e.kind == CadItemKind.text).toList();
      final areas = measures.where((e) => e.kind == CadItemKind.area).toList();
      final areaTotal = areas.fold<double>(0, (s, e) => s + CadMeasure.area(e.points) / 1e6);
      if (pins.isNotEmpty || measures.isNotEmpty || notes.isNotEmpty) {
        final lines = <String>[
          title,
          '만든 날: ${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}  ·  치수는 도면 단위(mm)',
          '',
          if (pins.isNotEmpty) ...['[위치 메모]', for (final p in pins) '${p.number}. ${p.text}', ''],
          if (measures.isNotEmpty) ...[
            '[치수]',
            for (var i = 0; i < measures.length; i++) '${i + 1}. ${CadMeasure.label(measures[i])}',
            if (areas.length >= 2) '면적 ${areas.length}개 합계: ${areaTotal.toStringAsFixed(2)} m²',
            '',
          ],
          if (notes.isNotEmpty) ...['[글자 메모]', for (final n in notes) '- ${n.text}'],
        ];
        _listPages(pdf, pp.PdfTtfFont(pdf, ByteData.sublistView(fontBytes)), lines);
      }
      return Uint8List.fromList(await pdf.save());
    } finally {
      r.dispose();
    }
  }

  /// A4 페이지들에 글 목록 (줄바꿈·페이지 넘김)
  static void _listPages(pp.PdfDocument pdf, pp.PdfTtfFont font, List<String> lines) {
    const pw = 595.0, ph = 842.0, margin = 40.0, fs = 11.0, lh = fs * 1.6;
    const maxW = pw - margin * 2;
    double width(String t) => font.stringMetrics(t).width * fs;
    final wrapped = <String>[];
    for (final l in lines) {
      for (final para in l.split('\n')) {
        var rest = para;
        while (width(rest) > maxW && rest.length > 1) {
          var k = rest.length - 1;
          while (k > 1 && width(rest.substring(0, k)) > maxW) {
            k--;
          }
          wrapped.add(rest.substring(0, k));
          rest = rest.substring(k);
        }
        wrapped.add(rest);
      }
    }
    pp.PdfGraphics? g;
    var y = 0.0;
    for (final l in wrapped) {
      if (g == null || y < margin + lh) {
        g = pp.PdfPage(pdf, pageFormat: const pp.PdfPageFormat(pw, ph)).getGraphics();
        g.setFillColor(const pp.PdfColor(0, 0, 0));
        y = ph - margin - fs;
      }
      if (l.isNotEmpty) g.drawString(font, fs, l, margin, y);
      y -= lh;
    }
  }
}
