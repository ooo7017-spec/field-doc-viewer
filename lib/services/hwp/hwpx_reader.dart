import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import 'hwp_doc.dart';
import 'hwp_password.dart';

/// 한글 새 형식(.hwpx, OWPML) 읽기. 압축 파일 안의 XML이다.
class HwpxReader {
  HwpxReader._(this._zip);

  final Archive _zip;
  final _chars = <String, HwpRun>{};
  final _paras = <String, _Para>{};
  final _fills = <String, int?>{};
  final _bins = <String, String>{};
  double _pageWidth = 595, _marginL = 85, _marginR = 85;
  bool _pageSet = false;

  /// 암호 건 문서는 [password]가 있어야 한다. 없으면 [HwpPasswordRequired], 틀리면 [HwpWrongPassword].
  static HwpDoc parse(Uint8List bytes, {String? password}) {
    Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('한글(HWPX) 파일을 열 수 없어요. 손상된 파일일 수 있어요.');
    }
    // 암호 건 HWPX는 본문이 암호화되어 manifest에 암호 정보가 들어 있다
    if (HwpxCrypto.isEncrypted(zip)) {
      if (password == null) throw const HwpPasswordRequired();
      zip = HwpxCrypto.decrypt(zip, password);
    }
    final r = HwpxReader._(zip);
    r._header();
    r._manifest();
    final sections = zip.files
        .map((f) => f.name)
        .where((n) => RegExp(r'^Contents/section\d+\.xml$').hasMatch(n))
        .toList()
      ..sort((a, b) => _num(a).compareTo(_num(b)));
    if (sections.isEmpty) throw const FormatException('한글(HWPX) 본문이 없어요.');
    final blocks = <HwpBlock>[];
    for (final s in sections) {
      final root = XmlDocument.parse(r._text(s)!).rootElement;
      blocks.addAll(r._paragraphs(root));
    }
    return HwpDoc(blocks: blocks, pageWidth: r._pageWidth, marginLeft: r._marginL, marginRight: r._marginR);
  }

  static int _num(String n) => int.parse(RegExp(r'(\d+)\.xml$').firstMatch(n)!.group(1)!);

  String? _text(String path) {
    final f = _zip.findFile(path);
    return f == null ? null : utf8.decode(f.content, allowMalformed: true);
  }

  static Iterable<XmlElement> _kids(XmlElement e, String local) => e.childElements.where((c) => c.name.local == local);
  static XmlElement? _kid(XmlElement e, String local) => _kids(e, local).firstOrNull;
  static Iterable<XmlElement> _all(XmlNode e, String local) => e.descendants.whereType<XmlElement>().where((c) => c.name.local == local);

  static int? _color(String? v) {
    if (v == null || !v.startsWith('#') || v.length < 7) return null;
    final c = int.tryParse(v.substring(1, 7), radix: 16);
    return c == null ? null : 0xFF000000 | c;
  }

  void _header() {
    final xml = _text('Contents/header.xml');
    if (xml == null) return;
    final doc = XmlDocument.parse(xml);
    for (final c in _all(doc, 'charPr')) {
      final id = c.getAttribute('id');
      if (id == null) continue;
      final u = _kid(c, 'underline')?.getAttribute('type');
      _chars[id] = HwpRun(
        '',
        size: ((int.tryParse(c.getAttribute('height') ?? '') ?? 1000) / 100).clamp(1, 400).toDouble(),
        bold: _kid(c, 'bold') != null,
        italic: _kid(c, 'italic') != null,
        underline: u != null && u != 'NONE',
        color: _color(c.getAttribute('textColor')) ?? 0xFF000000,
      );
    }
    for (final p in _all(doc, 'paraPr')) {
      final id = p.getAttribute('id');
      if (id == null) continue;
      double val(String local) {
        final e = _all(p, local).firstOrNull;
        return (int.tryParse(e?.getAttribute('value') ?? '') ?? 0) / 200;
      }

      final ls = _all(p, 'lineSpacing').firstOrNull;
      final lsv = int.tryParse(ls?.getAttribute('value') ?? '');
      _paras[id] = _Para(
        align: switch (_kid(p, 'align')?.getAttribute('horizontal')) {
          'LEFT' => HwpAlign.left,
          'RIGHT' => HwpAlign.right,
          'CENTER' => HwpAlign.center,
          _ => HwpAlign.justify,
        },
        left: val('left'),
        indent: val('intent'),
        top: val('prev'),
        bottom: val('next'),
        lineHeight: ls?.getAttribute('type') == 'PERCENT' && lsv != null && lsv > 0 ? (lsv / 100).clamp(0.8, 4).toDouble() : 1.6,
      );
    }
    for (final b in _all(doc, 'borderFill')) {
      final id = b.getAttribute('id');
      if (id == null) continue;
      final brush = _all(b, 'winBrush').firstOrNull;
      final c = _color(brush?.getAttribute('faceColor'));
      _fills[id] = c == 0xFFFFFFFF ? null : c;
    }
  }

  void _manifest() {
    final xml = _text('Contents/content.hpf');
    if (xml == null) return;
    for (final i in _all(XmlDocument.parse(xml), 'item')) {
      final id = i.getAttribute('id'), href = i.getAttribute('href');
      if (id != null && href != null) _bins[id] = href;
    }
  }

  List<HwpBlock> _paragraphs(XmlElement parent) {
    final out = <HwpBlock>[];
    for (final p in _kids(parent, 'p')) {
      out.addAll(_paragraph(p));
    }
    return out;
  }

  List<HwpBlock> _paragraph(XmlElement p) {
    final ps = _paras[p.getAttribute('paraPrIDRef')] ?? const _Para();
    final runs = <HwpRun>[];
    final objects = <HwpBlock>[];
    for (final run in _kids(p, 'run')) {
      final base = _chars[run.getAttribute('charPrIDRef')] ?? HwpRun('');
      final b = StringBuffer();
      void flush() {
        if (b.isEmpty) return;
        runs.add(HwpRun(b.toString(), size: base.size, bold: base.bold, italic: base.italic, underline: base.underline, color: base.color));
        b.clear();
      }

      for (final e in run.childElements) {
        switch (e.name.local) {
          case 't':
            for (final n in e.children) {
              if (n is XmlText) {
                b.write(n.value);
              } else if (n is XmlElement) {
                switch (n.name.local) {
                  case 'tab':
                    b.write('\t');
                  case 'lineBreak':
                    b.write('\n');
                  case 'nbSpace' || 'fwSpace':
                    b.write(' ');
                  case 'hyphen':
                    b.write('-');
                }
              }
            }
          case 'secPr':
            _page(e);
          case 'tbl':
            objects.add(_table(e));
          case 'pic':
            objects.add(_picture(e));
          case 'ctrl' || 'header' || 'footer' || 'footNote' || 'endNote':
            break;
          default:
            // 글상자·묶음 개체 안의 글
            for (final sub in _all(e, 'subList')) {
              objects.addAll(_paragraphs(sub));
            }
            for (final pic in _all(e, 'pic')) {
              objects.add(_picture(pic));
            }
        }
      }
      flush();
    }
    final out = <HwpBlock>[];
    if (runs.isNotEmpty || objects.isEmpty) {
      final size = runs.isNotEmpty ? runs.first.size : (_chars[_kids(p, 'run').firstOrNull?.getAttribute('charPrIDRef')]?.size ?? 10.0);
      out.add(HwpPara(
        runs.isEmpty ? [HwpRun('', size: size)] : runs,
        align: ps.align,
        lineHeight: ps.lineHeight,
        spaceBefore: ps.top.clamp(0, 40).toDouble(),
        spaceAfter: ps.bottom.clamp(0, 40).toDouble(),
        indentLeft: ps.left.clamp(0, 200).toDouble(),
        firstLine: ps.indent.clamp(-100, 100).toDouble(),
      ));
    }
    out.addAll(objects);
    return out;
  }

  void _page(XmlElement sec) {
    if (_pageSet) return;
    final pp = _kid(sec, 'pagePr');
    if (pp == null) return;
    var w = (int.tryParse(pp.getAttribute('width') ?? '') ?? 59528) / 100;
    final h = (int.tryParse(pp.getAttribute('height') ?? '') ?? 84186) / 100;
    if (pp.getAttribute('landscape') == 'NARROWLY' && h > w) w = h;
    final m = _kid(pp, 'margin');
    _pageWidth = w;
    _marginL = (int.tryParse(m?.getAttribute('left') ?? '') ?? 8504) / 100;
    _marginR = (int.tryParse(m?.getAttribute('right') ?? '') ?? 8504) / 100;
    _pageSet = true;
  }

  HwpTable _table(XmlElement t) {
    final cells = <HwpCell>[];
    for (final tr in _kids(t, 'tr')) {
      for (final tc in _kids(tr, 'tc')) {
        final addr = _kid(tc, 'cellAddr'), span = _kid(tc, 'cellSpan'), sz = _kid(tc, 'cellSz'), mg = _kid(tc, 'cellMargin');
        int a(XmlElement? e, String n, int d) => int.tryParse(e?.getAttribute(n) ?? '') ?? d;
        final sub = _kid(tc, 'subList');
        cells.add(HwpCell(
          row: a(addr, 'rowAddr', 0),
          col: a(addr, 'colAddr', 0),
          rowSpan: a(span, 'rowSpan', 1).clamp(1, 1000),
          colSpan: a(span, 'colSpan', 1).clamp(1, 1000),
          width: a(sz, 'width', 0).clamp(0, 10000000) / 100,
          height: a(sz, 'height', 0).clamp(0, 10000000) / 100,
          blocks: sub == null ? [] : _paragraphs(sub),
          fill: _fills[tc.getAttribute('borderFillIDRef')],
          padding: [a(mg, 'left', 141) / 100, a(mg, 'right', 141) / 100, a(mg, 'top', 141) / 100, a(mg, 'bottom', 141) / 100],
          vAlign: switch (sub?.getAttribute('vertAlign')) {
            'TOP' => 0,
            'BOTTOM' => 2,
            _ => 1,
          },
        ));
      }
    }
    int attr(String n) => int.tryParse(t.getAttribute(n) ?? '') ?? 0;
    return HwpTable(
      cells,
      rows: attr('rowCnt') > 0 ? attr('rowCnt') : cells.fold(0, (m, e) => e.row + e.rowSpan > m ? e.row + e.rowSpan : m),
      cols: attr('colCnt') > 0 ? attr('colCnt') : cells.fold(0, (m, e) => e.col + e.colSpan > m ? e.col + e.colSpan : m),
    );
  }

  HwpImage _picture(XmlElement pic) {
    final sz = _kid(pic, 'curSz') ?? _kid(pic, 'sz');
    final w = (int.tryParse(sz?.getAttribute('width') ?? '') ?? 10000) / 100;
    final h = (int.tryParse(sz?.getAttribute('height') ?? '') ?? 10000) / 100;
    final ref = _all(pic, 'img').firstOrNull?.getAttribute('binaryItemIDRef');
    final href = ref == null ? null : _bins[ref];
    Uint8List? bytes;
    if (href != null && RegExp(r'\.(png|jpe?g|gif|bmp|webp)$', caseSensitive: false).hasMatch(href)) {
      final f = _zip.findFile(href) ?? _zip.findFile('Contents/$href');
      if (f != null) bytes = Uint8List.fromList(f.content);
    }
    return HwpImage(bytes, width: w, height: h);
  }
}

class _Para {
  const _Para({this.align = HwpAlign.justify, this.left = 0, this.indent = 0, this.top = 0, this.bottom = 0, this.lineHeight = 1.6});
  final HwpAlign align;
  final double left, indent, top, bottom, lineHeight;
}
