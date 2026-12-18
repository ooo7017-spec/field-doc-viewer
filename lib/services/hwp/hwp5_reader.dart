import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'aes128.dart';
import 'cfb.dart';
import 'hwp_doc.dart';
import 'hwp_password.dart';

/// 한글 5.0 (.hwp) 읽기. 공개된 "한글 문서 파일 형식 5.0" 문서를 따른다.
class Hwp5Reader {
  Hwp5Reader._(this._cfb, this._compressed, this._cipher);

  final CfbFile _cfb;
  final bool _compressed;

  /// 암호 건 문서면 스트림을 푸는 열쇠
  final HwpPasswordCipher? _cipher;

  final _charShapes = <_CharShape>[];
  final _paraShapes = <_ParaShape>[];
  final _fills = <int?>[];
  final _bins = <_Bin>[];
  double _pageWidth = 595, _marginL = 85, _marginR = 85;
  bool _pageSet = false;

  static const _tagBinData = 18, _tagBorderFill = 20, _tagCharShape = 21, _tagParaShape = 25;
  static const _tagParaHeader = 66, _tagParaText = 67, _tagParaCharShape = 68, _tagCtrlHeader = 71;
  static const _tagListHeader = 72, _tagPageDef = 73, _tagTable = 77, _tagPicture = 85;

  /// 암호가 걸린 한글 5.0 문서인지
  static bool isEncrypted(Uint8List bytes) {
    try {
      final head = CfbFile.parse(bytes).read('FileHeader');
      return head != null && head.length >= 40 && ByteData.sublistView(head).getUint32(36, Endian.little) & 2 != 0;
    } catch (_) {
      return false;
    }
  }

  /// 암호 건 문서는 [password]가 있어야 한다. 없으면 [HwpPasswordRequired], 틀리면 [HwpWrongPassword].
  static HwpDoc parse(Uint8List bytes, {String? password}) {
    final cfb = CfbFile.parse(bytes);
    final head = cfb.read('FileHeader');
    if (head == null || head.length < 40 || !latin1.decode(head.sublist(0, 17), allowInvalid: true).startsWith('HWP Document File')) {
      throw const FormatException('한글 문서가 아니에요.');
    }
    final hd = ByteData.sublistView(head);
    final flags = hd.getUint32(36, Endian.little);
    final encrypted = flags & 2 != 0;
    HwpPasswordCipher? cipher;
    if (encrypted) {
      // 한글 7.0(2007) 이후 방식(4)만 안다. 그보다 옛날 방식은 풀 수 없다.
      final ver = head.length >= 48 ? hd.getUint32(44, Endian.little) : 0;
      if (ver != 4) {
        throw const FormatException('아주 옛날 한글에서 건 암호라 풀 수 없어요. 한글에서 암호를 풀고 저장해 주세요.');
      }
      if (password == null) throw const HwpPasswordRequired();
      cipher = HwpPasswordCipher.fromPassword(password);
    }
    final distributed = flags & 4 != 0;
    final r = Hwp5Reader._(cfb, flags & 1 != 0, cipher);
    if (encrypted) r._checkPassword();
    r._docInfo();
    final blocks = <HwpBlock>[];
    final dir = distributed ? 'ViewText' : 'BodyText';
    for (var i = 0; cfb.has('$dir/Section$i'); i++) {
      final data = distributed ? r._distributed('$dir/Section$i') : r._stream('$dir/Section$i');
      blocks.addAll(r._paragraphs(_tree(_records(data))));
    }
    return HwpDoc(blocks: blocks, pageWidth: r._pageWidth, marginLeft: r._marginL, marginRight: r._marginR);
  }

  Uint8List _stream(String name) {
    var raw = _cfb.read(name);
    if (raw == null) return Uint8List(0);
    if (_cipher != null) raw = _cipher.decrypt(raw);
    return _compressed ? _inflate(raw) : raw;
  }

  /// 암호가 맞는지: 문서 정보(DocInfo)를 풀었을 때 압축이 제대로 풀리고
  /// 첫 기록이 "문서 속성"(태그 16)이면 맞은 것
  void _checkPassword() {
    final raw = _cfb.read('DocInfo');
    if (raw == null) throw const FormatException('한글 문서 정보가 없어요. 손상된 파일일 수 있어요.');
    var data = _cipher!.decrypt(raw);
    if (_compressed) {
      try {
        data = Uint8List.fromList(Inflate(data).getBytes());
      } catch (_) {
        throw const HwpWrongPassword();
      }
    }
    if (data.length < 4 || ByteData.sublistView(data).getUint32(0, Endian.little) & 0x3FF != 16) {
      throw const HwpWrongPassword();
    }
  }

  /// 배포용 문서: 첫 레코드(256바이트)에서 열쇠를 꺼내 나머지를 AES-128로 푼다.
  Uint8List _distributed(String name) {
    final raw = _cfb.read(name);
    if (raw == null || raw.length < 4 + 256) return Uint8List(0);
    final d = ByteData.sublistView(raw);
    final h = d.getUint32(0, Endian.little);
    if (h & 0x3FF != 28 || h >> 20 != 256) throw const FormatException('배포용 문서를 풀 수 없어요.');
    final data = Uint8List.sublistView(raw, 4, 260);
    final seed = ByteData.sublistView(data).getUint32(0, Endian.little);
    var state = seed;
    int rand() {
      state = (state * 214013 + 2531011) & 0xFFFFFFFF;
      return (state >> 16) & 0x7FFF;
    }

    final mask = Uint8List(256);
    for (var i = 0; i < 256;) {
      final fill = rand() & 0xFF;
      final times = (rand() & 0x0F) + 1;
      for (var t = 0; t < times && i < 256; t++) {
        mask[i++] = fill;
      }
    }
    final plain = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      plain[i] = data[i] ^ mask[i];
    }
    final off = (seed & 0xF) + 4;
    final key = Uint8List.sublistView(plain, off, off + 16);
    final body = Aes128(Uint8List.fromList(key)).decryptEcb(Uint8List.sublistView(raw, 260));
    return _compressed ? _inflate(body) : body;
  }

  static Uint8List _inflate(Uint8List raw) {
    try {
      return Uint8List.fromList(Inflate(raw).getBytes());
    } catch (_) {
      try {
        return Uint8List.fromList(const ZLibDecoder().decodeBytes(raw));
      } catch (_) {
        return raw;
      }
    }
  }

  // ── 레코드 ──────────────────────────────────────────────
  static List<_Rec> _records(Uint8List b) {
    final d = ByteData.sublistView(b);
    final out = <_Rec>[];
    var o = 0;
    while (o + 4 <= b.length) {
      final h = d.getUint32(o, Endian.little);
      o += 4;
      var size = h >> 20;
      if (size == 0xFFF) {
        if (o + 4 > b.length) break;
        size = d.getUint32(o, Endian.little);
        o += 4;
      }
      if (o + size > b.length) break;
      out.add(_Rec(h & 0x3FF, (h >> 10) & 0x3FF, Uint8List.sublistView(b, o, o + size)));
      o += size;
    }
    return out;
  }

  /// 단계(level)로 부모·자식 나무를 만든다. 맨 위 레코드 목록을 돌려준다.
  static List<_Rec> _tree(List<_Rec> recs) {
    final top = <_Rec>[];
    final stack = <_Rec>[];
    for (final r in recs) {
      while (stack.isNotEmpty && stack.last.level >= r.level) {
        stack.removeLast();
      }
      (stack.isEmpty ? top : stack.last.children).add(r);
      stack.add(r);
    }
    return top;
  }

  // ── 문서 정보 (글자·문단 모양, 채우기, 그림 목록) ─────────────────
  void _docInfo() {
    for (final r in _records(_stream('DocInfo'))) {
      final d = ByteData.sublistView(r.data);
      int u32(int o) => o + 4 <= r.data.length ? d.getUint32(o, Endian.little) : 0;
      int i32(int o) => o + 4 <= r.data.length ? d.getInt32(o, Endian.little) : 0;
      int u16(int o) => o + 2 <= r.data.length ? d.getUint16(o, Endian.little) : 0;
      switch (r.tag) {
        case _tagCharShape:
          final attr = u32(46);
          _charShapes.add(_CharShape(
            size: (i32(42) / 100).clamp(1, 400).toDouble(),
            italic: attr & 1 != 0,
            bold: attr & 2 != 0,
            underline: (attr >> 2) & 3 == 1,
            color: _rgb(u32(52)),
          ));
        case _tagParaShape:
          final attr = u32(0);
          final spacingType = attr & 3;
          final ls = i32(24);
          _paraShapes.add(_ParaShape(
            align: switch ((attr >> 2) & 7) {
              1 => HwpAlign.left,
              2 => HwpAlign.right,
              3 => HwpAlign.center,
              _ => HwpAlign.justify,
            },
            left: i32(4) / 200,
            indent: i32(12) / 200,
            top: i32(16) / 200,
            bottom: i32(20) / 200,
            lineHeight: spacingType == 0 && ls > 0 ? (ls / 100).clamp(0.8, 4).toDouble() : 1.6,
          ));
        case _tagBorderFill:
          final kind = u32(32);
          int? fill;
          if (kind & 1 != 0) {
            final c = u32(36);
            if (c & 0xFFFFFF != 0xFFFFFF && c >> 24 == 0) fill = _rgb(c);
          }
          _fills.add(fill);
        case _tagBinData:
          final prop = u16(0);
          final type = prop & 0xF;
          if (type == 1 && r.data.length >= 6) {
            final id = u16(2);
            final n = u16(4);
            final ext = String.fromCharCodes([for (var i = 0; i < n && 6 + i * 2 + 2 <= r.data.length; i++) u16(6 + i * 2)]);
            _bins.add(_Bin(id, ext.toLowerCase(), (prop >> 4) & 3));
          } else {
            _bins.add(_Bin(-1, '', 0));
          }
      }
    }
  }

  static int _rgb(int colorRef) =>
      0xFF000000 | ((colorRef & 0xFF) << 16) | (colorRef & 0xFF00) | ((colorRef >> 16) & 0xFF);

  // ── 본문 ────────────────────────────────────────────────
  List<HwpBlock> _paragraphs(List<_Rec> recs) {
    final out = <HwpBlock>[];
    for (final r in recs) {
      if (r.tag == _tagParaHeader) out.addAll(_paragraph(r));
    }
    return out;
  }

  static const _extended = {1, 2, 3, 11, 12, 14, 15, 16, 17, 18, 21, 22, 23};
  static const _inline = {4, 5, 6, 7, 8, 9, 19, 20};

  List<HwpBlock> _paragraph(_Rec p) {
    final d = ByteData.sublistView(p.data);
    final shapeId = p.data.length >= 10 ? d.getUint16(8, Endian.little) : 0;
    final ps = shapeId < _paraShapes.length ? _paraShapes[shapeId] : const _ParaShape();

    Uint8List? text;
    final charPos = <(int, int)>[];
    final ctrls = <_Rec>[];
    for (final c in p.children) {
      switch (c.tag) {
        case _tagParaText:
          text = c.data;
        case _tagParaCharShape:
          final cd = ByteData.sublistView(c.data);
          for (var o = 0; o + 8 <= c.data.length; o += 8) {
            charPos.add((cd.getUint32(o, Endian.little), cd.getUint32(o + 4, Endian.little)));
          }
        case _tagCtrlHeader:
          ctrls.add(c);
      }
    }

    // 글자: 위치(wchar 단위)와 함께 모은다
    final chars = StringBuffer();
    final positions = <int>[];
    if (text != null) {
      final td = ByteData.sublistView(text);
      final n = text.length ~/ 2;
      var i = 0;
      while (i < n) {
        final c = td.getUint16(i * 2, Endian.little);
        if (c < 32) {
          if (_extended.contains(c) || _inline.contains(c)) {
            if (c == 9) {
              chars.write('\t');
              positions.add(i);
            }
            i += 8;
            continue;
          }
          if (c == 10) {
            chars.write('\n');
            positions.add(i);
          } else if (c == 24) {
            chars.write('-');
            positions.add(i);
          } else if (c == 30 || c == 31) {
            chars.write(' ');
            positions.add(i);
          }
          i++;
          continue;
        }
        if (c < 0xE000 || c > 0xF8FF) {
          chars.writeCharCode(c);
          positions.add(i);
        }
        i++;
      }
    }

    // 글자 모양별로 나누기
    final s = chars.toString();
    final runs = <HwpRun>[];
    if (s.isNotEmpty) {
      var shapeIdx = 0;
      var start = 0;
      int shapeAt(int pos) {
        while (shapeIdx + 1 < charPos.length && charPos[shapeIdx + 1].$1 <= pos) {
          shapeIdx++;
        }
        return charPos.isEmpty ? 0 : charPos[shapeIdx].$2;
      }

      var cur = shapeAt(positions[0]);
      for (var k = 1; k <= s.length; k++) {
        final next = k < s.length ? shapeAt(positions[k]) : -1;
        if (next != cur) {
          runs.add(_run(s.substring(start, k), cur));
          start = k;
          cur = next;
        }
      }
    }
    final fallbackSize = runs.isEmpty
        ? (charPos.isNotEmpty && charPos.first.$2 < _charShapes.length ? _charShapes[charPos.first.$2].size : 10.0)
        : runs.first.size;

    final out = <HwpBlock>[];
    if (runs.isNotEmpty || ctrls.isEmpty) {
      out.add(HwpPara(
        runs.isEmpty ? [HwpRun('', size: fallbackSize)] : runs,
        align: ps.align,
        lineHeight: ps.lineHeight,
        spaceBefore: ps.top.clamp(0, 40).toDouble(),
        spaceAfter: ps.bottom.clamp(0, 40).toDouble(),
        indentLeft: ps.left.clamp(0, 200).toDouble(),
        firstLine: ps.indent.clamp(-100, 100).toDouble(),
      ));
    }
    for (final c in ctrls) {
      out.addAll(_control(c));
    }
    return out;
  }

  HwpRun _run(String text, int shape) {
    final cs = shape >= 0 && shape < _charShapes.length ? _charShapes[shape] : const _CharShape();
    return HwpRun(text, size: cs.size, bold: cs.bold, italic: cs.italic, underline: cs.underline, color: cs.color);
  }

  static int _id(String s) => (s.codeUnitAt(0) << 24) | (s.codeUnitAt(1) << 16) | (s.codeUnitAt(2) << 8) | s.codeUnitAt(3);
  static final _tbl = _id('tbl '), _gso = _id('gso '), _secd = _id('secd');
  static final _skip = {_id('head'), _id('foot'), _id('fn  '), _id('en  '), _id('tcmt')};

  List<HwpBlock> _control(_Rec c) {
    if (c.data.length < 4) return const [];
    final d = ByteData.sublistView(c.data);
    final id = d.getUint32(0, Endian.little);
    if (id == _secd) {
      _pageDef(c);
      return const [];
    }
    if (_skip.contains(id)) return const [];
    if (id == _tbl) return _table(c);
    if (id == _gso) {
      final out = <HwpBlock>[];
      final w = c.data.length >= 24 ? math.max(0, d.getInt32(16, Endian.little)) / 100 : 100.0;
      final h = c.data.length >= 24 ? math.max(0, d.getInt32(20, Endian.little)) / 100 : 100.0;
      final pic = _find(c, _tagPicture);
      if (pic != null && pic.data.length >= 73) {
        final bin = ByteData.sublistView(pic.data).getUint16(71, Endian.little);
        out.add(HwpImage(_image(bin), width: w, height: h));
      }
      // 글상자 안의 글
      out.addAll(_nestedParagraphs(c));
      return out;
    }
    return _nestedParagraphs(c);
  }

  /// 컨트롤 아래 어딘가에 있는 문단들 (글상자, 묶음 개체 등)
  List<HwpBlock> _nestedParagraphs(_Rec c) {
    final out = <HwpBlock>[];
    for (final ch in c.children) {
      if (ch.tag == _tagParaHeader) {
        out.addAll(_paragraph(ch));
      } else if (ch.tag != _tagCtrlHeader) {
        out.addAll(_nestedParagraphs(ch));
      }
    }
    return out;
  }

  static _Rec? _find(_Rec r, int tag) {
    for (final c in r.children) {
      if (c.tag == tag) return c;
      final f = _find(c, tag);
      if (f != null) return f;
    }
    return null;
  }

  void _pageDef(_Rec secd) {
    if (_pageSet) return;
    final pd = _find(secd, _tagPageDef);
    if (pd == null || pd.data.length < 40) return;
    final d = ByteData.sublistView(pd.data);
    var w = d.getUint32(0, Endian.little) / 100;
    final h = d.getUint32(4, Endian.little) / 100;
    final landscape = d.getUint32(36, Endian.little) & 1 != 0;
    if (landscape) w = h;
    if (w < 50) return;
    _pageWidth = w;
    _marginL = d.getUint32(8, Endian.little) / 100;
    _marginR = d.getUint32(12, Endian.little) / 100;
    _pageSet = true;
  }

  /// 표. 표 레코드 앞의 목록은 캡션이라 표 아래에 문단으로 붙인다.
  List<HwpBlock> _table(_Rec c) {
    var rows = 0, cols = 0;
    final cells = <HwpCell>[];
    final caption = <HwpBlock>[];
    var seenTable = false;
    var inCaption = false;
    _CellBuild? cur;
    void flush() {
      final b = cur;
      if (b != null) cells.add(b.build());
      cur = null;
    }

    for (final ch in c.children) {
      switch (ch.tag) {
        case _tagTable:
          seenTable = true;
          inCaption = false;
          if (ch.data.length >= 8) {
            final d = ByteData.sublistView(ch.data);
            rows = d.getUint16(4, Endian.little);
            cols = d.getUint16(6, Endian.little);
          }
        case _tagListHeader:
          flush();
          if (!seenTable) {
            inCaption = true;
            for (final p in ch.children) {
              if (p.tag == _tagParaHeader) caption.addAll(_paragraph(p));
            }
            continue;
          }
          final d = ByteData.sublistView(ch.data);
          int u16(int o) => o + 2 <= ch.data.length ? d.getUint16(o, Endian.little) : 0;
          int u32(int o) => o + 4 <= ch.data.length ? d.getUint32(o, Endian.little) : 0;
          int i32(int o) => o + 4 <= ch.data.length ? d.getInt32(o, Endian.little) : 0;
          final attr = u32(4);
          final bf = u16(32);
          cur = _CellBuild(
            col: u16(8),
            row: u16(10),
            colSpan: u16(12).clamp(1, 1000),
            rowSpan: u16(14).clamp(1, 1000),
            width: math.max(0, i32(16)) / 100,
            height: math.max(0, i32(20)) / 100,
            padding: [u16(24) / 100, u16(26) / 100, u16(28) / 100, u16(30) / 100],
            fill: bf >= 1 && bf <= _fills.length ? _fills[bf - 1] : null,
            vAlign: (attr >> 5) & 3,
          );
          // 문단이 LIST_HEADER 아래에 붙는 파일도 있다
          for (final p in ch.children) {
            if (p.tag == _tagParaHeader) cur!.blocks.addAll(_paragraph(p));
          }
        case _tagParaHeader:
          if (inCaption) {
            caption.addAll(_paragraph(ch));
          } else {
            cur?.blocks.addAll(_paragraph(ch));
          }
      }
    }
    flush();
    if (rows == 0) rows = cells.fold(0, (m, e) => e.row + e.rowSpan > m ? e.row + e.rowSpan : m);
    if (cols == 0) cols = cells.fold(0, (m, e) => e.col + e.colSpan > m ? e.col + e.colSpan : m);
    return [HwpTable(cells, rows: rows, cols: cols), ...caption];
  }

  Uint8List? _image(int binItem) {
    if (binItem < 1 || binItem > _bins.length) return null;
    final b = _bins[binItem - 1];
    if (b.id < 0 || !const {'png', 'jpg', 'jpeg', 'gif', 'bmp', 'webp'}.contains(b.ext)) return null;
    final name = 'BinData/BIN${b.id.toRadixString(16).toUpperCase().padLeft(4, '0')}.${b.ext}';
    var raw = _cfb.read(name);
    if (raw == null) {
      // 확장자 대소문자가 다른 경우
      final alt = _cfb.names.where((n) => n.toLowerCase() == name.toLowerCase()).firstOrNull;
      raw = alt == null ? null : _cfb.read(alt);
    }
    if (raw == null) return null;
    if (_cipher != null) raw = _cipher.decrypt(raw);
    final compress = b.compress == 1 || (b.compress == 0 && _compressed) || (_cipher != null && _compressed);
    if (!compress || _looksLikeImage(raw)) return raw;
    final out = _inflate(raw);
    return _looksLikeImage(out) ? out : raw;
  }

  static bool _looksLikeImage(Uint8List b) =>
      b.length > 4 &&
      ((b[0] == 0x89 && b[1] == 0x50) || (b[0] == 0xFF && b[1] == 0xD8) || (b[0] == 0x47 && b[1] == 0x49) || (b[0] == 0x42 && b[1] == 0x4D) || (b[0] == 0x52 && b[1] == 0x49));
}

class _Rec {
  _Rec(this.tag, this.level, this.data);
  final int tag, level;
  final Uint8List data;
  final children = <_Rec>[];
}

class _CharShape {
  const _CharShape({this.size = 10, this.bold = false, this.italic = false, this.underline = false, this.color = 0xFF000000});
  final double size;
  final bool bold, italic, underline;
  final int color;
}

class _ParaShape {
  const _ParaShape({this.align = HwpAlign.justify, this.left = 0, this.indent = 0, this.top = 0, this.bottom = 0, this.lineHeight = 1.6});
  final HwpAlign align;
  final double left, indent, top, bottom, lineHeight;
}

class _Bin {
  _Bin(this.id, this.ext, this.compress);
  final int id;
  final String ext;
  final int compress;
}

class _CellBuild {
  _CellBuild({
    required this.col,
    required this.row,
    required this.colSpan,
    required this.rowSpan,
    required this.width,
    required this.height,
    required this.padding,
    required this.fill,
    required this.vAlign,
  });
  final int col, row, colSpan, rowSpan, vAlign;
  final double width, height;
  final List<double> padding;
  final int? fill;
  final blocks = <HwpBlock>[];

  HwpCell build() => HwpCell(
        row: row,
        col: col,
        rowSpan: rowSpan,
        colSpan: colSpan,
        width: width,
        height: height,
        blocks: blocks,
        fill: fill,
        padding: padding,
        vAlign: vAlign,
      );
}
