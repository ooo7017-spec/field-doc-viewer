import 'dart:math' as math;
import 'dart:ui';

import 'manual.dart';
import 'memo_shape.dart';

/// 캐드 도면 위 메모 하나의 종류
enum CadItemKind { stroke, text, pin, distance, area, shape }

/// 캐드 도면 위 메모 하나. 좌표는 모두 도면 좌표(모델 공간, 보통 mm)라서
/// 확대·이동·기기와 상관없이 도면의 같은 자리에 붙는다.
class CadItem {
  CadItem({
    required this.id,
    required this.kind,
    required this.points,
    required this.color,
    this.text = '',
    this.size = 0,
    this.number = 0,
    this.shape,
    this.fill,
    DateTime? created,
    this.images = const [],
    this.refs = const [],
  }) : created = created ?? DateTime.now();

  /// 기기 간에 합칠 때 쓰는 고유 번호
  final String id;
  final CadItemKind kind;

  /// 도면 좌표. 펜은 여러 점, 글자·핀은 1점, 거리 2점, 면적 3점 이상
  final List<Offset> points;
  final Color color;

  /// 글자·핀 내용
  String text;

  /// 펜 굵기·글자 높이 (도면 단위)
  final double size;

  /// 핀 번호
  final int number;

  /// 도형 종류와 채우기 색 (도형일 때만). 도형의 두 점은 끌기 시작·끝
  final ShapeKind? shape;
  final Color? fill;
  final DateTime created;

  /// 핀에 붙인 그림 (해설서에서 넣은 그림 등). 앱 폴더 안 파일 경로
  final List<String> images;

  /// 해설서 출처 (핀 메모 오른쪽 아래, 누르면 그 쪽)
  final List<ManualRef> refs;

  static final _rand = math.Random();
  static String newId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_rand.nextInt(1 << 30).toRadixString(36)}';

  Map<String, dynamic> toJson() => {
        'id': id,
        'k': kind.name,
        'p': [for (final o in points) ...[_r(o.dx), _r(o.dy)]],
        'c': color.toARGB32(),
        if (text.isNotEmpty) 't': text,
        if (size != 0) 's': _r(size),
        if (number != 0) 'n': number,
        if (shape != null) 'sk': shape!.name,
        if (fill != null) 'f': fill!.toARGB32(),
        'd': created.toIso8601String(),
        if (images.isNotEmpty) 'im': images,
        if (refs.isNotEmpty) 'rf': [for (final r in refs) r.toJson()],
      };

  static double _r(double v) => double.parse(v.toStringAsFixed(3));

  factory CadItem.fromJson(Map<String, dynamic> j) {
    final p = (j['p'] as List).map((e) => (e as num).toDouble()).toList();
    return CadItem(
      id: j['id'] as String,
      kind: CadItemKind.values.byName(j['k'] as String),
      points: [for (var i = 0; i + 1 < p.length; i += 2) Offset(p[i], p[i + 1])],
      color: Color(j['c'] as int),
      text: j['t'] as String? ?? '',
      size: (j['s'] as num?)?.toDouble() ?? 0,
      number: j['n'] as int? ?? 0,
      shape: j['sk'] == null ? null : ShapeKind.values.byName(j['sk'] as String),
      fill: j['f'] == null ? null : Color(j['f'] as int),
      created: DateTime.tryParse(j['d'] as String? ?? ''),
      images: [for (final e in (j['im'] as List? ?? const [])) '$e'],
      refs: ManualRef.listFrom(j['rf']),
    );
  }
}

/// 캐드 도면 하나의 메모 전체.
/// 지운 메모는 [deleted]에 번호를 남겨서, 다른 기기의 메모와 합칠 때 되살아나지 않게 한다.
class CadMemo {
  CadMemo();

  final List<CadItem> items = [];
  final Set<String> deleted = {};

  bool get isEmpty => items.isEmpty;

  int get nextPinNumber =>
      items.where((e) => e.kind == CadItemKind.pin).fold<int>(0, (m, e) => math.max(m, e.number)) + 1;

  void add(CadItem e) => items.add(e);

  void remove(CadItem e) {
    items.removeWhere((x) => x.id == e.id);
    deleted.add(e.id);
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'items': items.map((e) => e.toJson()).toList(),
        if (deleted.isNotEmpty) 'deleted': deleted.toList(),
      };

  factory CadMemo.fromJson(Map<String, dynamic> j) {
    final m = CadMemo();
    for (final e in (j['items'] as List? ?? [])) {
      try {
        m.items.add(CadItem.fromJson(e as Map<String, dynamic>));
      } catch (_) {}
    }
    m.deleted.addAll((j['deleted'] as List? ?? []).cast<String>());
    return m;
  }

  CadMemo copy() => CadMemo.fromJson(toJson());

  /// 두 메모 합치기: 양쪽 메모를 모두 두고, 어느 쪽에서든 지운 것은 뺀다.
  /// 같은 메모가 양쪽에 있으면 [preferred] 쪽(보통 이 기기) 내용을 쓴다.
  static CadMemo merge(CadMemo preferred, CadMemo other) {
    final out = CadMemo()..deleted.addAll(preferred.deleted)..deleted.addAll(other.deleted);
    final seen = <String>{};
    for (final e in [...preferred.items, ...other.items]) {
      if (out.deleted.contains(e.id) || !seen.add(e.id)) continue;
      out.items.add(CadItem.fromJson(e.toJson()));
    }
    out.items.sort((a, b) => a.created.compareTo(b.created));
    return out;
  }
}

/// 도면 단위(mm로 가정) 치수 계산과 글자
class CadMeasure {
  static double length(Offset a, Offset b) => (b - a).distance;

  static double area(List<Offset> pts) {
    var s = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final a = pts[i], b = pts[(i + 1) % pts.length];
      s += a.dx * b.dy - b.dx * a.dy;
    }
    return s.abs() / 2;
  }

  static String mm(double v) {
    final r = v.round().abs().toString();
    final b = StringBuffer();
    for (var i = 0; i < r.length; i++) {
      if (i > 0 && (r.length - i) % 3 == 0) b.write(',');
      b.write(r[i]);
    }
    return '$b';
  }

  /// 이름(예: 거실)이 있으면 앞에 붙인다
  static String label(CadItem e) {
    if (e.kind != CadItemKind.distance && e.kind != CadItemKind.area) return e.text;
    final v = value(e);
    return e.text.isEmpty ? v : '${e.text} $v';
  }

  /// 값만 (이름 없이)
  static String value(CadItem e) {
    switch (e.kind) {
      case CadItemKind.distance:
        return '${mm(length(e.points[0], e.points[1]))} mm';
      case CadItemKind.area:
        final m2 = area(e.points) / 1e6;
        var per = 0.0;
        for (var i = 0; i < e.points.length; i++) {
          per += length(e.points[i], e.points[(i + 1) % e.points.length]);
        }
        return '${m2.toStringAsFixed(2)} m² · 둘레 ${mm(per)} mm';
      default:
        return e.text;
    }
  }
}
