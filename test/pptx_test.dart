import 'dart:io';

import 'package:field_doc_viewer/services/pptx_reader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('파워포인트: 자리표시자 위치·글자 크기, 그림, 표', () {
    final d = PptxReader.parse(File('test/fixtures/sample.pptx').readAsBytesSync());
    expect(d.slides.length, 3);
    expect(d.width, 720);
    final title = d.slides[0].shapes.firstWhere((s) => s.paragraphs.any((p) => p.runs.any((r) => r.text == '공정 회의 자료')));
    expect(title.w, greaterThan(300)); // 레이아웃에서 물려받은 위치
    expect(title.paragraphs.first.runs.first.size, 44); // 마스터 제목 스타일
    final body = d.slides[1].shapes.expand((s) => s.paragraphs).firstWhere((p) => p.runs.any((r) => r.text.contains('경사로')));
    expect(body.runs.first.text.trim(), '–'); // 2단계 글머리표
    expect(d.slides[2].shapes.where((s) => s.isImage && s.image != null).length, 1);
    final red = d.slides[2].shapes.expand((s) => s.paragraphs).expand((p) => p.runs).firstWhere((r) => r.text == '빨간 굵은 글');
    expect(red.bold, isTrue);
    expect(red.size, 28);
    expect(red.color, 0xFFC4321F);
    expect(d.plainText, contains('값2'));
  });
}
