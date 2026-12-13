import 'package:material_ui/material_ui.dart';

import '../models/annotation.dart';
import '../models/memo_shape.dart';
import 'measure_draft.dart';
import 'memo_painter.dart';
import 'shape_options.dart';

/// 메모 모드에서 페이지 위에 올라가는 입력 층.
/// 손가락 하나: 그리기 / 손가락 둘: 확대·이동 (바깥의 InteractiveViewer가 처리)
class MemoLayer extends StatefulWidget {
  const MemoLayer({
    super.key,
    required this.memo,
    required this.pageIndex,
    required this.tool,
    required this.color,
    required this.onChanged,
    required this.onPlace,
    required this.draft,
    required this.onMeasureDone,
    this.shape,
    this.onMeasureTap,
  });

  /// 치수 도구에서 이미 넣은 치수의 숫자를 눌렀을 때
  final Future<void> Function(Measure m)? onMeasureTap;

  /// 도형 도구 설정
  final ShapeSettings? shape;

  final DocumentMemo memo;
  final int pageIndex;
  final MemoTool tool;
  final Color color;
  final VoidCallback onChanged;

  /// 글자·핀 도구로 페이지를 눌렀을 때 (위치는 비율 좌표)
  final Future<void> Function(MemoTool tool, Offset position) onPlace;

  /// 치수 도구에서 찍고 있는 점
  final MeasureDraft draft;

  /// 치수 점을 다 찍었을 때
  final Future<void> Function(MeasureMode mode, List<Offset> points) onMeasureDone;

  @override
  State<MemoLayer> createState() => _MemoLayerState();
}

class _MemoLayerState extends State<MemoLayer> {
  final Set<int> _pointers = {};
  Stroke? _active;
  ShapeNote? _shape;
  bool _addedThisDown = false;
  Offset? _downAt;
  bool _movedFar = false;

  Offset _norm(Offset local, Size size) => Offset(
        (local.dx / size.width).clamp(0.0, 1.0),
        (local.dy / size.height).clamp(0.0, 1.0),
      );

  void _down(PointerDownEvent e, Size size) {
    _pointers.add(e.pointer);
    final d = widget.draft;
    if (_pointers.length > 1) {
      // 두 손가락이면 확대·이동이므로 그리던 선·방금 찍은 점은 취소
      setState(() {
        _active = null;
        _shape = null;
      });
      if (_addedThisDown && d.points.isNotEmpty) {
        d.points.removeLast();
        d.dragging = false;
        _addedThisDown = false;
        d.changed();
      }
      return;
    }
    final pt = _norm(e.localPosition, size);
    _downAt = e.localPosition;
    _movedFar = false;
    switch (widget.tool) {
      case MemoTool.measure:
        d.points.add(pt);
        d.dragging = true;
        _addedThisDown = true;
        d.changed();
      case MemoTool.pen:
      case MemoTool.highlighter:
        final hl = widget.tool == MemoTool.highlighter;
        setState(() => _active = Stroke(
              color: widget.color,
              width: hl ? 0.018 : 0.0035,
              highlighter: hl,
              points: [pt],
            ));
      case MemoTool.shape:
        final st = widget.shape ?? ShapeSettings();
        setState(() => _shape = ShapeNote(
              kind: st.kind,
              a: pt,
              b: pt,
              color: widget.color,
              fill: st.fillWithAlpha,
              width: shapeWidthsPx[st.width] * 0.00117,
            ));
      case MemoTool.eraser:
        if (widget.memo.eraseAt(widget.pageIndex, pt)) widget.onChanged();
      case MemoTool.text:
      case MemoTool.pin:
        break;
    }
  }

  void _move(PointerMoveEvent e, Size size) {
    if (_pointers.length != 1) return;
    final pt = _norm(e.localPosition, size);
    if (_downAt != null && (e.localPosition - _downAt!).distance > 12) _movedFar = true;
    if (widget.tool == MemoTool.measure) {
      final d = widget.draft;
      if (d.dragging && d.points.isNotEmpty) {
        d.points[d.points.length - 1] = pt;
        d.changed();
      }
      return;
    }
    final sh = _shape;
    if (sh != null) {
      setState(() => _shape = ShapeNote(kind: sh.kind, a: sh.a, b: pt, color: sh.color, fill: sh.fill, width: sh.width));
      return;
    }
    if (_active != null) {
      setState(() => _active!.points.add(pt));
    } else if (widget.tool == MemoTool.eraser) {
      if (widget.memo.eraseAt(widget.pageIndex, pt)) widget.onChanged();
    }
  }

  Future<void> _up(PointerUpEvent e, Size size) async {
    final wasSingle = _pointers.length == 1;
    _pointers.remove(e.pointer);
    if (!wasSingle) return;
    if (widget.tool == MemoTool.measure) {
      final d = widget.draft;
      if (!_addedThisDown) return;
      _addedThisDown = false;
      d.dragging = false;
      // 처음 점을 찍으려던 게 아니라 넣은 치수의 숫자를 누른 것이면 그 치수를 고른다
      if (!_movedFar && d.points.length == 1 && widget.onMeasureTap != null) {
        final hit = widget.memo.measureLabelAt(widget.pageIndex, _norm(e.localPosition, size), size);
        if (hit != null) {
          d.points.clear();
          d.changed();
          await widget.onMeasureTap!(hit);
          return;
        }
      }
      final pts = d.points;
      final need = d.mode.pointCount;
      var done = need != null && pts.length >= need;
      if (d.mode == MeasureMode.area && pts.length >= 4) {
        // 첫 점 가까이를 다시 누르면 구역을 닫는다
        final first = Offset(pts.first.dx * size.width, pts.first.dy * size.height);
        final last = Offset(pts.last.dx * size.width, pts.last.dy * size.height);
        if ((first - last).distance < size.width * 0.025) {
          pts.removeLast();
          done = true;
        }
      }
      d.changed();
      if (done) {
        final copy = List<Offset>.of(pts);
        d.clear();
        await widget.onMeasureDone(d.mode, copy);
      }
      return;
    }
    final sh = _shape;
    if (sh != null) {
      final w = (sh.b.dx - sh.a.dx).abs() * size.width, h = (sh.b.dy - sh.a.dy).abs() * size.height;
      setState(() => _shape = null);
      if (w > 4 || h > 4) {
        widget.memo.addShape(widget.pageIndex, sh);
        widget.onChanged();
      }
      return;
    }
    if (_active != null) {
      widget.memo.addStroke(widget.pageIndex, _active!);
      setState(() => _active = null);
      widget.onChanged();
    } else if (widget.tool == MemoTool.text || widget.tool == MemoTool.pin) {
      await widget.onPlace(widget.tool, _norm(e.localPosition, size));
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final size = Size(c.maxWidth, c.maxHeight);
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => _down(e, size),
        onPointerMove: (e) => _move(e, size),
        onPointerUp: (e) => _up(e, size),
        onPointerCancel: (e) {
          _pointers.remove(e.pointer);
          setState(() {
            _active = null;
            _shape = null;
          });
          if (_addedThisDown && widget.draft.points.isNotEmpty) {
            widget.draft.points.removeLast();
            widget.draft.dragging = false;
            widget.draft.changed();
          }
          _addedThisDown = false;
        },
        child: CustomPaint(
          size: size,
          painter: MemoPainter(
            widget.memo.pageIfAny(widget.pageIndex),
            active: _active,
            activeShape: _shape,
            draft: widget.tool == MemoTool.measure ? widget.draft : null,
            draftColor: widget.color,
            repaint: widget.draft,
          ),
        ),
      );
    });
  }
}
