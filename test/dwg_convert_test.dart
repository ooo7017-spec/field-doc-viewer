import 'package:field_doc_viewer/models/file_item.dart';
import 'package:field_doc_viewer/services/app_store.dart';
import 'package:field_doc_viewer/services/dwg_convert.dart';
import 'package:field_doc_viewer/services/nas_service.dart';
import 'package:flutter_test/flutter_test.dart';

RemoteEntry f(String name, {bool dir = false}) => RemoteEntry(name: name, path: '/설계/A동/$name', isDir: dir);

/// 살아 있음 표시만 돌려주는 가짜 NAS
class _FakeNas extends NasService {
  _FakeNas(String folder, this.files)
      : super(NasSettings(url: 'https://nas.example.com:5006', user: 'u', password: 'p', convertFolder: folder));
  final Map<String, String> files;
  @override
  Future<String?> readText(String remotePath) async => files[remotePath];
}

String beat(Duration ago) => '{"time":"${DateTime.now().subtract(ago).toIso8601String()}"}';

void main() {
  test('설정한 요청 폴더의 변환기가 멈췄고 공유 폴더 맨 위가 살아 있으면 그쪽으로', () async {
    final nas = _FakeNas('/서버1/자료', {
      '/서버1/자료/.현장문서_PDF요청/_heartbeat.json': beat(const Duration(hours: 23)),
      '/서버1/.현장문서_PDF요청/_heartbeat.json': beat(const Duration(seconds: 30)),
    });
    final c = DwgConverter(nas);
    expect(await c.activeQueueDir('/서버1/01.프로젝트/a.dwg'), '/서버1/.현장문서_PDF요청');
    expect((await c.lastHeartbeat('/서버1/01.프로젝트/a.dwg'))!.isAfter(DateTime.now().subtract(const Duration(minutes: 1))), isTrue);
  });

  test('설정한 요청 폴더가 살아 있으면 그대로', () async {
    final nas = _FakeNas('/서버1/자료', {
      '/서버1/자료/.현장문서_PDF요청/_heartbeat.json': beat(const Duration(seconds: 10)),
      '/서버1/.현장문서_PDF요청/_heartbeat.json': beat(const Duration(seconds: 5)),
    });
    expect(await DwgConverter(nas).activeQueueDir('/서버1/a.dwg'), '/서버1/자료/.현장문서_PDF요청');
    final none = _FakeNas('/서버1/자료', {});
    expect(await DwgConverter(none).activeQueueDir('/서버1/a.dwg'), '/서버1/자료/.현장문서_PDF요청');
  });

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
