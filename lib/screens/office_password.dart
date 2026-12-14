import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:material_ui/material_ui.dart';

import '../services/office_crypto.dart';
import '../services/pdf_passwords.dart' show askPdfPassword;

/// 암호 걸린 엑셀·워드·파워포인트면 암호를 물어서 푼다.
/// 암호가 없는 파일은 그대로, 사용자가 취소하면 null.
Future<Uint8List?> unlockOfficeFile(BuildContext context, Uint8List bytes, String name) async {
  if (!OfficeCrypto.isEncrypted(bytes)) return bytes;
  var wrong = false;
  while (true) {
    if (!context.mounted) return null;
    final pw = await askPdfPassword(context, fileName: name, wrong: wrong);
    if (pw == null) return null;
    try {
      // 암호 확인에 계산이 많아서(10만 번) 화면이 멈추지 않게 따로 한다
      return await compute(_decrypt, (bytes, pw));
    } on OfficeWrongPassword {
      wrong = true;
    }
  }
}

Uint8List _decrypt((Uint8List, String) a) => OfficeCrypto.decrypt(a.$1, a.$2);

/// 암호를 넣지 않고 취소했을 때 보여줄 글
const officePasswordCancelled = '암호가 걸린 파일이에요.\n암호를 넣지 않아서 열지 않았어요. 다시 열면 암호를 물어봐요.';
