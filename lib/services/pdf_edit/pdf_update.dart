import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'pdf_core.dart';
import 'pdf_file.dart';

/// 원본 PDF 끝에 바뀐 개체만 덧붙이는 증분 저장.
class PdfIncrementalUpdate {
  PdfIncrementalUpdate(this.file) : _next = file.nextObjectNumber;

  final PdfFile file;
  int _next;
  final Map<int, (int gen, Object? value)> _objects = {};

  /// 새 개체를 추가하고 참조를 돌려준다.
  PdfRef add(Object? value) {
    final r = PdfRef(_next++);
    _objects[r.num] = (0, value);
    return r;
  }

  /// 원본 개체를 새 값으로 바꾼다 (같은 번호로 다시 씀).
  void replace(PdfRef ref, Object? value) => _objects[ref.num] = (ref.gen, value);

  /// 압축된 스트림 개체
  static PdfStream compressed(PdfDict dict, Uint8List data) =>
      PdfStream({...dict, 'Filter': const PdfName('FlateDecode')}, Uint8List.fromList(const ZLibEncoder().encode(data)));

  Uint8List save() {
    final src = file.bytes;
    final out = BytesBuilder(copy: false)..add(src);
    if (src.isNotEmpty && src.last != 0x0A && src.last != 0x0D) out.addByte(0x0A);
    final offsets = <int, (int offset, int gen)>{};
    final nums = _objects.keys.toList()..sort();
    for (final n in nums) {
      final (gen, v) = _objects[n]!;
      offsets[n] = (out.length, gen);
      out.add(latin1.encode('$n $gen obj\n'));
      PdfSerializer.write(out, v);
      out.add(latin1.encode('\nendobj\n'));
    }

    final trailer = <String, Object?>{};
    for (final k in ['Root', 'Info', 'ID']) {
      if (file.trailer.containsKey(k)) trailer[k] = file.trailer[k];
    }
    final useStream = file.lastXrefIsStream || file.rebuilt;
    if (!file.rebuilt) trailer['Prev'] = file.startXref;

    if (!useStream) {
      trailer['Size'] = _next;
      final xrefAt = out.length;
      final sb = StringBuffer('xref\n');
      // 연속된 번호끼리 묶어서
      var i = 0;
      while (i < nums.length) {
        var j = i;
        while (j + 1 < nums.length && nums[j + 1] == nums[j] + 1) {
          j++;
        }
        sb.write('${nums[i]} ${j - i + 1}\n');
        for (var k = i; k <= j; k++) {
          final (o, g) = offsets[nums[k]]!;
          sb.write('${o.toString().padLeft(10, '0')} ${g.toString().padLeft(5, '0')} n\r\n');
        }
        i = j + 1;
      }
      sb.write('trailer\n');
      out.add(latin1.encode(sb.toString()));
      PdfSerializer.write(out, trailer);
      out.add(latin1.encode('\nstartxref\n$xrefAt\n%%EOF\n'));
      return out.toBytes();
    }

    // 상호참조 스트림 (원본이 스트림이었거나, 상호참조를 다시 만든 경우)
    final xrefNum = _next++;
    final xrefAt = out.length;
    final entries = <int, List<int>>{}; // num → [type, f2, f3]
    if (file.rebuilt) {
      entries[0] = [0, 0, 0xFFFF];
      file.xref.forEach((n, e) {
        if (e.offset != null && e.offset! >= 0) {
          entries[n] = [1, e.offset!, e.gen];
        } else if (e.stream != null) {
          entries[n] = [2, e.stream!, e.index!];
        }
      });
    }
    offsets.forEach((n, v) => entries[n] = [1, v.$1, v.$2]);
    entries[xrefNum] = [1, xrefAt, 0];
    final keys = entries.keys.toList()..sort();
    final index = <int>[];
    final data = BytesBuilder();
    var i = 0;
    while (i < keys.length) {
      var j = i;
      while (j + 1 < keys.length && keys[j + 1] == keys[j] + 1) {
        j++;
      }
      index
        ..add(keys[i])
        ..add(j - i + 1);
      for (var k = i; k <= j; k++) {
        final e = entries[keys[k]]!;
        data.addByte(e[0]);
        for (var s = 24; s >= 0; s -= 8) {
          data.addByte((e[1] >> s) & 0xFF);
        }
        data
          ..addByte((e[2] >> 8) & 0xFF)
          ..addByte(e[2] & 0xFF);
      }
      i = j + 1;
    }
    final dict = <String, Object?>{
      'Type': const PdfName('XRef'),
      ...trailer,
      'Size': _next,
      'W': [1, 4, 2],
      'Index': index,
    };
    out.add(latin1.encode('$xrefNum 0 obj\n'));
    PdfSerializer.write(out, PdfStream(dict, data.toBytes()));
    out.add(latin1.encode('\nendobj\nstartxref\n$xrefAt\n%%EOF\n'));
    return out.toBytes();
  }
}

/// 다른 PDF(덧그림 PDF)의 개체를 대상 파일로 옮겨 심는다. 번호는 새로 매긴다.
class PdfObjectCopier {
  PdfObjectCopier(this.from, this.update);
  final PdfFile from;
  final PdfIncrementalUpdate update;
  final Map<int, PdfRef> _map = {};

  Object? copy(Object? v) {
    if (v is PdfRef) {
      final done = _map[v.num];
      if (done != null) return done;
      // 먼저 자리를 잡아 순환 참조도 처리
      final r = update.add(null);
      _map[v.num] = r;
      update.replace(r, copy(from.resolve(v)));
      return r;
    }
    if (v is PdfStream) {
      return PdfStream({for (final e in v.dict.entries) if (e.key != 'Length') e.key: copy(e.value)}, v.raw);
    }
    if (v is Map<String, Object?>) return {for (final e in v.entries) e.key: copy(e.value)};
    if (v is List) return [for (final e in v) copy(e)];
    return v;
  }
}

/// 덧그림 PDF의 페이지 하나를 Form XObject(그림 묶음)로 만들기 위한 재료
class OverlayPage {
  OverlayPage(this.content, this.resources, this.width, this.height);
  final Uint8List content;
  final Object? resources;
  final double width;
  final double height;

  static List<OverlayPage> read(PdfFile f) => [
        for (final p in f.pages())
          OverlayPage(_contentOf(f, p.dict), p.resources, p.width, p.height),
      ];

  static Uint8List _contentOf(PdfFile f, PdfDict page) {
    final c = f.resolve(page['Contents']);
    final list = c is List ? c : [page['Contents']];
    final out = BytesBuilder();
    for (final s in list) {
      final st = f.resolve(s);
      if (st is PdfStream) {
        out
          ..add(f.decodeStream(st))
          ..addByte(0x0A);
      }
    }
    return out.toBytes();
  }

  /// 대상 파일에 그림 묶음으로 넣는다.
  PdfRef addAsForm(PdfObjectCopier copier, {List<double>? matrix}) {
    final res = copier.copy(resources);
    return copier.update.add(PdfIncrementalUpdate.compressed({
      'Type': const PdfName('XObject'),
      'Subtype': const PdfName('Form'),
      'BBox': [0, 0, width, height],
      'Matrix': ?matrix,
      'Resources': res ?? <String, Object?>{},
    }, content));
  }
}

/// 원본 페이지 위에 그림 묶음을 얹고, 주석을 더한다.
void stampPage(
  PdfIncrementalUpdate up,
  PdfPageInfo page,
  PdfRef form,
  List<PdfRef> annots,
) {
  final f = up.file;
  final d = {...page.dict};
  // 자원: 페이지에 적용되는 자원 사전을 복사하고 그림 이름을 더함
  final res = {...?f.dict(page.resources)};
  final xo = {...?f.dict(res['XObject'])};
  var name = 'FdvMemo';
  var n = 1;
  while (xo.containsKey('$name$n')) {
    n++;
  }
  name = '$name$n';
  xo[name] = form;
  res['XObject'] = xo;
  d['Resources'] = res;

  // 내용: 원본을 q … Q 로 감싸서 원본의 그래픽 상태가 메모에 번지지 않게
  final m = page.visualToPage.map(PdfSerializer.number).join(' ');
  final pre = up.add(PdfStream({}, Uint8List.fromList(latin1.encode('q\n'))));
  final post = up.add(PdfStream({}, Uint8List.fromList(latin1.encode('\nQ\nq $m cm /$name Do Q\n'))));
  final c = f.resolve(d['Contents']);
  final original = c is List ? c : (d['Contents'] == null ? const [] : [d['Contents']]);
  d['Contents'] = [pre, ...original, post];

  if (annots.isNotEmpty) {
    final a = f.resolve(d['Annots']);
    d['Annots'] = [...(a is List ? a : const []), ...annots];
  }
  up.replace(page.ref, d);
}
