import 'dart:typed_data';

import 'package:image/image.dart' as im;
import 'package:path/path.dart' as p;

/// 사진 파일을 화면에 그릴 수 있는 바이트로.
/// JPG·PNG·WEBP·GIF·BMP는 그대로, TIF는 앱 안에서 PNG로 바꾼다.
/// HEIC는 기기(안드로이드 9 이상, 아이폰)가 직접 읽는다.
class ImageDecode {
  static const tiffExt = {'.tif', '.tiff'};

  static Future<Uint8List> displayable(String name, Uint8List bytes) async {
    final ext = p.extension(name).toLowerCase();
    if (tiffExt.contains(ext)) {
      final img = im.decodeTiff(bytes);
      if (img == null) throw const FormatException('TIF 사진을 읽지 못했어요.');
      return im.encodePng(img);
    }
    return bytes;
  }

  /// 기기가 못 읽었을 때 보여 줄 설명
  static String explain(String name) {
    final ext = p.extension(name).toLowerCase();
    if (ext == '.heic' || ext == '.heif') {
      return 'HEIC 사진을 이 기기에서 읽지 못했어요. 안드로이드 9 이상이나 아이폰에서 열 수 있어요.';
    }
    return '사진을 읽지 못했어요.';
  }
}
