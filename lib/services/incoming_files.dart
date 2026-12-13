import 'package:flutter/services.dart';

/// 다른 앱(카톡·메일·파일)에서 "다음 앱으로 열기"/"공유"로 받은 파일.
/// 안드로이드 쪽(MainActivity)이 앱 폴더에 복사해 경로를 넘겨 준다.
class IncomingFiles {
  static const _channel = MethodChannel('fielddoc/incoming');

  /// 받은 파일이 생길 때마다 [onFile]을 부른다. 앱이 그 파일로 처음 켜졌으면 바로 한 번.
  static Future<void> listen(void Function(String path) onFile) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'opened' && call.arguments is String) onFile(call.arguments as String);
    });
    try {
      final first = await _channel.invokeMethod<String>('takePending');
      if (first != null) onFile(first);
    } on MissingPluginException {
      // 안드로이드가 아닌 곳 (테스트 등)
    } on PlatformException {
      // 무시
    }
  }
}
