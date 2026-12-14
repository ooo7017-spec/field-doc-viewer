import 'package:field_doc_viewer/widgets/cad_measure.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('캐드 치수: 거리는 도면 단위(mm) 그대로', () {
    final m = CadMeasure(CadMeasureKind.distance, [const Offset(0, 0), const Offset(3000, 4000)]);
    expect(CadMeasureMath.label(m, (factor: 1, paper: false)), '5,000 mm');
  });

  test('캐드 치수: 배치 뷰포트 배율(1/100)로 실제 길이', () {
    final m = CadMeasure(CadMeasureKind.distance, [const Offset(10, 10), const Offset(46, 10)]);
    expect(CadMeasureMath.label(m, (factor: 100, paper: false)), '3,600 mm');
    expect(CadMeasureMath.label(m, (factor: 1, paper: true)), '36 mm (용지)');
  });

  test('캐드 치수: 면적은 m²', () {
    final m = CadMeasure(CadMeasureKind.area, [
      const Offset(0, 0),
      const Offset(6000, 0),
      const Offset(6000, 4500),
      const Offset(0, 4500),
    ]);
    expect(CadMeasureMath.label(m, (factor: 1, paper: false)), '27.00 m²');
  });

  test('캐드 치수: 짧은 길이는 소수점', () {
    expect(CadMeasureMath.mm(12.5), '12.5 mm');
    expect(CadMeasureMath.mm(3.0), '3 mm');
  });
}
