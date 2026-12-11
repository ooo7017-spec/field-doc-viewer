import 'package:field_doc_viewer/models/file_item.dart';
import 'package:field_doc_viewer/services/dwg_convert.dart';
import 'package:flutter_test/flutter_test.dart';

RemoteEntry f(String name, {bool dir = false}) => RemoteEntry(name: name, path: '/설계/A동/$name', isDir: dir);

void main() {
  test('요청 폴더는 공유 폴더 바로 아래', () {
    expect(DwgConverter.queueDirFor('/설계/A동 #1/도면.dwg'), '/설계/.현장문서_PDF요청');
    expect(DwgConverter.queueDirFor('/8테라/a.dwg', folder: '/서버1/자료/'), '/서버1/자료/.현장문서_PDF요청');
    expect(DwgConverter.requestId('/설계/a.dwg'), isNot(DwgConverter.requestId('/설계/b.dwg')));
  });

  test('변환기 결과 읽기 (BOM 있어도)', () {
    final r = ConvertResult.parse('﻿{"status":"ok","pdfs":["/설계/A동/A-101.pdf"],"message":"3페이지 PDF를 만들었어요.","missingXrefs":["도곽.dwg"]}')!;
    expect(r.ok, isTrue);
    expect(r.pdfs.single, '/설계/A동/A-101.pdf');
    final single = ConvertResult.parse('{"status":"error","message":"시간 초과","pdfs":null}')!;
    expect(single.ok, isFalse);
    expect(single.pdfs, isEmpty);
    expect(ConvertResult.parse(null), isNull);
    expect(ConvertResult.parse('반쯤 쓴 파일{'), isNull);
  });

  test('DWG 옆 PDF 찾기: 같은 이름, 레이아웃별 이름', () {
    final siblings = [
      f('A-101.dwg'), f('A-101.PDF'), f('A-101 - 배치1.pdf'), f('A-1010.pdf'), f('A-101.pdf', dir: true), f('B.pdf'),
    ];
    expect(pdfsFor(siblings.first, siblings).map((e) => e.name), ['A-101 - 배치1.pdf', 'A-101.PDF']);
  });
}
