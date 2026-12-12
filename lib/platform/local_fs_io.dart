import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class LocalFs {
  /// 앱 보관 폴더 (경로 계산용)
  static Future<String> appDir() async => (await getApplicationSupportDirectory()).path;

  static String get separator => Platform.pathSeparator;

  static Future<Uint8List> readBytes(String path) => File(path).readAsBytes();

  static Future<void> writeBytes(String path, List<int> bytes) async {
    await Directory(p.dirname(path)).create(recursive: true);
    await File(path).writeAsBytes(bytes);
  }

  static Future<bool> exists(String path) => File(path).exists();

  static Future<int> length(String path) async {
    final f = File(path);
    return await f.exists() ? f.length() : 0;
  }

  static Future<void> delete(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete();
  }

  static Future<void> rename(String from, String to) async {
    await File(from).rename(to);
  }

  /// 폴더 안 파일 경로들 (하위 폴더 제외). 폴더가 없으면 빈 목록.
  static Future<List<String>> list(String dir) async {
    final d = Directory(dir);
    if (!await d.exists()) return const [];
    return [await for (final e in d.list()) if (e is File) e.path];
  }

  /// 최근 파일에서 빠진 보관 파일 정리 (안드로이드는 따로 정리하지 않음)
  static Future<void> prune(Set<String> keep) async {}
}
