import 'dart:typed_data';

class WebShare {
  static bool get canShareFiles => false;
  static void download(Uint8List bytes, String name, String mime) {}
  static Future<String> share(Uint8List bytes, String name, String mime) async => 'error:unsupported';
}
