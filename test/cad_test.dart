import 'dart:convert';
import 'dart:typed_data';

import 'package:field_doc_viewer/cad/cad_render.dart';
import 'package:field_doc_viewer/cad/dwv.dart';
import 'package:field_doc_viewer/cad/xref_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

/// 시험용 DWV 자료 만들기
class _W {
  final b = BytesBuilder();
  void u8(int v) => b.addByte(v);
  void u16(int v) => b.add((ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
  void u32(int v) => b.add((ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
  void i32(int v) => b.add((ByteData(4)..setInt32(0, v, Endian.little)).buffer.asUint8List());
  void f(double v) => b.add((ByteData(8)..setFloat64(0, v, Endian.little)).buffer.asUint8List());
  void s(String v) {
    final e = utf8.encode(v);
    u32(e.length);
    b.add(e);
  }

  void head(int type, int layer, int color) {
    u8(type);
    i32(layer);
    u32(color);
  }
}

Uint8List _sample() {
  final w = _W();
  w.b.add('DWV1'.codeUnits);
  // 레이어 2개: 0, 벽(꺼짐 아님)
  w.u32(2);
  w.s('0');
  w.u32(2);
  w.u8(0);
  w.s('벽');
  w.u32(0xFFFF0000);
  w.u8(0);
  // 블록 3개: 모델, 문(블록), 외부참조
  w.u32(3);
  // 모델
  w.s('*Model_Space');
  w.u8(2);
  w.s('');
  w.f(0);
  w.f(0);
  w.u32(5);
  w.head(1, 1, 1); // 선, 레이어 따름
  w.u8(0);
  w.u32(2);
  for (final v in [100000.0, 200000.0, 100100.0, 200050.0]) {
    w.f(v);
  }
  w.head(7, 1, 0xFF00FF00); // 원호
  for (final v in [100050.0, 200025.0, 10.0, 0.0, 3.14159]) {
    w.f(v);
  }
  w.head(3, 0, 2); // 글자
  for (final v in [100000.0, 200000.0, 0.0, 0.0, 5.0, 0.0, 1.0]) {
    w.f(v);
  }
  w.u8(0);
  w.u8(0);
  w.s('거실 %%c100');
  w.head(5, 1, 1); // 블록 넣기 (자르기 있음)
  w.i32(1);
  for (final v in [100010.0, 200010.0, 1.0, 1.0, 0.5]) {
    w.f(v);
  }
  w.u16(1);
  w.u16(1);
  w.f(0);
  w.f(0);
  w.u32(4);
  for (final v in [0.0, 0.0, 5.0, 0.0, 5.0, 5.0, 0.0, 5.0]) {
    w.f(v);
  }
  w.head(8, 1, 1); // 볼록 폴리선
  w.u8(1);
  w.u32(2);
  for (final v in [100000.0, 200000.0, 1.0, 100010.0, 200000.0, 1.0]) {
    w.f(v);
  }
  // 문 블록
  w.s('문');
  w.u8(0);
  w.s('');
  w.f(0);
  w.f(0);
  w.u32(1);
  w.head(2, 0, 0); // 채움, 블록 따름
  w.u32(1);
  w.u32(3);
  for (final v in [0.0, 0.0, 10.0, 0.0, 0.0, 10.0]) {
    w.f(v);
  }
  // 외부참조
  w.s('XR_PLAN');
  w.u8(1);
  w.s(r'..\XREF\XR_PLAN.dwg');
  w.f(0);
  w.f(0);
  w.u32(0);
  // 배치 1개
  w.u32(1);
  w.s('배치1');
  w.u16(1);
  w.i32(-1);
  for (var i = 0; i < 10; i++) {
    w.f(i.toDouble());
  }
  return w.b.toBytes();
}

void main() {
  test('도면 자료(DWV)를 읽는다', () {
    final d = DwvDrawing.parse(_sample());
    expect(d.layers.map((l) => l.name), ['0', '벽']);
    expect(d.blocks.length, 3);
    expect(d.modelBlock, 0);
    final ents = d.blocks[0].entities;
    expect(ents[0], isA<DwvPolyline>());
    expect(ents[1], isA<DwvArc>());
    expect((ents[2] as DwvText).text, '거실 %%c100');
    final ins = ents[3] as DwvInsert;
    expect(ins.block, 1);
    expect(ins.clip!.length, 8);
    expect(ents[4], isA<DwvBulgePolyline>());
    expect(d.xrefs, {2: r'..\XREF\XR_PLAN.dwg'});
    expect(d.layouts.single.name, '배치1');
  });

  test('잘린 자료는 형식 오류', () {
    final b = _sample();
    expect(() => DwvDrawing.parse(Uint8List.sublistView(b, 0, b.length - 30)), throwsA(anything));
    expect(() => DwvDrawing.parse(Uint8List.fromList([1, 2, 3, 4])), throwsA(isA<DwvFormatException>()));
  });

  test('캐드 특수 글자', () {
    expect(CadRenderer.cleanText('%%c100 %%d %%p5'), 'Ø100 ° ±5');
    expect(CadRenderer.cleanText(r'면적\U+33A1'), '면적㎡');
  });

  test('외부참조 경로 후보', () {
    final c = xrefCandidates('/설계/여수/01.개축동/A-201.dwg', r'..\XREF\XR_PLAN(여수).dwg');
    expect(c.first, '/설계/여수/XREF/XR_PLAN(여수).dwg');
    expect(c, contains('/설계/여수/01.개축동/XR_PLAN(여수).dwg'));
    final abs = xrefCandidates('/설계/A.dwg', r'C:\작업\XR-FORM');
    expect(abs.first, '/설계/XR-FORM.dwg');
    expect(xrefCandidates('/a/b.dwg', '  '), isEmpty);
  });

  test('그림으로 그리고 범위를 잰다', () {
    final d = DwvDrawing.parse(_sample());
    final doc = CadDoc(d, path: '/a/b.dwg');
    final r = CadRenderer(doc, dark: false);
    final b = r.boundsOf(doc, d.modelBlock)!;
    expect(b.left, closeTo(100000, 1e-6));
    expect(b.right, greaterThanOrEqualTo(100100));
    final pic = r.topPicture(d.modelBlock, b.left, b.top);
    expect(pic, isNotNull);
    expect(r.mainBounds(doc, d.modelBlock), isNotNull);
    r.dispose();
  });

  test('개체가 많은 도면은 칸별로 묶어 그린다 (같은 글자는 한 번만 배치)', () {
    final ents = <DwvEntity>[
      for (var i = 0; i < 3000; i++)
        if (i % 3 == 0)
          DwvText(0, 1, i * 10.0, (i % 50) * 10.0, 0, 0, 2.5, 0, 1, 0, 0, '실${i % 4}')
        else if (i % 3 == 1)
          DwvSegments(0, 0xFF00FF00, Float64List.fromList([i * 10.0, 0, i * 10.0 + 5, 5, i * 10.0, 400, i * 10.0 + 5, 405]))
        else
          DwvPolyline(0, 1, false, Float64List.fromList([i * 10.0, 0, i * 10.0 + 5, 500])),
    ];
    final d = DwvDrawing([DwvLayer('0', 2, 0)], [DwvBlock('*Model_Space', 2, '', 0, 0, ents)], []);
    final doc = CadDoc(d, path: '/a/big.dwg');
    final r = CadRenderer(doc, dark: true);
    final b = r.boundsOf(doc, d.modelBlock)!;
    expect(r.topPicture(d.modelBlock, b.left, b.top), isNotNull);
    r.dispose();
  });
}
