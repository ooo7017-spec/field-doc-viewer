import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'cad_render.dart';
import 'dwv.dart';

/// 치수를 잴 때 손가락 근처의 "도면의 점"(선 끝점·중점, 원 중심 등)을 찾아 붙여 준다.
/// 블록과 외부참조 안의 점도 도면 좌표로 펼쳐서 격자에 넣어 둔다.
class CadSnap {
  CadSnap._(this._xs, this._ys, this._kinds, this._cellStart, this._order, this._gx0, this._gy0, this._cell, this._n);

  final Float64List _xs, _ys;
  final Uint8List _kinds;
  final Int32List _cellStart, _order;
  final double _gx0, _gy0, _cell;
  final int _n;

  /// 점 종류: 0 끝점, 1 중점, 2 중심
  static const endpoint = 0, midpoint = 1, center = 2;

  int get pointCount => _xs.length;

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
  int point = 0, insert = 0, row = 0, col = 0;
}

/// 도면의 점 모으기 → 격자 만들기를 조금씩 나눠서 할 수 있게 한 것
class _SnapBuilder {
  _SnapBuilder(CadDoc root, this.hidden, this.maxPoints) {
    _stack.add(_Frame(root, root.drawing.modelBlock, 1, 0, 0, 1, 0, 0, 0));
  }

  final Set<String> hidden;
  final int maxPoints;
  final _buf = _ChunkBuf();
  final _cache = <(CadDoc, int), _Local>{};
  final _stack = <_Frame>[];
  CadSnap? result;

  // 격자 만들기 단계
  int _phase = 0, _i = 0;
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
          result = CadSnap._(_xs, _ys, _kinds, _counts, _order, _x0, _y0, _cell, _gn);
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
              if (j != i) l.add((pts[2 * i] + pts[2 * j]) / 2, (pts[2 * i + 1] + pts[2 * j + 1]) / 2, CadSnap.midpoint);
            }
          }
        case DwvBulgePolyline(:final pts, :final closed):
          final n = pts.length ~/ 3;
          for (var i = 0; i < n; i++) {
            l.add(pts[3 * i], pts[3 * i + 1], CadSnap.endpoint);
            if ((i + 1 < n || closed) && pts[3 * i + 2] == 0) {
              final j = (i + 1) % n;
              if (j != i) l.add((pts[3 * i] + pts[3 * j]) / 2, (pts[3 * i + 1] + pts[3 * j + 1]) / 2, CadSnap.midpoint);
            }
          }
        case DwvArc(:final cx, :final cy, :final r, :final start, :final sweep):
          l.add(cx, cy, CadSnap.center);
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
