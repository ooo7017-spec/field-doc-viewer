import 'package:material_ui/material_ui.dart';

import '../models/annotation.dart';
import 'memo_painter.dart';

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
    required this.onRequestText,
  });

  final DocumentMemo memo;
  final int pageIndex;
  final MemoTool tool;
  final Color color;
  final VoidCallback onChanged;

  /// 글자 도구로 눌렀을 때 입력할 글을 물어본다.
  final Future<String?> Function() onRequestText;

  @override
  State<MemoLayer> createState() => _MemoLayerState();
}

class _MemoLayerState extends State<MemoLayer> {
  final Set<int> _pointers = {};
  Stroke? _active;

  Offset _norm(Offset local, Size size) => Offset(
        (local.dx / size.width).clamp(0.0, 1.0),
        (local.dy / size.height).clamp(0.0, 1.0),
      );

  void _down(PointerDownEvent e, Size size) {
    _pointers.add(e.pointer);
    if (_pointers.length > 1) {
      // 두 손가락이면 확대·이동이므로 그리던 선은 취소
      setState(() => _active = null);
      return;
    }
    final pt = _norm(e.localPosition, size);
    switch (widget.tool) {
      case MemoTool.pen:
      case MemoTool.highlighter:
        final hl = widget.tool == MemoTool.highlighter;
        setState(() => _active = Stroke(
              color: widget.color,
              width: hl ? 0.018 : 0.0035,
              highlighter: hl,
              points: [pt],
            ));
      case MemoTool.eraser:
        if (widget.memo.eraseAt(widget.pageIndex, pt)) widget.onChanged();
      case MemoTool.text:
        break;
    }
  }

  void _move(PointerMoveEvent e, Size size) {
    if (_pointers.length != 1) return;
    final pt = _norm(e.localPosition, size);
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
    if (_active != null) {
      widget.memo.addStroke(widget.pageIndex, _active!);
      setState(() => _active = null);
      widget.onChanged();
    } else if (widget.tool == MemoTool.text) {
      final pos = _norm(e.localPosition, size);
      final text = await widget.onRequestText();
      if (text != null && text.trim().isNotEmpty) {
        widget.memo.addNote(
          widget.pageIndex,
          TextNote(position: pos, text: text.trim(), color: widget.color),
        );
        widget.onChanged();
      }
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
          setState(() => _active = null);
        },
        child: CustomPaint(
          size: size,
          painter: MemoPainter(widget.memo.pageIfAny(widget.pageIndex), active: _active),
        ),
      );
    });
  }
}
