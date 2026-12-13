import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart' show Colors, Offset, Rect, Size;
import 'package:syncfusion_flutter_pdf/pdf.dart';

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
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (png == null) throw Exception('화면을 그림으로 만들지 못했어요');

      final fontBytes = (await rootBundle.load(_fontAsset)).buffer.asUint8List();
      final pdf = PdfDocument();
      try {
        // A3 긴 변(1190pt)에 맞춘 페이지
        final pw = w >= h ? 1190.0 : 1190.0 * w / h;
        final ph = w >= h ? 1190.0 * h / w : 1190.0;
        final section = pdf.sections!.add();
        section.pageSettings.margins.all = 0;
        section.pageSettings.size = Size(pw, ph);
        section.pageSettings.orientation = pw >= ph ? PdfPageOrientation.landscape : PdfPageOrientation.portrait;
        final page = section.pages.add();
        page.graphics.drawImage(PdfBitmap(png.buffer.asUint8List()), Rect.fromLTWH(0, 0, pw, ph));

        final pins = memo.items.where((e) => e.kind == CadItemKind.pin).toList()
          ..sort((a, b) => a.number.compareTo(b.number));
        final measures = memo.items.where((e) => e.kind == CadItemKind.distance || e.kind == CadItemKind.area).toList();
        final notes = memo.items.where((e) => e.kind == CadItemKind.text).toList();
        if (pins.isNotEmpty || measures.isNotEmpty || notes.isNotEmpty) {
          final b = StringBuffer()
            ..writeln(title)
            ..writeln('만든 날: ${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}  ·  치수는 도면 단위(mm)')
            ..writeln();
          if (pins.isNotEmpty) {
            b.writeln('[위치 메모]');
            for (final p in pins) {
              b.writeln('${p.number}. ${p.text}');
            }
            b.writeln();
          }
          if (measures.isNotEmpty) {
            b.writeln('[치수]');
            for (var i = 0; i < measures.length; i++) {
              b.writeln('${i + 1}. ${CadMeasure.label(measures[i])}');
            }
            b.writeln();
          }
          if (notes.isNotEmpty) {
            b.writeln('[글자 메모]');
            for (final n in notes) {
              b.writeln('- ${n.text}');
            }
          }
          final s2 = pdf.sections!.add();
          s2.pageSettings.margins.all = 40;
          s2.pageSettings.size = PdfPageSize.a4;
          final p2 = s2.pages.add();
          PdfTextElement(
            text: b.toString(),
            font: PdfTrueTypeFont(fontBytes, 11),
            brush: PdfSolidBrush(PdfColor(0, 0, 0)),
          ).draw(
            page: p2,
            bounds: Rect.fromLTWH(0, 0, p2.getClientSize().width, p2.getClientSize().height),
            format: PdfLayoutFormat(layoutType: PdfLayoutType.paginate),
          );
        }
        return Uint8List.fromList(await pdf.save());
      } finally {
        pdf.dispose();
      }
    } finally {
      r.dispose();
    }
  }
}
