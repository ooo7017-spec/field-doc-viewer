import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'pdf_core.dart';

/// 상호참조표 항목: 파일 위치(offset) 또는 개체 묶음(object stream) 안의 순번
class XrefEntry {
  XrefEntry.offset(this.offset, this.gen)
      : stream = null,
        index = null;
  XrefEntry.inStream(this.stream, this.index)
      : offset = null,
        gen = 0;
  final int? offset;
  final int gen;
  final int? stream;
  final int? index;
}

class PdfEncryptedException implements Exception {
  @override
  String toString() => '암호가 걸린 PDF예요';
}

/// 페이지 하나의 정보 (상속 속성까지 풀어서)
class PdfPageInfo {
  PdfPageInfo(this.ref, this.dict, this.mediaBox, this.cropBox, this.rotate, this.resources);
  final PdfRef ref;
  final PdfDict dict;
  final List<double> mediaBox;

  /// 보이는 영역 (CropBox, 없으면 MediaBox)
  final List<double> cropBox;

  /// 0, 90, 180, 270 (시계 방향)
  final int rotate;

  /// 페이지에 적용되는 자원 사전 (직접 사전이거나 참조, 없으면 null)
  final Object? resources;

  double get width => cropBox[2] - cropBox[0];
  double get height => cropBox[3] - cropBox[1];

  /// 화면에 보이는 방향의 크기
  ({double w, double h}) get visualSize => rotate % 180 == 0 ? (w: width, h: height) : (w: height, h: width);

  /// 화면 방향 좌표(왼쪽 아래 원점, 보이는 크기) → 페이지 좌표 변환 [a b c d e f]
  List<double> get visualToPage {
    final x0 = cropBox[0], y0 = cropBox[1], w = width, h = height;
    return switch (rotate) {
      90 => [0, 1, -1, 0, x0 + w, y0],
      180 => [-1, 0, 0, -1, x0 + w, y0 + h],
      270 => [0, -1, 1, 0, x0, y0 + h],
      _ => [1, 0, 0, 1, x0, y0],
    };
  }
}

/// 읽어 들인 PDF 파일.
class PdfFile {
  PdfFile._(this.bytes);

  final Uint8List bytes;
  final Map<int, XrefEntry> xref = {};
  PdfDict trailer = {};

  /// 마지막 상호참조가 표(xref)였는지, 스트림이었는지
  bool lastXrefIsStream = false;

  /// 마지막 상호참조 위치 (startxref)
  int startXref = 0;

  /// 상호참조가 깨져서 파일을 훑어 다시 만들었는지
  bool rebuilt = false;

  final Map<int, Object?> _cache = {};
  final Map<int, List<(int, int)>> _objStmIndex = {};

  static PdfFile parse(Uint8List bytes) {
    final f = PdfFile._(bytes);
    try {
      f._loadXref();
      if (f.trailer['Root'] is! PdfRef) throw PdfFormatException('Root 없음');
      f.resolve(f.trailer['Root']);
    } catch (_) {
      f._rebuild();
    }
    if (f.trailer.containsKey('Encrypt')) throw PdfEncryptedException();
    return f;
  }

  int get maxObjectNumber => xref.keys.fold(0, (a, b) => a > b ? a : b);

  /// 새 개체 번호를 시작할 값
  int get nextObjectNumber {
    final size = trailer['Size'];
    final m = maxObjectNumber + 1;
    return size is int && size > m ? size : m;
  }

  // ── 상호참조 읽기 ──

  void _loadXref() {
    final key = latin1.encode('startxref');
    var at = -1;
    for (var i = bytes.length - key.length; i >= 0 && i >= bytes.length - 4096; i--) {
      var ok = true;
      for (var k = 0; k < key.length; k++) {
        if (bytes[i + k] != key[k]) {
          ok = false;
          break;
        }
      }
      if (ok) {
        at = i;
        break;
      }
    }
    if (at < 0) throw PdfFormatException('startxref 없음');
    final p = PdfParser(bytes, at + key.length);
    final off = p.readObject();
    if (off is! int) throw PdfFormatException('startxref 값');
    startXref = off;
    final seen = <int>{};
    int? next = off;
    var first = true;
    while (next != null && seen.add(next)) {
      final (t, isStream) = _readXrefSection(next);
      if (first) {
        trailer = t;
        lastXrefIsStream = isStream;
        first = false;
      }
      // 혼합형: 표 옆에 스트림이 하나 더 있음
      final stm = t['XRefStm'];
      if (stm is int && seen.add(stm)) _readXrefSection(stm);
      final prev = t['Prev'];
      next = prev is int ? prev : null;
    }
  }

  (PdfDict, bool) _readXrefSection(int offset) {
    final p = PdfParser(bytes, offset);
    p.skipWs();
    if (_matches(p.pos, 'xref')) {
      p.pos += 4;
      while (true) {
        p.skipWs();
        if (_matches(p.pos, 'trailer')) {
          p.pos += 7;
          final t = p.readObject();
          if (t is! PdfDict) throw PdfFormatException('trailer');
          return (t, false);
        }
        final start = p.readObject();
        final count = p.readObject();
        if (start is! int || count is! int) throw PdfFormatException('xref 구역');
        for (var i = 0; i < count; i++) {
          final o = p.readObject();
          final g = p.readObject();
          p.skipWs();
          final type = p.pos < bytes.length ? bytes[p.pos] : 0;
          p.pos++;
          final num = start + i;
          if (o is! int || g is! int) throw PdfFormatException('xref 항목');
          if (xref.containsKey(num)) continue; // 새것이 먼저
          if (type == 0x6E && o > 0) {
            xref[num] = XrefEntry.offset(o, g);
          } else if (type == 0x66) {
            // 빈 번호: 앞선(오래된) 구역에 있어도 쓰지 않게 표시
            xref[num] = XrefEntry.offset(-1, g);
          }
        }
      }
    }
    // 상호참조 스트림
    final obj = p.readIndirect((l) => l is int ? l : null);
    final s = obj.value;
    if (s is! PdfStream || (s.dict['Type'] as PdfName?)?.name != 'XRef') {
      throw PdfFormatException('상호참조 스트림 아님');
    }
    final data = decodeStream(s);
    final w = (s.dict['W'] as List).cast<int>();
    final size = s.dict['Size'] as int;
    final index = (s.dict['Index'] as List?)?.cast<int>() ?? [0, size];
    final rowLen = w.fold(0, (a, b) => a + b);
    var pos = 0;
    int field(int k, int def) {
      if (w[k] == 0) return def;
      var v = 0;
      for (var i = 0; i < w[k]; i++) {
        v = (v << 8) | data[pos++];
      }
      return v;
    }

    for (var i = 0; i + 1 < index.length; i += 2) {
      for (var j = 0; j < index[i + 1]; j++) {
        if (pos + rowLen > data.length) break;
        final num = index[i] + j;
        final type = field(0, 1);
        final f2 = field(1, 0);
        final f3 = field(2, 0);
        if (xref.containsKey(num)) continue;
        if (type == 1) {
          xref[num] = XrefEntry.offset(f2, f3);
        } else if (type == 2) {
          xref[num] = XrefEntry.inStream(f2, f3);
        } else {
          xref[num] = XrefEntry.offset(-1, f3);
        }
      }
    }
    return (s.dict, true);
  }

  bool _matches(int at, String s) {
    if (at + s.length > bytes.length) return false;
    for (var i = 0; i < s.length; i++) {
      if (bytes[at + i] != s.codeUnitAt(i)) return false;
    }
    return true;
  }

  /// 상호참조가 깨진 파일: "N G obj"를 처음부터 훑어서 다시 만든다.
  void _rebuild() {
    rebuilt = true;
    xref.clear();
    _cache.clear();
    trailer = {};
    final re = RegExp(r'(\d+)\s+(\d+)\s+obj\b');
    final text = latin1.decode(bytes);
    for (final m in re.allMatches(text)) {
      if (m.start > 0 && !_isWsOrDelim(bytes[m.start - 1])) continue;
      xref[int.parse(m.group(1)!)] = XrefEntry.offset(m.start, int.parse(m.group(2)!));
    }
    // 개체 묶음 안의 개체와 trailer 후보
    for (final num in xref.keys.toList()) {
      Object? v;
      try {
        v = resolve(PdfRef(num, xref[num]!.gen));
      } catch (_) {
        continue;
      }
      if (v is PdfStream) {
        final type = (v.dict['Type'] as PdfName?)?.name;
        if (type == 'ObjStm') {
          try {
            final idx = _objStm(num);
            for (var i = 0; i < idx.length; i++) {
              xref.putIfAbsent(idx[i].$1, () => XrefEntry.inStream(num, i));
            }
          } catch (_) {}
        } else if (type == 'XRef' && v.dict['Root'] != null) {
          trailer = {...v.dict};
        }
      }
    }
    for (final m in RegExp(r'trailer\s*<<').allMatches(text)) {
      try {
        final t = PdfParser(bytes, m.start + 7).readObject();
        if (t is PdfDict && t['Root'] != null) trailer = {...trailer, ...t};
      } catch (_) {}
    }
    if (trailer['Root'] == null) {
      // Catalog 찾기
      for (final num in xref.keys) {
        try {
          final v = resolve(PdfRef(num, xref[num]!.gen));
          if (v is PdfDict && (v['Type'] as PdfName?)?.name == 'Catalog') {
            trailer['Root'] = PdfRef(num, xref[num]!.gen);
            break;
          }
        } catch (_) {}
      }
    }
    if (trailer['Root'] == null) throw PdfFormatException('문서 시작(Root)을 찾지 못함');
    for (final k in ['Prev', 'XRefStm', 'Type', 'W', 'Index', 'Filter', 'DecodeParms', 'Length']) {
      trailer.remove(k);
    }
    trailer['Size'] = maxObjectNumber + 1;
  }

  static bool _isWsOrDelim(int c) => c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32 || c == 0x3E || c == 0x5D || c == 0x29;

  // ── 개체 읽기 ──

  /// 참조면 실제 개체로, 아니면 그대로.
  Object? resolve(Object? v) {
    if (v is! PdfRef) return v;
    if (_cache.containsKey(v.num)) return _cache[v.num];
    _cache[v.num] = null; // 순환 방지
    final e = xref[v.num];
    Object? out;
    if (e == null || (e.offset != null && e.offset! < 0)) {
      out = null;
    } else if (e.offset != null) {
      final p = PdfParser(bytes, e.offset!);
      out = p.readIndirect((l) {
        final r = l is PdfRef ? resolve(l) : l;
        return r is int ? r : null;
      }).value;
    } else {
      final idx = _objStm(e.stream!);
      final s = resolve(PdfRef(e.stream!)) as PdfStream;
      final data = decodeStream(s);
      final first = s.dict['First'] as int;
      final entry = e.index! < idx.length && idx[e.index!].$1 == v.num ? idx[e.index!] : idx.firstWhere((x) => x.$1 == v.num);
      out = PdfParser(data, first + entry.$2).readObject();
    }
    _cache[v.num] = out;
    return out;
  }

  PdfDict? dict(Object? v) {
    final r = resolve(v);
    return r is PdfDict ? r : (r is PdfStream ? r.dict : null);
  }

  List<(int, int)> _objStm(int num) {
    final c = _objStmIndex[num];
    if (c != null) return c;
    final s = resolve(PdfRef(num));
    if (s is! PdfStream) throw PdfFormatException('개체 묶음 $num');
    final data = decodeStream(s);
    final n = s.dict['N'] as int;
    final p = PdfParser(data);
    final out = <(int, int)>[];
    for (var i = 0; i < n; i++) {
      out.add((p.readObject() as int, p.readObject() as int));
    }
    return _objStmIndex[num] = out;
  }

  /// 스트림 내용 풀기 (FlateDecode·예측자만. 다른 압축은 지원 안 함)
  Uint8List decodeStream(PdfStream s) {
    var data = s.raw;
    final f = resolve(s.dict['Filter']);
    final filters = f == null ? const [] : (f is List ? f.map(resolve).toList() : [f]);
    final p = resolve(s.dict['DecodeParms']);
    final parms = p is List ? p.map(resolve).toList() : [p];
    for (var i = 0; i < filters.length; i++) {
      final name = (filters[i] as PdfName).name;
      if (name != 'FlateDecode' && name != 'Fl') throw PdfFormatException('지원 안 하는 압축 $name');
      data = inflate(data);
      final dp = i < parms.length ? parms[i] : null;
      if (dp is PdfDict) data = _unpredict(data, dp);
    }
    return data;
  }

  static Uint8List inflate(Uint8List data) {
    try {
      return Uint8List.fromList(const ZLibDecoder().decodeBytes(data));
    } catch (_) {
      // zlib 머리 없이 압축된 경우
      return Uint8List.fromList(Inflate(data.length > 2 ? data.sublist(2) : data).getBytes());
    }
  }

  static Uint8List _unpredict(Uint8List data, PdfDict dp) {
    final predictor = dp['Predictor'] is int ? dp['Predictor'] as int : 1;
    if (predictor < 10) return data;
    final colors = dp['Colors'] is int ? dp['Colors'] as int : 1;
    final bpc = dp['BitsPerComponent'] is int ? dp['BitsPerComponent'] as int : 8;
    final columns = dp['Columns'] is int ? dp['Columns'] as int : 1;
    final bpp = (colors * bpc + 7) ~/ 8;
    final rowLen = (colors * bpc * columns + 7) ~/ 8;
    final out = BytesBuilder();
    var prev = Uint8List(rowLen);
    for (var pos = 0; pos < data.length; pos += rowLen + 1) {
      final type = data[pos];
      final row = Uint8List(rowLen);
      for (var i = 0; i < rowLen && pos + 1 + i < data.length; i++) {
        final raw = data[pos + 1 + i];
        final left = i >= bpp ? row[i - bpp] : 0;
        final up = prev[i];
        final upLeft = i >= bpp ? prev[i - bpp] : 0;
        row[i] = switch (type) {
          1 => raw + left,
          2 => raw + up,
          3 => raw + ((left + up) >> 1),
          4 => raw + _paeth(left, up, upLeft),
          _ => raw,
        } & 0xFF;
      }
      out.add(row);
      prev = row;
    }
    return out.toBytes();
  }

  static int _paeth(int a, int b, int c) {
    final p = a + b - c;
    final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
    if (pa <= pb && pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
  }

  // ── 페이지 ──

  List<PdfPageInfo> pages() {
    final root = dict(trailer['Root']);
    final out = <PdfPageInfo>[];
    final seen = <int>{};
    void walk(Object? node, PdfDict inherited) {
      if (node is PdfRef && !seen.add(node.num)) return;
      final d = dict(node);
      if (d == null) return;
      final inh = {...inherited};
      for (final k in ['Resources', 'MediaBox', 'CropBox', 'Rotate']) {
        if (d.containsKey(k)) inh[k] = d[k];
      }
      final type = (resolve(d['Type']) as PdfName?)?.name;
      final kids = resolve(d['Kids']);
      if (type == 'Pages' || (type == null && kids is List)) {
        if (kids is List) {
          for (final k in kids) {
            walk(k, inh);
          }
        }
        return;
      }
      if (node is! PdfRef) return; // 페이지는 항상 간접 개체여야 바꿔 쓸 수 있다
      final media = _box(inh['MediaBox']) ?? [0, 0, 612, 792];
      var crop = _box(inh['CropBox']) ?? media;
      // 보이는 영역은 MediaBox 안쪽만
      crop = [
        crop[0] < media[0] ? media[0] : crop[0],
        crop[1] < media[1] ? media[1] : crop[1],
        crop[2] > media[2] ? media[2] : crop[2],
        crop[3] > media[3] ? media[3] : crop[3],
      ];
      if (crop[2] <= crop[0] || crop[3] <= crop[1]) crop = media;
      final r = resolve(inh['Rotate']);
      var rot = r is num ? r.toInt() % 360 : 0;
      if (rot < 0) rot += 360;
      rot = (rot ~/ 90) * 90;
      out.add(PdfPageInfo(node, d, media, crop, rot, inh['Resources']));
    }

    walk(root?['Pages'], {});
    return out;
  }

  List<double>? _box(Object? v) {
    final a = resolve(v);
    if (a is! List || a.length < 4) return null;
    final n = a.map((e) => (resolve(e) as num?)?.toDouble() ?? 0).toList();
    return [
      n[0] < n[2] ? n[0] : n[2],
      n[1] < n[3] ? n[1] : n[3],
      n[0] < n[2] ? n[2] : n[0],
      n[1] < n[3] ? n[3] : n[1],
    ];
  }
}
