import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:field_doc_viewer/models/annotation.dart';
import 'package:field_doc_viewer/services/copy_exporter.dart';
import 'package:field_doc_viewer/services/pdf_edit/pdf_core.dart';
import 'package:field_doc_viewer/services/pdf_edit/pdf_file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart' as pp;

import 'pdf_test_util.dart';

final _font = File('assets/fonts/NanumGothic-Bold.ttf').readAsBytesSync();

DocumentMemo _memo(int page) => DocumentMemo()
  ..addNote(page, TextNote(position: const Offset(0.1, 0.1), text: '출입문 유효폭', color: const Color(0xFF1F5FD1)))
  ..addPin(page, const Offset(0.5, 0.5), '확인', const Color(0xFF2B8A3E));

/// 손으로 만든 PDF (페이지 회전·보이는 영역 지정)
Uint8List _handmade({required int rotate, List<int>? crop, bool brokenXref = false}) {
  final objs = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 1000 500] /Rotate $rotate >>',
    '<< /Type /Page /Parent 2 0 R ${crop == null ? '' : '/CropBox [${crop.join(' ')}]'} /Contents 4 0 R >>',
    '<< /Length 21 >>\nstream\n0 0 1000 500 re S\n\nendstream',
  ];
  final b = StringBuffer('%PDF-1.4\n');
  final offs = <int>[];
  for (var i = 0; i < objs.length; i++) {
    offs.add(latin1.encode(b.toString()).length);
    b.write('${i + 1} 0 obj\n${objs[i]}\nendobj\n');
  }
  final x = latin1.encode(b.toString()).length;
  b.write('xref\n0 ${objs.length + 1}\n0000000000 65535 f \n');
  for (final o in offs) {
    b.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  b.write('trailer\n<< /Size ${objs.length + 1} /Root 1 0 R >>\nstartxref\n${brokenXref ? x + 7 : x}\n%%EOF\n');
  return Uint8List.fromList(latin1.encode(b.toString()));
}

void main() {
  test('글자·이름·참조 읽고 쓰기', () {
    final p = PdfParser(Uint8List.fromList(latin1.encode(r'<< /A#20B (x\(y\)\101) /R 12 0 R /H <48 49> /N [1 -2.5 .5 true null] >>')));
    final d = p.readObject() as PdfDict;
    expect(d.keys, ['A B', 'R', 'H', 'N']);
    expect(latin1.decode((d['A B'] as PdfString).bytes), 'x(y)A');
    expect(d['R'], const PdfRef(12));
    expect(latin1.decode((d['H'] as PdfString).bytes), 'HI');
    expect(d['N'], [1, -2.5, 0.5, true, null]);
    final out = BytesBuilder();
    PdfSerializer.write(out, d);
    final again = PdfParser(out.toBytes()).readObject() as PdfDict;
    expect(again['N'], d['N']);
    expect((again['A B'] as PdfString).bytes, (d['A B'] as PdfString).bytes);
  });

  test('회전된 페이지: 화면 좌표 → 페이지 좌표', () {
    for (final (rot, vis) in [(0, (1000.0, 500.0)), (90, (500.0, 1000.0)), (180, (1000.0, 500.0)), (270, (500.0, 1000.0))]) {
      final f = PdfFile.parse(_handmade(rotate: rot));
      final pg = f.pages().single;
      expect((pg.visualSize.w, pg.visualSize.h), vis, reason: '회전 $rot');
      final m = pg.visualToPage;
      // 화면 왼쪽 아래(0,0)와 오른쪽 위가 페이지 안 꼭짓점으로
      for (final (u, v) in [(0.0, 0.0), (vis.$1, vis.$2)]) {
        final x = m[0] * u + m[2] * v + m[4], y = m[1] * u + m[3] * v + m[5];
        expect(x == 0 || x == 1000, isTrue);
        expect(y == 0 || y == 500, isTrue);
      }
    }
    // 90도: 화면 왼쪽 위 = 페이지 왼쪽 아래 (시계 방향으로 돌려 보이므로)
    final pg = PdfFile.parse(_handmade(rotate: 90)).pages().single;
    final m = pg.visualToPage;
    const u = 0.0, v = 1000.0; // 화면 왼쪽 위
    expect((m[0] * u + m[2] * v + m[4], m[1] * u + m[3] * v + m[5]), (0, 0));
  });

  test('보이는 영역(CropBox) 기준으로 맞춘다', () {
    final pg = PdfFile.parse(_handmade(rotate: 0, crop: [100, 50, 900, 450])).pages().single;
    expect((pg.visualSize.w, pg.visualSize.h), (800, 400));
    expect(pg.visualToPage, [1, 0, 0, 1, 100, 50]);
  });

  test('상호참조 스트림(PDF 1.5) 문서에도 덧붙이고, 사본에 한 번 더 덧붙일 수 있다', () async {
    final src = await blankPdf(3, version: pp.PdfVersion.pdf_1_5);
    final f = PdfFile.parse(src);
    expect(f.lastXrefIsStream, isTrue);
    final out = await CopyExporter.mergeMemo(f, _memo(2), _font);
    final copy = PdfFile.parse(out);
    expect(copy.lastXrefIsStream, isTrue);
    expect(copy.pages().length, 3);
    expect(embeddedText(copy), contains('출입문유효폭'));
    final again = PdfFile.parse(await CopyExporter.mergeMemo(copy, _memo(0), _font));
    expect((again.resolve(again.pages()[0].dict['Annots']) as List).length, 1);
    expect((again.resolve(again.pages()[2].dict['Annots']) as List).length, 1);
  });

  test('상호참조가 깨진 파일은 훑어서 다시 만든다', () async {
    final f = PdfFile.parse(_handmade(rotate: 0, brokenXref: true));
    expect(f.rebuilt, isTrue);
    final copy = PdfFile.parse(await CopyExporter.mergeMemo(f, _memo(0), _font));
    expect(copy.rebuilt, isFalse, reason: '사본은 정상 상호참조를 가진다');
    expect(embeddedText(copy), contains('출입문유효폭'));
  });

  test('메모가 없으면 원본 그대로', () async {
    final src = await blankPdf(1);
    expect(await CopyExporter.mergeMemo(PdfFile.parse(src), DocumentMemo(), _font), src);
  });

  test('암호 걸린 PDF는 알려 준다', () {
    final b = latin1.decode(_handmade(rotate: 0)).replaceFirst('/Root 1 0 R', '/Root 1 0 R /Encrypt << /Filter /Standard >>');
    expect(() => PdfFile.parse(Uint8List.fromList(latin1.encode(b))), throwsA(isA<PdfEncryptedException>()));
  });
}
