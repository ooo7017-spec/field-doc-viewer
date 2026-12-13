import 'package:field_doc_viewer/models/annotation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('치수 숫자를 누르면 그 치수를 고르고, 지운 뒤 되돌리기로 살아난다', () {
    final memo = DocumentMemo();
    final m = Measure(kind: MeasureKind.distance, points: const [Offset(0.1, 0.5), Offset(0.5, 0.5)], color: const Color(0xFFD62828));
    memo.addMeasure(0, m);
    const size = Size(1000, 1400);
    // 숫자는 가운데 (0.3, 0.5)
    expect(memo.measureLabelAt(0, const Offset(0.3, 0.5), size), same(m));
    // 선 끝(시작점)을 누르면 고르지 않는다 (새 치수를 시작할 수 있게)
    expect(memo.measureLabelAt(0, const Offset(0.1, 0.5), size), isNull);
    memo.removeMeasure(0, m);
    expect(memo.pageIfAny(0)!.measures, isEmpty);
    memo.undo();
    expect(memo.pageIfAny(0)!.measures, [m]);
  });
}
