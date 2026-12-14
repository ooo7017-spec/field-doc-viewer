import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'hwp/hwp_doc.dart';

/// 파워포인트(.pptx) 읽기. 슬라이드마다 글상자·그림·표를 위치와 함께 담는다.
/// 자리표시자(제목·본문)는 레이아웃·마스터에서 위치와 글자 크기를 물려받는다.
/// 길이 단위는 pt. 도형 모양(화살표 등)·차트·애니메이션은 뺀다.
class PptxDeck {
  PptxDeck(this.width, this.height, this.slides);
  final double width, height;
  final List<PptxSlide> slides;

  String get plainText => slides
      .expand((s) => s.shapes)
      .expand((sh) => sh.paragraphs)
      .map((p) => p.runs.map((r) => r.text).join())
      .join('\n');
}

class PptxSlide {
  PptxSlide(this.shapes, {this.background = 0xFFFFFFFF});
  final List<PptxShape> shapes;
  final int background;
}

class PptxShape {
  PptxShape({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.paragraphs = const [],
    this.fill,
    this.line,
    this.image,
    this.anchor = 0,
    this.insets = const [7.2, 7.2, 3.6, 3.6],
    this.isImage = false,
  });

  final double x, y, w, h;
  final List<PptxPara> paragraphs;
  final int? fill, line;
  final Uint8List? image;
  final bool isImage;

  /// 0 위, 1 가운데, 2 아래
  final int anchor;

  /// 왼쪽, 오른쪽, 위, 아래
  final List<double> insets;
}

class PptxPara {
  PptxPara(this.runs, {this.align = HwpAlign.left, this.indent = 0, this.spaceBefore = 0, this.lineHeight = 1.1});
  final List<HwpRun> runs;
  final HwpAlign align;
  final double indent;
  final double spaceBefore;
  final double lineHeight;
}

class PptxReader {
  PptxReader._(this._zip);
  final Archive _zip;
  final _theme = <String, int>{
    'dk1': 0xFF000000, 'lt1': 0xFFFFFFFF, 'dk2': 0xFF44546A, 'lt2': 0xFFE7E6E6,
    'accent1': 0xFF4472C4, 'accent2': 0xFFED7D31, 'accent3': 0xFFA5A5A5, 'accent4': 0xFFFFC000,
    'accent5': 0xFF5B9BD5, 'accent6': 0xFF70AD47, 'hlink': 0xFF0563C1, 'folHlink': 0xFF954F72,
  };
  final _xmlCache = <String, XmlElement?>{};

  static const _emu = 12700.0; // 1pt

  static PptxDeck parse(Uint8List bytes) {
    final Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('파워포인트 파일을 열 수 없어요. 옛날 형식(.ppt)이거나 손상된 파일일 수 있어요.');
    }
    final r = PptxReader._(zip);
    final pres = r._xml('ppt/presentation.xml');
    if (pres == null) throw const FormatException('파워포인트 파일이 아니에요.');
    r._loadTheme();
    final sz = _first(pres, 'sldSz');
    final w = (int.tryParse(sz?.getAttribute('cx') ?? '') ?? 9144000) / _emu;
    final h = (int.tryParse(sz?.getAttribute('cy') ?? '') ?? 6858000) / _emu;
    final rels = r._rels('ppt/presentation.xml');
    final slides = <PptxSlide>[];
    for (final id in _all(pres, 'sldId')) {
      final rid = id.getAttribute('r:id');
      final path = rid == null ? null : rels[rid];
      if (path == null) continue;
      if (id.getAttribute('show') == '0') continue;
      try {
        slides.add(r._slide(path));
      } catch (_) {
        slides.add(PptxSlide(const []));
      }
    }
    if (slides.isEmpty) throw const FormatException('보여줄 슬라이드가 없어요.');
    return PptxDeck(w, h, slides);
  }

  // ── 공통 ────────────────────────────────────────────────
  static XmlElement? _first(XmlElement? e, String local) =>
      e?.childElements.where((c) => c.name.local == local).firstOrNull;
  static Iterable<XmlElement> _kids(XmlElement e, String local) => e.childElements.where((c) => c.name.local == local);
  static Iterable<XmlElement> _all(XmlNode e, String local) =>
      e.descendants.whereType<XmlElement>().where((c) => c.name.local == local);

  XmlElement? _xml(String path) => _xmlCache.putIfAbsent(path, () {
        final f = _zip.findFile(path);
        if (f == null) return null;
        return XmlDocument.parse(utf8.decode(f.content, allowMalformed: true)).rootElement;
      });

  Map<String, String> _rels(String part) {
    final relPath = p.posix.join(p.posix.dirname(part), '_rels', '${p.posix.basename(part)}.rels');
    final x = _xml(relPath);
    final out = <String, String>{};
    if (x == null) return out;
    for (final r in _all(x, 'Relationship')) {
      final id = r.getAttribute('Id'), t = r.getAttribute('Target');
      if (id == null || t == null || r.getAttribute('TargetMode') == 'External') continue;
      out[id] = t.startsWith('/') ? t.substring(1) : p.posix.normalize(p.posix.join(p.posix.dirname(part), t));
    }
    return out;
  }

  String? _relOfType(String part, String type) {
    final relPath = p.posix.join(p.posix.dirname(part), '_rels', '${p.posix.basename(part)}.rels');
    final x = _xml(relPath);
    if (x == null) return null;
    for (final r in _all(x, 'Relationship')) {
      if ((r.getAttribute('Type') ?? '').endsWith('/$type')) {
        final t = r.getAttribute('Target')!;
        return t.startsWith('/') ? t.substring(1) : p.posix.normalize(p.posix.join(p.posix.dirname(part), t));
      }
    }
    return null;
  }

  void _loadTheme() {
    final f = _zip.files.where((f) => RegExp(r'^ppt/theme/theme\d+\.xml$').hasMatch(f.name)).map((f) => f.name).toList()..sort();
    if (f.isEmpty) return;
    final scheme = _all(_xml(f.first)!, 'clrScheme').firstOrNull;
    if (scheme == null) return;
    for (final c in scheme.childElements) {
      final v = c.childElements.firstOrNull;
      final hex = v?.getAttribute('val') == null || v!.name.local == 'sysClr' ? v?.getAttribute('lastClr') : v.getAttribute('val');
      final n = int.tryParse(hex ?? '', radix: 16);
      if (n != null) _theme[c.name.local] = 0xFF000000 | n;
    }
  }

  int? _color(XmlElement? fillParent) {
    final solid = _first(fillParent, 'solidFill');
    if (solid == null) return null;
    return _clr(solid.childElements.firstOrNull);
  }

  int? _clr(XmlElement? c) {
    if (c == null) return null;
    int? base;
    switch (c.name.local) {
      case 'srgbClr':
        final n = int.tryParse(c.getAttribute('val') ?? '', radix: 16);
        base = n == null ? null : 0xFF000000 | n;
      case 'sysClr':
        final n = int.tryParse(c.getAttribute('lastClr') ?? '', radix: 16);
        base = n == null ? null : 0xFF000000 | n;
      case 'schemeClr':
        final v = c.getAttribute('val') ?? '';
        base = _theme[switch (v) {
          'tx1' => 'dk1',
          'bg1' => 'lt1',
          'tx2' => 'dk2',
          'bg2' => 'lt2',
          _ => v,
        }];
      case 'prstClr':
        base = switch (c.getAttribute('val')) {
          'white' => 0xFFFFFFFF,
          'red' => 0xFFFF0000,
          'blue' => 0xFF0000FF,
          'green' => 0xFF008000,
          'yellow' => 0xFFFFFF00,
          'gray' => 0xFF808080,
          _ => 0xFF000000,
        };
    }
    if (base == null) return null;
    // 밝기 조절 (lumMod·lumOff, tint·shade 대략)
    var r = (base >> 16) & 255, g = (base >> 8) & 255, b = base & 255;
    for (final m in c.childElements) {
      final v = (int.tryParse(m.getAttribute('val') ?? '') ?? 100000) / 100000;
      switch (m.name.local) {
        case 'lumMod' || 'shade':
          r = (r * v).round();
          g = (g * v).round();
          b = (b * v).round();
        case 'lumOff':
          r = (r + 255 * v).round().clamp(0, 255);
          g = (g + 255 * v).round().clamp(0, 255);
          b = (b + 255 * v).round().clamp(0, 255);
        case 'tint':
          r = (255 - (255 - r) * v).round();
          g = (255 - (255 - g) * v).round();
          b = (255 - (255 - b) * v).round();
      }
    }
    return 0xFF000000 | (r << 16) | (g << 8) | b;
  }

  // ── 슬라이드 ────────────────────────────────────────────
  PptxSlide _slide(String path) {
    final sld = _xml(path)!;
    final layoutPath = _relOfType(path, 'slideLayout');
    final masterPath = layoutPath == null ? null : _relOfType(layoutPath, 'slideMaster');
    final layout = layoutPath == null ? null : _xml(layoutPath);
    final master = masterPath == null ? null : _xml(masterPath);
    final ctx = _Ctx(path, _rels(path), layout, master);

    int? bg(XmlElement? root) {
      final b = _first(_first(root, 'cSld'), 'bg');
      if (b == null) return null;
      final pr = _first(b, 'bgPr');
      if (pr != null) return _color(pr);
      final ref = _first(b, 'bgRef');
      return _clr(ref?.childElements.firstOrNull);
    }

    final shapes = <PptxShape>[];
    // 마스터·레이아웃의 자리표시자가 아닌 그림·글 (로고 등)
    for (final (root, part) in [(master, masterPath), (layout, layoutPath)]) {
      if (root == null || part == null) continue;
      if (root == layout && _first(root, 'cSld') != null && root.getAttribute('showMasterSp') == '0') shapes.clear();
      final tree = _first(_first(root, 'cSld'), 'spTree');
      if (tree == null) continue;
      _tree(tree, _Ctx(part, _rels(part), null, null), shapes, _Xf.identity, skipPlaceholders: true);
    }
    if (sld.getAttribute('showMasterSp') == '0') shapes.clear();
    final tree = _first(_first(sld, 'cSld'), 'spTree');
    if (tree != null) _tree(tree, ctx, shapes, _Xf.identity);
    return PptxSlide(shapes, background: bg(sld) ?? bg(layout) ?? bg(master) ?? 0xFFFFFFFF);
  }

  void _tree(XmlElement tree, _Ctx ctx, List<PptxShape> out, _Xf xf, {bool skipPlaceholders = false}) {
    for (final e in tree.childElements) {
      switch (e.name.local) {
        case 'sp':
          final ph = _all(_first(e, 'nvSpPr') ?? e, 'ph').firstOrNull;
          if (ph != null && skipPlaceholders) continue;
          final s = _shape(e, ctx, xf, ph);
          if (s != null) out.add(s);
        case 'pic':
          final s = _picture(e, ctx, xf);
          if (s != null) out.add(s);
        case 'graphicFrame':
          out.addAll(_frame(e, ctx, xf));
        case 'grpSp':
          final g = _first(_first(e, 'grpSpPr'), 'xfrm');
          _tree(e, ctx, out, g == null ? xf : xf.then(_Xf.group(g)), skipPlaceholders: skipPlaceholders);
      }
    }
  }

  static (double, double, double, double)? _rect(XmlElement? xfrm) {
    final off = _first(xfrm, 'off'), ext = _first(xfrm, 'ext');
    if (off == null || ext == null) return null;
    double n(XmlElement e, String a) => (int.tryParse(e.getAttribute(a) ?? '') ?? 0) / _emu;
    return (n(off, 'x'), n(off, 'y'), n(ext, 'cx'), n(ext, 'cy'));
  }

  /// 자리표시자: 레이아웃·마스터에서 같은 종류를 찾는다
  List<XmlElement> _phChain(XmlElement ph, _Ctx ctx) {
    final type = ph.getAttribute('type') ?? 'body';
    final idx = ph.getAttribute('idx');
    final out = <XmlElement>[];
    XmlElement? find(XmlElement? root, {required bool byIdx}) {
      if (root == null) return null;
      for (final sp in _all(root, 'sp')) {
        final q = _all(_first(sp, 'nvSpPr') ?? sp, 'ph').firstOrNull;
        if (q == null) continue;
        final qt = q.getAttribute('type') ?? 'body';
        if (byIdx && idx != null && q.getAttribute('idx') == idx) return sp;
        if (!byIdx && (qt == type || (_titleish(qt) && _titleish(type)))) return sp;
      }
      return null;
    }

    final l = find(ctx.layout, byIdx: true) ?? find(ctx.layout, byIdx: false);
    if (l != null) out.add(l);
    final masterType = _titleish(type) ? 'title' : (type == 'subTitle' || type == 'obj' ? 'body' : type);
    final m = ctx.master == null
        ? null
        : _all(ctx.master!, 'sp').where((sp) {
            final q = _all(_first(sp, 'nvSpPr') ?? sp, 'ph').firstOrNull;
            return q != null && (q.getAttribute('type') ?? 'body') == masterType;
          }).firstOrNull;
    if (m != null) out.add(m);
    return out;
  }

  static bool _titleish(String t) => t == 'title' || t == 'ctrTitle';

  PptxShape? _shape(XmlElement sp, _Ctx ctx, _Xf xf, XmlElement? ph) {
    final spPr = _first(sp, 'spPr');
    final chain = ph == null ? const <XmlElement>[] : _phChain(ph, ctx);
    var rect = _rect(_first(spPr, 'xfrm'));
    for (final c in chain) {
      rect ??= _rect(_first(_first(c, 'spPr'), 'xfrm'));
    }
    if (rect == null) return null;
    final fill = spPr == null || _first(spPr, 'noFill') != null ? null : _color(spPr);
    final ln = _first(spPr, 'ln');
    final line = ln == null || _first(ln, 'noFill') != null ? null : _color(ln);
    final body = _first(sp, 'txBody');
    final bodyPr = _first(body, 'bodyPr') ?? (chain.isEmpty ? null : _first(_first(chain.first, 'txBody'), 'bodyPr'));
    double ins(String a, double d) => (int.tryParse(bodyPr?.getAttribute(a) ?? '') ?? (d * _emu).round()) / _emu;
    final anchor = bodyPr?.getAttribute('anchor') ??
        chain.map((c) => _first(_first(c, 'txBody'), 'bodyPr')?.getAttribute('anchor')).whereType<String>().firstOrNull;
    final scale = (int.tryParse(_first(bodyPr, 'normAutofit')?.getAttribute('fontScale') ?? '') ?? 100000) / 100000;

    final type = ph?.getAttribute('type') ?? (ph != null ? 'body' : null);
    final paras = body == null ? <PptxPara>[] : _paragraphs(body, chain, type, ctx, scale);
    if (fill == null && line == null && paras.every((p) => p.runs.every((r) => r.text.trim().isEmpty))) return null;
    final (x, y, w, h) = xf.apply(rect);
    return PptxShape(
      x: x,
      y: y,
      w: w,
      h: h,
      paragraphs: paras,
      fill: fill,
      line: line,
      anchor: switch (anchor) {
        'ctr' => 1,
        'b' => 2,
        _ => 0,
      },
      insets: [ins('lIns', 7.2), ins('rIns', 7.2), ins('tIns', 3.6), ins('bIns', 3.6)],
    );
  }

  /// 단계(lvl)별 문단 모양: 도형 → 레이아웃 → 마스터 자리표시자 → 마스터 글 스타일
  List<XmlElement> _levelProps(int lvl, XmlElement body, List<XmlElement> chain, String? type, _Ctx ctx) {
    final name = 'lvl${lvl + 1}pPr';
    final out = <XmlElement>[];
    void add(XmlElement? lst) {
      final e = _first(lst, name);
      if (e != null) out.add(e);
    }

    add(_first(body, 'lstStyle'));
    for (final c in chain) {
      add(_first(_first(c, 'txBody'), 'lstStyle'));
    }
    final styles = _first(ctx.master, 'txStyles');
    if (styles != null) {
      final st = type == null
          ? 'otherStyle'
          : _titleish(type)
              ? 'titleStyle'
              : (type == 'body' || type == 'subTitle' || type == 'obj')
                  ? 'bodyStyle'
                  : 'otherStyle';
      add(_first(styles, st));
    }
    return out;
  }

  List<PptxPara> _paragraphs(XmlElement body, List<XmlElement> chain, String? type, _Ctx ctx, double scale) {
    final out = <PptxPara>[];
    for (final para in _kids(body, 'p')) {
      final pPr = _first(para, 'pPr');
      final lvl = int.tryParse(pPr?.getAttribute('lvl') ?? '') ?? 0;
      final levels = [?pPr, ..._levelProps(lvl, body, chain, type, ctx)];
      String? attr(String a) => levels.map((e) => e.getAttribute(a)).whereType<String>().firstOrNull;
      XmlElement? kid(String n) => levels.map((e) => _first(e, n)).whereType<XmlElement>().firstOrNull;
      final defR = levels.map((e) => _first(e, 'defRPr')).whereType<XmlElement>().toList();

      HwpRun run(String text, XmlElement? rPr) {
        final rs = [?rPr, ...defR];
        String? ra(String a) => rs.map((e) => e.getAttribute(a)).whereType<String>().firstOrNull;
        final sz = int.tryParse(ra('sz') ?? '');
        final color = rs.map(_color).whereType<int>().firstOrNull;
        return HwpRun(
          text,
          size: (sz != null ? sz / 100 : (type == null ? 18.0 : 18.0)) * scale,
          bold: ra('b') == '1',
          italic: ra('i') == '1',
          underline: (ra('u') ?? 'none') != 'none',
          color: color ?? 0xFF000000,
        );
      }

      final runs = <HwpRun>[];
      for (final r in para.childElements) {
        switch (r.name.local) {
          case 'r':
            runs.add(run(_first(r, 't')?.innerText ?? '', _first(r, 'rPr')));
          case 'br':
            runs.add(run('\n', _first(r, 'rPr')));
          case 'fld':
            runs.add(run(_first(r, 't')?.innerText ?? '', _first(r, 'rPr')));
        }
      }
      final endSize = run('', _first(para, 'endParaRPr')).size;
      final hasText = runs.any((r) => r.text.trim().isNotEmpty);
      // 글머리표
      final buNone = kid('buNone') != null && (pPr == null || _first(pPr, 'buChar') == null);
      final buChar = kid('buChar')?.getAttribute('char');
      final buAuto = kid('buAutoNum') != null;
      if (hasText && !buNone && (buChar != null || buAuto)) {
        final first = runs.firstWhere((r) => r.text.isNotEmpty);
        runs.insert(0, HwpRun('${buAuto ? '${out.length + 1}.' : buChar}  ', size: first.size, color: first.color));
      }
      final spc = _first(kid('spcBef'), 'spcPts')?.getAttribute('val');
      final ln = _first(kid('lnSpc'), 'spcPct')?.getAttribute('val');
      out.add(PptxPara(
        runs.isEmpty ? [HwpRun('', size: endSize)] : runs,
        align: switch (attr('algn')) {
          'ctr' => HwpAlign.center,
          'r' => HwpAlign.right,
          'just' || 'dist' => HwpAlign.justify,
          _ => HwpAlign.left,
        },
        indent: buChar != null || buAuto ? lvl * 24.0 : lvl * 24.0,
        spaceBefore: spc != null ? (int.tryParse(spc) ?? 0) / 100 : 0,
        lineHeight: ln != null ? ((int.tryParse(ln) ?? 100000) / 100000 * 1.15).clamp(0.8, 3).toDouble() : 1.15,
      ));
    }
    return out;
  }

  PptxShape? _picture(XmlElement pic, _Ctx ctx, _Xf xf) {
    final rect = _rect(_first(_first(pic, 'spPr'), 'xfrm'));
    if (rect == null) return null;
    final blip = _all(pic, 'blip').firstOrNull;
    final id = blip?.getAttribute('r:embed');
    final path = id == null ? null : ctx.rels[id];
    Uint8List? bytes;
    if (path != null && RegExp(r'\.(png|jpe?g|gif|bmp|webp)$', caseSensitive: false).hasMatch(path)) {
      final f = _zip.findFile(path);
      if (f != null) bytes = Uint8List.fromList(f.content);
    }
    final (x, y, w, h) = xf.apply(rect);
    return PptxShape(x: x, y: y, w: w, h: h, image: bytes, isImage: true);
  }

  /// 표 (graphicFrame 안의 a:tbl). 칸마다 글상자 하나로 만든다.
  List<PptxShape> _frame(XmlElement f, _Ctx ctx, _Xf xf) {
    final rect = _rect(_first(f, 'xfrm'));
    final tbl = _all(f, 'tbl').firstOrNull;
    if (rect == null || tbl == null) return const [];
    final grid = [for (final g in _all(tbl, 'gridCol')) (int.tryParse(g.getAttribute('w') ?? '') ?? 0) / _emu];
    final tblPr = _first(tbl, 'tblPr');
    final styled = _first(tblPr, 'tableStyleId') != null;
    final firstRow = tblPr?.getAttribute('firstRow') == '1';
    final band = tblPr?.getAttribute('bandRow') == '1';
    final accent = _theme['accent1'] ?? 0xFF4472C4;
    final out = <PptxShape>[];
    var y = rect.$2;
    var r = 0;
    for (final tr in _kids(tbl, 'tr')) {
      final h = (int.tryParse(tr.getAttribute('h') ?? '') ?? 0) / _emu;
      var x = rect.$1;
      var c = 0;
      for (final tc in _kids(tr, 'tc')) {
        final span = int.tryParse(tc.getAttribute('gridSpan') ?? '') ?? 1;
        var w = 0.0;
        for (var k = c; k < c + span && k < grid.length; k++) {
          w += grid[k];
        }
        final rowSpan = int.tryParse(tc.getAttribute('rowSpan') ?? '') ?? 1;
        if (tc.getAttribute('hMerge') != '1' && tc.getAttribute('vMerge') != '1') {
          final header = styled && firstRow && r == 0;
          final tcPr = _first(tc, 'tcPr');
          final fill = _color(tcPr) ?? (styled ? (header ? accent : (band && r % 2 == 1 ? _tintOf(accent, .8) : _tintOf(accent, .9))) : null);
          final body = _first(tc, 'txBody');
          var paras = body == null ? <PptxPara>[] : _paragraphs(body, const [], null, ctx, 1);
          if (header) {
            paras = [
              for (final p in paras)
                PptxPara([for (final r in p.runs) HwpRun(r.text, size: r.size, bold: true, color: 0xFFFFFFFF)], align: p.align)
            ];
          }
          final (sx, sy, sw, sh) = xf.apply((x, y, w, h * rowSpan));
          out.add(PptxShape(
            x: sx,
            y: sy,
            w: sw,
            h: sh,
            paragraphs: paras,
            fill: fill,
            line: styled ? 0xFFFFFFFF : 0xFF000000,
            anchor: tcPr?.getAttribute('anchor') == 'ctr' ? 1 : 0,
          ));
        }
        x += w;
        c += span;
      }
      y += h;
      r++;
    }
    return out;
  }

  static int _tintOf(int c, double t) {
    int ch(int v) => (v + (255 - v) * t).round();
    return 0xFF000000 | (ch((c >> 16) & 255) << 16) | (ch((c >> 8) & 255) << 8) | ch(c & 255);
  }
}

class _Ctx {
  _Ctx(this.part, this.rels, this.layout, this.master);
  final String part;
  final Map<String, String> rels;
  final XmlElement? layout, master;
}

/// 묶음 도형 좌표 바꾸기: 바깥 = 안쪽 * s + t
class _Xf {
  const _Xf(this.sx, this.sy, this.tx, this.ty);
  final double sx, sy, tx, ty;
  static const identity = _Xf(1, 1, 0, 0);

  static _Xf group(XmlElement xfrm) {
    double n(String el, String a) =>
        (int.tryParse(PptxReader._first(xfrm, el)?.getAttribute(a) ?? '') ?? 0) / PptxReader._emu;
    final cw = n('chExt', 'cx'), ch = n('chExt', 'cy');
    final sx = cw == 0 ? 1.0 : n('ext', 'cx') / cw, sy = ch == 0 ? 1.0 : n('ext', 'cy') / ch;
    return _Xf(sx, sy, n('off', 'x') - n('chOff', 'x') * sx, n('off', 'y') - n('chOff', 'y') * sy);
  }

  /// 먼저 inner를 적용하고 그다음 this
  _Xf then(_Xf inner) => _Xf(sx * inner.sx, sy * inner.sy, sx * inner.tx + tx, sy * inner.ty + ty);

  (double, double, double, double) apply((double, double, double, double) r) =>
      (r.$1 * sx + tx, r.$2 * sy + ty, math.max(0, r.$3 * sx), math.max(0, r.$4 * sy));
}
