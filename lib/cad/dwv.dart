import 'dart:convert';
import 'dart:typed_data';

/// 도면 자료(DWV). 네이티브 읽기 부품(native/dwgview.c)이 만든 이진 자료를 읽어 둔 것.
///
/// 앱의 그리기 부분은 이 형식만 안다. 그래서 DWG 읽기 엔진(지금은 LibreDWG)을
/// 다른 것으로 바꿔도 이 형식만 맞추면 화면 쪽은 그대로 쓸 수 있다.
class DwvDrawing {
  DwvDrawing(this.layers, this.blocks, this.layouts);

  final List<DwvLayer> layers;
  final List<DwvBlock> blocks;
  final List<DwvLayout> layouts;

  int get modelBlock {
    final i = blocks.indexWhere((b) => b.isModel);
    return i < 0 ? 0 : i;
  }

  /// 외부참조 블록들 (블록 번호 → 경로)
  Map<int, String> get xrefs => {
        for (var i = 0; i < blocks.length; i++)
          if (blocks[i].isXref && blocks[i].xrefPath.isNotEmpty) i: blocks[i].xrefPath,
      };

  static DwvDrawing parse(Uint8List bytes) => _Reader(bytes).drawing();
}

class DwvLayer {
  DwvLayer(this.name, this.color, this.flags);
  final String name;

  /// 0xFF000000|RGB, 또는 2(전경색)
  final int color;
  final int flags;
  bool get off => flags & 1 != 0;
  bool get frozen => flags & 2 != 0;
  bool get hidden => off || frozen;
}

class DwvBlock {
  DwvBlock(this.name, this.flags, this.xrefPath, this.baseX, this.baseY, this.entities);
  final String name;
  final int flags;
  final String xrefPath;
  final double baseX, baseY;
  final List<DwvEntity> entities;
  bool get isXref => flags & 1 != 0;
  bool get isModel => flags & 2 != 0;
}

class DwvLayout {
  DwvLayout(this.name, this.tabOrder, this.block, this.limits, this.extents, this.paperW, this.paperH);
  final String name;
  final int tabOrder;
  final int block;
  final List<double> limits; // minx, miny, maxx, maxy
  final List<double> extents;
  final double paperW, paperH;
}

/// 색 값: 0 블록 따름, 1 레이어 따름, 2 전경색, 그 밖 0xFF000000|RGB
abstract class DwvEntity {
  DwvEntity(this.layer, this.color);
  final int layer;
  final int color;
}

/// 꺾은선. pts = [x0, y0, x1, y1, ...]
class DwvPolyline extends DwvEntity {
  DwvPolyline(super.layer, super.color, this.closed, this.pts);
  final bool closed;
  final Float64List pts;
}

/// 볼록값이 있는 꺾은선. pts = [x, y, bulge, ...]
class DwvBulgePolyline extends DwvEntity {
  DwvBulgePolyline(super.layer, super.color, this.closed, this.pts);
  final bool closed;
  final Float64List pts;
}

class DwvArc extends DwvEntity {
  DwvArc(super.layer, super.color, this.cx, this.cy, this.r, this.start, this.sweep);
  final double cx, cy, r, start, sweep;
}

/// 채움. 고리들을 짝홀 규칙으로
class DwvFill extends DwvEntity {
  DwvFill(super.layer, super.color, this.rings);
  final List<Float64List> rings;
}

/// 해치 무늬 선분. [x1, y1, x2, y2, ...]
class DwvSegments extends DwvEntity {
  DwvSegments(super.layer, super.color, this.segs);
  final Float64List segs;
}

class DwvText extends DwvEntity {
  DwvText(super.layer, super.color, this.x, this.y, this.ax, this.ay, this.height, this.rotation,
      this.widthFactor, this.hAlign, this.vAlign, this.text);
  final double x, y, ax, ay, height, rotation, widthFactor;
  final int hAlign, vAlign;
  final String text;
}

class DwvMText extends DwvEntity {
  DwvMText(super.layer, super.color, this.x, this.y, this.height, this.width, this.rotation,
      this.lineSpacing, this.attachment, this.text);
  final double x, y, height, width, rotation, lineSpacing;
  /// 1~9 맞춤. 0x80 비트는 세로 쓰기 표시라 [anchor]/[vertical]로 읽는다.
  final int attachment;
  final String text;
  int get anchor => (attachment & 0x7F).clamp(1, 9);
  bool get vertical => attachment & 0x80 != 0;
}

class DwvInsert extends DwvEntity {
  DwvInsert(super.layer, super.color, this.block, this.x, this.y, this.sx, this.sy, this.rotation,
      this.cols, this.rows, this.colSpacing, this.rowSpacing, this.clip);
  final int block;
  final double x, y, sx, sy, rotation;
  final int cols, rows;
  final double colSpacing, rowSpacing;

  /// 자르기(XCLIP) 다각형, 블록 좌표 [x, y, ...]. 없으면 null
  final Float64List? clip;
}

class DwvViewport extends DwvEntity {
  DwvViewport(super.layer, super.color, this.cx, this.cy, this.width, this.height, this.viewX,
      this.viewY, this.viewHeight, this.twist, this.on, this.id, this.frozenLayers);
  final double cx, cy, width, height, viewX, viewY, viewHeight, twist;
  final bool on;
  final int id;
  final List<int> frozenLayers;
}

class DwvFormatException implements Exception {
  DwvFormatException(this.message);
  final String message;
  @override
  String toString() => '도면 자료 형식 오류: $message';
}

class _Reader {
  _Reader(this.b) : d = ByteData.sublistView(b);
  final Uint8List b;
  final ByteData d;
  int o = 0;

  int u8() => b[o++];
  int u16() {
    final v = d.getUint16(o, Endian.little);
    o += 2;
    return v;
  }

  int u32() {
    final v = d.getUint32(o, Endian.little);
    o += 4;
    return v;
  }

  int i32() {
    final v = d.getInt32(o, Endian.little);
    o += 4;
    return v;
  }

  double f() {
    final v = d.getFloat64(o, Endian.little);
    o += 8;
    return v;
  }

  Float64List fs(int n) {
    if (n < 0 || o + n * 8 > b.length) throw DwvFormatException('점 개수가 잘못됨');
    final out = Float64List(n);
    for (var i = 0; i < n; i++) {
      out[i] = d.getFloat64(o + i * 8, Endian.little);
    }
    o += n * 8;
    return out;
  }

  String s() {
    final n = u32();
    if (o + n > b.length) throw DwvFormatException('글자 길이가 잘못됨');
    final v = utf8.decode(Uint8List.sublistView(b, o, o + n), allowMalformed: true);
    o += n;
    return v;
  }

  DwvDrawing drawing() {
    if (b.length < 4 || String.fromCharCodes(b.sublist(0, 4)) != 'DWV1') {
      throw DwvFormatException('머리말이 없음');
    }
    o = 4;
    final layers = List.generate(u32(), (_) => DwvLayer(s(), u32(), u8()));
    final nb = u32();
    final blocks = <DwvBlock>[];
    for (var i = 0; i < nb; i++) {
      final name = s();
      final flags = u8();
      final xref = s();
      final bx = f(), by = f();
      final ne = u32();
      final ents = <DwvEntity>[];
      for (var k = 0; k < ne; k++) {
        ents.add(_entity());
      }
      blocks.add(DwvBlock(name, flags, xref, bx, by, ents));
    }
    final layouts = <DwvLayout>[];
    if (o < b.length) {
      final nl = u32();
      for (var i = 0; i < nl; i++) {
        layouts.add(DwvLayout(s(), u16(), i32(), [f(), f(), f(), f()], [f(), f(), f(), f()], f(), f()));
      }
    }
    return DwvDrawing(layers, blocks, layouts);
  }

  DwvEntity _entity() {
    final t = u8();
    final layer = i32();
    final color = u32();
    switch (t) {
      case 1:
        final c = u8() != 0;
        return DwvPolyline(layer, color, c, fs(u32() * 2));
      case 2:
        final n = u32();
        return DwvFill(layer, color, List.generate(n, (_) => fs(u32() * 2)));
      case 3:
        return DwvText(layer, color, f(), f(), f(), f(), f(), f(), f(), u8(), u8(), s());
      case 4:
        return DwvMText(layer, color, f(), f(), f(), f(), f(), f(), u8(), s());
      case 5:
        final ins = (i32(), f(), f(), f(), f(), f(), u16(), u16(), f(), f());
        final nc = u32();
        final clip = nc >= 3 ? fs(nc * 2) : null;
        return DwvInsert(layer, color, ins.$1, ins.$2, ins.$3, ins.$4, ins.$5, ins.$6, ins.$7, ins.$8, ins.$9, ins.$10, clip);
      case 6:
        return DwvSegments(layer, color, fs(u32() * 4));
      case 7:
        return DwvArc(layer, color, f(), f(), f(), f(), f());
      case 8:
        final c = u8() != 0;
        return DwvBulgePolyline(layer, color, c, fs(u32() * 3));
      case 9:
        final cx = f(), cy = f(), w = f(), h = f(), vx = f(), vy = f(), vh = f(), tw = f();
        final on = u8() != 0;
        final id = u16();
        final nf = u32();
        return DwvViewport(layer, color, cx, cy, w, h, vx, vy, vh, tw, on, id, List.generate(nf, (_) => i32()));
      default:
        throw DwvFormatException('모르는 개체 종류 $t');
    }
  }
}
