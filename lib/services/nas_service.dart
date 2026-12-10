import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;

import '../models/file_item.dart';
import 'app_store.dart';

/// 시놀로지 NAS에 WebDAV로 접속해 파일을 보고, 내려받고, 올린다.
class NasService {
  NasService(this.settings)
      : _client = webdav.newClient(
          settings.url,
          user: settings.user,
          password: settings.password,
        ) {
    _client.setConnectTimeout(15000);
    _client.setSendTimeout(60000);
    _client.setReceiveTimeout(60000);
  }

  final NasSettings settings;
  final webdav.Client _client;

  /// 접속이 되는지 확인. 실패하면 사람이 읽을 수 있는 이유를 담은 예외를 던진다.
  Future<void> testConnection() async {
    try {
      await _client.readDir('/');
    } catch (e) {
      throw NasException(describeError(e));
    }
  }

  /// 폴더 내용. 폴더가 먼저, 그다음 이름순.
  Future<List<RemoteEntry>> list(String dir) async {
    try {
      final files = await _client.readDir(dir);
      final entries = files
          .where((f) => (f.name ?? '').isNotEmpty && !(f.name!.startsWith('.')) && f.name != '#recycle' && f.name != '@eaDir')
          .map((f) => RemoteEntry(
                name: f.name!,
                path: f.path ?? p.posix.join(dir, f.name!),
                isDir: f.isDir ?? false,
                size: f.size,
                modified: f.mTime,
              ))
          .toList();
      entries.sort((a, b) {
        if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      return entries;
    } catch (e) {
      throw NasException(describeError(e));
    }
  }

  /// NAS 파일을 기기 임시 보관함에 내려받고 그 경로를 돌려준다.
  /// 같은 파일을 다시 열면 지하처럼 신호가 없는 곳에서도 보이도록 보관해 둔다.
  Future<String> download(String remotePath,
      {void Function(int, int)? onProgress}) async {
    final cacheRoot = await getApplicationSupportDirectory();
    final safe = remotePath.replaceAll(RegExp(r'^/+'), '');
    final local = p.join(cacheRoot.path, 'nas_cache', safe);
    await Directory(p.dirname(local)).create(recursive: true);
    try {
      await _client.read2File(remotePath, local, onProgress: onProgress);
    } catch (e) {
      if (await File(local).exists()) return local; // 네트워크가 끊겼으면 이전에 받은 것 사용
      throw NasException(describeError(e));
    }
    return local;
  }

  /// 바이트를 NAS에 올린다. 폴더가 없으면 만든다.
  Future<void> upload(String remotePath, Uint8List bytes) async {
    try {
      await _client.mkdirAll(p.posix.dirname(remotePath));
      await _client.write(remotePath, bytes);
    } catch (e) {
      throw NasException(describeError(e));
    }
  }

  /// 같은 폴더에 같은 이름이 있으면 (2), (3)… 을 붙인 이름을 돌려준다.
  Future<String> uniquePath(String remotePath) async {
    final dir = p.posix.dirname(remotePath);
    List<RemoteEntry> existing;
    try {
      existing = await list(dir);
    } catch (_) {
      return remotePath;
    }
    final names = existing.map((e) => e.name).toSet();
    final base = p.posix.basenameWithoutExtension(remotePath);
    final ext = p.posix.extension(remotePath);
    var candidate = p.posix.basename(remotePath);
    var n = 2;
    while (names.contains(candidate)) {
      candidate = '$base ($n)$ext';
      n++;
    }
    return p.posix.join(dir, candidate);
  }

  static String describeError(Object e) {
    final s = e.toString();
    if (s.contains('401')) return '아이디 또는 비밀번호가 맞지 않아요.';
    if (s.contains('403')) return '이 폴더에 접근할 권한이 없어요. NAS 공유 폴더 권한을 확인해 주세요.';
    if (s.contains('404')) return '폴더나 파일을 찾을 수 없어요.';
    if (s.contains('SocketException') || s.contains('connection') || s.contains('timeout') || s.contains('Timeout')) {
      return 'NAS에 연결할 수 없어요. 주소와 인터넷 연결을 확인해 주세요.';
    }
    if (s.contains('HandshakeException') || s.contains('CERTIFICATE')) {
      return 'NAS의 보안 인증서를 확인할 수 없어요. DSM에서 Let\'s Encrypt 인증서를 설정해 주세요.';
    }
    return '오류가 생겼어요: $s';
  }
}

class NasException implements Exception {
  NasException(this.message);
  final String message;
  @override
  String toString() => message;
}
