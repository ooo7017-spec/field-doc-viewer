import 'dart:convert';
import 'dart:typed_data';

import 'package:field_doc_viewer/services/pdf_edit/pdf_core.dart';
import 'package:field_doc_viewer/services/pdf_edit/pdf_file.dart';
import 'package:pdf/pdf.dart' as pp;

/// 빈 페이지 [n]장짜리 PDF (pdf 부품으로)
Future<Uint8List> blankPdf(int n, {pp.PdfVersion version = pp.PdfVersion.pdf_1_4}) async {
  final d = pp.PdfDocument(version: version);
  for (var i = 0; i < n; i++) {
    final page = pp.PdfPage(d, pageFormat: pp.PdfPageFormat.a4);
    page.getGraphics()
      ..drawRect(50, 50, 100, 100)
      ..strokePath();
  }
  return Uint8List.fromList(await d.save());
}

/// PDF 글자(UTF-16BE 또는 Latin-1) → 문자열
String pdfText(Object? v) {
  final b = (v as PdfString).bytes;
  if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
    final units = <int>[for (var i = 2; i + 1 < b.length; i += 2) (b[i] << 8) | b[i + 1]];
    return String.fromCharCodes(units);
  }
  return latin1.decode(b);
}

/// 그림 묶음(Form) 안에 쓰인 글자를 ToUnicode 표로 풀어서 이어 붙인다 (띄어쓰기 빼고).
String embeddedText(PdfFile f) {
  final out = StringBuffer();
  for (final n in f.xref.keys) {
    Object? o;
    try {
      o = f.resolve(PdfRef(n, f.xref[n]!.gen));
    } catch (_) {
      continue;
    }
    if (o is! PdfStream || (o.dict['Subtype'] as PdfName?)?.name != 'Form') continue;
    final fonts = f.dict(f.dict(o.dict['Resources'])?['Font']) ?? const {};
    final map = <int, String>{};
    for (final fr in fonts.values) {
      final tu = f.resolve(f.dict(fr)?['ToUnicode']);
      if (tu is PdfStream) map.addAll(_cmap(latin1.decode(f.decodeStream(tu))));
    }
    final content = latin1.decode(f.decodeStream(o));
    for (final m in RegExp(r'<([0-9A-Fa-f]+)>').allMatches(content)) {
      final hex = m.group(1)!;
      for (var i = 0; i + 4 <= hex.length; i += 4) {
        out.write(map[int.parse(hex.substring(i, i + 4), radix: 16)] ?? '');
      }
    }
  }
  return out.toString().replaceAll(' ', '');
}

Map<int, String> _cmap(String s) {
  final out = <int, String>{};
  String u(String hex) => String.fromCharCodes([for (var i = 0; i + 4 <= hex.length; i += 4) int.parse(hex.substring(i, i + 4), radix: 16)]);
  for (final block in RegExp(r'beginbfchar(.*?)endbfchar', dotAll: true).allMatches(s)) {
    for (final m in RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>').allMatches(block.group(1)!)) {
      out[int.parse(m.group(1)!, radix: 16)] = u(m.group(2)!);
    }
  }
  for (final block in RegExp(r'beginbfrange(.*?)endbfrange', dotAll: true).allMatches(s)) {
    for (final m in RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>').allMatches(block.group(1)!)) {
      final a = int.parse(m.group(1)!, radix: 16), b = int.parse(m.group(2)!, radix: 16);
      final base = int.parse(m.group(3)!, radix: 16);
      for (var c = a; c <= b; c++) {
        out[c] = String.fromCharCode(base + c - a);
      }
    }
  }
  return out;
}
