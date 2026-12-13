import 'dart:io';
import 'dart:typed_data';

import 'package:field_doc_viewer/services/hwp/aes128.dart';
import 'package:field_doc_viewer/services/hwp/hwp_reader.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List hex(String h) => Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);

void main() {
  test('AES-128 풀기 (FIPS-197 예제)', () {
    final aes = Aes128(hex('000102030405060708090a0b0c0d0e0f'));
    expect(aes.decryptEcb(hex('69c4e0d86a7b0430d8cdb78070b4c55a')), hex('00112233445566778899aabbccddeeff'));
  });

  // work_report.hwp: hwp 크레이트(Apache-2.0)의 시험 파일
  test('한글 5.0: 글과 표', () {
    final d = readHwp(File('test/fixtures/work_report.hwp').readAsBytesSync());
    expect(d.plainText, contains('주간업무보고서'));
    final tables = d.blocks.whereType<HwpTable>().toList();
    expect(tables.length, greaterThanOrEqualTo(3));
    for (final t in tables) {
      for (final c in t.cells) {
        expect(c.height, lessThan(2000)); // 음수 높이를 큰 수로 읽지 않기
      }
    }
  });

  test('한글 HWPX: 글·표·그림', () {
    final d = readHwp(File('test/fixtures/sample.hwpx').readAsBytesSync());
    expect(d.plainText, contains('경사로 유효폭 900'));
    final t = d.blocks.whereType<HwpTable>().single;
    expect(t.rows, 3);
    expect(t.cells.first.colSpan, 2);
    expect(d.blocks.whereType<HwpImage>().single.bytes, isNotNull);
  });

  test('한글이 아닌 파일', () {
    expect(() => readHwp(Uint8List.fromList(List.filled(600, 1))), throwsFormatException);
  });
}
