import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../models/manual.dart';
import 'local_fs.dart';

/// 한 판의 내용 (불러온 뒤 검색용 글을 미리 만들어 둠).
class LoadedManual {
  LoadedManual(this.info, this.dir, this.sections, this.figures)
      : _norm = [for (final s in sections) ManualLibrary.normalize(s.plainText)],
        _normHead = [for (final s in sections) ManualLibrary.normalize('${s.heading} ${s.path.join(' ')}')],
        figById = {for (final f in figures) f.id: f};

  final ManualInfo info;
  final String dir;
  final List<ManualSection> sections;
  final List<ManualFigure> figures;
  final Map<String, ManualFigure> figById;
  final List<String> _norm;
  final List<String> _normHead;

  String figPath(ManualFigure f) => p.join(dir, f.file);
  String get pdfPath => p.join(dir, 'source.pdf');

  String sourceOf(ManualSection s) =>
      '${info.label}${s.heading.isEmpty ? '' : ' ${s.heading}'} · ${s.page}쪽';

  ManualRef refOf(ManualSection s, {int? page, int? pdfPage}) => ManualRef(
        id: info.id,
        edition: info.edition,
        name: info.name,
        section: s.index,
        heading: s.heading,
        page: page ?? s.page,
        pdfPage: pdfPage ?? s.pdfPage,
      );
}

/// 기기에 넣어 둔 해설서들. 해설서마다 여러 판을 둘 수 있고, 그중 하나를 "쓰는 판"으로 고른다.
///
/// 저장 위치: `<앱 폴더>/manuals/<id>/<판>/` (manifest.json, sections.json, figures.json, img/, source.pdf)
/// 목록: `<앱 폴더>/manuals/index.json`
class ManualLibrary {
  ManualLibrary._();
  static final instance = ManualLibrary._();

  final List<ManualInfo> _installed = [];
  final Map<String, String> _active = {}; // id → edition
  final Map<String, LoadedManual> _cache = {}; // key → 불러온 판
  bool _ready = false;

  Future<String> _root() async => p.join(await LocalFs.appDir(), 'manuals');

  static String _safe(String s) => s.replaceAll(RegExp(r'[^\w가-힣.\-]'), '_');

  Future<String> _dirOf(ManualInfo m) async => p.join(await _root(), _safe(m.id), _safe(m.edition));

  Future<void> _load() async {
    if (_ready) return;
    _ready = true;
    try {
      final f = p.join(await _root(), 'index.json');
      if (!await LocalFs.exists(f)) return;
      final j = jsonDecode(utf8.decode(await LocalFs.readBytes(f))) as Map<String, dynamic>;
      _installed
        ..clear()
        ..addAll([for (final m in (j['installed'] as List? ?? const [])) ManualInfo.fromJson(m as Map<String, dynamic>)]);
      _active
        ..clear()
        ..addAll({for (final e in (j['active'] as Map? ?? const {}).entries) '${e.key}': '${e.value}'});
    } catch (_) {}
  }

  Future<void> _saveIndex() async {
    final f = p.join(await _root(), 'index.json');
    await LocalFs.writeBytes(
      f,
      utf8.encode(jsonEncode({
        'installed': [for (final m in _installed) _infoJson(m)],
        'active': _active,
      })),
    );
  }

  static Map<String, dynamic> _infoJson(ManualInfo m) => {
        'id': m.id,
        'name': m.name,
        'edition': m.edition,
        'publisher': m.publisher,
        'note': m.note,
        'source': m.source,
        'pages': m.pages,
        'pageOffset': m.pageOffset,
        'hasPdf': m.hasPdf,
        'sections': m.sections,
        'figures': m.figures,
        'createdAt': m.createdAt,
      };

  /// 넣어 둔 모든 판 (해설서 이름, 판 순)
  Future<List<ManualInfo>> installed() async {
    await _load();
    final l = [..._installed]..sort((a, b) {
        final c = a.name.compareTo(b.name);
        return c != 0 ? c : b.edition.compareTo(a.edition);
      });
    return l;
  }

  /// 해설서마다 지금 쓰는 판
  Future<List<ManualInfo>> activeManuals() async {
    final all = await installed();
    final ids = <String>{for (final m in all) m.id};
    return [
      for (final id in ids)
        all.firstWhere((m) => m.id == id && m.edition == _active[id], orElse: () => all.firstWhere((m) => m.id == id)),
    ];
  }

  bool isActive(ManualInfo m) {
    final a = _active[m.id];
    if (a != null) return a == m.edition;
    // 고른 적이 없으면 가장 최근 판
    final eds = _installed.where((x) => x.id == m.id).map((x) => x.edition).toList()..sort();
    return eds.isNotEmpty && eds.last == m.edition;
  }

  /// 출처가 가리키는 판 (없으면 같은 해설서의 보는 판, 그것도 없으면 null)
  Future<ManualInfo?> findForRef(ManualRef r) async {
    final all = await installed();
    for (final m in all) {
      if (m.id == r.id && m.edition == r.edition) return m;
    }
    for (final m in await activeManuals()) {
      if (m.id == r.id) return m;
    }
    return null;
  }

  Future<void> setActive(ManualInfo m) async {
    await _load();
    _active[m.id] = m.edition;
    await _saveIndex();
  }

  /// .fdvman(zip) 파일을 기기에 넣는다. 같은 해설서·같은 판이 있으면 바꿔 넣음.
  Future<ManualInfo> importPack(Uint8List bytes) async {
    await _load();
    final Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('해설서 묶음(.fdvman) 파일이 아니에요.');
    }
    final mf = zip.findFile('manifest.json');
    if (mf == null || zip.findFile('sections.json') == null) {
      throw const FormatException('해설서 묶음 안에 manifest.json·sections.json 이 없어요.');
    }
    final info = ManualInfo.fromJson(jsonDecode(utf8.decode(mf.content as List<int>)) as Map<String, dynamic>);
    if (info.id.isEmpty || info.edition.isEmpty) throw const FormatException('해설서 이름·판 정보가 비어 있어요.');
    final old = _installed.where((m) => m.key == info.key).toList();
    for (final m in old) {
      await _deleteFiles(m);
    }
    final dir = await _dirOf(info);
    for (final f in zip.files) {
      if (!f.isFile) continue;
      final name = p.normalize(f.name);
      if (name.startsWith('..') || p.isAbsolute(name)) continue;
      await LocalFs.writeBytes(p.join(dir, name), f.content as List<int>);
    }
    _installed
      ..removeWhere((m) => m.key == info.key)
      ..add(info);
    _active.putIfAbsent(info.id, () => info.edition);
    _cache.remove(info.key);
    await _saveIndex();
    return info;
  }

  Future<void> remove(ManualInfo m) async {
    await _load();
    await _deleteFiles(m);
    _installed.removeWhere((x) => x.key == m.key);
    _cache.remove(m.key);
    if (_active[m.id] == m.edition) {
      final rest = _installed.where((x) => x.id == m.id).toList();
      if (rest.isEmpty) {
        _active.remove(m.id);
      } else {
        _active[m.id] = rest.map((x) => x.edition).reduce((a, b) => a.compareTo(b) > 0 ? a : b);
      }
    }
    await _saveIndex();
  }

  Future<void> _deleteFiles(ManualInfo m) async {
    final dir = await _dirOf(m);
    try {
      final figs = await _readJson(p.join(dir, 'figures.json'));
      for (final f in (figs as List? ?? const [])) {
        await LocalFs.delete(p.join(dir, (f as Map)['file'] as String));
      }
    } catch (_) {}
    for (final n in ['manifest.json', 'sections.json', 'figures.json', 'report.md', 'source.pdf']) {
      await LocalFs.delete(p.join(dir, n));
    }
  }

  static Future<dynamic> _readJson(String path) async {
    if (!await LocalFs.exists(path)) return null;
    return jsonDecode(utf8.decode(await LocalFs.readBytes(path)));
  }

  Future<LoadedManual> open(ManualInfo m) async {
    final hit = _cache[m.key];
    if (hit != null) return hit;
    final dir = await _dirOf(m);
    final secs = await _readJson(p.join(dir, 'sections.json')) as List? ?? const [];
    final figs = await _readJson(p.join(dir, 'figures.json')) as List? ?? const [];
    final lm = LoadedManual(
      m,
      dir,
      [for (final s in secs) ManualSection.fromJson(s as Map<String, dynamic>)],
      [for (final f in figs) ManualFigure.fromJson(f as Map<String, dynamic>)],
    );
    return _cache[m.key] = lm;
  }

  // ---------------------------------------------------------------- 검색

  /// 검색용으로 고른 글: 소문자, 띄어쓰기 없앰 (한글은 띄어쓰기가 사람마다 달라서)
  static String normalize(String s) {
    final b = StringBuffer();
    for (final r in s.toLowerCase().runes) {
      if (r == 0x20 || r == 0x0A || r == 0x09 || r == 0x0D || r == 0xA0 || r == 0x3000) continue;
      // 전각 숫자·영문 → 반각
      if (r >= 0xFF01 && r <= 0xFF5E) {
        b.writeCharCode(r - 0xFEE0);
      } else {
        b.writeCharCode(r);
      }
    }
    return b.toString();
  }

  /// [manuals] 안에서 [query] 를 찾는다. 낱말을 띄어 쓰면 모두 들어 있는 절만 (그리고 조건).
  Future<List<ManualHit>> search(String query, List<ManualInfo> manuals, {int limit = 200}) async =>
      searchIn(query, [for (final m in manuals) await open(m)], limit: limit);

  /// 불러 둔 판들 안에서 찾기 (화면·시험 공용)
  static List<ManualHit> searchIn(String query, List<LoadedManual> loaded, {int limit = 200}) {
    final terms = query.trim().split(RegExp(r'\s+')).map(normalize).where((t) => t.isNotEmpty).toList();
    if (terms.isEmpty) return [];
    final whole = normalize(query);
    final hits = <ManualHit>[];
    for (final lm in loaded) {
      final info = lm.info;
      for (var i = 0; i < lm.sections.length; i++) {
        final s = lm.sections[i];
        final body = lm._norm[i], head = lm._normHead[i];
        // 이 절의 그림 설명·그림 안 글자·표 글자
        ManualFigure? figHit;
        String figNorm = '';
        for (final id in s.figs) {
          final f = lm.figById[id];
          if (f == null) continue;
          final n = normalize('${f.caption} ${f.text} ${f.table}');
          figNorm += n;
          if (figHit == null && terms.any(n.contains)) figHit = f;
        }
        var score = 0.0;
        var ok = true;
        for (final t in terms) {
          final inHead = head.contains(t);
          final inBody = body.contains(t);
          final inFig = figNorm.contains(t);
          if (!inHead && !inBody && !inFig) {
            ok = false;
            break;
          }
          if (inHead) score += 10;
          if (inBody) score += 1 + _count(body, t, 5) * 0.6;
          if (inFig) score += 3;
        }
        if (!ok) continue;
        if (terms.length > 1 && (head.contains(whole) || body.contains(whole))) score += 6;
        // 짧은 절일수록 조금 앞으로 (같은 점수라면 딱 그 내용인 절)
        score += 1.5 / (1 + body.length / 2000);
        hits.add(ManualHit(
          manual: info,
          section: s,
          score: score,
          snippet: snippet(s.plainText, terms) ?? (figHit?.label ?? ''),
          figure: body.contains(terms.first) ? null : figHit,
        ));
      }
    }
    hits.sort((a, b) => b.score.compareTo(a.score));
    return hits.length > limit ? hits.sublist(0, limit) : hits;
  }

  static int _count(String s, String t, int max) {
    var n = 0, i = 0;
    while (n < max && (i = s.indexOf(t, i)) >= 0) {
      n++;
      i += t.length;
    }
    return n;
  }

  /// 원문에서 [term] 을 띄어쓰기와 상관없이 찾는 정규식
  static RegExp termRegExp(String term) =>
      RegExp(term.split('').map(RegExp.escape).join(r'\s*'), caseSensitive: false);

  /// 찾은 낱말 둘레 글 (앞뒤 40자 남짓)
  static String? snippet(String text, List<String> terms) {
    for (final t in terms) {
      final m = termRegExp(t).firstMatch(text);
      if (m == null) continue;
      final a = (m.start - 40).clamp(0, text.length), b = (m.end + 70).clamp(0, text.length);
      final s = text.substring(a, b).replaceAll(RegExp(r'\s+'), ' ').trim();
      return '${a > 0 ? '…' : ''}$s${b < text.length ? '…' : ''}';
    }
    return null;
  }
}
