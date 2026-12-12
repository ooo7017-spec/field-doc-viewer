import 'dart:io';

import 'package:path/path.dart' as p;

import '../services/nas_service.dart';
import 'cad_render.dart';
import 'dwg_reader.dart';
import 'xref_resolver.dart';

/// 도면과 외부참조를 함께 불러온다.
class CadLoader {
  CadLoader({this.nas, this.onStatus});

  /// NAS에서 연 도면이면 외부참조도 NAS에서 찾는다
  final NasService? nas;
  final void Function(String)? onStatus;

  /// 찾지 못한 외부참조 이름
  final List<String> missing = [];

  final _dirCache = <String, Map<String, String>>{};

  /// [localPath]: 기기에 있는 DWG. [sourcePath]: 외부참조 경로 계산 기준 (NAS 경로 또는 기기 경로)
  Future<CadDoc> load(String localPath, String sourcePath) async {
    onStatus?.call('도면 읽는 중');
    final d = await DwgReader.read(localPath);
    final root = CadDoc(d, path: sourcePath);
    await _attachXrefs(root, {sourcePath.toLowerCase()}, 0);
    return root;
  }

  Future<void> _attachXrefs(CadDoc doc, Set<String> seen, int depth) async {
    if (depth > 4) return;
    final xs = doc.drawing.xrefs;
    var i = 0;
    for (final MapEntry(key: block, value: path) in xs.entries) {
      i++;
      final name = doc.drawing.blocks[block].name;
      onStatus?.call('외부참조 불러오는 중 ($i/${xs.length})\n$name');
      final found = await _find(doc.path, path);
      if (found == null) {
        if (!missing.contains(name)) missing.add(name);
        continue;
      }
      final (src, local) = found;
      if (seen.contains(src.toLowerCase())) continue;
      try {
        final d = await DwgReader.read(local);
        final x = CadDoc(d, path: src, host: doc, xrefName: name);
        doc.xrefs[block] = x;
        await _attachXrefs(x, {...seen, src.toLowerCase()}, depth + 1);
      } catch (_) {
        if (!missing.contains(name)) missing.add(name);
      }
    }
  }

  /// (원본 경로, 기기 파일 경로)
  Future<(String, String)?> _find(String hostPath, String xrefPath) async {
    final n = nas;
    for (final c in xrefCandidates(hostPath, xrefPath)) {
      if (n != null) {
        final real = await _nasExisting(n, c);
        if (real == null) continue;
        try {
          return (real, await n.download(real));
        } catch (_) {
          continue;
        }
      } else {
        final f = File(c);
        if (await f.exists()) return (c, c);
        // 대소문자 다른 이름
        final dir = Directory(p.dirname(c));
        if (await dir.exists()) {
          await for (final e in dir.list()) {
            if (e is File && p.basename(e.path).toLowerCase() == p.basename(c).toLowerCase()) return (e.path, e.path);
          }
        }
      }
    }
    return null;
  }

  Future<String?> _nasExisting(NasService n, String path) async {
    final dir = p.posix.dirname(path);
    var names = _dirCache[dir];
    if (names == null) {
      try {
        final list = await n.list(dir);
        names = {for (final e in list.where((e) => !e.isDir)) e.name.toLowerCase(): e.path};
      } catch (_) {
        names = {};
      }
      _dirCache[dir] = names;
    }
    return names[p.posix.basename(path).toLowerCase()];
  }
}
