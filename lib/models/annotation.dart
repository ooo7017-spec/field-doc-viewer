import 'dart:ui';

/// 메모 도구 종류.
enum MemoTool { pen, highlighter, text, pin, eraser }

Offset _off(List<dynamic> j) => Offset((j[0] as num).toDouble(), (j[1] as num).toDouble());
List<double> _offJ(Offset o) => [double.parse(o.dx.toStringAsFixed(5)), double.parse(o.dy.toStringAsFixed(5))];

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

  Map<String, dynamic> toJson() => {
        'c': color.toARGB32(),
        'w': width,
        'h': highlighter,
        'p': points.map(_offJ).toList(),
      };

  factory Stroke.fromJson(Map<String, dynamic> j) => Stroke(
        color: Color(j['c'] as int),
        width: (j['w'] as num).toDouble(),
        highlighter: j['h'] as bool,
        points: (j['p'] as List).map((e) => _off(e as List)).toList(),
      );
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

  Map<String, dynamic> toJson() => {'o': _offJ(position), 't': text, 'c': color.toARGB32(), 's': fontSize};

  factory TextNote.fromJson(Map<String, dynamic> j) => TextNote(
        position: _off(j['o'] as List),
        text: j['t'] as String,
        color: Color(j['c'] as int),
        fontSize: (j['s'] as num).toDouble(),
      );
}

/// 위치 핀 메모. 도면 위에 번호 표식이 찍히고, 누르면 포스트잇처럼 내용이 열린다.
class PinNote {
  PinNote({
    required this.number,
    required this.position,
    required this.text,
    required this.color,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  /// 문서 안에서 붙는 번호 (1, 2, 3…). 지워도 다른 핀 번호는 바뀌지 않는다.
  final int number;

  /// 핀 끝이 가리키는 지점 (비율 좌표)
  final Offset position;
  String text;
  final Color color;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
        'n': number,
        'o': _offJ(position),
        't': text,
        'c': color.toARGB32(),
        'd': createdAt.toIso8601String(),
      };

  factory PinNote.fromJson(Map<String, dynamic> j) => PinNote(
        number: j['n'] as int,
        position: _off(j['o'] as List),
        text: j['t'] as String,
        color: Color(j['c'] as int),
        createdAt: DateTime.tryParse(j['d'] as String? ?? ''),
      );
}

/// 한 페이지의 메모들.
class PageMemo {
  PageMemo();

  final List<Stroke> strokes = [];
  final List<TextNote> notes = [];
  final List<PinNote> pins = [];

  bool get isEmpty => strokes.isEmpty && notes.isEmpty && pins.isEmpty;

  Map<String, dynamic> toJson() => {
        's': strokes.map((e) => e.toJson()).toList(),
        'n': notes.map((e) => e.toJson()).toList(),
        'p': pins.map((e) => e.toJson()).toList(),
      };

  factory PageMemo.fromJson(Map<String, dynamic> j) => PageMemo()
    ..strokes.addAll((j['s'] as List? ?? []).map((e) => Stroke.fromJson(e as Map<String, dynamic>)))
    ..notes.addAll((j['n'] as List? ?? []).map((e) => TextNote.fromJson(e as Map<String, dynamic>)))
    ..pins.addAll((j['p'] as List? ?? []).map((e) => PinNote.fromJson(e as Map<String, dynamic>)));
}

/// 핀과 그 핀이 있는 페이지.
typedef PinRef = ({int pageIndex, PinNote pin});

/// 문서 전체의 메모. 페이지 번호는 0부터 시작.
class DocumentMemo {
  DocumentMemo();

  final Map<int, PageMemo> _pages = {};
  final List<_HistoryEntry> _history = [];
  int _lastPinNumber = 0;

  PageMemo page(int index) => _pages.putIfAbsent(index, PageMemo.new);
  PageMemo? pageIfAny(int index) => _pages[index];

  Iterable<int> get annotatedPages =>
      (_pages.entries.where((e) => !e.value.isEmpty).map((e) => e.key).toList()..sort());

  bool get isEmpty => annotatedPages.isEmpty;
  bool get canUndo => _history.isNotEmpty;

  /// 모든 핀 (페이지 순, 번호 순).
  List<PinRef> get allPins {
    final out = <PinRef>[];
    for (final i in annotatedPages) {
      final pins = [..._pages[i]!.pins]..sort((a, b) => a.number.compareTo(b.number));
      out.addAll(pins.map((p) => (pageIndex: i, pin: p)));
    }
    return out;
  }

  void addStroke(int pageIndex, Stroke s) {
    page(pageIndex).strokes.add(s);
    _history.add(_HistoryEntry.added(pageIndex, s));
  }

  void addNote(int pageIndex, TextNote n) {
    page(pageIndex).notes.add(n);
    _history.add(_HistoryEntry.added(pageIndex, n));
  }

  PinNote addPin(int pageIndex, Offset position, String text, Color color) {
    final pin = PinNote(number: ++_lastPinNumber, position: position, text: text, color: color);
    page(pageIndex).pins.add(pin);
    _history.add(_HistoryEntry.added(pageIndex, pin));
    return pin;
  }

  void editPin(PinNote pin, String text) {
    final before = pin.text;
    pin.text = text;
    _history.add(_HistoryEntry.edited(pin, before));
  }

  void removePin(int pageIndex, PinNote pin) {
    final p = page(pageIndex);
    final i = p.pins.indexOf(pin);
    if (i < 0) return;
    p.pins.removeAt(i);
    _history.add(_HistoryEntry.removed(pageIndex, pin, i));
  }

  /// [point] 근처(비율 좌표 [radius] 이내)의 메모 하나를 지운다. 핀은 지우개로 지우지 않는다(실수 방지).
  bool eraseAt(int pageIndex, Offset point, {double radius = 0.02}) {
    final p = _pages[pageIndex];
    if (p == null) return false;
    for (var i = p.notes.length - 1; i >= 0; i--) {
      final n = p.notes[i];
      final box = Rect.fromLTWH(n.position.dx, n.position.dy, TextNote.maxWidth, n.fontSize * 3);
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
    final item = h.item;
    if (h.kind == _Kind.edited) {
      (item as PinNote).text = h.previousText!;
      return;
    }
    final p = page(h.pageIndex);
    if (h.kind == _Kind.added) {
      if (item is Stroke) p.strokes.remove(item);
      if (item is TextNote) p.notes.remove(item);
      if (item is PinNote) p.pins.remove(item);
    } else {
      final i = h.index!;
      if (item is Stroke) p.strokes.insert(i.clamp(0, p.strokes.length), item);
      if (item is TextNote) p.notes.insert(i.clamp(0, p.notes.length), item);
      if (item is PinNote) p.pins.insert(i.clamp(0, p.pins.length), item);
    }
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'lastPin': _lastPinNumber,
        'pages': {for (final i in annotatedPages) '$i': _pages[i]!.toJson()},
      };

  factory DocumentMemo.fromJson(Map<String, dynamic> j) {
    final m = DocumentMemo();
    m._lastPinNumber = j['lastPin'] as int? ?? 0;
    (j['pages'] as Map<String, dynamic>? ?? {}).forEach((k, v) {
      m._pages[int.parse(k)] = PageMemo.fromJson(v as Map<String, dynamic>);
    });
    for (final r in m.allPins) {
      if (r.pin.number > m._lastPinNumber) m._lastPinNumber = r.pin.number;
    }
    return m;
  }
}

enum _Kind { added, removed, edited }

class _HistoryEntry {
  _HistoryEntry.added(this.pageIndex, this.item)
      : kind = _Kind.added,
        index = null,
        previousText = null;
  _HistoryEntry.removed(this.pageIndex, this.item, this.index)
      : kind = _Kind.removed,
        previousText = null;
  _HistoryEntry.edited(PinNote pin, this.previousText)
      : item = pin,
        pageIndex = -1,
        kind = _Kind.edited,
        index = null;

  final int pageIndex;
  final Object item;
  final _Kind kind;
  final int? index;
  final String? previousText;
}
