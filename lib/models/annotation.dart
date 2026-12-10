import 'dart:ui';

/// 메모 도구 종류.
enum MemoTool { pen, highlighter, text, eraser }

/// 손으로 그린 선 하나. 좌표는 페이지 크기에 대한 비율(0~1)로 저장해서
/// 화면 크기나 확대 배율이 달라도 같은 위치에 그려진다.
class Stroke {
  Stroke({
    required this.color,
    required this.width,
    required this.highlighter,
    List<Offset>? points,
  }) : points = points ?? [];

  final Color color;

  /// 선 굵기 (페이지 가로 길이 대비 비율)
  final double width;
  final bool highlighter;
  final List<Offset> points;
}

/// 글자 메모. [position]은 글상자 왼쪽 위 모서리(비율 좌표).
class TextNote {
  TextNote({
    required this.position,
    required this.text,
    required this.color,
    this.fontSize = 0.022,
  });

  final Offset position;
  final String text;
  final Color color;

  /// 글자 크기 (페이지 가로 길이 대비 비율)
  final double fontSize;

  /// 글상자 최대 너비 (페이지 가로 길이 대비 비율)
  static const double maxWidth = 0.42;
}

/// 한 페이지의 메모들.
class PageMemo {
  final List<Stroke> strokes = [];
  final List<TextNote> notes = [];

  bool get isEmpty => strokes.isEmpty && notes.isEmpty;
}

/// 문서 전체의 메모. 페이지 번호는 0부터 시작.
class DocumentMemo {
  final Map<int, PageMemo> _pages = {};
  final List<_HistoryEntry> _history = [];

  PageMemo page(int index) => _pages.putIfAbsent(index, PageMemo.new);
  PageMemo? pageIfAny(int index) => _pages[index];

  Iterable<int> get annotatedPages =>
      _pages.entries.where((e) => !e.value.isEmpty).map((e) => e.key);

  bool get isEmpty => annotatedPages.isEmpty;
  bool get canUndo => _history.isNotEmpty;

  void addStroke(int pageIndex, Stroke s) {
    page(pageIndex).strokes.add(s);
    _history.add(_HistoryEntry.added(pageIndex, s));
  }

  void addNote(int pageIndex, TextNote n) {
    page(pageIndex).notes.add(n);
    _history.add(_HistoryEntry.added(pageIndex, n));
  }

  /// [point] 근처(비율 좌표 [radius] 이내)의 메모 하나를 지운다.
  bool eraseAt(int pageIndex, Offset point, {double radius = 0.02}) {
    final p = _pages[pageIndex];
    if (p == null) return false;
    for (var i = p.notes.length - 1; i >= 0; i--) {
      final n = p.notes[i];
      final box = Rect.fromLTWH(
          n.position.dx, n.position.dy, TextNote.maxWidth, n.fontSize * 3);
      if (box.inflate(radius).contains(point)) {
        p.notes.removeAt(i);
        _history.add(_HistoryEntry.removed(pageIndex, n, i));
        return true;
      }
    }
    for (var i = p.strokes.length - 1; i >= 0; i--) {
      final s = p.strokes[i];
      if (s.points.any((q) => (q - point).distance <= radius + s.width)) {
        p.strokes.removeAt(i);
        _history.add(_HistoryEntry.removed(pageIndex, s, i));
        return true;
      }
    }
    return false;
  }

  void undo() {
    if (_history.isEmpty) return;
    final h = _history.removeLast();
    final p = page(h.pageIndex);
    final item = h.item;
    if (h.wasAdded) {
      if (item is Stroke) p.strokes.remove(item);
      if (item is TextNote) p.notes.remove(item);
    } else {
      if (item is Stroke) p.strokes.insert(h.index!.clamp(0, p.strokes.length), item);
      if (item is TextNote) p.notes.insert(h.index!.clamp(0, p.notes.length), item);
    }
  }
}

class _HistoryEntry {
  _HistoryEntry.added(this.pageIndex, this.item)
      : wasAdded = true,
        index = null;
  _HistoryEntry.removed(this.pageIndex, this.item, this.index) : wasAdded = false;

  final int pageIndex;
  final Object item;
  final bool wasAdded;
  final int? index;
}
