import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// 웹: 브라우저 저장소(IndexedDB)에 "경로 → 바이트"로 보관한다.
/// IndexedDB를 못 쓰는 경우(사생활 보호 모드 등)는 메모리에만 둔다 (새로고침하면 사라짐).
class LocalFs {
  static const _dbName = 'fielddoc_files';
  static const _store = 'files';
  static Future<web.IDBDatabase?>? _db;
  static final Map<String, Uint8List> _mem = {};

  static Future<String> appDir() async => '/app';

  static String get separator => '/';

  static Future<web.IDBDatabase?> _open() => _db ??= () async {
        try {
          // 아이폰이 저장 공간이 모자랄 때 지우지 않도록 요청 (홈 화면 앱이면 대개 허락됨)
          unawaited(web.window.navigator.storage.persist().toDart.then((_) {}, onError: (_) {}));
          final req = web.window.indexedDB.open(_dbName, 1);
          req.onupgradeneeded = ((web.Event _) {
            final db = req.result as web.IDBDatabase;
            if (!db.objectStoreNames.contains(_store)) db.createObjectStore(_store);
          }).toJS;
          return (await _wait(req)) as web.IDBDatabase;
        } catch (_) {
          return null;
        }
      }();

  static Future<JSAny?> _wait(web.IDBRequest r) {
    final c = Completer<JSAny?>();
    r.onsuccess = ((web.Event _) => c.complete(r.result)).toJS;
    r.onerror = ((web.Event _) => c.completeError(StateError('저장소 오류: ${r.error?.message ?? ''}'))).toJS;
    return c.future;
  }

  static Future<web.IDBObjectStore?> _os(bool write) async {
    final db = await _open();
    if (db == null) return null;
    return db.transaction(_store.toJS, write ? 'readwrite' : 'readonly').objectStore(_store);
  }

  static Future<Uint8List> readBytes(String path) async {
    final os = await _os(false);
    if (os == null) {
      final m = _mem[path];
      if (m == null) throw StateError('파일이 없어요: $path');
      return m;
    }
    final v = await _wait(os.get(path.toJS));
    if (v == null || v.isUndefinedOrNull) throw StateError('파일이 없어요: $path');
    return (v as JSUint8Array).toDart;
  }

  static Future<void> writeBytes(String path, List<int> bytes) async {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    final os = await _os(true);
    if (os == null) {
      _mem[path] = data;
      return;
    }
    try {
      await _wait(os.put(data.toJS, path.toJS));
    } catch (_) {
      // 저장 공간이 모자라면 메모리에라도 (이번에만 열 수 있게)
      _mem[path] = data;
    }
  }

  static Future<bool> exists(String path) async {
    if (_mem.containsKey(path)) return true;
    final os = await _os(false);
    if (os == null) return false;
    final n = await _wait(os.count(path.toJS));
    return ((n as JSNumber?)?.toDartInt ?? 0) > 0;
  }

  static Future<int> length(String path) async {
    if (!await exists(path)) return 0;
    return (await readBytes(path)).length;
  }

  static Future<void> delete(String path) async {
    _mem.remove(path);
    final os = await _os(true);
    if (os != null) await _wait(os.delete(path.toJS));
  }

  static Future<void> rename(String from, String to) async {
    final b = await readBytes(from);
    await writeBytes(to, b);
    await delete(from);
  }

  static Future<List<String>> _keys() async {
    final os = await _os(false);
    final keys = <String>{..._mem.keys};
    if (os != null) {
      final r = await _wait(os.getAllKeys());
      for (final k in (r as JSArray<JSAny?>).toDart) {
        if (k != null && k.isA<JSString>()) keys.add((k as JSString).toDart);
      }
    }
    return keys.toList();
  }

  /// 폴더 바로 안의 파일 경로들
  static Future<List<String>> list(String dir) async {
    final prefix = dir.endsWith('/') ? dir : '$dir/';
    return [
      for (final k in await _keys())
        if (k.startsWith(prefix) && !k.substring(prefix.length).contains('/')) k,
    ];
  }

  /// 내려받은 파일(NAS·기기)이 쌓이지 않게: [keep]에 없는 것은 지운다. 메모는 남긴다.
  static Future<void> prune(Set<String> keep) async {
    for (final k in await _keys()) {
      final cached = k.startsWith('/app/nas_cache/') || k.startsWith('/app/device_files/');
      if (cached && !keep.contains(k)) await delete(k);
    }
  }
}
