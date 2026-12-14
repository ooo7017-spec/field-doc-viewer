import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'office_password.dart';
import '../models/file_item.dart';
import '../services/local_fs.dart';
import '../services/xlsx_reader.dart';
import '../widgets/wheel_pan.dart';
import '../widgets/share_button.dart';

/// 엑셀(.xlsx) 보기: 시트 탭, 확대·이동, 머리글(A·B·C / 1·2·3) 고정.
class ExcelViewerScreen extends StatefulWidget {
  const ExcelViewerScreen({super.key, required this.document});
  final OpenedDocument document;

  @override
  State<ExcelViewerScreen> createState() => _ExcelViewerScreenState();
}

class _ExcelViewerScreenState extends State<ExcelViewerScreen> {
  XlsxBook? _book;
  String? _error;
  int _sheet = 0;
  final _ctrl = TransformationController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final raw = await LocalFs.readBytes(widget.document.localPath);
      if (!mounted) return;
      final bytes = await unlockOfficeFile(context, raw, widget.document.displayName);
      if (bytes == null) {
        if (mounted) setState(() => _error = officePasswordCancelled);
        return;
      }
      final book = await compute(XlsxBook.parse, bytes);
      if (mounted) setState(() => _book = book);
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '엑셀 파일을 읽을 수 없어요.\n$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = _book;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.document.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          ShareButton(document: widget.document),
          IconButton(
            tooltip: '처음 위치로',
            onPressed: () => _ctrl.value = Matrix4.identity(),
            icon: const Icon(Icons.fit_screen_outlined),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: _error != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
            : book == null
                ? const Center(child: CircularProgressIndicator())
                : Column(children: [
                    Expanded(child: _SheetView(key: ValueKey(_sheet), sheet: book.sheets[_sheet], ctrl: _ctrl)),
                    if (book.sheets.length > 1)
                      Container(
                        height: 48,
                        decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFD5DCE3)))),
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          children: [
                            for (var i = 0; i < book.sheets.length; i++)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  label: Text(book.sheets[i].name),
                                  selected: i == _sheet,
                                  onSelected: (_) => setState(() {
                                    _sheet = i;
                                    _ctrl.value = Matrix4.identity();
                                  }),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ]),
      ),
    );
  }
}

/// 시트 한 장. 보이는 칸만 그린다.
class _SheetView extends StatefulWidget {
  const _SheetView({super.key, required this.sheet, required this.ctrl});
  final XlsxSheet sheet;
  final TransformationController ctrl;

  @override
  State<_SheetView> createState() => _SheetViewState();
}

class _SheetViewState extends State<_SheetView> {
  late final _Layout _l = _Layout(widget.sheet);

  @override
  Widget build(BuildContext context) {
    final l = _l;
    return Stack(children: [
      Positioned.fill(
        left: _Layout.headW,
        top: _Layout.headH,
        child: Container(
          color: Colors.white,
          child: InteractiveViewer(
            transformationController: widget.ctrl,
            constrained: false,
            minScale: 0.2,
            maxScale: 6,
            scaleFactor: double.infinity, // 휠은 확대 대신 이동 (WheelPan)
            boundaryMargin: EdgeInsets.zero,
            child: SizedBox(
              width: math.max(l.width, 1),
              height: math.max(l.height, 1),
              child: WheelPan(controller: widget.ctrl, child: CustomPaint(painter: _CellsPainter(l))),
            ),
          ),
        ),
      ),
      // 머리글: 열(A B C), 행(1 2 3). 표를 움직이면 같이 움직인다
      Positioned(
        left: _Layout.headW,
        right: 0,
        top: 0,
        height: _Layout.headH,
        child: ClipRect(child: CustomPaint(painter: _HeaderPainter(l, widget.ctrl, columns: true))),
      ),
      Positioned(
        left: 0,
        top: _Layout.headH,
        bottom: 0,
        width: _Layout.headW,
        child: ClipRect(child: CustomPaint(painter: _HeaderPainter(l, widget.ctrl, columns: false))),
      ),
      const Positioned(
        left: 0,
        top: 0,
        width: _Layout.headW,
        height: _Layout.headH,
        child: ColoredBox(color: Color(0xFFEFF2F5)),
      ),
    ]);
  }
}

class _Layout {
  _Layout(this.s) {
    // 데이터가 끝나도 조금 더 칸을 보여준다 (엑셀처럼)
    nCols = math.max(s.cols, 1) + 3;
    nRows = math.max(s.rows, 1) + 5;
    x = List<double>.filled(nCols + 1, 0);
    for (var c = 0; c < nCols; c++) {
      x[c + 1] = x[c] + s.colPx(c);
    }
    y = List<double>.filled(nRows + 1, 0);
    for (var r = 0; r < nRows; r++) {
      y[r + 1] = y[r] + s.rowPx(r);
    }
    for (final m in s.merges) {
      if ((m.r2 - m.r1 + 1) * (m.c2 - m.c1 + 1) > 200000) continue;
      for (var r = m.r1; r <= m.r2; r++) {
        for (var c = m.c1; c <= m.c2; c++) {
          covered[r * 20000 + c] = m;
        }
      }
    }
  }

  static const double headW = 44;
  static const double headH = 24;

  final XlsxSheet s;
  late final int nCols, nRows;
  late final List<double> x, y;
  final Map<int, XlsxMerge> covered = {};

  double get width => x.last;
  double get height => y.last;

  /// v 위치가 들어 있는 칸 번호
  static int find(List<double> edges, double v) {
    var lo = 0, hi = edges.length - 2;
    if (hi < 0) return 0;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (edges[mid] <= v) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }
}

class _CellsPainter extends CustomPainter {
  _CellsPainter(this.l);
  final _Layout l;

  static const _grid = Color(0xFFE1E5EA);
  static const _ink = Color(0xFF16202B);

  @override
  void paint(Canvas canvas, Size size) {
    final s = l.s;
    final view = canvas.getLocalClipBounds();
    final c0 = _Layout.find(l.x, math.max(0, view.left));
    final c1 = _Layout.find(l.x, math.min(l.width - 0.01, view.right));
    final r0 = _Layout.find(l.y, math.max(0, view.top));
    final r1 = _Layout.find(l.y, math.min(l.height - 0.01, view.bottom));
    if (r1 - r0 > 3000 || c1 - c0 > 1000) {
      // 아주 작게 줄였을 때: 칸 대신 채우기만 대략
      canvas.drawRect(view, Paint()..color = const Color(0xFFF7F8FA));
      return;
    }
    final paint = Paint();

    // 1) 채우기
    for (var r = r0; r <= r1; r++) {
      final row = s.cells[r];
      if (row == null) continue;
      for (var c = c0; c <= c1; c++) {
        final cell = row[c];
        if (cell?.style.fill == null) continue;
        final rect = _rectOf(r, c);
        if (rect == null) continue;
        paint.color = Color(cell!.style.fill!);
        canvas.drawRect(rect, paint);
      }
    }
    // 병합된 칸의 채우기 (왼쪽 위 칸이 화면 밖일 때도)
    for (final m in s.merges) {
      if (m.r2 < r0 || m.r1 > r1 || m.c2 < c0 || m.c1 > c1) continue;
      final cell = s.cell(m.r1, m.c1);
      if (cell?.style.fill == null) continue;
      paint.color = Color(cell!.style.fill!);
      canvas.drawRect(Rect.fromLTRB(l.x[m.c1], l.y[m.r1], l.x[m.c2 + 1], l.y[m.r2 + 1]), paint);
    }

    // 2) 눈금선 (병합 칸 안쪽은 빼고)
    if (s.showGrid) {
      paint
        ..color = _grid
        ..strokeWidth = 1;
      for (var r = r0; r <= r1 + 1 && r <= l.nRows; r++) {
        for (var c = c0; c <= c1; c++) {
          final m = l.covered[r * 20000 + c];
          if (m != null && r > m.r1 && r <= m.r2) continue;
          final yy = l.y[r];
          canvas.drawLine(Offset(l.x[c], yy), Offset(l.x[c + 1], yy), paint);
        }
      }
      for (var c = c0; c <= c1 + 1 && c <= l.nCols; c++) {
        for (var r = r0; r <= r1; r++) {
          final m = l.covered[r * 20000 + c];
          if (m != null && c > m.c1 && c <= m.c2) continue;
          final xx = l.x[c];
          canvas.drawLine(Offset(xx, l.y[r]), Offset(xx, l.y[r + 1]), paint);
        }
      }
    }

    // 3) 테두리
    paint
      ..color = const Color(0xFF3A4652)
      ..strokeWidth = 1;
    for (var r = r0; r <= r1; r++) {
      final row = s.cells[r];
      if (row == null) continue;
      for (var c = c0; c <= c1; c++) {
        final b = row[c]?.style.border ?? 0;
        if (b == 0) continue;
        final m = l.covered[r * 20000 + c];
        final rect = m != null && m.r1 == r && m.c1 == c
            ? Rect.fromLTRB(l.x[m.c1], l.y[m.r1], l.x[m.c2 + 1], l.y[m.r2 + 1])
            : Rect.fromLTRB(l.x[c], l.y[r], l.x[c + 1], l.y[r + 1]);
        if (b & 1 != 0) canvas.drawLine(rect.topLeft, rect.bottomLeft, paint);
        if (b & 2 != 0) canvas.drawLine(rect.topRight, rect.bottomRight, paint);
        if (b & 4 != 0) canvas.drawLine(rect.topLeft, rect.topRight, paint);
        if (b & 8 != 0) canvas.drawLine(rect.bottomLeft, rect.bottomRight, paint);
      }
    }

    // 4) 글자. 병합 칸은 왼쪽 위 칸이 화면 밖이어도 그린다
    final drawn = <XlsxMerge>{};
    for (final m in s.merges) {
      if (m.r2 < r0 || m.r1 > r1 || m.c2 < c0 || m.c1 > c1) continue;
      final cell = s.cell(m.r1, m.c1);
      if (cell != null && cell.text.isNotEmpty) {
        _text(canvas, cell, Rect.fromLTRB(l.x[m.c1], l.y[m.r1], l.x[m.c2 + 1], l.y[m.r2 + 1]), null);
      }
      drawn.add(m);
    }
    // 왼쪽 정렬 글자는 오른쪽 빈칸으로 넘쳐 보이게: 화면 왼쪽 밖에서 시작한 글자도 찾는다
    final cStart = math.max(0, c0 - 20);
    for (var r = r0; r <= r1; r++) {
      final row = s.cells[r];
      if (row == null) continue;
      for (var c = cStart; c <= c1; c++) {
        final cell = row[c];
        if (cell == null || cell.text.isEmpty) continue;
        if (l.covered.containsKey(r * 20000 + c)) continue;
        var rect = Rect.fromLTRB(l.x[c], l.y[r], l.x[c + 1], l.y[r + 1]);
        Rect? clip;
        final align = _align(cell);
        if (!cell.style.wrap && align == TextAlign.left) {
          var e = c + 1;
          while (e < l.nCols && e <= c1 + 20 && (row[e] == null || row[e]!.text.isEmpty) && !l.covered.containsKey(r * 20000 + e)) {
            e++;
          }
          clip = Rect.fromLTRB(rect.left, rect.top, l.x[e], rect.bottom);
        }
        if (c < c0 && (clip == null || clip.right < l.x[c0])) continue;
        _text(canvas, cell, rect, clip);
      }
    }
  }

  Rect? _rectOf(int r, int c) {
    final m = l.covered[r * 20000 + c];
    if (m != null) return null; // 병합은 따로 칠한다
    return Rect.fromLTRB(l.x[c], l.y[r], l.x[c + 1], l.y[r + 1]);
  }

  static TextAlign _align(XlsxCell cell) => switch (cell.style.hAlign) {
        'center' || 'centerContinuous' => TextAlign.center,
        'right' => TextAlign.right,
        'left' || 'fill' || 'justify' || 'distributed' => TextAlign.left,
        _ => cell.numeric ? TextAlign.right : TextAlign.left,
      };

  void _text(Canvas canvas, XlsxCell cell, Rect rect, Rect? clip) {
    if (rect.width <= 0 || rect.height <= 0) return;
    final st = cell.style;
    final align = _align(cell);
    final tp = TextPainter(
      text: TextSpan(
        text: cell.text,
        style: TextStyle(
          fontSize: st.fontSize * 4 / 3,
          height: 1.15,
          color: st.color != null ? Color(st.color!) : _ink,
          fontWeight: st.bold ? FontWeight.w700 : FontWeight.w400,
          fontStyle: st.italic ? FontStyle.italic : FontStyle.normal,
        ),
      ),
      textAlign: align,
      textDirection: TextDirection.ltr,
      maxLines: st.wrap ? null : 1,
    );
    const pad = 3.0;
    final inner = (clip ?? rect).width - pad * 2;
    tp.layout(maxWidth: st.wrap ? math.max(1, rect.width - pad * 2) : double.infinity);
    double dx;
    if (st.wrap) {
      dx = rect.left + pad;
    } else {
      dx = switch (align) {
        TextAlign.center => rect.center.dx - tp.width / 2,
        TextAlign.right => rect.right - pad - tp.width,
        _ => rect.left + pad,
      };
    }
    // 숫자가 칸보다 길면 엑셀처럼 ###
    if (cell.numeric && !st.wrap && tp.width > inner && clip == null) {
      tp.text = TextSpan(text: '#' * math.max(1, (inner / (st.fontSize * 0.75)).floor()), style: tp.text!.style);
      tp.layout();
      dx = rect.right - pad - tp.width;
    }
    final dy = switch (st.vAlign) {
      'top' => rect.top + 1,
      'center' => rect.center.dy - tp.height / 2,
      _ => rect.bottom - tp.height - 1,
    };
    canvas.save();
    canvas.clipRect(clip ?? rect);
    tp.paint(canvas, Offset(dx, dy));
    canvas.restore();
    tp.dispose();
  }

  @override
  bool shouldRepaint(_CellsPainter old) => old.l != l;
}

class _HeaderPainter extends CustomPainter {
  _HeaderPainter(this.l, this.ctrl, {required this.columns}) : super(repaint: ctrl);
  final _Layout l;
  final TransformationController ctrl;
  final bool columns;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFEFF2F5));
    final m = ctrl.value;
    final scale = m.getMaxScaleOnAxis();
    final tx = m.getTranslation().x, ty = m.getTranslation().y;
    final line = Paint()
      ..color = const Color(0xFFCBD3DC)
      ..strokeWidth = 1;
    final edges = columns ? l.x : l.y;
    final off = columns ? tx : ty;
    final extent = columns ? size.width : size.height;
    final i0 = _Layout.find(edges, math.max(0, -off / scale));
    final i1 = _Layout.find(edges, math.min(edges.last - 0.01, (extent - off) / scale));
    final fs = (11 * scale.clamp(0.6, 1.4)).toDouble();
    for (var i = i0; i <= i1; i++) {
      final a = edges[i] * scale + off, b = edges[i + 1] * scale + off;
      if (b - a < 1) continue;
      final label = columns ? XlsxBook.colName(i) : '${i + 1}';
      final tp = TextPainter(
        text: TextSpan(text: label, style: TextStyle(fontSize: fs, color: const Color(0xFF5B6875))),
        textDirection: TextDirection.ltr,
      )..layout();
      if (columns) {
        canvas.drawLine(Offset(b, 0), Offset(b, size.height), line);
        if (tp.width < b - a) tp.paint(canvas, Offset((a + b - tp.width) / 2, (size.height - tp.height) / 2));
      } else {
        canvas.drawLine(Offset(0, b), Offset(size.width, b), line);
        if (tp.height < b - a + 2) tp.paint(canvas, Offset((size.width - tp.width) / 2, (a + b - tp.height) / 2));
      }
      tp.dispose();
    }
    if (columns) {
      canvas.drawLine(Offset(0, size.height - 0.5), Offset(size.width, size.height - 0.5), line);
    } else {
      canvas.drawLine(Offset(size.width - 0.5, 0), Offset(size.width - 0.5, size.height), line);
    }
  }

  @override
  bool shouldRepaint(_HeaderPainter old) => old.l != l || old.columns != columns;
}
