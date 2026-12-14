import 'dart:typed_data';

import 'cfb.dart';
import 'hwp5_reader.dart';
import 'hwp_doc.dart';
import 'hwpx_reader.dart';

export 'hwp_doc.dart';

/// 한글 파일 읽기: 5.0(.hwp, 복합 문서)과 새 형식(.hwpx, 압축 XML)을 내용으로 구분한다.
HwpDoc readHwp(Uint8List bytes) {
  if (CfbFile.isCfb(bytes)) return Hwp5Reader.parse(bytes);
  if (bytes.length > 4 && bytes[0] == 0x50 && bytes[1] == 0x4B) return HwpxReader.parse(bytes);
  if (bytes.length > 17 && String.fromCharCodes(bytes.sublist(0, 17)).startsWith('HWP Document File')) {
    throw const FormatException('아주 옛날 한글 형식(한글 97 이전)이라 열 수 없어요. 한글에서 다시 저장해 주세요.');
  }
  throw const FormatException('한글 문서가 아니에요.');
}
