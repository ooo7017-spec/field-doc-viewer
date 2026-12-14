import 'dart:math' as math;
import 'dart:ui';

import 'manual.dart';
import 'memo_shape.dart';

/// 메모 도구 종류.
enum MemoTool { pen, highlighter, shape, text, pin, measure, eraser }

/// 치수 재기 종류.
enum MeasureKind { distance, slope, area }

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
    List<String>? images,
    List<ManualRef>? refs,
  })  : createdAt = createdAt ?? DateTime.now(),
        images = images ?? [],
        refs = refs ?? [];

  /// 문서 안에서 붙는 번호 (1, 2, 3…). 지워도 다른 핀 번호는 바뀌지 않는다.
  final int number;

  /// 핀 끝이 가리키는 지점 (비율 좌표)
  final Offset position;
  String text;
  final Color color;
  final DateTime createdAt;

  /// 붙인 그림 (해설서에서 넣은 그림 등). 앱 폴더 안 파일 경로
  List<String> images;

  /// 해설서 출처 (메모 오른쪽 아래에 작게, 누르면 그 쪽)
  List<ManualRef> refs;

  Map<String, dynamic> toJson() => {
        'n': number,
        'o': _offJ(position),
        't': text,
        'c': color.toARGB32(),
        'd': createdAt.toIso8601String(),
        if (images.isNotEmpty) 'im': images,
        if (refs.isNotEmpty) 'rf': [for (final r in refs) r.toJson()],
      };

  factory PinNote.fromJson(Map<String, dynamic> j) => PinNote(
        number: j['n'] as int,
        position: _off(j['o'] as List),
        text: j['t'] as String,
        color: Color(j['c'] as int),
        createdAt: DateTime.tryParse(j['d'] as String? ?? ''),
        images: [for (final e in (j['im'] as List? ?? const [])) '$e'],
        refs: ManualRef.listFrom(j['rf']),
      );
}

/// 도면 위에서 잰 치수 하나 (거리, 기울기, 면적).
/// 값은 저장하지 않고 그릴 때마다 페이지 축척으로 계산한다. 축척을 고치면 숫자도 같이 바뀐다.
class Measure {
  Measure({required this.kind, required this.points, required this.color, this.name = ''});

  final MeasureKind kind;

  /// 이름 (예: 거실). 비어 있으면 값만 보인다
  String name;

  /// 비율 좌표. 거리·기울기는 2개, 면적은 3개 이상.
  final List<Offset> points;
  final Color color;

  Map<String, dynamic> toJson() => {
        'k': kind.name,
        'p': points.map(_offJ).toList(),
        'c': color.toARGB32(),
        if (name.isNotEmpty) 't': name,
      };

  factory Measure.fromJson(Map<String, dynamic> j) => Measure(
        kind: MeasureKind.values.byName(j['k'] as String),
        points: (j['p'] as List).map((e) => _off(e as List)).toList(),
        color: Color(j['c'] as int),
        name: j['t'] as String? ?? '',
      );
}

/// 도형 메모 (선, 화살표, 사각형, 삼각형, 원). 두 점은 비율 좌표(끌기 시작·끝).
class ShapeNote {
  ShapeNote({required this.kind, required this.a, required this.b, required this.color, this.fill, required this.width});

  final ShapeKind kind;
  final Offset a, b;
  final Color color;

  /// 채우기 색 (투명도 포함). null이면 채우기 없음
  final Color? fill;

  /// 선 굵기 (페이지 가로 길이 대비 비율)
  final double width;

  Map<String, dynamic> toJson() => {
        'k': kind.name,
        'a': _offJ(a),
        'b': _offJ(b),
        'c': color.toARGB32(),
        if (fill != null) 'f': fill!.toARGB32(),
        'w': width,
      };

  factory ShapeNote.fromJson(Map<String, dynamic> j) => ShapeNote(
        kind: ShapeKind.values.byName(j['k'] as String),
        a: _off(j['a'] as List),
        b: _off(j['b'] as List),
        color: Color(j['c'] as int),
        fill: j['f'] == null ? null : Color(j['f'] as int),
        width: (j['w'] as num).toDouble(),
      );
}

/// 페이지 축척. [mmPerWidth]는 "페이지 가로 전체가 실제로 몇 mm인지".
typedef PageScale = ({double mmPerWidth, String label});

/// 치수 계산. 좌표는 비율(0~1)이라 가로·세로 단위가 다르므로
/// [aspect](= 페이지 세로 / 가로)로 세로를 맞춰서 "페이지 가로 = 1" 단위로 계산한다.
class MeasureMath {
  static double length(Offset a, Offset b, double aspect) =>
      math.sqrt(math.pow(b.dx - a.dx, 2) + math.pow((b.dy - a.dy) * aspect, 2));

  /// 다각형 넓이 (페이지 가로² 단위)
  static double area(List<Offset> pts, double aspect) {
    var s = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final a = pts[i], b = pts[(i + 1) % pts.length];
      s += a.dx * b.dy * aspect - b.dx * a.dy * aspect;
    }
    return s.abs() / 2;
  }

  /// 두 점 사이 실제 길이(mm)로 축척 계산
  static double scaleFromPoints(Offset a, Offset b, double aspect, double realMm) => realMm / length(a, b, aspect);

  /// 도면 축척 1/[n]과 페이지 가로 길이(pt)로 축척 계산. PDF를 축척대로(용지 맞춤 없이) 출력했을 때만 맞다.
  static double scaleFromRatio(double pageWidthPt, double n) => pageWidthPt * 25.4 / 72 * n;

  static String mm(double v) {
    final r = v.round().toString();
    final b = StringBuffer();
    for (var i = 0; i < r.length; i++) {
      if (i > 0 && (r.length - i) % 3 == 0) b.write(',');
      b.write(r[i]);
    }
    return '$b mm';
  }

  /// 화면·사본에 표시할 글자 (이름이 있으면 앞에 붙인다)
  static String label(Measure m, double aspect, PageScale? scale) {
    final v = value(m, aspect, scale);
    return m.name.isEmpty ? v : '${m.name} $v';
  }

  /// 면적(m²). 면적 치수가 아니거나 축척이 없으면 null
  static double? areaM2(Measure m, double aspect, PageScale? scale) {
    if (m.kind != MeasureKind.area || scale == null) return null;
    return area(m.points, aspect) * scale.mmPerWidth * scale.mmPerWidth / 1e6;
  }

  /// 값만 (이름 없이)
  static String value(Measure m, double aspect, PageScale? scale) {
    switch (m.kind) {
      case MeasureKind.distance:
        if (scale == null) return '축척 없음';
        return mm(length(m.points[0], m.points[1], aspect) * scale.mmPerWidth);
      case MeasureKind.slope:
        final run = (m.points[1].dx - m.points[0].dx).abs();
        final rise = ((m.points[1].dy - m.points[0].dy) * aspect).abs();
        if (rise < 1e-9) return '기울기 0 (수평)';
        if (run < 1e-9) return '수직';
        final n = run / rise;
        final pct = rise / run * 100;
        return '1/${n.toStringAsFixed(n >= 10 ? 1 : 2)} (${pct.toStringAsFixed(1)}%)';
      case MeasureKind.area:
        if (scale == null) return '축척 없음';
        final m2 = area(m.points, aspect) * scale.mmPerWidth * scale.mmPerWidth / 1e6;
        return '${m2.toStringAsFixed(2)} m²';
    }
  }

  /// 글자를 놓을 자리 (비율 좌표): 선은 가운데, 면적은 꼭짓점 평균
  static Offset labelAnchor(Measure m) {
    var x = 0.0, y = 0.0;
    for (final p in m.points) {
      x += p.dx;
      y += p.dy;
    }
    return Offset(x / m.points.length, y / m.points.length);
  }

  /// 점과 선분 사이 거리 (비율 좌표 그대로)
  static double distToSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }
}

/// 한 페이지의 메모들.
class PageMemo {
  PageMemo();

  final List<Stroke> strokes = [];
  final List<TextNote> notes = [];
  final List<PinNote> pins = [];
  final List<Measure> measures = [];
  final List<ShapeNote> shapes = [];
  PageScale? scale;

  bool get isEmpty => strokes.isEmpty && notes.isEmpty && pins.isEmpty && measures.isEmpty && shapes.isEmpty;

  /// 저장할 것이 아무것도 없는지 (축척만 있어도 보관한다)
  bool get isBlank => isEmpty && scale == null;

  Map<String, dynamic> toJson() => {
        's': strokes.map((e) => e.toJson()).toList(),
        'n': notes.map((e) => e.toJson()).toList(),
        'p': pins.map((e) => e.toJson()).toList(),
        'm': measures.map((e) => e.toJson()).toList(),
        if (shapes.isNotEmpty) 'sh': shapes.map((e) => e.toJson()).toList(),
        if (scale != null) 'sc': {'mm': scale!.mmPerWidth, 'l': scale!.label},
      };

  factory PageMemo.fromJson(Map<String, dynamic> j) {
    final sc = j['sc'] as Map<String, dynamic>?;
    return PageMemo()
      ..strokes.addAll((j['s'] as List? ?? []).map((e) => Stroke.fromJson(e as Map<String, dynamic>)))
      ..notes.addAll((j['n'] as List? ?? []).map((e) => TextNote.fromJson(e as Map<String, dynamic>)))
      ..pins.addAll((j['p'] as List? ?? []).map((e) => PinNote.fromJson(e as Map<String, dynamic>)))
      ..measures.addAll((j['m'] as List? ?? []).map((e) => Measure.fromJson(e as Map<String, dynamic>)))
      ..shapes.addAll((j['sh'] as List? ?? []).map((e) => ShapeNote.fromJson(e as Map<String, dynamic>)))
      ..scale = sc == null ? null : (mmPerWidth: (sc['mm'] as num).toDouble(), label: sc['l'] as String);
  }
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

  /// 축척까지 포함해 보관할 것이 없는지
  bool get isBlank => _pages.values.every((p) => p.isBlank);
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

  PinNote addPin(int pageIndex, Offset position, String text, Color color,
      {List<String>? images, List<ManualRef>? refs}) {
    final pin =
        PinNote(number: ++_lastPinNumber, position: position, text: text, color: color, images: images, refs: refs);
    page(pageIndex).pins.add(pin);
    _history.add(_HistoryEntry.added(pageIndex, pin));
    return pin;
  }

  void addShape(int pageIndex, ShapeNote sh) {
    page(pageIndex).shapes.add(sh);
    _history.add(_HistoryEntry.added(pageIndex, sh));
  }

  void addMeasure(int pageIndex, Measure m) {
    page(pageIndex).measures.add(m);
    _history.add(_HistoryEntry.added(pageIndex, m));
  }

  /// 페이지 축척 정하기 (되돌리기 가능)
  void setScale(int pageIndex, PageScale? scale) => setScales({pageIndex: scale});

  /// 여러 페이지 축척을 한 번에 (되돌리기 한 번으로 모두 원래대로)
  void setScales(Map<int, PageScale?> scales) {
    _history.add(_HistoryEntry.scale({for (final i in scales.keys) i: page(i).scale}));
    scales.forEach((i, s) => page(i).scale = s);
  }

  void editPin(PinNote pin, String text, {List<String>? images, List<ManualRef>? refs}) {
    final before = pin.text;
    final beforeImages = pin.images, beforeRefs = pin.refs;
    pin.text = text;
    if (images != null) pin.images = images;
    if (refs != null) pin.refs = refs;
    _history.add(_HistoryEntry.edited(pin, before)
      ..previousImages = beforeImages
      ..previousRefs = beforeRefs);
  }

  void removePin(int pageIndex, PinNote pin) {
    final p = page(pageIndex);
    final i = p.pins.indexOf(pin);
    if (i < 0) return;
    p.pins.removeAt(i);
    _history.add(_HistoryEntry.removed(pageIndex, pin, i));
  }

  /// 치수 하나 지우기 (되돌리기 가능)
  void removeMeasure(int pageIndex, Measure m) {
    final p = _pages[pageIndex];
    if (p == null) return;
    final i = p.measures.indexOf(m);
    if (i < 0) return;
    p.measures.removeAt(i);
    _history.add(_HistoryEntry.removed(pageIndex, m, i));
  }

  /// 화면 [size]의 페이지에서 [point](비율 좌표)를 눌렀을 때 그 숫자(값 표시)가 있는 치수.
  /// 선이 아니라 숫자 상자로 고르는 건, 기존 치수 끝에서 새로 재기 시작하는 것과 헷갈리지 않게 하려고.
  Measure? measureLabelAt(int pageIndex, Offset point, Size size) {
    final p = _pages[pageIndex];
    if (p == null) return null;
    final fs = (size.width * 0.016).clamp(10.0, 120.0);
    final tap = Offset(point.dx * size.width, point.dy * size.height);
    Measure? best;
    var bestD = double.infinity;
    for (final m in p.measures) {
      final a = MeasureMath.labelAnchor(m);
      final c = Offset(a.dx * size.width, a.dy * size.height);
      final dx = (tap.dx - c.dx).abs(), dy = (tap.dy - c.dy).abs();
      // 숫자 상자 크기 정도 (손가락 여유 포함). 이름이 있으면 그만큼 넓다
      if (dx <= fs * (4 + m.name.length * 0.55) + 16 && dy <= fs + 16) {
        final d = dx + dy;
        if (d < bestD) {
          bestD = d;
          best = m;
        }
      }
    }
    return best;
  }

  /// 치수 이름 바꾸기 (되돌리기 가능)
  void renameMeasure(Measure m, String name) {
    _history.add(_HistoryEntry.renamed(m, m.name));
    m.name = name;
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
    for (var i = p.measures.length - 1; i >= 0; i--) {
      final m = p.measures[i];
      final pts = m.points;
      var near = false;
      for (var k = 0; k < pts.length - 1 && !near; k++) {
        near = MeasureMath.distToSegment(point, pts[k], pts[k + 1]) <= radius;
      }
      if (!near && m.kind == MeasureKind.area) {
        near = MeasureMath.distToSegment(point, pts.last, pts.first) <= radius;
      }
      if (near) {
        p.measures.removeAt(i);
        _history.add(_HistoryEntry.removed(pageIndex, m, i));
        return true;
      }
    }
    for (var i = p.shapes.length - 1; i >= 0; i--) {
      final sh = p.shapes[i];
      // 가로·세로 비율이 달라도 대략 맞도록 비율 좌표 그대로 거리 계산
      if (shapeDistance(sh.kind, sh.a, sh.b, point, filled: sh.fill != null) <= radius + sh.width) {
        p.shapes.removeAt(i);
        _history.add(_HistoryEntry.removed(pageIndex, sh, i));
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
      if (h.previousImages != null) item.images = h.previousImages!;
      if (h.previousRefs != null) item.refs = h.previousRefs!;
      return;
    }
    if (h.kind == _Kind.renamed) {
      (item as Measure).name = h.previousText!;
      return;
    }
    if (h.kind == _Kind.scale) {
      h.previousScales!.forEach((i, s) => page(i).scale = s);
      return;
    }
    final p = page(h.pageIndex);
    if (h.kind == _Kind.added) {
      if (item is Measure) p.measures.remove(item);
      if (item is Stroke) p.strokes.remove(item);
      if (item is TextNote) p.notes.remove(item);
      if (item is PinNote) p.pins.remove(item);
      if (item is ShapeNote) p.shapes.remove(item);
    } else {
      final i = h.index!;
      if (item is Measure) p.measures.insert(i.clamp(0, p.measures.length), item);
      if (item is Stroke) p.strokes.insert(i.clamp(0, p.strokes.length), item);
      if (item is TextNote) p.notes.insert(i.clamp(0, p.notes.length), item);
      if (item is PinNote) p.pins.insert(i.clamp(0, p.pins.length), item);
      if (item is ShapeNote) p.shapes.insert(i.clamp(0, p.shapes.length), item);
    }
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'lastPin': _lastPinNumber,
        'pages': {
          for (final e in _pages.entries)
            if (!e.value.isBlank) '${e.key}': e.value.toJson(),
        },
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

enum _Kind { added, removed, edited, scale, renamed }

class _HistoryEntry {
  _HistoryEntry.added(this.pageIndex, this.item)
      : kind = _Kind.added,
        index = null,
        previousText = null,
        previousScales = null;
  _HistoryEntry.removed(this.pageIndex, this.item, this.index)
      : kind = _Kind.removed,
        previousText = null,
        previousScales = null;
  _HistoryEntry.edited(PinNote pin, this.previousText)
      : item = pin,
        pageIndex = -1,
        kind = _Kind.edited,
        index = null,
        previousScales = null;
  _HistoryEntry.renamed(Measure m, this.previousText)
      : item = m,
        pageIndex = -1,
        kind = _Kind.renamed,
        index = null,
        previousScales = null;
  _HistoryEntry.scale(this.previousScales)
      : item = const Object(),
        pageIndex = -1,
        kind = _Kind.scale,
        index = null,
        previousText = null;

  final int pageIndex;
  final Object item;
  final _Kind kind;
  final int? index;
  final String? previousText;
  final Map<int, PageScale?>? previousScales;

  /// 핀 수정 전 그림 목록 (되돌리기용)
  List<String>? previousImages;
  List<ManualRef>? previousRefs;
}
