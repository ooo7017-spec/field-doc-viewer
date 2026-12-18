import 'dart:typed_data';

import 'cfb.dart';
import 'hwp5_reader.dart';
import 'hwp_doc.dart';
import 'hwp_password.dart';
import 'hwpx_reader.dart';

export 'hwp_doc.dart';
export 'hwp_password.dart' show HwpPasswordRequired, HwpWrongPassword;

/// 한글 파일 읽기: 5.0(.hwp, 복합 문서)과 새 형식(.hwpx, 압축 XML)을 내용으로 구분한다.
/// 암호 건 문서는 [password]가 필요하다 (없으면 [HwpPasswordRequired], 틀리면 [HwpWrongPassword]).
HwpDoc readHwp(Uint8List bytes, {String? password}) {
  if (CfbFile.isCfb(bytes)) return Hwp5Reader.parse(bytes, password: password);
  if (_isZip(bytes)) return HwpxReader.parse(bytes, password: password);
  if (bytes.length > 17 && String.fromCharCodes(bytes.sublist(0, 17)).startsWith('HWP Document File')) {
    throw const FormatException('아주 옛날 한글 형식(한글 97 이전)이라 열 수 없어요. 한글에서 다시 저장해 주세요.');
  }
  throw const FormatException('한글 문서가 아니에요.');
}

/// 암호가 걸린 한글 문서인지 (.hwp, .hwpx 모두)
bool isHwpEncrypted(Uint8List bytes) {
  if (CfbFile.isCfb(bytes)) return Hwp5Reader.isEncrypted(bytes);
  if (_isZip(bytes)) return HwpxCrypto.isEncryptedBytes(bytes);
  return false;
}

bool _isZip(Uint8List b) => b.length > 4 && b[0] == 0x50 && b[1] == 0x4B;
