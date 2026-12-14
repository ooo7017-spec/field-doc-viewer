import 'dart:convert';
import 'dart:typed_data';

import 'package:cp949_codec/cp949_codec.dart';

/// 한글 윈도우 형식(CP949)으로 저장된 옛 DXF를 읽기 엔진이 알아듣게 바꾼다.
/// 한글 글자를 캐드 표준 표기(\U+AC00)로 바꿔 두면 엔진이 글자를 그대로 살린다.
/// DWG나 UTF-8 DXF면 null (바꿀 필요 없음).
Uint8List? prepareDxf(Uint8List bytes) {
  if (bytes.length >= 2 && bytes[0] == 0x41 && bytes[1] == 0x43) return null; // "AC" = DWG
  if (bytes.length >= 18 && ascii.decode(bytes.sublist(0, 18), allowInvalid: true) == 'AutoCAD Binary DXF') return null;
  var high = false;
  for (final c in bytes) {
    if (c >= 0x80) {
      high = true;
      break;
    }
  }
  if (!high) return null;
  try {
    utf8.decode(bytes);
    return null; // 이미 UTF-8
  } on FormatException {
    // CP949로 읽는다
  }
  final String text;
  try {
    text = cp949.decode(bytes);
  } catch (_) {
    return null;
  }
  final out = StringBuffer();
  for (final r in text.runes) {
    if (r < 0x80) {
      out.writeCharCode(r);
    } else if (r <= 0xFFFF) {
      out.write('\\U+${r.toRadixString(16).toUpperCase().padLeft(4, '0')}');
    } else {
      out.write('?');
    }
  }
  return Uint8List.fromList(ascii.encode(out.toString()));
}
