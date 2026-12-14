import 'dart:convert';
import 'dart:typed_data';

import 'package:cp949_codec/cp949_codec.dart';
import 'package:field_doc_viewer/cad/dxf_prep.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('한글 옛 DXF(CP949)는 \\U+ 표기로 바꾸고, UTF-8 DXF와 DWG는 그대로', () {
    final dxf = '  0\nTEXT\n  1\n거실 25°C\n';
    final cp = Uint8List.fromList(cp949.encode(dxf));
    final out = ascii.decode(prepareDxf(cp)!);
    expect(out, contains(r'\U+AC70\U+C2E4 25\U+00B0C'));
    expect(prepareDxf(Uint8List.fromList(utf8.encode(dxf))), isNull);
    expect(prepareDxf(Uint8List.fromList([0x41, 0x43, 0x31, 0x30, 0x33, 0x32, 0xB0, 0xC5])), isNull);
    expect(prepareDxf(Uint8List.fromList(ascii.encode('  0\nEOF\n'))), isNull);
  });
}
