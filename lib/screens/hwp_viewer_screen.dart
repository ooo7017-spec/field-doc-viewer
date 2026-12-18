import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'office_password.dart';
import '../models/file_item.dart';
import '../services/docx_reader.dart';
import '../services/hwp/hwp_reader.dart';
import '../services/local_fs.dart';
import '../widgets/wheel_pan.dart';
import '../widgets/share_button.dart';

/// 한글(.hwp, .hwpx)·워드(.docx) 보기. 쪽 나눔 없이 한 장으로 이어서 보여주고, 두 손가락으로 확대한다.
class HwpViewerScreen extends StatefulWidget {
  const HwpViewerScreen({super.key, required this.document});
  final OpenedDocument document;

  @override
  State<HwpViewerScreen> createState() => _HwpViewerScreenState();
}

class _HwpViewerScreenState extends State<HwpViewerScreen> {
  HwpDoc? _doc;
  String? _error;
  final _ctrl = TransformationController();
  double? _fitFor;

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
      final word = widget.document.displayName.toLowerCase().endsWith('.docx');
      final raw = await LocalFs.readBytes(widget.document.localPath);
      if (!mounted) return;
      final HwpDoc? doc;
      if (word) {
        final bytes = await unlockOfficeFile(context, raw, widget.document.displayName);
        doc = bytes == null ? null : await compute(DocxReader.parse, bytes);
      } else {
        doc = await openHwpFile(context, raw, widget.document.displayName);
      }
      if (doc == null) {
        if (mounted) setState(() => _error = officePasswordCancelled);
        return;
      }
      if (mounted) setState(() => _doc = doc);
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '한글 문서를 읽을 수 없어요.\n$e');
    }
  }

  static const _gap = 12.0;

  double _pageW(HwpDoc d) => d.marginLeft + math.max(d.bodyWidth, _widest(d.blocks)) + d.marginRight;

  static double _widest(List<HwpBlock> bs) {
    var w = 0.0;
    for (final b in bs) {
      if (b is HwpTable) w = math.max(w, _HwpTableView.columns(b).last);
    }
    return w;
  }

  void _fit(double viewW, HwpDoc d) {
    final s = (viewW - _gap * 2) / _pageW(d);
    _ctrl.value = Matrix4.identity()
      ..translateByDouble(_gap, _gap, 0, 1)
      ..scaleByDouble(s, s, 1, 1);
    _fitFor = viewW;
  }

  @override
  Widget build(BuildContext context) {
    final d = _doc;
    return Scaffold(
      backgroundColor: const Color(0xFFE9ECEF),
      appBar: AppBar(
        title: Text(widget.document.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          ShareButton(document: widget.document),
          if (d != null)
            IconButton(
              tooltip: '폭 맞춤',
              onPressed: () => setState(() => _fitFor = null),
              icon: const Icon(Icons.fit_screen_outlined),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: _error != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
            : d == null
                ? const Center(child: CircularProgressIndicator())
                : LayoutBuilder(builder: (context, box) {
                    if (_fitFor != box.maxWidth) _fit(box.maxWidth, d);
                    final pageW = _pageW(d);
                    return InteractiveViewer(
                      transformationController: _ctrl,
                      constrained: false,
                      minScale: 0.1,
                      maxScale: 8,
                      scaleFactor: double.infinity, // 휠은 확대 대신 이동 (WheelPan)
                      boundaryMargin: const EdgeInsets.all(400),
                      child: Container(
                        width: pageW,
                        padding: EdgeInsets.fromLTRB(d.marginLeft, 40, d.marginRight, 60),
                        decoration: const BoxDecoration(
                          color: Colors.white,
                          boxShadow: [BoxShadow(color: Color(0x22000000), blurRadius: 6)],
                        ),
                        child: WheelPan(
                          controller: _ctrl,
                          child: d.blocks.isEmpty
                              ? const Text('보여줄 글이 없어요. (그림·도형만 있는 문서일 수 있어요)', style: TextStyle(fontSize: 11))
                              : _Blocks(d.blocks),
                        ),
                      ),
                    );
                  }),
      ),
    );
  }
}

class _Blocks extends StatelessWidget {
  const _Blocks(this.blocks);
  final List<HwpBlock> blocks;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [for (final b in blocks) _block(b)],
    );
  }

  static Widget _block(HwpBlock b) => switch (b) {
        HwpPara p => _ParaView(p),
        HwpTable t => Align(alignment: Alignment.centerLeft, child: _HwpTableView(t)),
        HwpImage i => _ImageView(i),
      };
}

class _ParaView extends StatelessWidget {
  const _ParaView(this.p);
  final HwpPara p;

  @override
  Widget build(BuildContext context) {
    final size = p.runs.isEmpty ? 10.0 : p.runs.first.size;
    final spans = <InlineSpan>[
      if (p.firstLine > 0) WidgetSpan(child: SizedBox(width: p.firstLine)),
      for (final r in p.runs)
        TextSpan(
          text: r.text.isEmpty ? ' ' : r.text,
          style: TextStyle(
            fontSize: r.size,
            fontWeight: r.bold ? FontWeight.w700 : FontWeight.w400,
            fontStyle: r.italic ? FontStyle.italic : FontStyle.normal,
            decoration: r.underline ? TextDecoration.underline : null,
            color: Color(r.color),
          ),
        ),
    ];
    return Padding(
      padding: EdgeInsets.only(left: p.indentLeft, top: p.spaceBefore, bottom: p.spaceAfter),
      child: Text.rich(
        TextSpan(children: spans),
        textAlign: switch (p.align) {
          HwpAlign.left => TextAlign.left,
          HwpAlign.right => TextAlign.right,
          HwpAlign.center => TextAlign.center,
          HwpAlign.justify => TextAlign.justify,
        },
        textScaler: TextScaler.noScaling,
        style: TextStyle(fontSize: size, height: p.lineHeight * 0.92, color: Colors.black),
      ),
    );
  }
}

class _ImageView extends StatelessWidget {
  const _ImageView(this.i);
  final HwpImage i;

  @override
  Widget build(BuildContext context) {
    final w = math.max(i.width, 8.0), h = math.max(i.height, 8.0);
    final bytes = i.bytes;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Align(
        alignment: Alignment.centerLeft,
        child: LayoutBuilder(builder: (context, box) {
          final scale = box.maxWidth.isFinite && w > box.maxWidth ? box.maxWidth / w : 1.0;
          return SizedBox(
            width: w * scale,
            height: h * scale,
            child: bytes == null
                ? Container(
                    color: const Color(0xFFF1F3F5),
                    alignment: Alignment.center,
                    child: const Text('그림', style: TextStyle(fontSize: 9, color: Color(0xFF8A96A3))),
                  )
                : Image.memory(bytes, fit: BoxFit.fill, gaplessPlayback: true, errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFFF1F3F5))),
          );
        }),
      ),
    );
  }
}

/// 표: 칸 너비는 파일에 적힌 대로, 높이는 내용에 맞춰 늘린다 (합친 칸 포함).
class _HwpTableView extends StatelessWidget {
  const _HwpTableView(this.t);
  final HwpTable t;

  /// 열 경계 x 위치 (cols+1개)
  static List<double> columns(HwpTable t) {
    final n = math.max(t.cols, 1);
    final x = List<double?>.filled(n + 1, null)..[0] = 0;
    final rows = <int, List<HwpCell>>{};
    for (final c in t.cells) {
      (rows[c.row] ??= []).add(c);
    }
    // 같은 행에서 왼쪽부터 너비를 더해 경계를 찾는다
    for (var pass = 0; pass < 3; pass++) {
      for (final cs in rows.values) {
        cs.sort((a, b) => a.col.compareTo(b.col));
        for (final c in cs) {
          final s = c.col.clamp(0, n), e = (c.col + c.colSpan).clamp(0, n);
          if (x[s] != null && x[e] == null) x[e] = x[s]! + c.width;
          if (x[e] != null && x[s] == null) x[s] = x[e]! - c.width;
        }
      }
    }
    // 빈 경계는 앞뒤 사이를 나눠 채운다
    var last = 0;
    for (var i = 1; i <= n; i++) {
      if (x[i] == null) continue;
      for (var k = last + 1; k < i; k++) {
        x[k] = x[last]! + (x[i]! - x[last]!) * (k - last) / (i - last);
      }
      last = i;
    }
    for (var k = last + 1; k <= n; k++) {
      x[k] = x[k - 1]! + 40;
    }
    final out = x.map((v) => v!).toList();
    for (var i = 1; i <= n; i++) {
      if (out[i] < out[i - 1] + 4) out[i] = out[i - 1] + 4;
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final xs = columns(t);
    final rows = math.max(t.rows, 1);
    final minH = List<double>.filled(rows, 0);
    for (final c in t.cells) {
      if (c.rowSpan == 1 && c.row < rows) minH[c.row] = math.max(minH[c.row], c.height);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: _TableLayout(
        xs: xs,
        minRowHeights: minH,
        children: [
          for (final c in t.cells)
            _CellData(
              row: c.row.clamp(0, rows - 1),
              col: c.col.clamp(0, xs.length - 2),
              rowSpan: c.rowSpan,
              colSpan: c.colSpan,
              child: Container(
                decoration: BoxDecoration(
                  color: c.fill != null ? Color(c.fill!) : null,
                  border: Border.all(color: const Color(0xFF333333), width: 0.4),
                ),
                padding: EdgeInsets.fromLTRB(c.padding[0], c.padding[2], c.padding[1], c.padding[3]),
                alignment: switch (c.vAlign) {
                  0 => Alignment.topLeft,
                  2 => Alignment.bottomLeft,
                  _ => Alignment.centerLeft,
                },
                child: _Blocks(c.blocks),
              ),
            ),
        ],
      ),
    );
  }
}

class _CellData extends ParentDataWidget<_CellParent> {
  const _CellData({required this.row, required this.col, required this.rowSpan, required this.colSpan, required super.child});
  final int row, col, rowSpan, colSpan;

  @override
  void applyParentData(RenderObject renderObject) {
    final pd = renderObject.parentData as _CellParent;
    pd
      ..row = row
      ..col = col
      ..rowSpan = rowSpan
      ..colSpan = colSpan;
    renderObject.parent?.markNeedsLayout();
  }

  @override
  Type get debugTypicalAncestorWidgetClass => _TableLayout;
}

class _CellParent extends ContainerBoxParentData<RenderBox> {
  int row = 0, col = 0, rowSpan = 1, colSpan = 1;
}

class _TableLayout extends MultiChildRenderObjectWidget {
  const _TableLayout({required this.xs, required this.minRowHeights, required super.children});
  final List<double> xs;
  final List<double> minRowHeights;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderTable(xs, minRowHeights);

  @override
  void updateRenderObject(BuildContext context, _RenderTable r) {
    r
      ..xs = xs
      ..minRowHeights = minRowHeights
      ..markNeedsLayout();
  }
}

class _RenderTable extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _CellParent>, RenderBoxContainerDefaultsMixin<RenderBox, _CellParent> {
  _RenderTable(this.xs, this.minRowHeights);
  List<double> xs;
  List<double> minRowHeights;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _CellParent) child.parentData = _CellParent();
  }

  @override
  void performLayout() {
    final n = xs.length - 1;
    final rows = minRowHeights.length;
    final h = List<double>.of(minRowHeights);
    double colW(_CellParent p) => xs[(p.col + p.colSpan).clamp(0, n)] - xs[p.col.clamp(0, n)];

    final heights = <RenderBox, double>{};
    var child = firstChild;
    while (child != null) {
      final p = child.parentData as _CellParent;
      child.layout(BoxConstraints.tightFor(width: math.max(colW(p), 1)), parentUsesSize: true);
      heights[child] = child.size.height;
      if (p.rowSpan == 1) h[p.row] = math.max(h[p.row], child.size.height);
      child = p.nextSibling;
    }
    // 합친 칸: 모자라면 마지막 행을 늘린다
    child = firstChild;
    while (child != null) {
      final p = child.parentData as _CellParent;
      if (p.rowSpan > 1) {
        final e = math.min(p.row + p.rowSpan, rows);
        var sum = 0.0;
        for (var r = p.row; r < e; r++) {
          sum += h[r];
        }
        final need = heights[child]! - sum;
        if (need > 0) h[e - 1] += need;
      }
      child = p.nextSibling;
    }
    final ys = List<double>.filled(rows + 1, 0);
    for (var r = 0; r < rows; r++) {
      ys[r + 1] = ys[r] + h[r];
    }
    child = firstChild;
    while (child != null) {
      final p = child.parentData as _CellParent;
      final e = math.min(p.row + p.rowSpan, rows);
      final cellH = ys[e] - ys[p.row];
      child.layout(BoxConstraints.tight(Size(math.max(colW(p), 1), math.max(cellH, 1))));
      p.offset = Offset(xs[p.col.clamp(0, n)], ys[p.row]);
      child = p.nextSibling;
    }
    size = constraints.constrain(Size(xs.last, ys.last));
  }

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) => defaultHitTestChildren(result, position: position);
}
