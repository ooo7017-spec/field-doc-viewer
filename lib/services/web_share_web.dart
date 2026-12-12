import 'dart:js_interop';
import 'dart:typed_data';

@JS('fdvShare.canShareFiles')
external bool _canShare();
@JS('fdvShare.download')
external void _download(JSUint8Array bytes, JSString name, JSString mime);
@JS('fdvShare.share')
external JSPromise<JSString> _share(JSUint8Array bytes, JSString name, JSString mime);

/// 아이폰·아이패드 공유 시트 ("파일에 저장", 카톡, 메일 …). 버튼 누른 직후에 불러야 한다.
class WebShare {
  static bool get canShareFiles {
    try {
      return _canShare();
    } catch (_) {
      return false;
    }
  }

  /// 공유 시트가 없는 브라우저: 파일 이름을 지켜서 내려받기
  static void download(Uint8List bytes, String name, String mime) => _download(bytes.toJS, name.toJS, mime.toJS);

  /// 'ok', 'cancel', 'error:…'
  static Future<String> share(Uint8List bytes, String name, String mime) async =>
      (await _share(bytes.toJS, name.toJS, mime.toJS).toDart).toDart;
}
