import 'package:field_doc_viewer/cad/cad_render.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // 글자 하나 = 폭 1
  double m(String s) => s.runes.length.toDouble();

  test('폭 안이면 그대로', () {
    expect(CadRenderer.wrapMTextLine('외벽', 5, m), ['외벽']);
  });
  test('좁은 칸은 띄어쓰기에서 끊음', () {
    expect(CadRenderer.wrapMTextLine('외 기 직접', 2, m), ['외', '기', '직접']);
  });
  test('긴 낱말은 글자 단위로', () {
    expect(CadRenderer.wrapMTextLine('외기간접', 1.2, m), ['외', '기', '간', '접']);
  });
}
