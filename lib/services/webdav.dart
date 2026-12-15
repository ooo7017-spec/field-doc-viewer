import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http_parser/http_parser.dart' show parseHttpDate;
import 'package:xml/xml.dart';

import 'local_fs.dart';

/// WebDAV 항목 하나.
class DavEntry {
  DavEntry({required this.path, required this.name, required this.isDir, this.size, this.modified});

  /// NAS 안의 경로 (디코딩된 사람이 읽는 형태, 폴더는 '/'로 끝남)
  final String path;
  final String name;
  final bool isDir;
  final int? size;
  final DateTime? modified;
}

/// 시놀로지 WebDAV 전용 작은 클라이언트.
///
/// 폴더·파일 이름에 한글, 공백, #, %, +, & 같은 글자가 있어도
/// 경로를 조각마다 정확히 인코딩해서 보낸다.
class WebDavClient {
  /// [relay]: 웹 버전에서 같은 사이트의 NAS 중계(/dav/)를 거쳐 보낸다 (브라우저 CORS 제한 때문).
  WebDavClient({required String baseUrl, required String user, required String password, this.relay = false})
      : _base = Uri.parse(baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl),
        _dio = Dio(BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          sendTimeout: const Duration(minutes: 5),
          receiveTimeout: const Duration(minutes: 2),
          headers: {
            'Authorization': 'Basic ${base64Encode(utf8.encode('$user:$password'))}',
            if (relay) 'X-Fdv-Target': baseUrl,
          },
          // 상태코드는 직접 확인
          validateStatus: (_) => true,
        ));

  final Uri _base;
  final Dio _dio;
  final bool relay;

  /// 사람이 읽는 경로('/프로젝트/A동 #1/도면.pdf')를 요청 주소로 바꾼다.
  Uri uriFor(String path) {
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    final encoded = segments.map(Uri.encodeComponent).join('/');
    final trailing = path.endsWith('/') && segments.isNotEmpty ? '/' : '';
    if (relay) return Uri.parse('${Uri.base.origin}/dav/$encoded$trailing');
    final basePath = _base.path;
    return Uri.parse('${_base.scheme}://${_base.authority}$basePath/$encoded$trailing');
  }

  /// 서버가 돌려준 href를 사람이 읽는 경로로 바꾼다.
  String _hrefToPath(String href) {
    var p = href;
    // 절대 주소로 올 수도 있음
    if (p.startsWith('http://') || p.startsWith('https://')) p = Uri.parse(p).path;
    final basePath = _base.path;
    if (basePath.isNotEmpty && p.startsWith(basePath)) p = p.substring(basePath.length);
    final segs = p.split('/').where((s) => s.isNotEmpty).map((s) {
      try {
        return Uri.decodeComponent(s);
      } catch (_) {
        return s;
      }
    }).toList();
    return '/${segs.join('/')}${p.endsWith('/') && segs.isNotEmpty ? '/' : ''}';
  }

  static String _norm(String path) {
    final segs = path.split('/').where((s) => s.isNotEmpty);
    return '/${segs.join('/')}';
  }

  void _check(Response r, String what) {
    final code = r.statusCode ?? 0;
    if (code >= 200 && code < 300) return;
    // 중계가 직접 거절한 경우(주소 오류 등) 그 이유를 보여준다
    final body = r.data;
    final detail = relay && (code == 400 || code == 502) && body is String && body.length < 300 ? body : null;
    throw DavHttpException(code, what, detail);
  }

  /// 폴더 내용 (자기 자신은 빼고).
  Future<List<DavEntry>> list(String dir) async {
    final r = await _dio.requestUri<String>(
      uriFor(dir.endsWith('/') ? dir : '$dir/'),
      data: '<?xml version="1.0" encoding="utf-8"?>'
          '<d:propfind xmlns:d="DAV:"><d:prop>'
          '<d:resourcetype/><d:getcontentlength/><d:getlastmodified/>'
          '</d:prop></d:propfind>',
      options: Options(
        method: 'PROPFIND',
        headers: {'Depth': '1', 'Content-Type': 'application/xml; charset=utf-8'},
        responseType: ResponseType.plain,
      ),
    );
    _check(r, dir);
    return parseListing(r.data ?? '', dir);
  }

  /// PROPFIND 응답을 목록으로 바꾼다.
  List<DavEntry> parseListing(String xml, String dir) {
    final doc = XmlDocument.parse(xml);
    final self = _norm(dir);
    final out = <DavEntry>[];
    for (final resp in doc.findAllElements('response', namespaceUri: '*')) {
      final href = resp.findElements('href', namespaceUri: '*').firstOrNull?.innerText ?? '';
      final path = _hrefToPath(href);
      if (_norm(path) == self) continue; // 자기 자신
      XmlElement? prop;
      for (final ps in resp.findElements('propstat', namespaceUri: '*')) {
        final status = ps.findElements('status', namespaceUri: '*').firstOrNull?.innerText ?? '';
        if (status.contains(' 200')) prop = ps.findElements('prop', namespaceUri: '*').firstOrNull;
      }
      final isDir = prop?.findAllElements('collection', namespaceUri: '*').isNotEmpty ?? path.endsWith('/');
      final sizeText = prop?.findElements('getcontentlength', namespaceUri: '*').firstOrNull?.innerText;
      final modText = prop?.findElements('getlastmodified', namespaceUri: '*').firstOrNull?.innerText;
      DateTime? modified;
      if (modText != null && modText.isNotEmpty) {
        try {
          modified = parseHttpDate(modText);
        } catch (_) {}
      }
      final segs = path.split('/').where((s) => s.isNotEmpty).toList();
      if (segs.isEmpty) continue;
      out.add(DavEntry(
        path: isDir ? '${_norm(path)}/' : _norm(path),
        name: segs.last,
        isDir: isDir,
        size: int.tryParse(sizeText ?? ''),
        modified: modified,
      ));
    }
    return out;
  }

  /// 파일을 내려받아 [savePath]에 저장. 끝까지 받은 경우에만 파일을 바꾼다.
  Future<void> download(String path, String savePath, {void Function(int, int)? onProgress}) async {
    if (kIsWeb) return _downloadWeb(path, savePath, onProgress);
    final part = '$savePath.part';
    final r = await _dio.downloadUri(
      uriFor(path),
      part,
      onReceiveProgress: onProgress,
      deleteOnError: true,
    );
    if ((r.statusCode ?? 0) >= 300) {
      try {
        await LocalFs.delete(part);
      } catch (_) {}
      throw DavHttpException(r.statusCode ?? 0, path);
    }
    final expected = int.tryParse(r.headers.value('content-length') ?? '');
    final got = await LocalFs.length(part);
    if (expected != null && expected != got) {
      await LocalFs.delete(part);
      throw DavIncompleteException();
    }
    await LocalFs.rename(part, savePath);
  }

  /// 웹에서 받는 중 이만큼 아무 진전이 없으면 멈춘 것으로 보고 끊는다.
  static const stallLimit = Duration(seconds: 30);

  /// 웹: 파일 경로로 바로 받을 수 없어 메모리로 받은 뒤 브라우저 저장소에 넣는다.
  ///
  /// 브라우저 쪽 dio는 "연결 + 받기" 전체에 시간 제한을 걸어서(약 2분) 큰 PDF를 느린 망에서
  /// 받으면 중간에 끊긴다. 그래서 전체 제한은 넉넉히 두고, 대신 [stallLimit] 동안 새 데이터가
  /// 안 오면(다 받은 듯 보이는데 끝나지 않는 경우 포함) 직접 끊는다.
  Future<void> _downloadWeb(String path, String savePath, void Function(int, int)? onProgress) async {
    final cancel = CancelToken();
    var stalled = false;
    Timer? watchdog;
    void arm() {
      watchdog?.cancel();
      watchdog = Timer(stallLimit, () {
        stalled = true;
        cancel.cancel('stalled');
      });
    }

    arm();
    Response<List<int>> r;
    try {
      r = await _dio.getUri<List<int>>(
        uriFor(path),
        cancelToken: cancel,
        options: Options(responseType: ResponseType.bytes, receiveTimeout: const Duration(minutes: 30)),
        onReceiveProgress: (count, total) {
          arm();
          onProgress?.call(count, total);
        },
      );
    } on DioException catch (e) {
      if (stalled || CancelToken.isCancel(e)) throw DavStalledException();
      rethrow;
    } finally {
      watchdog?.cancel();
    }
    if ((r.statusCode ?? 0) >= 300) throw DavHttpException(r.statusCode ?? 0, path);
    final data = r.data ?? const <int>[];
    // 브라우저가 압축을 풀면 길이가 달라질 수 있어 "모자란" 경우만 실패로 본다
    final expected = int.tryParse(r.headers.value('content-length') ?? '');
    if (expected != null && data.length < expected) throw DavIncompleteException();
    await LocalFs.writeBytes(savePath, data);
  }

  Future<void> put(String path, Uint8List bytes) async {
    final r = await _dio.putUri(
      uriFor(path),
      data: Stream.fromIterable([bytes]),
      options: Options(headers: {
        Headers.contentLengthHeader: bytes.length,
        Headers.contentTypeHeader: 'application/octet-stream',
      }),
    );
    _check(r, path);
  }

  /// 작은 글자 파일 읽기. 없으면 null.
  Future<String?> getText(String path) async {
    final r = await _dio.getUri<List<int>>(uriFor(path), options: Options(responseType: ResponseType.bytes));
    if (r.statusCode == 404) return null;
    _check(r, path);
    var text = utf8.decode(r.data ?? const [], allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return text;
  }

  /// 파일 지우기. 없으면 그냥 넘어간다.
  Future<void> delete(String path) async {
    final r = await _dio.deleteUri(uriFor(path));
    if (r.statusCode == 404) return;
    _check(r, path);
  }

  /// 폴더를 (없으면) 만든다. 중간 폴더도 차례로 만든다.
  Future<void> mkdirs(String dir) async {
    final segs = dir.split('/').where((s) => s.isNotEmpty).toList();
    var acc = '';
    for (final s in segs) {
      acc = '$acc/$s';
      final r = await _dio.requestUri(uriFor('$acc/'), options: Options(method: 'MKCOL'));
      final code = r.statusCode ?? 0;
      // 201 생성됨, 405 이미 있음
      if (code != 201 && code != 405 && (code < 200 || code >= 300)) {
        throw DavHttpException(code, acc);
      }
    }
  }
}

class DavHttpException implements Exception {
  DavHttpException(this.status, this.path, [this.detail]);
  final int status;
  final String path;

  /// 웹 중계가 보낸 이유 (있으면)
  final String? detail;
  @override
  String toString() => 'HTTP $status ($path)';
}

class DavIncompleteException implements Exception {
  @override
  String toString() => 'download incomplete';
}

/// 받는 도중 NAS(또는 중계) 응답이 한동안 멈춤
class DavStalledException implements Exception {
  @override
  String toString() => 'download stalled';
}
