import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'cad_render.dart';
import 'dwv.dart';

/// 치수를 잴 때 손가락 근처의 "도면의 점"(선 끝점·중점, 원 중심 등)을 찾아 붙여 준다.
/// 블록과 외부참조 안의 점도 도면 좌표로 펼쳐서 격자에 넣어 둔다.
class CadSnap {
  CadSnap._(this._xs, this._ys, this._kinds, this._cellStart, this._order, this._gx0, this._gy0, this._cell, this._n,
      [this._lines]);

  /// 선·원호 (선 위 아무 점에 붙이기용). 점이 없는 도면이면 null
  final _LineIndex? _lines;

  final Float64List _xs, _ys;
  final Uint8List _kinds;
  final Int32List _cellStart, _order;
  final double _gx0, _gy0, _cell;
  final int _n;

  /// 점 종류: 0 끝점, 1 중점, 2 중심, 3 근처점(선 위), 4 직교로 맞춘 선 위 점
  static const endpoint = 0, midpoint = 1, center = 2, nearPoint = 3, orthoOnLine = 4;

  int get pointCount => _xs.length;

  /// 선·원호 개수
  int get lineCount => _lines?.count ?? 0;

  /// [p] 근처 [radius] 안의 선(또는 원호) 위에서 가장 가까운 점
  Offset? nearestOnLine(Offset p, double radius) => _lines?.nearest(p, radius);

  /// [from]에서 가로(또는 세로)로 뻗은 직선이 [near] 근처 [radius] 안에서 선과 만나는 점 (가장 가까운 것)
  Offset? axisHit(Offset from, bool horizontal, Offset near, double radius) =>
      _lines?.axisHit(from, horizontal, near, radius);

  /// [hiddenLayers]: 사용자가 끈 레이어 (CadDoc.layerKey 값)
  static CadSnap build(CadDoc root, {Set<String> hiddenLayers = const {}, int maxPoints = 3000000}) {
    final b = _SnapBuilder(root, hiddenLayers, maxPoints);
    while (!b.step(null)) {}
    return b.result!;
  }

  /// [build]와 같은데, 조금씩(약 [sliceMs]) 나눠 하면서 사이사이 화면을 그리게 둔다.
  /// 큰 도면에서도 화면이 멈추지 않는다. [cancelled]가 true가 되면 null.
  static Future<CadSnap?> buildInSlices(CadDoc root,
      {Set<String> hiddenLayers = const {}, int maxPoints = 3000000, int sliceMs = 6, bool Function()? cancelled}) async {
    final b = _SnapBuilder(root, hiddenLayers, maxPoints);
    final sw = Stopwatch()..start();
    while (true) {
      sw.reset();
      if (b.step(() => sw.elapsedMilliseconds >= sliceMs)) return b.result;
      // 한 번 쉬면서 화면 그리기·손가락 입력을 먼저 처리하게 한다
      await Future<void>.delayed(const Duration(milliseconds: 1));
      if (cancelled?.call() ?? false) return null;
    }
  }

  /// [p] 근처 [radius] 안에서 가장 가까운 점. 끝점·중심을 중점보다 조금 우선한다.
  ({Offset point, int kind})? nearest(Offset p, double radius) {
    if (_xs.isEmpty) return null;
    final c0x = ((p.dx - radius - _gx0) / _cell).floor().clamp(0, _n - 1);
    final c1x = ((p.dx + radius - _gx0) / _cell).floor().clamp(0, _n - 1);
    final c0y = ((p.dy - radius - _gy0) / _cell).floor().clamp(0, _n - 1);
    final c1y = ((p.dy + radius - _gy0) / _cell).floor().clamp(0, _n - 1);
    if ((c1x - c0x + 1) * (c1y - c0y + 1) > 4096) return null; // 너무 축소된 화면에서는 붙이지 않음
    var best = -1;
    var bestD = double.infinity;
    var scanned = 0;
    for (var cy = c0y; cy <= c1y; cy++) {
      for (var cx = c0x; cx <= c1x; cx++) {
        final ci = cy * _n + cx;
        for (var k = _cellStart[ci]; k < _cellStart[ci + 1]; k++) {
          final i = _order[k];
          final dx = _xs[i] - p.dx, dy = _ys[i] - p.dy;
          var d2 = dx * dx + dy * dy;
          if (d2 > radius * radius) continue;
          if (_kinds[i] == midpoint) d2 *= 1.6;
          if (d2 < bestD) {
            bestD = d2;
            best = i;
          }
          if (++scanned > 400000) break;
        }
      }
    }
    if (best < 0) return null;
    return (point: Offset(_xs[best], _ys[best]), kind: _kinds[best]);
  }
}

class _Buf {
  Float64List data = Float64List(3 * 4096);
  int length = 0;
  void add(double x, double y, int kind) {
    if (!x.isFinite || !y.isFinite) return;
    if (3 * length + 3 > data.length) {
      final nd = Float64List(data.length * 2)..setRange(0, data.length, data);
      data = nd;
    }
    data[3 * length] = x;
    data[3 * length + 1] = y;
    data[3 * length + 2] = kind.toDouble();
    length++;
  }
}

class _Local {
  final _b = _Buf();

  /// 선분 (x1, y1, x2, y2)과 원호 (cx, cy, r, 시작각, 각도)
  final segs = _FBuf(), arcs = _FBuf();
  int cursor = 0;
  bool done = false;
  final inserts = <DwvInsert>[];
  Float64List get pts => _b.data;
  int get length => _b.length;
  void add(double x, double y, int kind) => _b.add(x, y, kind);
}

/// 블록 하나를 펼치는 중인 상태 (블록 좌표 → 도면 좌표: (a*x + c*y + tx, b*x + d*y + ty))
class _Frame {
  _Frame(this.doc, this.block, this.a, this.b, this.c, this.d, this.tx, this.ty, this.depth);
  final CadDoc doc;
  final int block;
  final double a, b, c, d, tx, ty;
  final int depth;
  _Local? local;
  int point = 0, seg = 0, arc = 0, insert = 0, row = 0, col = 0;
}

/// 도면의 점 모으기 → 격자 만들기를 조금씩 나눠서 할 수 있게 한 것
class _SnapBuilder {
  _SnapBuilder(CadDoc root, this.hidden, this.maxPoints) {
    _stack.add(_Frame(root, root.drawing.modelBlock, 1, 0, 0, 1, 0, 0, 0));
  }

  final Set<String> hidden;
  final int maxPoints;
  final _buf = _ChunkBuf();

  /// 도면 좌표의 선·원호: 종류(0 선분, 1 원호) + 값 5개
  final _shapes = _ShapeBuf();
  static const maxShapes = 2000000;
  final _cache = <(CadDoc, int), _Local>{};
  final _stack = <_Frame>[];
  CadSnap? result;

  // 격자 만들기 단계
  int _phase = 0, _i = 0;
  _LineIndex? _li;

  /// 원호를 도면 좌표로. 회전·같은 배율(·뒤집기)이면 원호 그대로, 찌그러지면 짧은 선분들로
  void _addArc(_Frame f, double cx, double cy, double r, double start, double sweep) {
    final a = f.a, b = f.b, c = f.c, d = f.d;
    final wx = a * cx + c * cy + f.tx, wy = b * cx + d * cy + f.ty;
    final s1 = math.sqrt(a * a + b * b), s2 = math.sqrt(c * c + d * d);
    final det = a * d - b * c;
    final tol = 1e-6 * (s1 + s2);
    if ((s1 - s2).abs() <= tol && (a * c + b * d).abs() <= tol * (s1 + s2)) {
      final phi = math.atan2(b, a);
      if (det >= 0) {
        _shapes.add(1, wx, wy, r * s1, start + phi, sweep);
      } else {
        _shapes.add(1, wx, wy, r * s1, phi - start - sweep, sweep);
      }
      return;
    }
    final n = math.max(2, (64 * sweep / (2 * math.pi)).ceil());
    var px = cx + r * math.cos(start), py = cy + r * math.sin(start);
    for (var k = 1; k <= n; k++) {
      final t = start + sweep * k / n;
      final qx = cx + r * math.cos(t), qy = cy + r * math.sin(t);
      _shapes.add(0, a * px + c * py + f.tx, b * px + d * py + f.ty, a * qx + c * qy + f.tx, b * qx + d * qy + f.ty, 0);
      px = qx;
      py = qy;
    }
  }
  late Float64List _xs, _ys;
  late Uint8List _kinds;
  late Int32List _counts, _cellOf, _order, _fill;
  double _x0 = 0, _y0 = 0, _cell = 1;
  static const _gn = 1026;

  /// 조금 일한다. 다 끝났으면 true. [over]가 true를 돌려주면 그만 쉰다 (null이면 끝까지).
  bool step(bool Function()? over) {
    var tick = 0;
    bool tired() => over != null && (++tick & 1023) == 0 && over();
    while (true) {
      switch (_phase) {
        case 0:
          if (!_walk(tired)) return false;
          _startIndex();
          // 큰 배열을 만든 다음에는 한 번 쉰다 (아래 단계들도 같음)
          if (over != null) return false;
        case 1:
          for (; _i < _buf.length; _i++) {
            if (tired()) return false;
            final c = _buf.chunks[_i >> _ChunkBuf.shift];
            final j = 3 * (_i & _ChunkBuf.mask);
            _xs[_i] = c[j];
            _ys[_i] = c[j + 1];
            _kinds[_i] = c[j + 2].toInt();
          }
          _buf.chunks.clear();
          _phase = 7;
          if (over != null) return false;
        case 7:
          _grid();
          if (over != null) return false;
        case 8:
          _counts = Int32List(_gn * _gn + 1);
          _cellOf = Int32List(_xs.length);
          _phase = 2;
          _i = 0;
          if (over != null) return false;
        case 2:
          final n = _xs.length;
          for (; _i < n; _i++) {
            if (tired()) return false;
            final cx = ((_xs[_i] - _x0) / _cell).floor().clamp(0, _gn - 1);
            final cy = ((_ys[_i] - _y0) / _cell).floor().clamp(0, _gn - 1);
            final ci = cy * _gn + cx;
            _cellOf[_i] = ci;
            _counts[ci + 1]++;
          }
          _phase = 5;
          _i = 1;
        case 5:
          for (; _i < _counts.length; _i++) {
            if (tired()) return false;
            _counts[_i] += _counts[_i - 1];
          }
          _order = Int32List(_xs.length);
          _phase = 6;
          if (over != null) return false;
        case 6:
          _fill = Int32List.fromList(_counts);
          _phase = 3;
          _i = 0;
          if (over != null) return false;
        case 3:
          final n = _xs.length;
          for (; _i < n; _i++) {
            if (tired()) return false;
            _order[_fill[_cellOf[_i]]++] = _i;
          }
          _phase = 10;
          if (over != null) return false;
        case 10:
          _li = _LineIndex(_shapes, _x0, _y0, _cell * 1024 / _LineIndex.gn);
          _phase = 11;
          _i = 0;
        case 11:
          for (; _i < _shapes.length; _i++) {
            if (tired()) return false;
            _li!.count1(_i);
          }
          _li!.prefix();
          _phase = 12;
          _i = 0;
          if (over != null) return false;
        case 12:
          for (; _i < _shapes.length; _i++) {
            if (tired()) return false;
            _li!.fill1(_i);
          }
          result = CadSnap._(_xs, _ys, _kinds, _counts, _order, _x0, _y0, _cell, _gn, _li);
          return true;
        default:
          return true;
      }
    }
  }

  void _startIndex() {
    final n = _buf.length;
    _xs = Float64List(n);
    _ys = Float64List(n);
    _kinds = Uint8List(n);
    _phase = 1;
    _i = 0;
  }

  void _grid() {
    final n = _xs.length;
    if (n == 0) {
      result = CadSnap._(_xs, _ys, _kinds, Int32List(2), Int32List(0), 0, 0, 1, 1);
      _phase = 9;
      return;
    }
    // 멀리 떨어진 몇 개 점 때문에 격자가 커지지 않게 1~99% 구간으로 격자 범위를 잡는다
    final step = math.max(1, n ~/ 20000);
    final sx = <double>[for (var i = 0; i < n; i += step) _xs[i]]..sort();
    final sy = <double>[for (var i = 0; i < n; i += step) _ys[i]]..sort();
    final lo = (sx.length * 0.01).floor(), hi = math.max(lo, (sx.length * 0.99).ceil() - 1);
    var x0 = sx[lo], y0 = sy[lo];
    final w = math.max(sx[hi] - x0, 1e-6), h = math.max(sy[hi] - y0, 1e-6);
    _cell = math.max(w, h) / 1024;
    _x0 = x0 - _cell;
    _y0 = y0 - _cell;
    _phase = 8;
  }

  /// 블록을 펼쳐 점을 모은다. 다 했으면 true
  bool _walk(bool Function() tired) {
    while (_stack.isNotEmpty) {
      if (_buf.length >= maxPoints) {
        _stack.clear();
        break;
      }
      final f = _stack.last;
      final blocks = f.doc.drawing.blocks;
      if (f.depth > 12 || f.block < 0 || f.block >= blocks.length) {
        _stack.removeLast();
        continue;
      }
      if (blocks[f.block].isXref) {
        _stack.removeLast();
        final x = f.doc.xrefs[f.block];
        if (x != null) _stack.add(_Frame(x, x.drawing.modelBlock, f.a, f.b, f.c, f.d, f.tx, f.ty, f.depth + 1));
        continue;
      }
      final l = f.local ??= _cache.putIfAbsent((f.doc, f.block), _Local.new);
      if (!l.done) {
        if (!_buildLocal(f.doc, f.block, l, tired)) return false;
      }
      final p = l.pts;
      for (; f.point < l.length; f.point++) {
        if (tired()) return false;
        final i = f.point;
        final x = p[3 * i], y = p[3 * i + 1];
        _buf.add(f.a * x + f.c * y + f.tx, f.b * x + f.d * y + f.ty, p[3 * i + 2].toInt());
        if (_buf.length >= maxPoints) break;
      }
      if (_buf.length >= maxPoints) continue;
      // 선분·원호도 도면 좌표로 (선 위 아무 점에 붙이기용)
      final sg = l.segs.data;
      for (; f.seg < l.segs.length ~/ 4 && _shapes.length < maxShapes; f.seg++) {
        if (tired()) return false;
        final i = 4 * f.seg;
        final x1 = sg[i], y1 = sg[i + 1], x2 = sg[i + 2], y2 = sg[i + 3];
        _shapes.add(0, f.a * x1 + f.c * y1 + f.tx, f.b * x1 + f.d * y1 + f.ty, f.a * x2 + f.c * y2 + f.tx,
            f.b * x2 + f.d * y2 + f.ty, 0);
      }
      final ar = l.arcs.data;
      for (; f.arc < l.arcs.length ~/ 5 && _shapes.length < maxShapes; f.arc++) {
        if (tired()) return false;
        final i = 5 * f.arc;
        _addArc(f, ar[i], ar[i + 1], ar[i + 2], ar[i + 3], ar[i + 4]);
      }
      // 블록 넣기: 다음 하나(배열이면 다음 칸)를 쌓는다
      var pushed = false;
      while (f.insert < l.inserts.length && !pushed) {
        final e = l.inserts[f.insert];
        if (e.block < 0 || e.block >= blocks.length) {
          f.insert++;
          continue;
        }
        final cols = e.cols.clamp(1, 200), rows = e.rows.clamp(1, 200);
        if (f.row >= rows) {
          f.insert++;
          f.row = 0;
          f.col = 0;
          continue;
        }
        final cb = blocks[e.block];
        final cs = math.cos(e.rotation), sn = math.sin(e.rotation);
        // 넣기 변환 (블록 → 넣은 쪽): 회전·배율, 기준점 빼고 넣는 점 더하기
        final ia = cs * e.sx, ib = sn * e.sx, ic = -sn * e.sy, id = cs * e.sy;
        final dx = f.col * e.colSpacing, dy = f.row * e.rowSpacing;
        final ox = e.x + cs * dx - sn * dy - (ia * cb.baseX + ic * cb.baseY);
        final oy = e.y + sn * dx + cs * dy - (ib * cb.baseX + id * cb.baseY);
        if (++f.col >= cols) {
          f.col = 0;
          f.row++;
        }
        // 부모 변환과 합치기
        _stack.add(_Frame(
          f.doc,
          e.block,
          f.a * ia + f.c * ib,
          f.b * ia + f.d * ib,
          f.a * ic + f.c * id,
          f.b * ic + f.d * id,
          f.a * ox + f.c * oy + f.tx,
          f.b * ox + f.d * oy + f.ty,
          f.depth + 1,
        ));
        pushed = true;
      }
      if (!pushed) _stack.removeLast();
      if (tired()) return false;
    }
    return true;
  }

  /// 볼록 구간(시작점, 끝점, bulge) → 원호. bulge = tan(각도/4), 양수면 반시계
  static void _bulgeArc(_Local l, double x1, double y1, double x2, double y2, double bulge) {
    final dx = x2 - x1, dy = y2 - y1;
    if (dx == 0 && dy == 0) return;
    final h = (1 - bulge * bulge) / (4 * bulge);
    final cx = (x1 + x2) / 2 - h * dy, cy = (y1 + y2) / 2 + h * dx;
    final r = math.sqrt((x1 - cx) * (x1 - cx) + (y1 - cy) * (y1 - cy));
    final theta = 4 * math.atan(bulge);
    if (theta >= 0) {
      l.arcs.add5(cx, cy, r, math.atan2(y1 - cy, x1 - cx), theta);
    } else {
      l.arcs.add5(cx, cy, r, math.atan2(y2 - cy, x2 - cx), -theta);
    }
  }

  /// 블록 안의 점(블록 좌표)을 모은다. 다 했으면 true
  bool _buildLocal(CadDoc doc, int block, _Local l, bool Function() tired) {
    final ents = doc.drawing.blocks[block].entities;
    for (; l.cursor < ents.length; l.cursor++) {
      if (tired()) return false;
      final e = ents[l.cursor];
      final li = e.layer;
      if (li >= 0 && li < doc.layerHidden.length && (doc.layerHidden[li] || hidden.contains(doc.layerKey[li]))) {
        continue;
      }
      switch (e) {
        case DwvPolyline(:final pts, :final closed):
          final n = pts.length ~/ 2;
          for (var i = 0; i < n; i++) {
            l.add(pts[2 * i], pts[2 * i + 1], CadSnap.endpoint);
            if (i + 1 < n || closed) {
              final j = (i + 1) % n;
              if (j != i) {
                l.add((pts[2 * i] + pts[2 * j]) / 2, (pts[2 * i + 1] + pts[2 * j + 1]) / 2, CadSnap.midpoint);
                l.segs.add4(pts[2 * i], pts[2 * i + 1], pts[2 * j], pts[2 * j + 1]);
              }
            }
          }
        case DwvBulgePolyline(:final pts, :final closed):
          final n = pts.length ~/ 3;
          for (var i = 0; i < n; i++) {
            l.add(pts[3 * i], pts[3 * i + 1], CadSnap.endpoint);
            if ((i + 1 < n || closed) && pts[3 * i + 2] == 0) {
              final j = (i + 1) % n;
              if (j != i) {
                l.add((pts[3 * i] + pts[3 * j]) / 2, (pts[3 * i + 1] + pts[3 * j + 1]) / 2, CadSnap.midpoint);
                l.segs.add4(pts[3 * i], pts[3 * i + 1], pts[3 * j], pts[3 * j + 1]);
              }
            } else if (i + 1 < n || closed) {
              // 볼록(bulge) 구간은 원호로
              final j = (i + 1) % n;
              if (j != i) _bulgeArc(l, pts[3 * i], pts[3 * i + 1], pts[3 * j], pts[3 * j + 1], pts[3 * i + 2]);
            }
          }
        case DwvArc(:final cx, :final cy, :final r, :final start, :final sweep):
          l.add(cx, cy, CadSnap.center);
          if (r > 0) l.arcs.add5(cx, cy, r, start, sweep);
          if (sweep < 2 * math.pi - 1e-9) {
            l.add(cx + r * math.cos(start), cy + r * math.sin(start), CadSnap.endpoint);
            l.add(cx + r * math.cos(start + sweep), cy + r * math.sin(start + sweep), CadSnap.endpoint);
            l.add(cx + r * math.cos(start + sweep / 2), cy + r * math.sin(start + sweep / 2), CadSnap.midpoint);
          }
        case DwvFill(:final rings):
          for (final ring in rings) {
            for (var i = 0; i + 1 < ring.length; i += 2) {
              l.add(ring[i], ring[i + 1], CadSnap.endpoint);
            }
          }
        case DwvInsert():
          l.inserts.add(e);
        default:
          break;
      }
    }
    l.done = true;
    return true;
  }
}

/// 점을 모으는 큰 버퍼. 한 덩어리로 키우면 커질 때마다 통째로 옮겨서 화면이 멈칫해서, 작은 덩어리로 나눠 둔다
class _ChunkBuf {
  static const shift = 16, size = 1 << shift, mask = size - 1;
  final chunks = <Float64List>[];
  int length = 0;
  void add(double x, double y, int kind) {
    if (!x.isFinite || !y.isFinite) return;
    final j = length & mask;
    if (j == 0) chunks.add(Float64List(3 * size));
    final c = chunks.last;
    c[3 * j] = x;
    c[3 * j + 1] = y;
    c[3 * j + 2] = kind.toDouble();
    length++;
  }
}

/// 늘어나는 실수 배열
class _FBuf {
  Float64List data = Float64List(64);
  int length = 0;
  void _grow(int n) {
    if (length + n > data.length) data = Float64List(math.max(data.length * 2, length + n))..setRange(0, length, data);
  }

  void add4(double a, double b, double c, double d) {
    _grow(4);
    data[length] = a;
    data[length + 1] = b;
    data[length + 2] = c;
    data[length + 3] = d;
    length += 4;
  }

  void add5(double a, double b, double c, double d, double e) {
    _grow(5);
    data[length] = a;
    data[length + 1] = b;
    data[length + 2] = c;
    data[length + 3] = d;
    data[length + 4] = e;
    length += 5;
  }
}

/// 도면 좌표의 선분·원호. 한 개 = 종류 + 값 5개 (선분: x1 y1 x2 y2 -, 원호: cx cy r 시작각 각도)
class _ShapeBuf {
  static const shift = 14, size = 1 << shift, mask = size - 1;
  final chunks = <Float64List>[];
  int length = 0;
  void add(int kind, double a, double b, double c, double d, double e) {
    if (!a.isFinite || !b.isFinite || !c.isFinite || !d.isFinite || !e.isFinite) return;
    final j = length & mask;
    if (j == 0) chunks.add(Float64List(6 * size));
    final ch = chunks.last;
    final o = 6 * j;
    ch[o] = kind.toDouble();
    ch[o + 1] = a;
    ch[o + 2] = b;
    ch[o + 3] = c;
    ch[o + 4] = d;
    ch[o + 5] = e;
    length++;
  }
}

/// 선분·원호를 거친 격자에 넣어 두고, 손가락 근처의 선 위 점을 빨리 찾는다.
/// 칸을 너무 많이 차지하는 긴 선·큰 원은 따로 모아 매번 다 본다.
class _LineIndex {
  _LineIndex(this.s, this.x0, this.y0, this.cell)
      : counts = Int32List(gn * gn + 1),
        count = s.length;

  static const gn = 256, maxCells = 64;
  final _ShapeBuf s;
  final double x0, y0, cell;
  final int count;
  final Int32List counts;
  late Int32List _items;
  late Int32List _fill;
  final _long = <int>[];

  Float64List _ch(int i) => s.chunks[i >> _ShapeBuf.shift];
  int _o(int i) => 6 * (i & _ShapeBuf.mask);

  /// 칸 범위 (x0, y0, x1, y1). 너무 크면 null
  (int, int, int, int)? _cells(int i) {
    final ch = _ch(i), o = _o(i);
    double ax, ay, bx, by;
    if (ch[o] == 0) {
      ax = math.min(ch[o + 1], ch[o + 3]);
      bx = math.max(ch[o + 1], ch[o + 3]);
      ay = math.min(ch[o + 2], ch[o + 4]);
      by = math.max(ch[o + 2], ch[o + 4]);
    } else {
      final r = ch[o + 3];
      ax = ch[o + 1] - r;
      bx = ch[o + 1] + r;
      ay = ch[o + 2] - r;
      by = ch[o + 2] + r;
    }
    final cx0 = ((ax - x0) / cell).floor().clamp(0, gn - 1), cx1 = ((bx - x0) / cell).floor().clamp(0, gn - 1);
    final cy0 = ((ay - y0) / cell).floor().clamp(0, gn - 1), cy1 = ((by - y0) / cell).floor().clamp(0, gn - 1);
    if ((cx1 - cx0 + 1) * (cy1 - cy0 + 1) > maxCells) return null;
    return (cx0, cy0, cx1, cy1);
  }

  void count1(int i) {
    final c = _cells(i);
    if (c == null) {
      _long.add(i);
      return;
    }
    for (var y = c.$2; y <= c.$4; y++) {
      for (var x = c.$1; x <= c.$3; x++) {
        counts[y * gn + x + 1]++;
      }
    }
  }

  void prefix() {
    for (var k = 1; k < counts.length; k++) {
      counts[k] += counts[k - 1];
    }
    _items = Int32List(counts.last);
    _fill = Int32List.fromList(counts);
  }

  void fill1(int i) {
    final c = _cells(i);
    if (c == null) return;
    for (var y = c.$2; y <= c.$4; y++) {
      for (var x = c.$1; x <= c.$3; x++) {
        _items[_fill[y * gn + x]++] = i;
      }
    }
  }

  /// [p] 근처 [r] 안에서 볼 도형들
  Iterable<int> _around(Offset p, double r) sync* {
    final cx0 = ((p.dx - r - x0) / cell).floor().clamp(0, gn - 1), cx1 = ((p.dx + r - x0) / cell).floor().clamp(0, gn - 1);
    final cy0 = ((p.dy - r - y0) / cell).floor().clamp(0, gn - 1), cy1 = ((p.dy + r - y0) / cell).floor().clamp(0, gn - 1);
    if ((cx1 - cx0 + 1) * (cy1 - cy0 + 1) <= 1024) {
      for (var y = cy0; y <= cy1; y++) {
        for (var x = cx0; x <= cx1; x++) {
          final ci = y * gn + x;
          for (var k = counts[ci]; k < counts[ci + 1]; k++) {
            yield _items[k];
          }
        }
      }
    }
    yield* _long;
  }

  static bool _inSweep(double ang, double start, double sweep) {
    if (sweep >= 2 * math.pi - 1e-9) return true;
    var t = (ang - start) % (2 * math.pi);
    if (t < 0) t += 2 * math.pi;
    return t <= sweep + 1e-12;
  }

  Offset? nearest(Offset p, double r) {
    Offset? best;
    var bestD = r;
    for (final i in _around(p, r)) {
      final ch = _ch(i), o = _o(i);
      Offset q;
      if (ch[o] == 0) {
        final ax = ch[o + 1], ay = ch[o + 2], bx = ch[o + 3], by = ch[o + 4];
        final dx = bx - ax, dy = by - ay;
        final len2 = dx * dx + dy * dy;
        final t = len2 == 0 ? 0.0 : (((p.dx - ax) * dx + (p.dy - ay) * dy) / len2).clamp(0.0, 1.0);
        q = Offset(ax + dx * t, ay + dy * t);
      } else {
        final cx = ch[o + 1], cy = ch[o + 2], rr = ch[o + 3], st = ch[o + 4], sw = ch[o + 5];
        final vx = p.dx - cx, vy = p.dy - cy;
        final len = math.sqrt(vx * vx + vy * vy);
        if (len == 0) continue;
        final ang = math.atan2(vy, vx);
        if (_inSweep(ang, st, sw)) {
          q = Offset(cx + rr * vx / len, cy + rr * vy / len);
        } else {
          final e1 = Offset(cx + rr * math.cos(st), cy + rr * math.sin(st));
          final e2 = Offset(cx + rr * math.cos(st + sw), cy + rr * math.sin(st + sw));
          q = (e1 - p).distance < (e2 - p).distance ? e1 : e2;
        }
      }
      final d = (q - p).distance;
      if (d < bestD) {
        bestD = d;
        best = q;
      }
    }
    return best;
  }

  Offset? axisHit(Offset from, bool horizontal, Offset near, double r) {
    Offset? best;
    var bestD = r;
    void consider(Offset q) {
      final d = (q - near).distance;
      if (d < bestD) {
        bestD = d;
        best = q;
      }
    }

    // 가로면 y = from.dy 인 직선, 세로면 x = from.dx 인 직선
    final k = horizontal ? from.dy : from.dx;
    for (final i in _around(near, r)) {
      final ch = _ch(i), o = _o(i);
      if (ch[o] == 0) {
        final ax = ch[o + 1], ay = ch[o + 2], bx = ch[o + 3], by = ch[o + 4];
        final ua = horizontal ? ay : ax, ub = horizontal ? by : bx;
        if ((ua - k) * (ub - k) > 0 || ua == ub) continue;
        final t = (k - ua) / (ub - ua);
        final v = horizontal ? ax + (bx - ax) * t : ay + (by - ay) * t;
        consider(horizontal ? Offset(v, k) : Offset(k, v));
      } else {
        final cx = ch[o + 1], cy = ch[o + 2], rr = ch[o + 3], st = ch[o + 4], sw = ch[o + 5];
        final dd = horizontal ? k - cy : k - cx;
        if (dd.abs() > rr) continue;
        final w = math.sqrt(rr * rr - dd * dd);
        for (final sgn in const [-1.0, 1.0]) {
          final q = horizontal ? Offset(cx + sgn * w, k) : Offset(k, cy + sgn * w);
          if (_inSweep(math.atan2(q.dy - cy, q.dx - cx), st, sw)) consider(q);
        }
      }
    }
    return best;
  }
}
