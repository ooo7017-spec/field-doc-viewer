import 'package:field_doc_viewer/models/annotation.dart';
import 'package:field_doc_viewer/models/cad_memo.dart';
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

  test('치수 이름: 표시·저장·되돌리기', () {
    final memo = DocumentMemo();
    final m = Measure(kind: MeasureKind.area, points: const [Offset(0, 0), Offset(0.1, 0), Offset(0.1, 0.1)], color: const Color(0xFF000000));
    memo.addMeasure(0, m);
    const sc = (mmPerWidth: 10000.0, label: '1/100');
    memo.renameMeasure(m, '거실');
    expect(MeasureMath.label(m, 1, sc), '거실 0.50 m²');
    expect(MeasureMath.areaM2(m, 1, sc), closeTo(0.5, 1e-9));
    final back = DocumentMemo.fromJson(memo.toJson());
    expect(back.pageIfAny(0)!.measures.single.name, '거실');
    memo.undo();
    expect(m.name, '');
    expect(MeasureMath.label(m, 1, sc), '0.50 m²');
  });

  test('캐드 치수 이름은 값 앞에 붙는다', () {
    final e = CadItem(id: 'a', kind: CadItemKind.distance, points: const [Offset(0, 0), Offset(3600, 0)], color: const Color(0xFF000000), text: '복도 폭');
    expect(CadMeasure.label(e), '복도 폭 3,600 mm');
    expect(CadMeasure.value(e), '3,600 mm');
  });
}
