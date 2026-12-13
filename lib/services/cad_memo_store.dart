import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/cad_memo.dart';
import '../models/file_item.dart';
import 'local_fs.dart';
import 'nas_service.dart';

/// 캐드 도면 메모 보관.
/// 기기에는 늘 저장하고, NAS 도면이면 도면 옆 숨김 파일('.도면.dwg.memo.json')에도 저장해서
/// 다른 기기(태블릿·휴대폰·웹)에서 열어도 같은 메모가 보이게 한다. 원본 도면은 절대 고치지 않는다.
class CadMemoStore {
  CadMemoStore(this.document, this.nas);

  final OpenedDocument document;
  final NasService? nas;

  /// NAS에 저장된 마지막 결과 (화면 안내용)
  String? lastNasError;
  DateTime? lastNasSave;

  static String nasPathFor(String remoteDwg) {
    final dir = p.posix.dirname(remoteDwg);
    return p.posix.join(dir, '.${p.posix.basename(remoteDwg)}.memo.json');
  }

  String? get nasPath => (document.fromNas && nas != null) ? nasPathFor(document.remotePath!) : null;

  Future<String> _localFile() async {
    final id = document.remotePath ?? document.localPath;
    final key = sha1.convert(utf8.encode('cad:$id')).toString();
    return p.join(await LocalFs.appDir(), 'cad_memos', '$key.json');
  }

  Future<CadMemo?> _readLocal() async {
    try {
      final f = await _localFile();
      if (!await LocalFs.exists(f)) return null;
      return CadMemo.fromJson(jsonDecode(utf8.decode(await LocalFs.readBytes(f))) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<CadMemo?> _readNas() async {
    final path = nasPath;
    if (path == null) return null;
    final t = await nas!.readText(path);
    if (t == null || t.trim().isEmpty) return null;
    return CadMemo.fromJson(jsonDecode(t.replaceFirst('﻿', '')) as Map<String, dynamic>);
  }

  /// 기기 메모와 NAS 메모를 합쳐서 불러온다
  Future<CadMemo> load() async {
    final local = await _readLocal() ?? CadMemo();
    CadMemo? remote;
    try {
      remote = await _readNas();
      lastNasError = null;
    } catch (e) {
      lastNasError = '$e';
    }
    return remote == null ? local : CadMemo.merge(local, remote);
  }

  Future<void> saveLocal(CadMemo m) async {
    final f = await _localFile();
    await LocalFs.writeBytes(f, utf8.encode(jsonEncode(m.toJson())));
  }

  /// NAS에 저장. 그 사이 다른 기기가 남긴 메모가 있으면 합쳐서 저장하고, 합친 결과를 돌려준다.
  Future<CadMemo> saveNas(CadMemo m) async {
    final path = nasPath;
    if (path == null) return m;
    try {
      CadMemo merged = m;
      final remote = await _readNas();
      if (remote != null) merged = CadMemo.merge(m, remote);
      if (merged.isEmpty && merged.deleted.isEmpty) return merged;
      await nas!.writeText(path, jsonEncode(merged.toJson()));
      lastNasError = null;
      lastNasSave = DateTime.now();
      return merged;
    } catch (e) {
      lastNasError = '$e';
      rethrow;
    }
  }
}
