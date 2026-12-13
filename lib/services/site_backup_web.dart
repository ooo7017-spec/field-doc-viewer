import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'site_backup_stub.dart' show SiteBackupResult;
export 'site_backup_stub.dart' show SiteBackupResult;

@JS('fdvMove.pack')
external JSPromise<JSUint8Array> _pack(JSBoolean withSecrets);
@JS('fdvMove.unpack')
external JSPromise<JSString> _unpack(JSUint8Array bytes);
@JS('fdvMove.reload')
external void _reload();

/// 브라우저 저장소는 주소(도메인)마다 따로라서, 주소를 옮길 때 이 백업 파일로 옮긴다.
class SiteBackup {
  static const bool supported = true;

  static Future<Uint8List> pack({bool withPassword = false}) async =>
      (await _pack(withPassword.toJS).toDart).toDart;

  static Future<SiteBackupResult> unpack(Uint8List bytes) async {
    final r = jsonDecode((await _unpack(bytes.toJS).toDart).toDart) as Map<String, dynamic>;
    return SiteBackupResult(r['files'] as int? ?? 0, r['from'] as String? ?? '', r['secrets'] == true);
  }

  static void reload() => _reload();
}
