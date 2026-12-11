import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models/file_item.dart';
import 'nas_service.dart';

/// 변환 결과.
class ConvertResult {
  ConvertResult({required this.ok, this.pdfs = const [], this.message});
  final bool ok;

  /// 만들어진 PDF들의 NAS 경로 (레이아웃이 여러 개면 여러 개)
  final List<String> pdfs;
  final String? message;

  static ConvertResult? parse(String? text) {
    if (text == null || text.trim().isEmpty) return null;
    try {
      final j = jsonDecode(text.replaceFirst('﻿', '')) as Map<String, dynamic>;
      return ConvertResult(
        ok: j['status'] == 'ok',
        pdfs: (j['pdfs'] as List? ?? const []).map((e) => '$e').toList(),
        message: j['message'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

/// DWG를 사무실 PC의 ZWCAD로 PDF 변환하는 요청.
///
/// 앱은 NAS 공유 폴더 안의 [queueName] 폴더에 요청 파일을 남기고,
/// 사무실 PC의 변환기가 이를 보고 PDF를 DWG 옆에 만든 뒤 결과 파일을 남긴다.
class DwgConverter {
  DwgConverter(this.nas);
  final NasService nas;

  static const queueName = '.현장문서_PDF요청';

  /// 요청 폴더. 설정한 폴더가 있으면 그 안, 없으면 도면이 있는 공유 폴더 맨 위.
  /// '/공유폴더/…/도면.dwg' → '/공유폴더/.현장문서_PDF요청'  또는  '/서버1/자료/.현장문서_PDF요청'
  static String queueDirFor(String dwgPath, {String folder = ''}) {
    final f = folder.trim();
    if (f.isNotEmpty) {
      final segs = f.split('/').where((s) => s.isNotEmpty);
      return '/${segs.join('/')}/$queueName';
    }
    final segs = dwgPath.split('/').where((s) => s.isNotEmpty).toList();
    return '/${segs.first}/$queueName';
  }

  String queueDir(String dwgPath) => queueDirFor(dwgPath, folder: nas.settings.convertFolder);

  static String requestId(String dwgPath) => sha1.convert(utf8.encode(dwgPath)).toString().substring(0, 16);

  String requestPath(String dwgPath) => '${queueDir(dwgPath)}/${requestId(dwgPath)}.request.json';
  String resultPath(String dwgPath) => '${queueDir(dwgPath)}/${requestId(dwgPath)}.result.json';

  /// 변환기가 마지막으로 살아 있다고 알린 시각 (한 번도 안 왔으면 null)
  Future<DateTime?> lastHeartbeat(String dwgPath) async {
    try {
      final t = await nas.readText('${queueDir(dwgPath)}/_heartbeat.json');
      if (t == null) return null;
      final j = jsonDecode(t.replaceFirst('﻿', '')) as Map<String, dynamic>;
      return DateTime.tryParse(j['time'] as String? ?? '');
    } catch (_) {
      return null;
    }
  }

  /// 변환 요청 남기기. [force]면 PDF가 있어도 다시 만든다.
  Future<void> request(String dwgPath, {bool force = false}) async {
    await nas.delete(resultPath(dwgPath));
    await nas.writeText(
      requestPath(dwgPath),
      jsonEncode({
        'path': dwgPath,
        'force': force,
        'requested': DateTime.now().toIso8601String(),
      }),
    );
  }

  Future<ConvertResult?> checkResult(String dwgPath) async => ConvertResult.parse(await nas.readText(resultPath(dwgPath)));

  Future<void> cancel(String dwgPath) async {
    try {
      await nas.delete(requestPath(dwgPath));
    } catch (_) {}
  }

  Future<void> clearResult(String dwgPath) async {
    try {
      await nas.delete(resultPath(dwgPath));
    } catch (_) {}
  }
}

/// DWG 옆에 있는 PDF 출력본들: '도면.pdf' 또는 레이아웃별 '도면 - 배치1.pdf'
List<RemoteEntry> pdfsFor(RemoteEntry source, List<RemoteEntry> siblings) {
  final base = p.basenameWithoutExtension(source.name).toLowerCase();
  return siblings.where((e) {
    if (e.isDir || e.kind != DocKind.pdf) return false;
    final b = p.basenameWithoutExtension(e.name).toLowerCase();
    return b == base || b.startsWith('$base - ');
  }).toList()
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
}
