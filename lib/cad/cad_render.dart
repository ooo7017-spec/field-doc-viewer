import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'dwv.dart';

/// 열린 도면 하나 (외부참조로 붙은 도면도 각각 하나).
class CadDoc {
  CadDoc(this.drawing, {required this.path, this.host, this.xrefName = ''}) {
    _resolveLayers();
  }

  final DwvDrawing drawing;

  /// 기기 또는 NAS 경로 (외부참조 상대 경로 계산에 씀)
  final String path;

  /// 이 도면을 외부참조로 붙인 도면. 맨 위 도면이면 null
  final CadDoc? host;

  /// 붙인 도면에서의 외부참조 블록 이름 ("XR_PLAN(여수서초)")
  final String xrefName;

  /// 블록 번호 → 붙은 외부참조 도면
  final Map<int, CadDoc> xrefs = {};

  /// 레이어별 실제 색·숨김 (외부참조면 붙인 도면의 "외부참조|레이어" 설정을 따름)
  late final List<int> layerColor;
  late final List<bool> layerHidden;

  /// 화면 레이어 목록에 쓰는 이름 (외부참조면 "외부참조|레이어")
  late final List<String> layerKey;

  int _layer0 = -1;
  int get layer0 => _layer0;

  /// 맨 위 도면부터 붙인 도면들 (가까운 순서가 뒤)
  List<CadDoc> get _ancestors {
    final out = <CadDoc>[];
    for (var h = host; h != null; h = h.host) {
      out.insert(0, h);
    }
    return out;
  }

  void _resolveLayers() {
    final ls = drawing.layers;
    layerColor = List.filled(ls.length, 2);
    layerHidden = List.filled(ls.length, false);
    layerKey = List.filled(ls.length, '');
    // 외부참조 레이어 설정은 붙인 도면의 "외부참조이름|레이어"가 정한다.
    // 중첩 외부참조도 맨 위 도면에 같은 이름으로 들어 있으므로 위에서부터 찾는다.
    final tables = [
      for (final h in _ancestors)
        {for (var i = 0; i < h.drawing.layers.length; i++) h.drawing.layers[i].name.toUpperCase(): (h, i)},
    ];
    for (var i = 0; i < ls.length; i++) {
      final l = ls[i];
      if (l.name == '0') _layer0 = i;
      var color = l.color;
      var hidden = l.hidden;
      var key = l.name;
      if (host != null && l.name != '0') {
        key = '$xrefName|${l.name}';
        for (final t in tables) {
          final hit = t[key.toUpperCase()];
          if (hit != null) {
            final (h, hi) = hit;
            color = h.drawing.layers[hi].color;
            hidden = h.drawing.layers[hi].hidden;
            break;
          }
        }
      }
      layerColor[i] = color;
      layerHidden[i] = hidden;
      layerKey[i] = key;
    }
  }
}

/// 블록을 그릴 때 물려받는 값
class _Ctx {
  const _Ctx(this.byBlock, this.layer0Color, this.inBlock);
  final int byBlock;
  final int layer0Color;
  final bool inBlock;
}

/// 도면을 ui.Picture로 그려 둔다. 블록은 한 번만 그려 재사용한다.
class CadRenderer {
  CadRenderer(this.root, {required this.dark, this.hiddenLayers = const {}});

  final CadDoc root;
  final bool dark;

  /// 사용자가 끈 레이어 (CadDoc.layerKey 값)
  final Set<String> hiddenLayers;

  final _pictures = <String, ui.Picture>{};
  final _bounds = <String, ui.Rect?>{};
  final _docIds = <CadDoc, int>{};
  static const _fontFamily = 'CadSans';

  int _docId(CadDoc d) => _docIds.putIfAbsent(d, () => _docIds.length);

  void dispose() {
    for (final p in _pictures.values) {
      p.dispose();
    }
    _pictures.clear();
    for (final p in _paras.values) {
      p.dispose();
    }
    _paras.clear();
  }

  // ---------- 색 ----------

  ui.Color colorOf(int c) {
    if (c == 0xFFFFFFFF || c <= 2) {
      // 흰색·전경색
      return dark ? const ui.Color(0xFFFFFFFF) : const ui.Color(0xFF000000);
    }
    var col = ui.Color(c | 0xFF000000);
    if (!dark) {
      // 흰 바탕에서 노랑·연한 색은 잘 안 보이니 조금 진하게
      final lum = 0.2126 * col.r + 0.7152 * col.g + 0.0722 * col.b;
      if (lum > 0.7) {
        final k = 0.55 / lum;
        col = ui.Color.from(alpha: 1, red: col.r * k, green: col.g * k, blue: col.b * k);
      }
    } else if (c & 0xFFFFFF == 0) {
      col = const ui.Color(0xFFFFFFFF);
    }
    return col;
  }

  /// 개체의 실제 색과 보이는지. null이면 숨김
  int? _resolve(CadDoc doc, DwvEntity e, _Ctx ctx) {
    final li = e.layer;
    final valid = li >= 0 && li < doc.layerColor.length;
    int layerColor;
    if (ctx.inBlock && li == doc.layer0) {
      layerColor = ctx.layer0Color; // 블록 안 0 레이어는 넣은 쪽을 따름
    } else if (valid) {
      if (doc.layerHidden[li] || hiddenLayers.contains(doc.layerKey[li])) return null;
      layerColor = doc.layerColor[li];
    } else {
      layerColor = 2;
    }
    switch (e.color) {
      case 0:
        return ctx.byBlock;
      case 1:
        return layerColor;
      default:
        return e.color;
    }
  }

  // ---------- 범위 ----------

  /// 블록(또는 모델 공간)의 범위. 블록 자기 좌표 기준
  ui.Rect? boundsOf(CadDoc doc, int block) {
    final key = '${_docId(doc)}:$block';
    if (_bounds.containsKey(key)) return _bounds[key];
    _bounds[key] = null; // 순환 막기
    final b = _computeBounds(doc, block);
    _bounds[key] = b;
    return b;
  }

  ui.Rect? _computeBounds(CadDoc doc, int block) {
    if (block < 0 || block >= doc.drawing.blocks.length) return null;
    final blk = doc.drawing.blocks[block];
    if (blk.isXref) {
      final x = doc.xrefs[block];
      return x == null ? null : boundsOf(x, x.drawing.modelBlock);
    }
    double x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    void add(double x, double y) {
      if (!x.isFinite || !y.isFinite) return;
      if (x < x0) x0 = x;
      if (y < y0) y0 = y;
      if (x > x1) x1 = x;
      if (y > y1) y1 = y;
    }

    for (final e in blk.entities) {
      if (e.layer >= 0 && e.layer < doc.layerHidden.length && doc.layerHidden[e.layer]) continue;
      switch (e) {
        case DwvPolyline(:final pts):
          for (var i = 0; i + 1 < pts.length; i += 2) {
            add(pts[i], pts[i + 1]);
          }
        case DwvBulgePolyline(:final pts):
          for (var i = 0; i + 2 < pts.length; i += 3) {
            add(pts[i], pts[i + 1]);
          }
        case DwvArc(:final cx, :final cy, :final r):
          add(cx - r, cy - r);
          add(cx + r, cy + r);
        case DwvFill(:final rings):
          for (final r in rings) {
            for (var i = 0; i + 1 < r.length; i += 2) {
              add(r[i], r[i + 1]);
            }
          }
        case DwvText(:final x, :final y):
          add(x, y);
        case DwvMText(:final x, :final y):
          add(x, y);
        case DwvInsert():
          var cb = boundsOf(doc, e.block);
          final clip = e.clip;
          if (clip != null) {
            final cr = _clipPath(clip).getBounds();
            cb = cb?.intersect(cr);
            if (cb != null && (cb.width < 0 || cb.height < 0)) cb = null;
          }
          if (cb == null) break;
          final base = _baseOf(doc, e.block);
          final m = _insertMatrix(e, base.$1, base.$2, 0, 0);
          final cols = e.cols.clamp(1, 1000), rows = e.rows.clamp(1, 1000);
          for (final c in [cb.topLeft, cb.topRight, cb.bottomLeft, cb.bottomRight]) {
            for (final (ci, ri) in [(0, 0), (cols - 1, rows - 1)]) {
              final (px, py) = _apply(m, c.dx + ci * e.colSpacing / (e.sx == 0 ? 1 : e.sx), c.dy + ri * e.rowSpacing / (e.sy == 0 ? 1 : e.sy));
              add(px, py);
            }
          }
        case DwvViewport(:final cx, :final cy, :final width, :final height):
          add(cx - width / 2, cy - height / 2);
          add(cx + width / 2, cy + height / 2);
        case DwvSegments():
          break;
      }
    }
    if (!x0.isFinite) return null;
    return ui.Rect.fromLTRB(x0, y0, x1, y1);
  }

  (double, double) _baseOf(CadDoc doc, int block) {
    if (block < 0 || block >= doc.drawing.blocks.length) return (0, 0);
    final b = doc.drawing.blocks[block];
    return (b.baseX, b.baseY);
  }

  /// 블록 넣기 변환: 넣는 점 - 원점 → 회전 → 배율 → -기준점
  Float64List _insertMatrix(DwvInsert e, double bx, double by, double ox, double oy) {
    final c = math.cos(e.rotation), s = math.sin(e.rotation);
    final a = c * e.sx, b = s * e.sx, cc = -s * e.sy, d = c * e.sy;
    final tx = e.x - ox - (a * bx + cc * by);
    final ty = e.y - oy - (b * bx + d * by);
    return Float64List.fromList([a, b, 0, 0, cc, d, 0, 0, 0, 0, 1, 0, tx, ty, 0, 1]);
  }

  (double, double) _apply(Float64List m, double x, double y) => (m[0] * x + m[4] * y + m[12], m[1] * x + m[5] * y + m[13]);

  // ---------- 그림 ----------

  /// 맨 위 도면의 블록을 원점(ox, oy)만큼 옮겨 그린 그림.
  /// 큰 좌표(수십만)를 그대로 쓰면 그래픽 장치의 float 정밀도가 모자라 떨리므로 원점을 뺀다.
  ui.Picture topPicture(int block, double ox, double oy) {
    final key = 'top:${_docId(root)}:$block:$ox:$oy';
    return _pictures[key] ??= _record(root, block, const _Ctx(2, 2, false), ox, oy);
  }

  ui.Picture _blockPicture(CadDoc doc, int block, _Ctx ctx) {
    final key = '${_docId(doc)}:$block:${ctx.byBlock}:${ctx.layer0Color}';
    final p = _pictures[key];
    if (p != null) return p;
    _pictures[key] = _empty; // 순환 막기
    final pic = _record(doc, block, ctx, 0, 0);
    _pictures[key] = pic;
    return pic;
  }

  static final ui.Picture _empty = () {
    final r = ui.PictureRecorder();
    ui.Canvas(r);
    return r.endRecording();
  }();

  ui.Picture _record(CadDoc doc, int block, _Ctx ctx, double ox, double oy) {
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    if (block >= 0 && block < doc.drawing.blocks.length) {
      final blk = doc.drawing.blocks[block];
      if (blk.isXref) {
        final x = doc.xrefs[block];
        if (x != null) {
          // 외부참조 도면의 모델 공간을 그대로
          final pic = _record(x, x.drawing.modelBlock, ctx, ox, oy);
          canvas.drawPicture(pic);
        }
      } else {
        _drawEntities(canvas, doc, blk.entities, ctx, ox, oy, blk.entities.length >= _gridMinEntities ? boundsOf(doc, block) : null);
      }
    }
    return rec.endRecording();
  }

  /// 개체가 이보다 많으면 같은 색 선을 칸(격자)별로 나눠 묶는다.
  /// 한 색을 통째로 한 Path에 넣으면 확대해서 일부만 보일 때도 매 화면 전체를 다시 그려야 하지만,
  /// 칸별로 나누면 화면 밖 칸은 그래픽 엔진이 건너뛴다.
  static const _gridMinEntities = 1500;

  void _drawEntities(ui.Canvas canvas, CadDoc doc, List<DwvEntity> ents, _Ctx ctx, double ox, double oy, [ui.Rect? area]) {
    final strokes = <int, ui.Path>{};
    final fills = <int, ui.Path>{};
    final texts = <(DwvEntity, int)>[];
    final inserts = <(DwvInsert, int)>[];

    // 칸 나누기: 개체 수에 맞춰 한 칸에 수백 개 정도 들어가게 (최대 32×32)
    var gx = 1, gy = 1;
    double gx0 = 0, gy0 = 0, cw = 1, ch = 1;
    if (area != null && ents.length >= _gridMinEntities && area.width > 0 && area.height > 0) {
      final n = math.sqrt(ents.length / 300).ceil().clamp(2, 32);
      final aspect = area.width / area.height;
      gx = (n * math.sqrt(aspect)).round().clamp(1, 32);
      gy = (n / math.sqrt(aspect)).round().clamp(1, 32);
      gx0 = area.left;
      gy0 = area.top;
      cw = area.width / gx;
      ch = area.height / gy;
    }
    // 색과 칸을 한 정수 열쇠로 (색은 32비트, 칸은 아래 10비트)
    int cell(double x, double y) {
      if (gx == 1 && gy == 1) return 0;
      final i = ((x - gx0) / cw).floor().clamp(0, gx - 1);
      final j = ((y - gy0) / ch).floor().clamp(0, gy - 1);
      return j * gx + i;
    }

    ui.Path pathFor(Map<int, ui.Path> m, int c, [int cellNo = 0]) =>
        m[c * 1024 + cellNo] ??= (ui.Path()..fillType = ui.PathFillType.evenOdd);

    for (final e in ents) {
      final c = _resolve(doc, e, ctx);
      if (c == null) continue;
      switch (e) {
        case DwvPolyline(:final pts, :final closed):
          if (pts.length < 4) break;
          final p = pathFor(strokes, c, cell(pts[0], pts[1]));
          p.moveTo(pts[0] - ox, pts[1] - oy);
          for (var i = 2; i + 1 < pts.length; i += 2) {
            p.lineTo(pts[i] - ox, pts[i + 1] - oy);
          }
          if (closed) p.close();
        case DwvBulgePolyline(:final pts, :final closed):
          if (pts.length < 3) break;
          _bulged(pathFor(strokes, c, cell(pts[0], pts[1])), pts, closed, ox, oy);
        case DwvArc(:final cx, :final cy, :final r, :final start, :final sweep):
          final rect = ui.Rect.fromCircle(center: ui.Offset(cx - ox, cy - oy), radius: r);
          final p = pathFor(strokes, c, cell(cx, cy));
          if (sweep >= 2 * math.pi - 1e-9) {
            p.addOval(rect);
          } else {
            p.addArc(rect, start, sweep);
          }
        case DwvFill(:final rings):
          if (rings.isEmpty || rings.first.length < 2) break;
          // 한 채움의 고리들은 짝홀 규칙 때문에 같은 Path에 있어야 한다
          final p = pathFor(fills, c, cell(rings.first[0], rings.first[1]));
          for (final r in rings) {
            if (r.length < 6) continue;
            p.moveTo(r[0] - ox, r[1] - oy);
            for (var i = 2; i + 1 < r.length; i += 2) {
              p.lineTo(r[i] - ox, r[i + 1] - oy);
            }
            p.close();
          }
        case DwvSegments(:final segs):
          // 해치 선분은 넓게 퍼져 있으므로 선분마다 칸을 정한다
          for (var i = 0; i + 3 < segs.length; i += 4) {
            final p = pathFor(strokes, c, cell(segs[i], segs[i + 1]));
            p.moveTo(segs[i] - ox, segs[i + 1] - oy);
            p.lineTo(segs[i + 2] - ox, segs[i + 3] - oy);
          }
        case DwvText() || DwvMText():
          texts.add((e, c));
        case DwvInsert():
          inserts.add((e, c));
        case DwvViewport():
          break; // 배치 화면에서 따로 그림
      }
    }

    final fillPaint = ui.Paint()..style = ui.PaintingStyle.fill;
    for (final MapEntry(:key, :value) in fills.entries) {
      fillPaint.color = colorOf(key ~/ 1024).withValues(alpha: 0.85);
      canvas.drawPath(value, fillPaint);
    }
    for (final (e, c) in inserts) {
      _drawInsert(canvas, doc, e, c, ctx, ox, oy);
    }
    final strokePaint = ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 0
      ..isAntiAlias = true;
    for (final MapEntry(:key, :value) in strokes.entries) {
      strokePaint.color = colorOf(key ~/ 1024);
      canvas.drawPath(value, strokePaint);
    }
    for (final (e, c) in texts) {
      if (e is DwvText) {
        _drawText(canvas, e, colorOf(c), ox, oy);
      } else if (e is DwvMText) {
        _drawMText(canvas, e, colorOf(c), ox, oy);
      }
    }
  }

  void _drawInsert(ui.Canvas canvas, CadDoc doc, DwvInsert e, int color, _Ctx ctx, double ox, double oy) {
    if (e.block < 0 || e.block >= doc.drawing.blocks.length) return;
    final li = e.layer;
    var layerColor = (li >= 0 && li < doc.layerColor.length) ? doc.layerColor[li] : 2;
    if (ctx.inBlock && li == doc.layer0) layerColor = ctx.layer0Color;
    final child = _Ctx(color, layerColor, true);
    final blk = doc.drawing.blocks[e.block];
    CadDoc target = doc;
    int targetBlock = e.block;
    if (blk.isXref) {
      final x = doc.xrefs[e.block];
      if (x == null) return;
      target = x;
      targetBlock = x.drawing.modelBlock;
    }
    final pic = _blockPicture(target, targetBlock, child);
    final cols = e.cols.clamp(1, 200), rows = e.rows.clamp(1, 200);
    final m = _insertMatrix(e, blk.baseX, blk.baseY, ox, oy);
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        canvas.save();
        if (r != 0 || c != 0) {
          // 배열 간격은 넣는 점 기준 회전 좌표계
          final cs = math.cos(e.rotation), sn = math.sin(e.rotation);
          final dx = c * e.colSpacing, dy = r * e.rowSpacing;
          canvas.translate(cs * dx - sn * dy, sn * dx + cs * dy);
        }
        canvas.transform(m);
        final clip = e.clip;
        if (clip != null) canvas.clipPath(_clipPath(clip));
        canvas.drawPicture(pic);
        canvas.restore();
      }
    }
  }

  ui.Path _clipPath(Float64List c) {
    final p = ui.Path()..moveTo(c[0], c[1]);
    for (var i = 2; i + 1 < c.length; i += 2) {
      p.lineTo(c[i], c[i + 1]);
    }
    return p..close();
  }

  void _bulged(ui.Path p, Float64List pts, bool closed, double ox, double oy) {
    final n = pts.length ~/ 3;
    if (n < 1) return;
    p.moveTo(pts[0] - ox, pts[1] - oy);
    final segs = closed ? n : n - 1;
    for (var i = 0; i < segs; i++) {
      final j = (i + 1) % n;
      final x2 = pts[j * 3] - ox, y2 = pts[j * 3 + 1] - oy;
      final bulge = pts[i * 3 + 2];
      if (bulge == 0 || !bulge.isFinite) {
        if (!(closed && i == n - 1)) p.lineTo(x2, y2);
        continue;
      }
      final x1 = pts[i * 3] - ox, y1 = pts[i * 3 + 1] - oy;
      final chord = math.sqrt((x2 - x1) * (x2 - x1) + (y2 - y1) * (y2 - y1));
      if (chord == 0) continue;
      final theta = 4 * math.atan(bulge.abs());
      final r = chord / (2 * math.sin(theta / 2));
      // 좌표계가 y 위쪽이므로 반시계(+bulge)가 Path 기준 시계 방향
      p.arcToPoint(ui.Offset(x2, y2), radius: ui.Radius.circular(r), largeArc: bulge.abs() > 1, clockwise: bulge > 0);
    }
    if (closed) p.close();
  }

  // ---------- 글자 ----------

  static final _uEscape = RegExp(r'\\U\+([0-9A-Fa-f]{4})');
  static final _percent = RegExp(r'%%([cCdDpPuUoO%]|\d{3})');

  static String cleanText(String s) {
    s = s.replaceAllMapped(_uEscape, (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)));
    return s.replaceAllMapped(_percent, (m) {
      final c = m[1]!;
      switch (c.toLowerCase()) {
        case 'c':
          return 'Ø';
        case 'd':
          return '°';
        case 'p':
          return '±';
        case '%':
          return '%';
        case 'u':
        case 'o':
          return '';
        default:
          final n = int.tryParse(c);
          return n == null ? '' : String.fromCharCode(n);
      }
    });
  }

  /// MTEXT 한 줄을 [width] 안에 들어가게 나눈다. 띄어쓰기에서 먼저 끊고,
  /// 한 낱말이 폭보다 길면 글자 단위로 끊는다(캐드와 같은 방식).
  static List<String> wrapMTextLine(String line, double width, double Function(String) measure) {
    if (line.trim().isEmpty || measure(line) <= width) return [line];
    final out = <String>[];
    var cur = '';
    void pushWord(String w) {
      final cand = cur.isEmpty ? w : '$cur $w';
      if (measure(cand) <= width) {
        cur = cand;
        return;
      }
      if (cur.isNotEmpty) out.add(cur);
      cur = '';
      if (measure(w) <= width) {
        cur = w;
        return;
      }
      for (final ch in w.runes.map(String.fromCharCode)) {
        final c2 = cur + ch;
        if (cur.isNotEmpty && measure(c2) > width) {
          out.add(cur);
          cur = ch;
        } else {
          cur = c2;
        }
      }
    }

    for (final w in line.split(' ')) {
      if (w.isEmpty) continue;
      pushWord(w);
    }
    if (cur.isNotEmpty) out.add(cur);
    return out.isEmpty ? [line] : out;
  }

  // 캐드 글자 높이는 대문자 높이. 나눔고딕은 글자 크기의 약 0.72
  static const _capRatio = 0.72;

  /// 글자는 기준 크기로 한 번만 배치(layout)해 두고, 그릴 때 배율로 키우거나 줄인다.
  /// 도면에는 같은 글자(치수, 실 이름, 도곽 글씨)가 많아서, 열 때마다 수천 번 하던
  /// 글자 배치를 크게 줄인다.
  static const _refSize = 100.0;
  final _paras = <(String, int), ui.Paragraph>{};

  ui.Paragraph _para(String text, ui.Color color) {
    final key = (text, color.toARGB32());
    return _paras[key] ??= () {
      final b = ui.ParagraphBuilder(ui.ParagraphStyle(fontFamily: _fontFamily, fontSize: _refSize, height: 1.0, maxLines: 1))
        ..pushStyle(ui.TextStyle(color: color, fontFamily: _fontFamily, fontSize: _refSize))
        ..addText(text);
      return b.build()..layout(const ui.ParagraphConstraints(width: double.infinity));
    }();
  }

  /// 캐드 글자 높이 [height]일 때 기준 크기 글자에 곱할 배율
  static double _k(double height) => height / _capRatio / _refSize;

  void _drawText(ui.Canvas canvas, DwvText t, ui.Color color, double ox, double oy) {
    final text = cleanText(t.text);
    if (text.trim().isEmpty || !(t.height > 0) || !t.height.isFinite) return;
    final p = _para(text, color);
    final k = _k(t.height);
    final w = p.maxIntrinsicWidth * k;
    var ax = t.x, ay = t.y, rot = t.rotation, sx = t.widthFactor;
    var h = t.hAlign, v = t.vAlign;
    if (h == 3 || h == 5) {
      // 맞춤(aligned/fit): 두 점 사이에 맞춘다
      final dx = t.ax - t.x, dy = t.ay - t.y;
      final dist = math.sqrt(dx * dx + dy * dy);
      if (dist > 0 && w > 0) {
        rot = math.atan2(dy, dx);
        sx = dist / w;
      }
      h = 0;
      v = 0;
    } else if (h != 0 || v != 0) {
      ax = t.ax;
      ay = t.ay;
    }
    if (h == 4) v = 2; // 가운데(middle)
    final double xOff = switch (h) { 1 || 4 => -w / 2, 2 => -w, _ => 0 };
    final cap = t.height;
    final double baseline = switch (v) { 2 => cap / 2, 3 => cap, _ => 0 };
    canvas.save();
    canvas.translate(ax - ox, ay - oy);
    canvas.rotate(rot);
    canvas.scale(sx, -1);
    canvas.translate(xOff, baseline);
    canvas.scale(k);
    canvas.drawParagraph(p, ui.Offset(0, -p.alphabeticBaseline));
    canvas.restore();
  }

  void _drawMText(ui.Canvas canvas, DwvMText t, ui.Color color, double ox, double oy) {
    if (!(t.height > 0) || !t.height.isFinite) return;
    var lines = cleanText(t.text).split('\n');
    if (t.vertical) {
      _drawMTextVertical(canvas, t, lines, color, ox, oy);
      return;
    }
    final k = _k(t.height);
    if (t.width > 0 && t.width.isFinite) {
      // 글상자 폭이 있으면 캐드처럼 폭에 맞춰 줄을 바꾼다 (좁은 칸의 세로 글자)
      double measure(String s) => _para(s, color).maxIntrinsicWidth * k;
      lines = [for (final l in lines) ...wrapMTextLine(l, t.width * 1.02, measure)];
    }
    final lh = t.height * 1.667 * t.lineSpacing;
    final total = t.height + (lines.length - 1) * lh;
    final a = t.anchor - 1;
    final col = a % 3, row = a ~/ 3;
    final double top = switch (row) { 1 => -total / 2, 2 => -total, _ => 0 };
    canvas.save();
    canvas.translate(t.x - ox, t.y - oy);
    canvas.rotate(t.rotation);
    canvas.scale(1, -1);
    for (var i = 0; i < lines.length; i++) {
      final s = lines[i];
      if (s.trim().isEmpty) continue;
      final p = _para(s, color);
      final w = p.maxIntrinsicWidth * k;
      final double x = switch (col) { 1 => -w / 2, 2 => -w, _ => 0 };
      final baseline = top + t.height + i * lh;
      _drawScaled(canvas, p, k, x, baseline);
    }
    canvas.restore();
  }

  /// (x, baseline) 위치에 배율 k로 글자 한 줄
  void _drawScaled(ui.Canvas canvas, ui.Paragraph p, double k, double x, double baseline) {
    canvas.save();
    canvas.translate(x, baseline);
    canvas.scale(k);
    canvas.drawParagraph(p, ui.Offset(0, -p.alphabeticBaseline));
    canvas.restore();
  }

  /// 세로 쓰기: 한 줄이 위→아래 한 칸, 줄은 오른쪽→왼쪽으로 이어진다.
  void _drawMTextVertical(ui.Canvas canvas, DwvMText t, List<String> lines, ui.Color color, double ox, double oy) {
    final cols = [for (final l in lines) l.runes.map(String.fromCharCode).toList()];
    if (cols.every((c) => c.every((ch) => ch.trim().isEmpty))) return;
    final k = _k(t.height);
    final cw = t.height / _capRatio; // 한 글자 폭(전각 기준)
    final step = t.height * 1.4; // 위아래 글자 간격
    final lh = t.height * 1.667 * t.lineSpacing; // 줄(세로줄) 간격
    final maxLen = cols.fold<int>(0, (m, c) => math.max(m, c.length));
    final totalH = t.height + (maxLen - 1) * step;
    final totalW = cw + (cols.length - 1) * lh;
    final a = t.anchor - 1;
    final col = a % 3, row = a ~/ 3;
    final double left = switch (col) { 1 => -totalW / 2, 2 => -totalW, _ => 0 };
    final double top = switch (row) { 1 => -totalH / 2, 2 => -totalH, _ => 0 };
    canvas.save();
    canvas.translate(t.x - ox, t.y - oy);
    canvas.rotate(t.rotation);
    canvas.scale(1, -1);
    for (var i = 0; i < cols.length; i++) {
      final cx = left + totalW - cw / 2 - i * lh;
      for (var j = 0; j < cols[i].length; j++) {
        final ch = cols[i][j];
        if (ch.trim().isEmpty) continue;
        final p = _para(ch, color);
        final baseline = top + t.height + j * step;
        _drawScaled(canvas, p, k, cx - p.maxIntrinsicWidth * k / 2, baseline);
      }
    }
    canvas.restore();
  }

  // ---------- 배치(용지) 화면 ----------

  /// 배치 공간 그림. 뷰포트 안에 모델 공간을 잘라 그린다.
  ui.Picture layoutPicture(DwvLayout layout) {
    final key = 'layout:${layout.name}';
    final cached = _pictures[key];
    if (cached != null) return cached;
    final doc = root;
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    final paper = layoutPaperRect(layout);
    if (paper != null) {
      canvas.drawRect(paper, ui.Paint()..color = dark ? const ui.Color(0xFF1A1A1A) : const ui.Color(0xFFFFFFFF));
    }
    if (layout.block >= 0 && layout.block < doc.drawing.blocks.length) {
      final blk = doc.drawing.blocks[layout.block];
      _drawEntities(canvas, doc, blk.entities, const _Ctx(2, 2, false), 0, 0,
          blk.entities.length >= _gridMinEntities ? boundsOf(doc, layout.block) : null);
      final mb = doc.drawing.modelBlock;
      final mBounds = boundsOf(doc, mb);
      final ox = mBounds?.left ?? 0, oy = mBounds?.top ?? 0;
      var first = true;
      for (final e in blk.entities) {
        if (e is! DwvViewport) continue;
        // 첫 뷰포트(번호 1)는 용지 자체
        if (e.id == 1 || (first && e.id == 0)) {
          first = false;
          continue;
        }
        first = false;
        if (!e.on || !(e.viewHeight > 0) || !(e.height > 0)) continue;
        final k = e.height / e.viewHeight;
        final pic = topPicture(mb, ox, oy);
        canvas.save();
        canvas.clipRect(ui.Rect.fromCenter(center: ui.Offset(e.cx, e.cy), width: e.width, height: e.height));
        canvas.translate(e.cx, e.cy);
        canvas.scale(k, k);
        canvas.rotate(-e.twist);
        canvas.translate(-(e.viewX - ox), -(e.viewY - oy));
        canvas.drawPicture(pic);
        canvas.restore();
      }
    }
    final pic = rec.endRecording();
    _pictures[key] = pic;
    return pic;
  }

  /// 배치의 켜진 뷰포트들: 용지 위 사각형과 배율 k (용지 길이 = 모델 길이 × k).
  /// 치수 재기에서 배치 화면의 길이를 실제(모델) 길이로 바꿀 때 쓴다.
  List<({ui.Rect rect, double k})> layoutViewports(DwvLayout layout) {
    final out = <({ui.Rect rect, double k})>[];
    if (layout.block < 0 || layout.block >= root.drawing.blocks.length) return out;
    var first = true;
    for (final e in root.drawing.blocks[layout.block].entities) {
      if (e is! DwvViewport) continue;
      if (e.id == 1 || (first && e.id == 0)) {
        first = false;
        continue;
      }
      first = false;
      if (!e.on || !(e.viewHeight > 0) || !(e.height > 0)) continue;
      out.add((
        rect: ui.Rect.fromCenter(center: ui.Offset(e.cx, e.cy), width: e.width, height: e.height),
        k: e.height / e.viewHeight,
      ));
    }
    return out;
  }

  /// 배치에 그릴 것이 있는지 (뷰포트나 선·글자)
  bool layoutHasContent(DwvLayout l) {
    if (l.block < 0 || l.block >= root.drawing.blocks.length) return false;
    return root.drawing.blocks[l.block].entities.any((e) => e is! DwvViewport || (e.id != 1 && e.on));
  }

  /// 배치의 용지 사각형. 한계값이 기본값(12×9)이면 믿지 않고 내용 범위를 쓴다
  ui.Rect? layoutPaperRect(DwvLayout l) {
    final content = l.block >= 0 ? boundsOf(root, l.block) : null;
    final lim = l.limits;
    final w = lim[2] - lim[0], h = lim[3] - lim[1];
    final defaultLimits = lim[0] == 0 && lim[1] == 0 && lim[2] == 12 && lim[3] == 9;
    if (!defaultLimits && w.isFinite && h.isFinite && w > 0 && h > 0 && w < 1e7 && h < 1e7) {
      final r = ui.Rect.fromLTRB(lim[0], lim[1], lim[2], lim[3]);
      return content == null ? r : r.expandToInclude(content);
    }
    if (content != null) return content;
    if (l.paperW > 0 && l.paperH > 0) return ui.Rect.fromLTWH(0, 0, l.paperW, l.paperH);
    return null;
  }

  /// "전체 보기"용 범위: 멀리 떨어진 몇 개 개체 때문에 도면이 점처럼 작아지지 않게,
  /// 개체 중심의 1~99% 구간 안에 있는 개체들만의 범위.
  ui.Rect? mainBounds(CadDoc doc, int block) {
    final all = boundsOf(doc, block);
    if (all == null || block < 0 || block >= doc.drawing.blocks.length) return all;
    final ents = doc.drawing.blocks[block].entities;
    final rects = <ui.Rect>[];
    for (final e in ents) {
      final r = _entityRect(doc, e);
      if (r != null) rects.add(r);
    }
    if (rects.length < 20) return all;
    final xs = rects.map((r) => r.center.dx).toList()..sort();
    final ys = rects.map((r) => r.center.dy).toList()..sort();
    final lo = (rects.length * 0.01).floor(), hi = (rects.length * 0.99).ceil() - 1;
    final win = ui.Rect.fromLTRB(xs[lo], ys[lo], xs[hi], ys[hi]);
    // 구간 크기만큼 여유를 두고 그 안에 중심이 있는 개체만
    final grow = win.inflate(math.max(win.width, win.height) * 0.25);
    ui.Rect? out;
    for (final r in rects) {
      if (!grow.contains(r.center)) continue;
      out = out == null ? r : out.expandToInclude(r);
    }
    return out ?? all;
  }

  ui.Rect? _entityRect(CadDoc doc, DwvEntity e) {
    if (e.layer >= 0 && e.layer < doc.layerHidden.length && doc.layerHidden[e.layer]) return null;
    switch (e) {
      case DwvPolyline(:final pts) when pts.length >= 2:
        var x0 = pts[0], y0 = pts[1], x1 = pts[0], y1 = pts[1];
        for (var i = 2; i + 1 < pts.length; i += 2) {
          final x = pts[i], y = pts[i + 1];
          if (x < x0) x0 = x;
          if (x > x1) x1 = x;
          if (y < y0) y0 = y;
          if (y > y1) y1 = y;
        }
        return ui.Rect.fromLTRB(x0, y0, x1, y1);
      case DwvArc(:final cx, :final cy, :final r):
        return ui.Rect.fromLTRB(cx - r, cy - r, cx + r, cy + r);
      case DwvText(:final x, :final y):
        return ui.Rect.fromLTRB(x, y, x, y);
      case DwvMText(:final x, :final y):
        return ui.Rect.fromLTRB(x, y, x, y);
      case DwvInsert():
        final cb = boundsOf(doc, e.block);
        if (cb == null) return null;
        final blk = doc.drawing.blocks[e.block];
        final m = _insertMatrix(e, blk.baseX, blk.baseY, 0, 0);
        ui.Rect? r;
        final clip = e.clip;
        final src = clip != null ? cb.intersect(_clipPath(clip).getBounds()) : cb;
        for (final c in [src.topLeft, src.topRight, src.bottomLeft, src.bottomRight]) {
          final (px, py) = _apply(m, c.dx, c.dy);
          final pr = ui.Rect.fromLTRB(px, py, px, py);
          r = r == null ? pr : r.expandToInclude(pr);
        }
        return r;
      default:
        return null;
    }
  }
}

