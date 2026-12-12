import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// 아이폰·아이패드: 공유 시트를 띄워 "파일에 저장"(NAS 앱·iCloud 등)으로 고르게 한다.
/// 공유가 안 되는 브라우저는 내려받기로. 저장(또는 공유)했으면 true, 취소하면 false.
Future<bool> saveFileToDevice(Uint8List bytes, String fileName, String mimeType) async {
  final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: mimeType));
  final file = web.File([bytes.toJS].toJS, fileName, web.FilePropertyBag(type: mimeType));
  final nav = web.window.navigator;
  final data = web.ShareData(files: [file].toJS);
  var canShare = false;
  try {
    canShare = nav.canShare(data);
  } catch (_) {}
  if (canShare) {
    try {
      await nav.share(data).toDart;
      return true;
    } catch (e) {
      // 사용자가 공유 시트를 닫음
      if ('$e'.contains('AbortError')) return false;
      // 그 밖의 실패는 내려받기로
    }
  }
  final url = web.URL.createObjectURL(blob);
  final a = web.HTMLAnchorElement()
    ..href = url
    ..download = fileName;
  web.document.body?.append(a);
  a.click();
  a.remove();
  Future<void>.delayed(const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
  return true;
}

const saveToDeviceHint = '공유 → "파일에 저장"으로 위치 고르기';
