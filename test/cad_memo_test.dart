import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:field_doc_viewer/cad/cad_render.dart';
import 'package:field_doc_viewer/cad/cad_snap.dart';
import 'package:field_doc_viewer/cad/dwv.dart';
import 'package:field_doc_viewer/models/cad_memo.dart';
import 'package:field_doc_viewer/widgets/cad_memo_painter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  CadDoc doc() {
    // 블록 "기둥": 0,0 ~ 100,0 선 (기준점 50,0)
    final col = DwvBlock('기둥', 0, '', 50, 0, [DwvPolyline(0, 1, false, Float64List.fromList([0, 0, 100, 0]))]);
    final model = DwvBlock('*Model_Space', 2, '', 0, 0, [
      DwvPolyline(0, 1, false, Float64List.fromList([0, 0, 3600, 0])),
      // 1000,1000에 2배, 90도 회전해서 넣기
      DwvInsert(0, 1, 0, 1000, 1000, 2, 2, math.pi / 2, 1, 1, 0, 0, null),
    ]);
    return CadDoc(DwvDrawing([DwvLayer('0', 2, 0)], [col, model], []), path: 'a.dwg');
  }

  test('끝점·중점에 붙고, 블록 안 점은 도면 좌표로 펼친다', () {
    final s = CadSnap.build(doc());
    final e = s.nearest(const Offset(3590, 5), 30)!;
    expect(e.point, const Offset(3600, 0));
    expect(e.kind, CadSnap.endpoint);
    final m = s.nearest(const Offset(1795, 8), 30)!;
    expect(m.point, const Offset(1800, 0));
    expect(m.kind, CadSnap.midpoint);
    // 블록의 (0,0): 기준점 50 빼고 2배 → (-100,0), 90도 → (0,-100), + (1000,1000) = (1000, 900)
    final b = s.nearest(const Offset(1003, 897), 20)!;
    expect(b.point.dx, closeTo(1000, 1e-6));
    expect(b.point.dy, closeTo(900, 1e-6));
    // 블록의 (100,0) → (1000, 1100)
    final b2 = s.nearest(const Offset(998, 1102), 20)!;
    expect(b2.point.dy, closeTo(1100, 1e-6));
    expect(s.nearest(const Offset(500, 500), 10), isNull);
  });

  test('나눠서 만든 점 목록도 같다 (큰 블록 배열 포함), 취소하면 null', () async {
    // 블록을 200x200 배열로 넣어 점이 많게
    final col = DwvBlock('기둥', 0, '', 0, 0, [DwvPolyline(0, 1, true, Float64List.fromList([0, 0, 100, 0, 100, 100, 0, 100]))]);
    final model = DwvBlock('*Model_Space', 2, '', 0, 0, [
      DwvPolyline(0, 1, false, Float64List.fromList([0, 0, 3600, 0])),
      DwvInsert(0, 1, 0, 0, 0, 1, 1, 0, 200, 200, 500, 500, null),
    ]);
    final d = CadDoc(DwvDrawing([DwvLayer('0', 2, 0)], [col, model], []), path: 'b.dwg');
    final a = CadSnap.build(d);
    final b = (await CadSnap.buildInSlices(d, sliceMs: 1))!;
    expect(b.pointCount, a.pointCount);
    expect(a.pointCount, 2 + 1 + 200 * 200 * 8);
    for (final q in const [Offset(3590, 5), Offset(50510, 70040), Offset(99600, 99640), Offset(250, 260)]) {
      expect(b.nearest(q, 60)?.point, a.nearest(q, 60)?.point);
    }
    expect(b.nearest(const Offset(50490, 70010), 60)!.point, const Offset(50500, 70000));
    expect(await CadSnap.buildInSlices(d, sliceMs: 0, cancelled: () => true), isNull);
  });

  test('치수 글자는 도면 단위(mm) 그대로', () {
    final d = CadItem(id: 'a', kind: CadItemKind.distance, points: const [Offset(0, 0), Offset(3600, 0)], color: const Color(0xFFFF0000));
    expect(CadMeasure.label(d), '3,600 mm');
    final a = CadItem(
        id: 'b',
        kind: CadItemKind.area,
        points: const [Offset(0, 0), Offset(3000, 0), Offset(3000, 2000), Offset(0, 2000)],
        color: const Color(0xFFFF0000));
    expect(CadMeasure.label(a), '6.00 m² · 둘레 10,000 mm');
  });

  test('기기 간 합치기: 양쪽 메모를 모으고 지운 것은 되살리지 않는다', () {
    CadItem pin(String id, int n) => CadItem(id: id, kind: CadItemKind.pin, points: const [Offset(1, 2)], color: const Color(0xFF0000FF), text: '메모$n', number: n);
    final tablet = CadMemo()..add(pin('t1', 1))..add(pin('s1', 2));
    final phone = CadMemo()..add(pin('s1', 2))..add(pin('p1', 3));
    phone.remove(phone.items.first); // 휴대폰에서 s1 지움
    final m = CadMemo.merge(tablet, phone);
    expect(m.items.map((e) => e.id).toSet(), {'t1', 'p1'});
    final back = CadMemo.fromJson(m.toJson());
    expect(back.items.length, 2);
    expect(back.deleted, contains('s1'));
    expect(back.nextPinNumber, 4);
  });

  test('화면 ↔ 도면 좌표 변환', () {
    const x = CadXform(0.5, 100, 400, 1000, 2000);
    const w = Offset(1600, 2200);
    final s = x.toScreen(w);
    expect(s, const Offset(400, 300));
    expect(x.toWorld(s), w);
  });
}
