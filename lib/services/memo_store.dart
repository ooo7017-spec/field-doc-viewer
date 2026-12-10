import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/annotation.dart';
import '../models/file_item.dart';

/// 작업 중인 메모를 기기에 자동 보관한다.
/// 같은 문서를 다시 열면 이어서 볼 수 있다 (사본 저장과는 별개).
class MemoStore {
  static String _key(OpenedDocument d) {
    final id = d.remotePath ?? d.localPath;
    return sha1.convert(utf8.encode(id)).toString();
  }

  static Future<File> _file(OpenedDocument d) async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'memos', '${_key(d)}.json'));
  }

  static Future<DocumentMemo> load(OpenedDocument d) async {
    try {
      final f = await _file(d);
      if (!await f.exists()) return DocumentMemo();
      return DocumentMemo.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
    } catch (_) {
      return DocumentMemo();
    }
  }

  static Future<void> save(OpenedDocument d, DocumentMemo m) async {
    final f = await _file(d);
    if (m.isBlank) {
      if (await f.exists()) await f.delete();
      return;
    }
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(m.toJson()));
    await tmp.rename(f.path);
  }
}
