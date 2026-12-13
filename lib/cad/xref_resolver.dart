import 'package:path/path.dart' as p;

/// 외부참조 경로를 실제로 찾아볼 후보 경로들로 바꾼다.
///
/// 도면 안의 경로는 윈도우 형식이다: "..\XREF\XR_PLAN.dwg", ".\현황base.dwg",
/// "C:\작업\XR.dwg", 또는 이름만. 앱에서는 NAS·기기 경로(슬래시)이므로
/// 상대 경로는 도면 폴더 기준으로, 절대 경로는 파일 이름만 떼서 도면 폴더 주변에서 찾는다.
List<String> xrefCandidates(String hostPath, String xrefPath) {
  final raw = xrefPath.trim().replaceAll('\\', '/');
  if (raw.isEmpty) return const [];
  final ctx = p.posix;
  final dir = ctx.dirname(hostPath);
  var name = ctx.basename(raw);
  if (ctx.extension(name).isEmpty) name = '$name.dwg';
  final out = <String>[];
  void add(String s) {
    final n = ctx.normalize(s);
    if (!out.contains(n)) out.add(n);
  }

  final isAbsolute = RegExp(r'^[A-Za-z]:/').hasMatch(raw) || raw.startsWith('//') || raw.startsWith('/');
  if (!isAbsolute) {
    final rel = ctx.extension(raw).isEmpty ? '$raw.dwg' : raw;
    add(ctx.join(dir, rel));
  }
  add(ctx.join(dir, name));
  for (final sub in const ['XREF', '0. XREF', 'xref', 'Xref']) {
    add(ctx.join(dir, sub, name));
    add(ctx.join(ctx.dirname(dir), sub, name));
  }
  add(ctx.join(ctx.dirname(dir), name));
  return out;
}
