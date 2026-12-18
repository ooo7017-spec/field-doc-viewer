import 'dart:convert';

import 'package:cp949_codec/cp949_codec.dart';
import 'package:field_doc_viewer/screens/text_viewer_screen.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> _utf16le(String s) => [for (final c in s.codeUnits) ...[c & 0xff, c >> 8]];
List<int> _utf16be(String s) => [for (final c in s.codeUnits) ...[c >> 8, c & 0xff]];

void main() {
  const text = '현장 점검 메모\r\nA-201 도면 확인 OK';

  test('UTF-8 (표시 있음·없음)', () {
    expect(decodeText(utf8.encode(text)), text);
    expect(decodeText([0xEF, 0xBB, 0xBF, ...utf8.encode(text)]), text);
  });

  test('한글 윈도우 형식(CP949)', () {
    expect(decodeText(cp949.encode(text)), text);
  });

  test('윈도우 메모장 유니코드(UTF-16)', () {
    expect(decodeText([0xFF, 0xFE, ..._utf16le(text)]), text);
    expect(decodeText([0xFE, 0xFF, ..._utf16be(text)]), text);
    expect(decodeText(_utf16le('log line 1\nlog line 2')), 'log line 1\nlog line 2');
  });

  test('깨진 바이트가 섞여도 나머지는 읽는다', () {
    final cp = [...cp949.encode('앞부분 '), 0xFF, ...cp949.encode(' 뒷부분')];
    expect(decodeText(cp), '앞부분 \uFFFD 뒷부분');
    final u8 = [...utf8.encode('앞부분 '), 0xFF, ...utf8.encode(' 뒷부분')];
    expect(decodeText(u8), '앞부분 \uFFFD 뒷부분');
  });

  test('빈 파일', () {
    expect(decodeText(const []), '');
  });
}
