import 'package:field_doc_viewer/models/annotation.dart';
import 'package:field_doc_viewer/widgets/measure_draft.dart';
import 'package:field_doc_viewer/widgets/memo_layer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<List<(MeasureMode, List<Offset>)>> pumpLayer(WidgetTester t, MeasureDraft draft) async {
    final done = <(MeasureMode, List<Offset>)>[];
    await t.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 400,
          height: 600,
          child: MemoLayer(
            memo: DocumentMemo(),
            pageIndex: 0,
            tool: MemoTool.measure,
            color: const Color(0xFFD63B1F),
            onChanged: () {},
            onPlace: (_, _) async {},
            draft: draft,
            onMeasureDone: (m, p) async => done.add((m, p)),
          ),
        ),
      ),
    ));
    return done;
  }

  testWidgets('거리: 두 번 누르면 끝, 누른 채 밀면 점 위치가 따라간다', (t) async {
    final draft = MeasureDraft()..setMode(MeasureMode.distance);
    final done = await pumpLayer(t, draft);
    await t.tapAt(const Offset(40, 60));
    expect(draft.points.length, 1);
    final g = await t.startGesture(const Offset(100, 100));
    await g.moveTo(const Offset(200, 300));
    expect(draft.dragging, isTrue);
    await g.up();
    expect(done.single.$1, MeasureMode.distance);
    expect(done.single.$2[0], const Offset(0.1, 0.1));
    expect(done.single.$2[1], const Offset(0.5, 0.5));
    expect(draft.points, isEmpty);
  });

  testWidgets('면적: 첫 점을 다시 누르면 구역이 닫힌다', (t) async {
    final draft = MeasureDraft()..setMode(MeasureMode.area);
    final done = await pumpLayer(t, draft);
    for (final p in const [Offset(40, 60), Offset(200, 60), Offset(200, 300)]) {
      await t.tapAt(p);
    }
    expect(done, isEmpty);
    await t.tapAt(const Offset(42, 62));
    expect(done.single.$2.length, 3);
  });

  testWidgets('두 손가락(확대)이면 방금 찍은 점은 취소', (t) async {
    final draft = MeasureDraft()..setMode(MeasureMode.distance);
    await pumpLayer(t, draft);
    final a = await t.startGesture(const Offset(100, 100), pointer: 1);
    expect(draft.points.length, 1);
    final b = await t.startGesture(const Offset(200, 200), pointer: 2);
    expect(draft.points, isEmpty);
    await a.up();
    await b.up();
    expect(draft.points, isEmpty);
  });
}
