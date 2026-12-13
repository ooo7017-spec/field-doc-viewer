import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

/// 엑셀(.xlsx) 읽기: 시트, 셀 값(표시용 글자), 굵게·색·채우기, 병합, 열 너비·행 높이.
/// 수식은 엑셀이 마지막으로 저장한 결과값을 보여준다 (다시 계산하지 않음).
class XlsxBook {
  XlsxBook(this.sheets);
  final List<XlsxSheet> sheets;

  static XlsxBook parse(Uint8List bytes) {
    final Archive zip;
    try {
      zip = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('엑셀 파일을 열 수 없어요. 옛날 형식(.xls)이거나 손상된 파일일 수 있어요.');
    }
    String? text(String path) {
      final f = zip.findFile(path);
      if (f == null) return null;
      return utf8.decode(f.content, allowMalformed: true);
    }

    final wb = text('xl/workbook.xml');
    if (wb == null) throw const FormatException('엑셀 통합문서가 아니에요.');
    final rels = <String, String>{};
    final relDoc = text('xl/_rels/workbook.xml.rels');
    if (relDoc != null) {
      for (final r in XmlDocument.parse(relDoc).findAllElements('Relationship')) {
        final t = r.getAttribute('Target') ?? '';
        rels[r.getAttribute('Id') ?? ''] = t.startsWith('/') ? t.substring(1) : p.posix.normalize(p.posix.join('xl', t));
      }
    }
    final date1904 = XmlDocument.parse(wb).findAllElements('workbookPr').any((e) => _truthy(e.getAttribute('date1904')));
    final strings = _sharedStrings(text('xl/sharedStrings.xml'));
    final styles = _Styles.parse(text('xl/styles.xml'));

    final sheets = <XlsxSheet>[];
    for (final s in XmlDocument.parse(wb).findAllElements('sheet')) {
      if ((s.getAttribute('state') ?? 'visible') != 'visible') continue;
      final rid = s.getAttribute('r:id') ?? s.attributes.where((a) => a.name.local == 'id').map((a) => a.value).firstOrNull ?? '';
      final path = rels[rid];
      final xml = path == null ? null : text(path);
      if (xml == null) continue;
      sheets.add(_sheet(s.getAttribute('name') ?? '시트', xml, strings, styles, date1904));
    }
    if (sheets.isEmpty) throw const FormatException('보여줄 시트가 없어요.');
    return XlsxBook(sheets);
  }

  static List<String> _sharedStrings(String? xml) {
    if (xml == null) return const [];
    return XmlDocument.parse(xml).findAllElements('si').map(_richText).toList();
  }

  static String _richText(XmlElement si) {
    // <t> 직접 또는 <r><t>…</t></r> 여러 개. 발음 표기(<rPh>)는 뺀다.
    final b = StringBuffer();
    for (final t in si.findAllElements('t')) {
      if (t.parentElement?.name.local == 'rPh') continue;
      b.write(t.innerText);
    }
    return b.toString();
  }

  static XlsxSheet _sheet(String name, String xml, List<String> strings, _Styles styles, bool date1904) {
    final doc = XmlDocument.parse(xml);
    final cells = <int, Map<int, XlsxCell>>{};
    final colWidths = <int, double>{};
    final hiddenCols = <int>{};
    final rowHeights = <int, double>{};
    final hiddenRows = <int>{};
    var maxRow = -1, maxCol = -1;

    final fmt = doc.findAllElements('sheetFormatPr').firstOrNull;
    final defW = double.tryParse(fmt?.getAttribute('defaultColWidth') ?? '') ??
        ((double.tryParse(fmt?.getAttribute('baseColWidth') ?? '') ?? 8) + 0.71);
    final defH = double.tryParse(fmt?.getAttribute('defaultRowHeight') ?? '') ?? 15;

    for (final c in doc.findAllElements('col')) {
      final min = int.tryParse(c.getAttribute('min') ?? '') ?? 1;
      final max = (int.tryParse(c.getAttribute('max') ?? '') ?? min).clamp(min, min + 16384);
      final w = double.tryParse(c.getAttribute('width') ?? '');
      final hidden = _truthy(c.getAttribute('hidden'));
      for (var i = min - 1; i < max && i < 16384; i++) {
        if (w != null) colWidths[i] = w;
        if (hidden) hiddenCols.add(i);
      }
    }

    var nextRow = 0;
    for (final r in doc.findAllElements('row')) {
      final ri = (int.tryParse(r.getAttribute('r') ?? '') ?? (nextRow + 1)) - 1;
      nextRow = ri + 1;
      final ht = double.tryParse(r.getAttribute('ht') ?? '');
      if (ht != null) rowHeights[ri] = ht;
      var autoHt = 0.0; // 높이가 안 적혀 있으면 글자 크기·줄 수로 어림
      if (_truthy(r.getAttribute('hidden'))) hiddenRows.add(ri);
      var nextCol = 0;
      for (final c in r.findElements('c')) {
        final ref = c.getAttribute('r');
        final ci = ref != null ? _colOf(ref) : nextCol;
        nextCol = ci + 1;
        final style = styles.xf(int.tryParse(c.getAttribute('s') ?? '') ?? 0);
        final t = c.getAttribute('t') ?? 'n';
        final v = c.findElements('v').firstOrNull?.innerText;
        String text;
        var numeric = false;
        switch (t) {
          case 's':
            final i = int.tryParse(v ?? '');
            text = i != null && i >= 0 && i < strings.length ? strings[i] : '';
          case 'inlineStr':
            final is_ = c.findElements('is').firstOrNull;
            text = is_ == null ? '' : _richText(is_);
          case 'b':
            text = v == '1' ? 'TRUE' : 'FALSE';
          case 'str':
          case 'e':
            text = v ?? '';
          default:
            final n = double.tryParse(v ?? '');
            if (n == null) {
              text = v ?? '';
            } else {
              text = formatNumber(n, style.numFmt, date1904: date1904);
              numeric = true;
            }
        }
        if (text.isEmpty && style.isPlain) continue;
        (cells[ri] ??= {})[ci] = XlsxCell(text, style, numeric);
        if (ht == null && text.isNotEmpty) {
          final lines = style.wrap ? '\n'.allMatches(text).length + 1 : 1;
          autoHt = autoHt < style.fontSize * 1.3 * lines ? style.fontSize * 1.3 * lines : autoHt;
        }
        if (ri > maxRow) maxRow = ri;
        if (ci > maxCol) maxCol = ci;
      }
      if (autoHt > defH) rowHeights[ri] = autoHt;
    }

    final merges = <XlsxMerge>[];
    for (final m in doc.findAllElements('mergeCell')) {
      final ref = m.getAttribute('ref') ?? '';
      final parts = ref.split(':');
      if (parts.length != 2) continue;
      final a = _cellRef(parts[0]), b = _cellRef(parts[1]);
      if (a == null || b == null) continue;
      merges.add(XlsxMerge(a.$1, a.$2, b.$1, b.$2));
      if (b.$1 > maxRow) maxRow = b.$1;
      if (b.$2 > maxCol) maxCol = b.$2;
    }

    return XlsxSheet(
      name: name,
      cells: cells,
      rows: maxRow + 1,
      cols: maxCol + 1,
      colWidths: colWidths,
      hiddenCols: hiddenCols,
      rowHeights: rowHeights,
      hiddenRows: hiddenRows,
      defaultColWidth: defW,
      defaultRowHeight: defH,
      merges: merges,
      showGrid: doc.findAllElements('sheetView').firstOrNull?.getAttribute('showGridLines') != '0',
    );
  }

  static bool _truthy(String? v) => v == '1' || v == 'true';

  static int _colOf(String ref) {
    var c = 0;
    for (final u in ref.toUpperCase().codeUnits) {
      if (u < 65 || u > 90) break;
      c = c * 26 + (u - 64);
    }
    return c - 1;
  }

  static (int, int)? _cellRef(String ref) {
    final m = RegExp(r'^\$?([A-Za-z]+)\$?(\d+)$').firstMatch(ref.trim());
    if (m == null) return null;
    return (int.parse(m.group(2)!) - 1, _colOf(m.group(1)!));
  }

  /// 0 → A, 26 → AA
  static String colName(int c) {
    var n = c + 1, s = '';
    while (n > 0) {
      final r = (n - 1) % 26;
      s = String.fromCharCode(65 + r) + s;
      n = (n - 1) ~/ 26;
    }
    return s;
  }

  // ── 숫자 표시 형식 ───────────────────────────────────────
  static const _builtin = {
    1: '0', 2: '0.00', 3: '#,##0', 4: '#,##0.00', 9: '0%', 10: '0.00%', 11: '0.00E+00',
    14: 'yyyy-mm-dd', 15: 'd-mmm-yy', 16: 'd-mmm', 17: 'mmm-yy', 18: 'h:mm AM/PM', 19: 'h:mm:ss AM/PM',
    20: 'h:mm', 21: 'h:mm:ss', 22: 'yyyy-mm-dd h:mm', 37: '#,##0 ;(#,##0)', 38: '#,##0 ;[Red](#,##0)',
    39: '#,##0.00;(#,##0.00)', 40: '#,##0.00;[Red](#,##0.00)', 45: 'mm:ss', 46: '[h]:mm:ss', 47: 'mm:ss.0', 49: '@',
  };

  static String builtinFormat(int id) => _builtin[id] ?? '';

  /// 엑셀 표시 형식 중 자주 쓰는 것만: 날짜·시간, %, 천 단위 쉼표, 소수 자리.
  static String formatNumber(double n, String format, {bool date1904 = false}) {
    var f = format.split(';').first;
    if (n < 0 && format.contains(';')) {
      f = format.split(';')[1];
      n = -n;
      final neg = _format(n, f, date1904);
      return f.contains('(') ? '($neg)' : (f.contains('-') ? neg : '-$neg');
    }
    return _format(n, f, date1904);
  }

  static String _format(double n, String f, bool date1904) {
    final clean = f.replaceAll(RegExp(r'"[^"]*"|\\.|\[[^\]]*\]|_.|\*.'), '');
    if (f.isEmpty || f.toLowerCase() == 'general' || f == '@') return _general(n);
    final lower = clean.toLowerCase();
    if (RegExp(r'[ymdhs]').hasMatch(lower) && !lower.contains('0') && !lower.contains('#')) {
      return _date(n, lower, date1904);
    }
    final literal = RegExp(r'"([^"]*)"').allMatches(f).map((m) => m.group(1)).join();
    final pct = clean.contains('%');
    final v = pct ? n * 100 : n;
    if (lower.contains('e+')) {
      final d = RegExp(r'\.(0+)').firstMatch(clean)?.group(1)?.length ?? 0;
      return v.toStringAsExponential(d).toUpperCase().replaceFirstMapped(RegExp(r'E([+-])(\d)$'), (m) => 'E${m[1]}0${m[2]}');
    }
    final decimals = RegExp(r'\.([0#]+)').firstMatch(clean)?.group(1)?.length ?? 0;
    final grouped = clean.contains(',');
    final pattern = '${grouped ? '#,##0' : '0'}${decimals > 0 ? '.${'0' * decimals}' : ''}';
    var s = NumberFormat(pattern, 'en_US').format(v);
    if (pct) s = '$s%';
    final prefix = f.startsWith('"') ? literal : '';
    final suffix = f.startsWith('"') ? '' : literal;
    final cur = RegExp(r'\[\$([^\]-]+)').firstMatch(f)?.group(1) ?? (f.contains('₩') ? '₩' : (f.contains(r'\$') || clean.contains(r'$') ? r'$' : ''));
    return '$cur$prefix$s$suffix';
  }

  static String _general(double n) {
    if (n == n.roundToDouble() && n.abs() < 1e15) return n.toInt().toString();
    var s = n.toStringAsPrecision(11);
    if (s.contains('e')) return s;
    if (s.contains('.')) s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    return s;
  }

  static String _date(double n, String f, bool date1904) {
    final base = date1904 ? DateTime.utc(1904, 1, 1) : DateTime.utc(1899, 12, 30);
    final ms = (n * 86400000).round();
    final d = base.add(Duration(milliseconds: ms));
    final hasDate = RegExp(r'[yd]').hasMatch(f) || (f.contains('m') && !RegExp(r'[hs]').hasMatch(f));
    final hasTime = RegExp(r'[hs]').hasMatch(f);
    final parts = <String>[];
    if (hasDate) {
      parts.add(f.contains('y') || !f.contains('d') || f.contains('m')
          ? '${d.year}-${_two(d.month)}-${_two(d.day)}'
          : '${d.month}/${d.day}');
    }
    if (hasTime) {
      if (f.startsWith('[h]')) {
        final total = (n * 24).floor();
        parts.add('$total:${_two(d.minute)}:${_two(d.second)}');
      } else {
        parts.add(f.contains('s') ? '${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)}' : '${_two(d.hour)}:${_two(d.minute)}');
      }
    }
    return parts.join(' ');
  }

  static String _two(int v) => v.toString().padLeft(2, '0');
}

class XlsxSheet {
  XlsxSheet({
    required this.name,
    required this.cells,
    required this.rows,
    required this.cols,
    required this.colWidths,
    required this.hiddenCols,
    required this.rowHeights,
    required this.hiddenRows,
    required this.defaultColWidth,
    required this.defaultRowHeight,
    required this.merges,
    required this.showGrid,
  });

  final String name;
  final Map<int, Map<int, XlsxCell>> cells;
  final int rows;
  final int cols;
  final Map<int, double> colWidths;
  final Set<int> hiddenCols;
  final Map<int, double> rowHeights;
  final Set<int> hiddenRows;
  final double defaultColWidth;
  final double defaultRowHeight;
  final List<XlsxMerge> merges;
  final bool showGrid;

  XlsxCell? cell(int r, int c) => cells[r]?[c];

  /// 화면 픽셀 (엑셀 100% 배율 기준)
  double colPx(int c) => hiddenCols.contains(c) ? 0 : ((colWidths[c] ?? defaultColWidth) * 7 + 5).roundToDouble();
  double rowPx(int r) => hiddenRows.contains(r) ? 0 : ((rowHeights[r] ?? defaultRowHeight) * 4 / 3).roundToDouble();
}

class XlsxMerge {
  const XlsxMerge(this.r1, this.c1, this.r2, this.c2);
  final int r1, c1, r2, c2;
  bool contains(int r, int c) => r >= r1 && r <= r2 && c >= c1 && c <= c2;
}

class XlsxCell {
  const XlsxCell(this.text, this.style, this.numeric);
  final String text;
  final XlsxStyle style;
  final bool numeric;
}

class XlsxStyle {
  const XlsxStyle({
    this.numFmt = '',
    this.bold = false,
    this.italic = false,
    this.fontSize = 11,
    this.color,
    this.fill,
    this.hAlign,
    this.vAlign,
    this.wrap = false,
    this.border = 0,
  });

  final String numFmt;
  final bool bold;
  final bool italic;
  final double fontSize;

  /// ARGB
  final int? color;
  final int? fill;

  /// left, center, right, …
  final String? hAlign;
  final String? vAlign;
  final bool wrap;

  /// 테두리 있는 변: 1 왼쪽, 2 오른쪽, 4 위, 8 아래
  final int border;

  bool get isPlain => fill == null && border == 0;
  static const plain = XlsxStyle();
}

class _Styles {
  _Styles(this._xfs);
  final List<XlsxStyle> _xfs;

  XlsxStyle xf(int i) => i >= 0 && i < _xfs.length ? _xfs[i] : XlsxStyle.plain;

  static _Styles parse(String? xml) {
    if (xml == null) return _Styles(const []);
    final doc = XmlDocument.parse(xml);
    final theme = _themeColors;
    int? color(XmlElement? e) {
      if (e == null) return null;
      final rgb = e.getAttribute('rgb');
      if (rgb != null && rgb.length >= 6) {
        final v = int.tryParse(rgb.length == 6 ? 'FF$rgb' : rgb, radix: 16);
        if (v != null) return v | 0xFF000000;
      }
      final t = int.tryParse(e.getAttribute('theme') ?? '');
      if (t != null && t < theme.length) {
        var c = theme[t];
        final tint = double.tryParse(e.getAttribute('tint') ?? '') ?? 0;
        if (tint != 0) c = _tint(c, tint);
        return c;
      }
      final idx = int.tryParse(e.getAttribute('indexed') ?? '');
      if (idx != null && idx < _indexed.length) return _indexed[idx];
      return null;
    }

    final numFmts = <int, String>{};
    for (final n in doc.findAllElements('numFmt')) {
      final id = int.tryParse(n.getAttribute('numFmtId') ?? '');
      if (id != null) numFmts[id] = n.getAttribute('formatCode') ?? '';
    }
    final fonts = doc.findAllElements('fonts').firstOrNull?.findElements('font').toList() ?? const [];
    final fills = doc.findAllElements('fills').firstOrNull?.findElements('fill').toList() ?? const [];
    final borders = doc.findAllElements('borders').firstOrNull?.findElements('border').toList() ?? const [];
    final xfs = <XlsxStyle>[];
    for (final x in doc.findAllElements('cellXfs').firstOrNull?.findElements('xf') ?? const <XmlElement>[]) {
      final nf = int.tryParse(x.getAttribute('numFmtId') ?? '') ?? 0;
      final fi = int.tryParse(x.getAttribute('fontId') ?? '') ?? 0;
      final fl = int.tryParse(x.getAttribute('fillId') ?? '') ?? 0;
      final bi = int.tryParse(x.getAttribute('borderId') ?? '') ?? 0;
      final font = fi < fonts.length ? fonts[fi] : null;
      final fill = fl < fills.length ? fills[fl].findElements('patternFill').firstOrNull : null;
      final al = x.findElements('alignment').firstOrNull;
      var border = 0;
      if (bi < borders.length) {
        const sides = {'left': 1, 'right': 2, 'top': 4, 'bottom': 8};
        for (final e in sides.entries) {
          final s = borders[bi].findElements(e.key).firstOrNull?.getAttribute('style');
          if (s != null && s != 'none') border |= e.value;
        }
      }
      final pattern = fill?.getAttribute('patternType');
      xfs.add(XlsxStyle(
        numFmt: numFmts[nf] ?? XlsxBook.builtinFormat(nf),
        bold: font?.findElements('b').any((e) => e.getAttribute('val') != '0') ?? false,
        italic: font?.findElements('i').any((e) => e.getAttribute('val') != '0') ?? false,
        fontSize: double.tryParse(font?.findElements('sz').firstOrNull?.getAttribute('val') ?? '') ?? 11,
        color: color(font?.findElements('color').firstOrNull),
        fill: pattern != null && pattern != 'none' ? color(fill!.findElements('fgColor').firstOrNull) : null,
        hAlign: al?.getAttribute('horizontal'),
        vAlign: al?.getAttribute('vertical'),
        wrap: al?.getAttribute('wrapText') == '1' || al?.getAttribute('wrapText') == 'true',
        border: border,
      ));
    }
    return _Styles(xfs);
  }

  // 기본 오피스 테마 색 (테마 파일은 읽지 않음): lt1, dk1, lt2, dk2, accent1..6
  static const _themeColors = [
    0xFFFFFFFF, 0xFF000000, 0xFFE7E6E6, 0xFF44546A, 0xFF4472C4, 0xFFED7D31,
    0xFFA5A5A5, 0xFFFFC000, 0xFF5B9BD5, 0xFF70AD47, 0xFF0563C1, 0xFF954F72,
  ];

  static int _tint(int argb, double tint) {
    int ch(int v) => (tint < 0 ? v * (1 + tint) : v + (255 - v) * tint).round().clamp(0, 255);
    return 0xFF000000 | (ch((argb >> 16) & 255) << 16) | (ch((argb >> 8) & 255) << 8) | ch(argb & 255);
  }

  static const _indexed = [
    0xFF000000, 0xFFFFFFFF, 0xFFFF0000, 0xFF00FF00, 0xFF0000FF, 0xFFFFFF00, 0xFFFF00FF, 0xFF00FFFF,
    0xFF000000, 0xFFFFFFFF, 0xFFFF0000, 0xFF00FF00, 0xFF0000FF, 0xFFFFFF00, 0xFFFF00FF, 0xFF00FFFF,
    0xFF800000, 0xFF008000, 0xFF000080, 0xFF808000, 0xFF800080, 0xFF008080, 0xFFC0C0C0, 0xFF808080,
    0xFF9999FF, 0xFF993366, 0xFFFFFFCC, 0xFFCCFFFF, 0xFF660066, 0xFFFF8080, 0xFF0066CC, 0xFFCCCCFF,
    0xFF000080, 0xFFFF00FF, 0xFFFFFF00, 0xFF00FFFF, 0xFF800080, 0xFF800000, 0xFF008080, 0xFF0000FF,
    0xFF00CCFF, 0xFFCCFFFF, 0xFFCCFFCC, 0xFFFFFF99, 0xFF99CCFF, 0xFFFF99CC, 0xFFCC99FF, 0xFFFFCC99,
    0xFF3366FF, 0xFF33CCCC, 0xFF99CC00, 0xFFFFCC00, 0xFFFF9900, 0xFFFF6600, 0xFF666699, 0xFF969696,
    0xFF003366, 0xFF339966, 0xFF003300, 0xFF333300, 0xFF993300, 0xFF993366, 0xFF333399, 0xFF333333,
  ];
}
