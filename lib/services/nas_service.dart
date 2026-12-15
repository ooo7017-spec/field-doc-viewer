import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;

import '../models/file_item.dart';
import 'app_store.dart';
import 'local_fs.dart';
import 'webdav.dart';

/// 시놀로지 NAS에 WebDAV로 접속해 파일을 보고, 내려받고, 올린다.
class NasService {
  NasService(this.settings)
      : _dav = WebDavClient(
          baseUrl: settings.url,
          user: settings.user,
          password: settings.password,
          // 웹: 브라우저가 NAS에 바로 못 가므로 이 사이트의 중계(/dav/)를 거친다
          relay: kIsWeb && !settings.direct,
        );

  final NasSettings settings;
  final WebDavClient _dav;

  static const _hidden = {'#recycle', '@eaDir', '#snapshot', '@tmp'};

  /// 접속이 되는지 확인. 실패하면 사람이 읽을 수 있는 이유를 담은 예외를 던진다.
  Future<void> testConnection() async {
    try {
      await _dav.list('/');
    } catch (e) {
      throw NasException(describeError(e));
    }
  }

  /// 폴더 내용. 폴더가 먼저, 그다음 이름순.
  Future<List<RemoteEntry>> list(String dir) async {
    try {
      final files = await _dav.list(dir);
      final entries = files
          .where((f) => !f.name.startsWith('.') && !_hidden.contains(f.name))
          .map((f) => RemoteEntry(
                name: f.name,
                path: f.path,
                isDir: f.isDir,
                size: f.size,
                modified: f.modified,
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

  /// NAS 파일을 기기 보관함에 내려받고 그 경로를 돌려준다.
  /// 중간에 끊기면 한 번 더 시도하고, 그래도 안 되면 예전에 받아 둔 파일이 있으면 그걸 쓴다.
  Future<String> download(String remotePath, {void Function(int, int)? onProgress}) async {
    final safe = remotePath.split('/').where((s) => s.isNotEmpty).join(LocalFs.separator);
    final local = p.join(await LocalFs.appDir(), 'nas_cache', safe);
    Object? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await _dav.download(remotePath, local, onProgress: onProgress);
        return local;
      } catch (e) {
        lastError = e;
        if (e is DavHttpException) break; // 권한·없는 파일은 다시 해도 같음
      }
    }
    if (await LocalFs.length(local) > 0) return local;
    throw NasException(describeError(lastError!));
  }

  /// 바이트를 NAS에 올린다. 폴더가 없으면 만든다.
  Future<void> upload(String remotePath, Uint8List bytes) async {
    try {
      await _dav.mkdirs(p.posix.dirname(remotePath));
      await _dav.put(remotePath, bytes);
    } catch (e) {
      throw NasException(describeError(e));
    }
  }

  /// 작은 글자 파일 읽기 (없으면 null)
  Future<String?> readText(String remotePath) async {
    try {
      return await _dav.getText(remotePath);
    } catch (e) {
      throw NasException(describeError(e));
    }
  }

  Future<void> writeText(String remotePath, String text) => upload(remotePath, Uint8List.fromList(utf8.encode(text)));

  Future<void> delete(String remotePath) async {
    try {
      await _dav.delete(remotePath);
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
    if (e is NasException) return e.message;
    if (e is DavHttpException) {
      if (e.detail != null) return e.detail!;
      return switch (e.status) {
        401 => '아이디 또는 비밀번호가 맞지 않아요.',
        403 => '이 폴더에 접근할 권한이 없어요. NAS 공유 폴더 권한을 확인해 주세요.',
        404 => '폴더나 파일을 찾을 수 없어요.',
        _ => 'NAS가 요청을 처리하지 못했어요 (코드 ${e.status}).',
      };
    }
    if (e is DavStalledException) return '파일을 받다가 NAS 응답이 멈췄어요. 잠시 뒤 다시 열어 주세요.';
    if (e is DavIncompleteException) return '파일을 끝까지 받지 못했어요. 신호가 좋은 곳에서 다시 열어 주세요.';
    if (e is DioException) {
      final inner = e.error;
      if ('${inner.runtimeType}'.contains('Handshake') || '$inner'.contains('CERTIFICATE')) {
        return 'NAS의 보안 인증서를 확인할 수 없어요. DSM에서 Let\'s Encrypt 인증서를 설정해 주세요.';
      }
      return switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.receiveTimeout ||
        DioExceptionType.sendTimeout =>
          'NAS 응답이 너무 느려요. 신호가 좋은 곳에서 다시 시도해 주세요.',
        DioExceptionType.connectionError => kIsWeb
            ? 'NAS에 연결할 수 없어요. 주소와 인터넷 연결을 확인해 주세요. ("중계 없이 직접 연결"을 켰다면 NAS에서 이 사이트 접속(CORS)을 허용해야 해요.)'
            : 'NAS에 연결할 수 없어요. 주소와 인터넷 연결을 확인해 주세요.',
        _ => 'NAS 연결 중 문제가 생겼어요: ${e.message ?? e.type.name}',
      };
    }
    return '오류가 생겼어요: $e';
  }
}

class NasException implements Exception {
  NasException(this.message);
  final String message;
  @override
  String toString() => message;
}
