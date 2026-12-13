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
    final b = _Buf();
    final localCache = <(CadDoc, int), _Local>{};

    _Local localOf(CadDoc doc, int block) {
      return localCache.putIfAbsent((doc, block), () {
        final l = _Local();
        if (block < 0 || block >= doc.drawing.blocks.length) return l;
        for (final e in doc.drawing.blocks[block].entities) {
          final li = e.layer;
          if (li >= 0 && li < doc.layerHidden.length && (doc.layerHidden[li] || hiddenLayers.contains(doc.layerKey[li]))) {
            continue;
          }
          switch (e) {
            case DwvPolyline(:final pts, :final closed):
              final n = pts.length ~/ 2;
              for (var i = 0; i < n; i++) {
                l.add(pts[2 * i], pts[2 * i + 1], endpoint);
                if (i + 1 < n || closed) {
                  final j = (i + 1) % n;
                  if (j != i) l.add((pts[2 * i] + pts[2 * j]) / 2, (pts[2 * i + 1] + pts[2 * j + 1]) / 2, midpoint);
                }
              }
            case DwvBulgePolyline(:final pts, :final closed):
              final n = pts.length ~/ 3;
              for (var i = 0; i < n; i++) {
                l.add(pts[3 * i], pts[3 * i + 1], endpoint);
                if ((i + 1 < n || closed) && pts[3 * i + 2] == 0) {
                  final j = (i + 1) % n;
                  if (j != i) l.add((pts[3 * i] + pts[3 * j]) / 2, (pts[3 * i + 1] + pts[3 * j + 1]) / 2, midpoint);
                }
              }
            case DwvArc(:final cx, :final cy, :final r, :final start, :final sweep):
              l.add(cx, cy, center);
              if (sweep < 2 * math.pi - 1e-9) {
                l.add(cx + r * math.cos(start), cy + r * math.sin(start), endpoint);
                l.add(cx + r * math.cos(start + sweep), cy + r * math.sin(start + sweep), endpoint);
                l.add(cx + r * math.cos(start + sweep / 2), cy + r * math.sin(start + sweep / 2), midpoint);
              }
            case DwvFill(:final rings):
              for (final ring in rings) {
                for (var i = 0; i + 1 < ring.length; i += 2) {
                  l.add(ring[i], ring[i + 1], endpoint);
                }
              }
            case DwvInsert():
              l.inserts.add(e);
            default:
              break;
          }
        }
        return l;
      });
    }

    // 블록 좌표 → 도면 좌표: (a*x + c*y + tx, b*x + d*y + ty)
    void walk(CadDoc doc, int block, double a, double bb, double c, double d, double tx, double ty, int depth) {
      if (b.length >= maxPoints || depth > 12) return;
      if (block < 0 || block >= doc.drawing.blocks.length) return;
      final blk = doc.drawing.blocks[block];
      if (blk.isXref) {
        final x = doc.xrefs[block];
        if (x != null) walk(x, x.drawing.modelBlock, a, bb, c, d, tx, ty, depth + 1);
        return;
      }
      final l = localOf(doc, block);
      final p = l.pts;
      for (var i = 0; i < l.length; i++) {
        final x = p[3 * i], y = p[3 * i + 1];
        b.add(a * x + c * y + tx, bb * x + d * y + ty, p[3 * i + 2].toInt());
        if (b.length >= maxPoints) return;
      }
      for (final e in l.inserts) {
        if (e.block < 0 || e.block >= doc.drawing.blocks.length) continue;
        final cb = doc.drawing.blocks[e.block];
        final cs = math.cos(e.rotation), sn = math.sin(e.rotation);
        // 넣기 변환 (블록 → 넣은 쪽): 회전·배율, 기준점 빼고 넣는 점 더하기
        final ia = cs * e.sx, ib = sn * e.sx, ic = -sn * e.sy, id = cs * e.sy;
        final cols = e.cols.clamp(1, 200), rows = e.rows.clamp(1, 200);
        for (var r = 0; r < rows; r++) {
          for (var k = 0; k < cols; k++) {
            final dx = k * e.colSpacing, dy = r * e.rowSpacing;
            final ox = e.x + cs * dx - sn * dy - (ia * cb.baseX + ic * cb.baseY);
            final oy = e.y + sn * dx + cs * dy - (ib * cb.baseX + id * cb.baseY);
            // 부모 변환과 합치기
            walk(
              doc,
              e.block,
              a * ia + c * ib,
              bb * ia + d * ib,
              a * ic + c * id,
              bb * ic + d * id,
              a * ox + c * oy + tx,
              bb * ox + d * oy + ty,
              depth + 1,
            );
            if (b.length >= maxPoints) return;
          }
        }
      }
    }

    walk(root, root.drawing.modelBlock, 1, 0, 0, 1, 0, 0, 0);
    return _index(b);
  }

  static CadSnap _index(_Buf b) {
    final n = b.length;
    final xs = Float64List(n), ys = Float64List(n), kinds = Uint8List(n);
    for (var i = 0; i < n; i++) {
      xs[i] = b.data[3 * i];
      ys[i] = b.data[3 * i + 1];
      kinds[i] = b.data[3 * i + 2].toInt();
    }
    if (n == 0) return CadSnap._(xs, ys, kinds, Int32List(2), Int32List(0), 0, 0, 1, 1);
    // 멀리 떨어진 몇 개 점 때문에 격자가 커지지 않게 1~99% 구간으로 격자 범위를 잡는다
    final step = math.max(1, n ~/ 20000);
    final sx = <double>[for (var i = 0; i < n; i += step) xs[i]]..sort();
    final sy = <double>[for (var i = 0; i < n; i += step) ys[i]]..sort();
    final lo = (sx.length * 0.01).floor(), hi = math.max(lo, (sx.length * 0.99).ceil() - 1);
    var x0 = sx[lo], x1 = sx[hi], y0 = sy[lo], y1 = sy[hi];
    final w = math.max(x1 - x0, 1e-6), h = math.max(y1 - y0, 1e-6);
    final g = 1024;
    final cell = math.max(w, h) / g;
    x0 -= cell;
    y0 -= cell;
    const gn = 1026;
    final counts = Int32List(gn * gn + 1);
    final cellOf = Int32List(n);
    for (var i = 0; i < n; i++) {
      final cx = ((xs[i] - x0) / cell).floor().clamp(0, gn - 1);
      final cy = ((ys[i] - y0) / cell).floor().clamp(0, gn - 1);
      final ci = cy * gn + cx;
      cellOf[i] = ci;
      counts[ci + 1]++;
    }
    for (var i = 1; i < counts.length; i++) {
      counts[i] += counts[i - 1];
    }
    final order = Int32List(n);
    final fill = Int32List.fromList(counts);
    for (var i = 0; i < n; i++) {
      order[fill[cellOf[i]]++] = i;
    }
    return CadSnap._(xs, ys, kinds, counts, order, x0, y0, cell, gn);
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
  final inserts = <DwvInsert>[];
  Float64List get pts => _b.data;
  int get length => _b.length;
  void add(double x, double y, int kind) => _b.add(x, y, kind);
}
