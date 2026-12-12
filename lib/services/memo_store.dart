import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/annotation.dart';
import '../models/file_item.dart';
import 'local_fs.dart';

/// 작업 중인 메모를 기기에 자동 보관한다.
/// 같은 문서를 다시 열면 이어서 볼 수 있다 (사본 저장과는 별개).
class MemoStore {
  static String _key(OpenedDocument d) {
    final id = d.remotePath ?? d.localPath;
    return sha1.convert(utf8.encode(id)).toString();
  }

  static Future<String> _file(OpenedDocument d) async {
    return p.join(await LocalFs.appDir(), 'memos', '${_key(d)}.json');
  }

  static Future<DocumentMemo> load(OpenedDocument d) async {
    try {
      final f = await _file(d);
      if (!await LocalFs.exists(f)) return DocumentMemo();
      return DocumentMemo.fromJson(jsonDecode(utf8.decode(await LocalFs.readBytes(f))) as Map<String, dynamic>);
    } catch (_) {
      return DocumentMemo();
    }
  }

  static Future<void> save(OpenedDocument d, DocumentMemo m) async {
    final f = await _file(d);
    if (m.isBlank) {
      await LocalFs.delete(f);
      return;
    }
    await LocalFs.writeBytes(f, utf8.encode(jsonEncode(m.toJson())));
  }
}
