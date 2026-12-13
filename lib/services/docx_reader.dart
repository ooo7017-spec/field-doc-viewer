import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'hwp/hwp_doc.dart';

/// 워드(.docx) 읽기. 한글 보기와 같은 모양(HwpDoc)으로 바꿔서 같은 화면으로 보여준다.
/// 문단·글자 모양(스타일 포함), 표(합친 칸), 그림을 읽는다. 머리말·각주·도형은 뺀다.
class DocxReader {
  DocxReader._(this._zip);

  final Archive _zip;
  final _rels = <String, String>{};
  final _styles = <String, _Style>{};
  var _defRun = const _RunProps(size: 11);
  var _defPara = const _ParaProps();

  static HwpDoc parse(Uint8List bytes) {
    final Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('워드 파일을 열 수 없어요. 옛날 형식(.doc)이거나 손상된 파일일 수 있어요.');
    }
    final r = DocxReader._(zip);
    final doc = r._text('word/document.xml');
    if (doc == null) throw const FormatException('워드 문서가 아니에요.');
    r._loadRels();
    r._loadStyles();
    final body = _first(XmlDocument.parse(doc).rootElement, 'body');
    if (body == null) throw const FormatException('워드 본문이 없어요.');
    var pageW = 595.0, ml = 72.0, mr = 72.0;
    final sect = _all(body, 'sectPr').lastOrNull;
    if (sect != null) {
      pageW = (_twip(_first(sect, 'pgSz')?.getAttribute('w:w')) ?? 595).toDouble();
      ml = (_twip(_first(sect, 'pgMar')?.getAttribute('w:left')) ?? 72).toDouble();
      mr = (_twip(_first(sect, 'pgMar')?.getAttribute('w:right')) ?? 72).toDouble();
    }
    return HwpDoc(blocks: r._blocks(body), pageWidth: pageW, marginLeft: ml, marginRight: mr);
  }

  String? _text(String path) {
    final f = _zip.findFile(path);
    return f == null ? null : utf8.decode(f.content, allowMalformed: true);
  }

  static XmlElement? _first(XmlElement e, String local) =>
      e.childElements.where((c) => c.name.local == local).firstOrNull;
  static Iterable<XmlElement> _kids(XmlElement e, String local) => e.childElements.where((c) => c.name.local == local);
  static Iterable<XmlElement> _all(XmlNode e, String local) =>
      e.descendants.whereType<XmlElement>().where((c) => c.name.local == local);
  static String? _val(XmlElement? e) => e?.getAttribute('w:val');

  /// 1/20pt → pt
  static double? _twip(String? v) {
    final n = int.tryParse(v ?? '');
    return n == null ? null : n / 20;
  }

  static bool? _onOff(XmlElement? e) {
    if (e == null) return null;
    final v = _val(e);
    return v == null || !(v == '0' || v == 'false' || v == 'none');
  }

  void _loadRels() {
    final xml = _text('word/_rels/document.xml.rels');
    if (xml == null) return;
    for (final r in _all(XmlDocument.parse(xml), 'Relationship')) {
      final id = r.getAttribute('Id'), t = r.getAttribute('Target');
      if (id == null || t == null || r.getAttribute('TargetMode') == 'External') continue;
      _rels[id] = t.startsWith('/') ? t.substring(1) : p.posix.normalize(p.posix.join('word', t));
    }
  }

  void _loadStyles() {
    final xml = _text('word/styles.xml');
    if (xml == null) return;
    final doc = XmlDocument.parse(xml);
    final dr = _all(doc, 'rPrDefault').firstOrNull;
    if (dr != null) _defRun = _RunProps.read(_first(dr, 'rPr'), _defRun);
    final dp = _all(doc, 'pPrDefault').firstOrNull;
    if (dp != null) _defPara = _ParaProps.read(_first(dp, 'pPr'), _defPara);
    for (final s in _all(doc, 'style')) {
      final id = s.getAttribute('w:styleId');
      if (id == null) continue;
      _styles[id] = _Style(_val(_first(s, 'basedOn')), _first(s, 'pPr'), _first(s, 'rPr'));
    }
  }

  /// 스타일을 바탕(basedOn)부터 차례로 덮어쓴 결과
  (_ParaProps, _RunProps) _style(String? id) {
    final chain = <_Style>[];
    final seen = <String>{};
    var cur = id;
    while (cur != null && seen.add(cur)) {
      final s = _styles[cur];
      if (s == null) break;
      chain.add(s);
      cur = s.basedOn;
    }
    var pp = _defPara, rp = _defRun;
    for (final s in chain.reversed) {
      pp = _ParaProps.read(s.pPr, pp);
      rp = _RunProps.read(s.rPr, rp);
    }
    return (pp, rp);
  }

  List<HwpBlock> _blocks(XmlElement parent) {
    final out = <HwpBlock>[];
    for (final e in parent.childElements) {
      switch (e.name.local) {
        case 'p':
          out.addAll(_paragraph(e));
        case 'tbl':
          out.add(_table(e));
        case 'sdt':
          final c = _first(e, 'sdtContent');
          if (c != null) out.addAll(_blocks(c));
      }
    }
    return out;
  }

  List<HwpBlock> _paragraph(XmlElement para) {
    final pPr = _first(para, 'pPr');
    final (sp, sr) = _style(_val(pPr == null ? null : _first(pPr, 'pStyle')) ?? 'Normal');
    final pp = _ParaProps.read(pPr, sp);
    final paraRun = _RunProps.read(pPr == null ? null : _first(pPr, 'rPr'), sr);
    final runs = <HwpRun>[];
    final images = <HwpBlock>[];
    if (pp.bullet) runs.add(_mk('•  ', sr));

    void walk(XmlElement e) {
      for (final c in e.childElements) {
        switch (c.name.local) {
          case 'r':
            final rPr = _first(c, 'rPr');
            final (_, cr) = _style(_val(rPr == null ? null : _first(rPr, 'rStyle')));
            final base = _val(rPr == null ? null : _first(rPr, 'rStyle')) == null ? sr : cr;
            final rp = _RunProps.read(rPr, base);
            final b = StringBuffer();
            for (final x in c.childElements) {
              switch (x.name.local) {
                case 't':
                  b.write(x.innerText);
                case 'tab':
                  b.write('\t');
                case 'br' || 'cr':
                  b.write('\n');
                case 'noBreakHyphen':
                  b.write('-');
                case 'drawing' || 'pict':
                  images.addAll(_drawings(x));
              }
            }
            if (b.isNotEmpty) runs.add(_mk(b.toString(), rp));
          case 'hyperlink' || 'smartTag' || 'ins' || 'fldSimple' || 'customXml':
            walk(c);
          case 'sdt':
            final sc = _first(c, 'sdtContent');
            if (sc != null) walk(sc);
        }
      }
    }

    walk(para);
    final out = <HwpBlock>[];
    if (runs.isNotEmpty || images.isEmpty) {
      out.add(HwpPara(
        runs.isEmpty ? [_mk('', paraRun)] : runs,
        align: pp.align,
        lineHeight: pp.lineHeight,
        spaceBefore: pp.before.clamp(0, 60).toDouble(),
        spaceAfter: pp.after.clamp(0, 60).toDouble(),
        indentLeft: pp.left.clamp(0, 300).toDouble(),
        firstLine: pp.firstLine.clamp(-100, 100).toDouble(),
      ));
    }
    out.addAll(images);
    return out;
  }

  static HwpRun _mk(String t, _RunProps r) =>
      HwpRun(t, size: r.size, bold: r.bold, italic: r.italic, underline: r.underline, color: r.color);

  List<HwpBlock> _drawings(XmlElement d) {
    final out = <HwpBlock>[];
    final extent = _all(d, 'extent').firstOrNull;
    final w = (int.tryParse(extent?.getAttribute('cx') ?? '') ?? 1270000) / 12700;
    final h = (int.tryParse(extent?.getAttribute('cy') ?? '') ?? 1270000) / 12700;
    for (final blip in [..._all(d, 'blip'), ..._all(d, 'imagedata')]) {
      final id = blip.getAttribute('r:embed') ?? blip.getAttribute('r:id');
      final path = id == null ? null : _rels[id];
      Uint8List? bytes;
      if (path != null && RegExp(r'\.(png|jpe?g|gif|bmp|webp)$', caseSensitive: false).hasMatch(path)) {
        final f = _zip.findFile(path);
        if (f != null) bytes = Uint8List.fromList(f.content);
      }
      out.add(HwpImage(bytes, width: math.max(w, 4), height: math.max(h, 4)));
      break;
    }
    // 글상자 안의 글
    for (final tx in _all(d, 'txbxContent')) {
      out.addAll(_blocks(tx));
    }
    return out;
  }

  HwpTable _table(XmlElement t) {
    final grid = [for (final g in _all(t, 'gridCol').where((g) => g.parentElement?.parentElement == t)) _twip(g.getAttribute('w:w')) ?? 50];
    final tblPr = _first(t, 'tblPr');
    final tblFill = _fill(tblPr == null ? null : _first(tblPr, 'shd'));
    final cells = <HwpCell>[];
    // 세로 합침(vMerge): 열 번호 → 시작 칸
    final open = <int, _CellB>{};
    final built = <_CellB>[];
    var row = 0;
    for (final tr in _kids(t, 'tr')) {
      var col = 0;
      final trPr = _first(tr, 'trPr');
      final rowH = _twip(trPr == null ? null : _first(trPr, 'trHeight')?.getAttribute('w:val')) ?? 0;
      final skipBefore = int.tryParse(_val(trPr == null ? null : _first(trPr, 'gridBefore')) ?? '') ?? 0;
      col += skipBefore;
      for (final tc in _kids(tr, 'tc')) {
        final tcPr = _first(tc, 'tcPr');
        final span = int.tryParse(_val(tcPr == null ? null : _first(tcPr, 'gridSpan')) ?? '') ?? 1;
        final vm = tcPr == null ? null : _first(tcPr, 'vMerge');
        final vmVal = _val(vm);
        if (vm != null && vmVal != 'restart') {
          // 위 칸과 합쳐진 칸: 내용 없이 위 칸을 늘린다
          final o = open[col];
          if (o != null) o.rowSpan = row - o.row + 1;
          col += span;
          continue;
        }
        var w = 0.0;
        for (var k = col; k < col + span; k++) {
          w += k < grid.length ? grid[k] : 50;
        }
        final vAlign = _val(tcPr == null ? null : _first(tcPr, 'vAlign'));
        final b = _CellB(
          row,
          col,
          span,
          w,
          rowH,
          _blocks(tc),
          _fill(tcPr == null ? null : _first(tcPr, 'shd')) ?? tblFill,
          switch (vAlign) {
            'center' => 1,
            'bottom' => 2,
            _ => 0,
          },
        );
        built.add(b);
        if (vmVal == 'restart') {
          open[col] = b;
        } else {
          open.remove(col);
        }
        col += span;
      }
      row++;
    }
    for (final b in built) {
      cells.add(HwpCell(
        row: b.row,
        col: b.col,
        rowSpan: b.rowSpan,
        colSpan: b.colSpan,
        width: b.width,
        height: b.rowSpan == 1 ? b.height : 0,
        blocks: b.blocks,
        fill: b.fill,
        padding: const [5.4, 5.4, 1, 1],
        vAlign: b.vAlign,
      ));
    }
    final cols = math.max(grid.length, cells.fold(0, (m, c) => math.max(m, c.col + c.colSpan)));
    return HwpTable(cells, rows: row, cols: cols);
  }

  static int? _fill(XmlElement? shd) {
    final f = shd?.getAttribute('w:fill');
    if (f == null || f == 'auto' || f.length != 6) return null;
    final c = int.tryParse(f, radix: 16);
    if (c == null || c == 0xFFFFFF) return null;
    return 0xFF000000 | c;
  }
}

class _Style {
  _Style(this.basedOn, this.pPr, this.rPr);
  final String? basedOn;
  final XmlElement? pPr, rPr;
}

class _RunProps {
  const _RunProps({this.size = 11, this.bold = false, this.italic = false, this.underline = false, this.color = 0xFF000000});
  final double size;
  final bool bold, italic, underline;
  final int color;

  static _RunProps read(XmlElement? r, _RunProps base) {
    if (r == null) return base;
    XmlElement? k(String n) => DocxReader._first(r, n);
    final sz = int.tryParse(DocxReader._val(k('sz')) ?? '');
    final col = DocxReader._val(k('color'));
    final c = col == null || col == 'auto' ? null : int.tryParse(col, radix: 16);
    final u = DocxReader._val(k('u'));
    return _RunProps(
      size: sz != null ? (sz / 2).clamp(1, 400).toDouble() : base.size,
      bold: DocxReader._onOff(k('b')) ?? base.bold,
      italic: DocxReader._onOff(k('i')) ?? base.italic,
      underline: k('u') != null ? u != 'none' : base.underline,
      color: c != null ? 0xFF000000 | c : base.color,
    );
  }
}

class _ParaProps {
  const _ParaProps({this.align = HwpAlign.left, this.before = 0, this.after = 0, this.left = 0, this.firstLine = 0, this.lineHeight = 1.15, this.bullet = false});
  final HwpAlign align;

  /// 번호·글머리표 목록 (번호 모양은 읽지 않고 •로 보여준다)
  final bool bullet;
  final double before, after, left, firstLine, lineHeight;

  static _ParaProps read(XmlElement? p, _ParaProps base) {
    if (p == null) return base;
    final jc = DocxReader._val(DocxReader._first(p, 'jc'));
    final sp = DocxReader._first(p, 'spacing');
    final ind = DocxReader._first(p, 'ind');
    final line = int.tryParse(sp?.getAttribute('w:line') ?? '');
    final rule = sp?.getAttribute('w:lineRule');
    final hanging = DocxReader._twip(ind?.getAttribute('w:hanging'));
    return _ParaProps(
      align: switch (jc) {
        'center' => HwpAlign.center,
        'right' || 'end' => HwpAlign.right,
        'both' || 'distribute' => HwpAlign.justify,
        'left' || 'start' => HwpAlign.left,
        _ => base.align,
      },
      before: DocxReader._twip(sp?.getAttribute('w:before')) ?? base.before,
      after: DocxReader._twip(sp?.getAttribute('w:after')) ?? base.after,
      left: DocxReader._twip(ind?.getAttribute('w:left') ?? ind?.getAttribute('w:start')) ?? base.left,
      firstLine: hanging != null ? -hanging : (DocxReader._twip(ind?.getAttribute('w:firstLine')) ?? base.firstLine),
      lineHeight: line != null && (rule == null || rule == 'auto') ? (line / 240 * 1.15).clamp(0.8, 4).toDouble() : base.lineHeight,
      bullet: DocxReader._first(p, 'numPr') != null ? DocxReader._val(DocxReader._first(DocxReader._first(p, 'numPr')!, 'numId')) != '0' : base.bullet,
    );
  }
}

class _CellB {
  _CellB(this.row, this.col, this.colSpan, this.width, this.height, this.blocks, this.fill, this.vAlign);
  final int row, col, colSpan, vAlign;
  final double width, height;
  final List<HwpBlock> blocks;
  final int? fill;
  int rowSpan = 1;
}
