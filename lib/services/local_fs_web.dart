import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

@JS('fdvStore.get')
external JSPromise<JSUint8Array?> _get(JSString key);
@JS('fdvStore.put')
external JSPromise<JSAny?> _put(JSString key, JSUint8Array value);
@JS('fdvStore.del')
external JSPromise<JSAny?> _del(JSString key);
@JS('fdvStore.keys')
external JSPromise<JSArray<JSString>> _keys();

/// 웹(아이폰·아이패드 사파리): 브라우저 저장소(IndexedDB)에 보관하는 가상 파일.
/// 경로는 '/app/...' 형식의 이름일 뿐이다. 최근 연 파일·메모가 다시 열어도 남는다.
class LocalFs {
  static const bool isWeb = true;

  /// 아이폰·아이패드 사파리는 앱을 잠깐 내렸다 오면 브라우저 저장소가 대답 없이 멈출 때가 있다.
  /// 그때 "내려받는 중"에서 영영 멈추지 않도록 일정 시간 넘으면 포기하고 메모리로만 쓴다.
  static const _storeWait = Duration(seconds: 8);

  static final Map<String, Uint8List> _cache = {};
  static final Set<String> _all = {};

  static Future<void> init() async {
    try {
      _all.addAll((await _keys().toDart).toDart.map((k) => k.toDart));
    } catch (_) {
      // 개인정보 보호 모드 등 저장소를 못 쓰면 메모리에만 보관
    }
  }

  static Future<String> appDir() async => '/app';

  static Future<Uint8List> readBytes(String path) async {
    final c = _cache[path];
    if (c != null) return c;
    Uint8List? v;
    try {
      v = (await _get(path.toJS).toDart.timeout(_storeWait))?.toDart;
    } catch (_) {}
    if (v == null) throw Exception('파일이 없어요: ${p.basename(path)}');
    _cache[path] = v;
    return v;
  }

  static Future<void> writeBytes(String path, List<int> bytes) async {
    final b = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    _cache[path] = b;
    _all.add(path);
    try {
      await _put(path.toJS, b.toJS).toDart.timeout(_storeWait);
    } catch (_) {
      // 저장 공간이 모자라도 이번 실행 동안은 메모리로 쓴다
    }
  }

  static Future<bool> exists(String path) async => _cache.containsKey(path) || _all.contains(path);

  static Future<void> delete(String path) async {
    _cache.remove(path);
    _all.remove(path);
    try {
      await _del(path.toJS).toDart;
    } catch (_) {}
  }

  static Future<int> length(String path) async {
    if (!await exists(path)) return 0;
    try {
      return (await readBytes(path)).length;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> rename(String from, String to) async {
    await writeBytes(to, await readBytes(from));
    await delete(from);
  }

  static String get separator => '/';

  static Future<String?> findIgnoreCase(String path) async {
    if (await exists(path)) return path;
    final dir = p.posix.dirname(path).toLowerCase();
    final want = p.posix.basename(path).toLowerCase();
    for (final k in {..._all, ..._cache.keys}) {
      if (p.posix.dirname(k).toLowerCase() == dir && p.posix.basename(k).toLowerCase() == want) return k;
    }
    return null;
  }
}
