import 'dart:ui';

import 'package:field_doc_viewer/models/annotation.dart';
import 'package:field_doc_viewer/models/cad_memo.dart';
import 'package:field_doc_viewer/models/memo_shape.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('도형 메모 저장·불러오기, 되돌리기, 지우개', () {
    final m = DocumentMemo();
    final sh = ShapeNote(
        kind: ShapeKind.rect, a: const Offset(0.1, 0.1), b: const Offset(0.3, 0.2), color: const Color(0xFFE03131), fill: const Color(0x591F5FD1), width: 0.0035);
    m.addShape(0, sh);
    final back = DocumentMemo.fromJson(m.toJson());
    final s2 = back.page(0).shapes.single;
    expect(s2.kind, ShapeKind.rect);
    expect(s2.fill, const Color(0x591F5FD1));
    expect(s2.b, const Offset(0.3, 0.2));
    // 채운 사각형은 안쪽을 눌러도 지워진다
    expect(back.eraseAt(0, const Offset(0.2, 0.15)), isTrue);
    expect(back.page(0).shapes, isEmpty);
    back.undo();
    expect(back.page(0).shapes.length, 1);
    m.undo();
    expect(m.page(0).shapes, isEmpty);
  });

  test('도형 테두리 거리', () {
    const a = Offset(0, 0), b = Offset(100, 50);
    expect(shapeDistance(ShapeKind.rect, a, b, const Offset(50, 0)), 0);
    expect(shapeDistance(ShapeKind.rect, a, b, const Offset(50, 25)), 25);
    expect(shapeDistance(ShapeKind.rect, a, b, const Offset(50, 25), filled: true), 0);
    expect(shapeDistance(ShapeKind.ellipse, a, b, const Offset(100, 25)), closeTo(0, 1e-9));
    expect(shapeDistance(ShapeKind.line, a, b, const Offset(0, 10)), closeTo(8.94, 0.01));
    expect(shapePolygon(ShapeKind.triangle, a, b), [const Offset(50, 0), const Offset(100, 50), const Offset(0, 50)]);
  });

  test('캐드 도형 메모 저장·불러오기', () {
    final e = CadItem(
        id: 'x',
        kind: CadItemKind.shape,
        points: const [Offset(0, 0), Offset(3600, 2400)],
        color: const Color(0xFF000000),
        size: 12,
        shape: ShapeKind.ellipse,
        fill: const Color(0x59E03131));
    final back = CadItem.fromJson(e.toJson());
    expect(back.shape, ShapeKind.ellipse);
    expect(back.fill, const Color(0x59E03131));
    expect(back.points[1], const Offset(3600, 2400));
  });
}
