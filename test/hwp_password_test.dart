import 'dart:io';
import 'dart:typed_data';

import 'package:field_doc_viewer/services/hwp/hwp_password.dart';
import 'package:field_doc_viewer/services/hwp/hwp_reader.dart';
import 'package:flutter_test/flutter_test.dart';

// 암호 건 한글 시험 파일은 rhwp(MIT, github.com/edwardkim/rhwp)의 samples에서 가져왔다.
// 한컴오피스로 암호 '123456'을 건 실제 파일이다.
//  - encrypted/enc.hwp  : HWP 5.0, 암호 방식 4 (한글 7.0 이후)
//  - encrypted/enc.hwpx : HWPX (ODF 방식 AES-256), 암호 없는 같은 문서는 plain_of_enc.hwpx
Uint8List fx(String n) => File('test/fixtures/$n').readAsBytesSync();

void main() {
  test('한글 5.0 암호 풀기: 알려진 값과 같다', () {
    // rhwp의 외부 검증 값 (암호 helloworld, 암호문 0~31)
    final out = HwpPasswordCipher.fromPassword('helloworld').decrypt(Uint8List.fromList(List.generate(32, (i) => i)));
    expect(out, [
      0x00, 0x01, 0x3e, 0xec, 0x90, 0x3d, 0xbc, 0x26, 0xfa, 0xff, 0x9c, 0x6c, 0xfb, 0x35, 0x48, 0x00, //
      0xbc, 0xaa, 0x14, 0x7b, 0x0e, 0xd1, 0x5c, 0x32, 0x21, 0x17, 0x37, 0xfa, 0x97, 0x1d, 0xe3, 0x79,
    ]);
  });

  test('암호 건 한글 5.0(.hwp): 암호를 물어야 하고, 틀리면 틀렸다고, 맞으면 열린다', () {
    final b = fx('encrypted/enc.hwp');
    expect(isHwpEncrypted(b), isTrue);
    expect(isHwpEncrypted(fx('work_report.hwp')), isFalse);
    expect(() => readHwp(b), throwsA(isA<HwpPasswordRequired>()));
    expect(() => readHwp(b, password: '12345'), throwsA(isA<HwpWrongPassword>()));
    final d = readHwp(b, password: '123456');
    expect(d.plainText.trim(), isNotEmpty);
    expect(d.blocks.length, greaterThan(10));
    // 그림(gif·bmp)도 풀려서 그림으로 읽혀야 한다
    expect(d.blocks.whereType<HwpImage>().where((i) => i.bytes != null), isNotEmpty);
  });

  test('암호 건 한글 새 형식(.hwpx): 맞는 암호로 풀면 암호 없는 같은 문서와 내용이 같다', () {
    final b = fx('encrypted/enc.hwpx');
    expect(isHwpEncrypted(b), isTrue);
    expect(isHwpEncrypted(fx('sample.hwpx')), isFalse);
    expect(() => readHwp(b), throwsA(isA<HwpPasswordRequired>()));
    expect(() => readHwp(b, password: '1234567'), throwsA(isA<HwpWrongPassword>()));
    final d = readHwp(b, password: '123456');
    final plain = readHwp(fx('encrypted/plain_of_enc.hwpx'));
    expect(d.plainText, plain.plainText);
    expect(d.plainText.trim(), isNotEmpty);
    expect(d.blocks.length, plain.blocks.length);
  });
}
