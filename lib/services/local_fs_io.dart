import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 안드로이드·PC: 실제 파일.
class LocalFs {
  static const bool isWeb = false;

  static Future<void> init() async {}

  static Future<String> appDir() async => (await getApplicationSupportDirectory()).path;

  static Future<Uint8List> readBytes(String path) => File(path).readAsBytes();

  static Future<void> writeBytes(String path, List<int> bytes) async {
    await Directory(p.dirname(path)).create(recursive: true);
    final tmp = File('$path.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(path);
  }

  static Future<bool> exists(String path) => File(path).exists();

  static Future<int> length(String path) async {
    final f = File(path);
    return await f.exists() ? f.length() : 0;
  }

  static Future<void> rename(String from, String to) async {
    await File(from).rename(to);
  }

  static String get separator => Platform.pathSeparator;

  static Future<void> delete(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete();
  }

  /// [path]가 있으면 그대로, 대소문자만 다른 파일이 있으면 그 경로, 없으면 null.
  static Future<String?> findIgnoreCase(String path) async {
    if (await File(path).exists()) return path;
    final dir = Directory(p.dirname(path));
    if (!await dir.exists()) return null;
    final want = p.basename(path).toLowerCase();
    await for (final e in dir.list()) {
      if (e is File && p.basename(e.path).toLowerCase() == want) return e.path;
    }
    return null;
  }
}
