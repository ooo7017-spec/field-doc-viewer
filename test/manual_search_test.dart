import 'dart:ui';

import 'package:field_doc_viewer/models/annotation.dart';
import 'package:field_doc_viewer/models/manual.dart';
import 'package:field_doc_viewer/services/manual_library.dart';
import 'package:flutter_test/flutter_test.dart';

ManualSection _s(int i, String no, String title, String text, {List<String> figs = const []}) => ManualSection(
    index: i, level: 3, no: no, title: title, path: const ['제2장 의무사항'], page: i + 1, pdfPage: i + 1, text: text, figs: figs);

void main() {
  final info = ManualInfo(id: 'energy', name: '에너지절약설계기준 해설서', edition: '2025');
  final lm = LoadedManual(info, '/x', [
    _s(0, '제6조', '건축부문의 의무사항', '외기에 직접 면하는 부위는 단열재를 연속으로 시공한다.\n⟦fig:p1⟧', figs: ['p1']),
    _s(1, '제8조', '기계부문의 의무사항', '펌프는 KS 인증제품을 설치한다. 열관류율 계산은 별표1에 따른다.'),
    _s(2, '제2조', '건축물의 열 손실방지 등', '외벽의 열관류율은 지역별 기준에 맞춘다.'),
  ], [
    ManualFigure(id: 'p1', kind: 'table', file: 'img/p1.png', page: 1, caption: '<표 2-1> 지역별 외벽 열관류율',
        text: '', table: '중부1 | 0.150', width: 10, height: 10, section: 0),
  ]);

  test('띄어쓰기 달라도 찾고, 제목에 있으면 앞에', () {
    final hits = ManualLibrary.searchIn('열손실 방지', [lm]);
    expect(hits.first.section.no, '제2조');
  });

  test('여러 낱말은 모두 들어 있는 절만', () {
    final hits = ManualLibrary.searchIn('열관류율 외벽', [lm]);
    expect(hits.map((h) => h.section.no), containsAll(['제2조', '제6조']));
    expect(hits.map((h) => h.section.no), isNot(contains('제8조')));
    final fig = hits.firstWhere((h) => h.section.no == '제6조');
    expect(fig.figure?.id, 'p1'); // 표 설명에서 찾음
  });

  test('본문 조각과 출처', () {
    final hits = ManualLibrary.searchIn('KS 인증', [lm]);
    expect(hits.single.snippet, contains('KS 인증제품'));
    final src = lm.sourceOf(hits.single.section);
    expect(src, '에너지절약설계기준 해설서 (2025) 제8조 기계부문의 의무사항 · 2쪽');
    final ref = lm.refOf(hits.single.section);
    expect(ref.label, '에너지절약설계기준 해설서(2025) · 2쪽');
    expect(ManualClip(text: '본문', ref: ref).textWithSource, '본문\n— ${ref.label}');
  });

  test('그림 표시는 순수 글에서 빠짐', () {
    expect(lm.sections.first.plainText, isNot(contains('⟦')));
  });

  test('핀 메모에 그림·출처가 저장되고 다시 읽힘 (예전 메모도 읽힘)', () {
    final ref = lm.refOf(lm.sections[0], page: 45, pdfPage: 47);
    final pin = PinNote(
        number: 1, position: const Offset(0.1, 0.2), text: '1.1.1 보도에서 주출입구까지 접근', color: const Color(0xFFFF0000),
        images: ['memo_images/a.png'], refs: [ref]);
    final back = PinNote.fromJson(pin.toJson());
    expect(back.images, ['memo_images/a.png']);
    expect(back.refs.single.pdfPage, 47);
    expect(back.refs.single.label, '에너지절약설계기준 해설서(2025) · 45쪽');
    final old = PinNote.fromJson({'n': 1, 'o': [0.1, 0.2], 't': '예전', 'c': 0xFFFF0000});
    expect(old.refs, isEmpty);
    expect(old.images, isEmpty);
  });
}
