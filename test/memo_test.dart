import 'dart:convert';
import 'dart:io';

import 'package:field_doc_viewer/models/annotation.dart';
import 'package:field_doc_viewer/models/file_item.dart';
import 'package:field_doc_viewer/screens/text_viewer_screen.dart';
import 'package:field_doc_viewer/services/copy_exporter.dart';
import 'package:cp949_codec/cp949_codec.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

Stroke _line(Offset a, Offset b) => Stroke(
      color: const Color(0xFFD63B1F),
      width: 0.004,
      highlighter: false,
      points: [a, b],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DocumentMemo', () {
    test('추가, 되돌리기', () {
      final m = DocumentMemo();
      expect(m.isEmpty, isTrue);
      m.addStroke(0, _line(const Offset(0.1, 0.1), const Offset(0.2, 0.2)));
      m.addNote(2, TextNote(position: const Offset(0.5, 0.5), text: '확인', color: const Color(0xFF000000)));
      expect(m.annotatedPages.toSet(), {0, 2});
      m.undo();
      expect(m.annotatedPages.toSet(), {0});
      m.undo();
      expect(m.isEmpty, isTrue);
      expect(m.canUndo, isFalse);
    });

    test('지우개로 지운 것도 되돌릴 수 있다', () {
      final m = DocumentMemo();
      m.addStroke(0, _line(const Offset(0.1, 0.1), const Offset(0.2, 0.2)));
      expect(m.eraseAt(0, const Offset(0.8, 0.8)), isFalse);
      expect(m.eraseAt(0, const Offset(0.2, 0.2)), isTrue);
      expect(m.isEmpty, isTrue);
      m.undo();
      expect(m.page(0).strokes.length, 1);
    });
  });

  test('핀 메모: 번호, 수정 되돌리기, 저장 후 다시 불러오기', () {
    final m = DocumentMemo();
    final a = m.addPin(0, const Offset(0.3, 0.4), '경사로 확인', const Color(0xFFD63B1F));
    final b = m.addPin(2, const Offset(0.5, 0.5), '유효폭 900', const Color(0xFF1F5FD1));
    expect([a.number, b.number], [1, 2]);
    m.editPin(a, '경사로 1/12 초과');
    expect(a.text, '경사로 1/12 초과');
    m.undo();
    expect(a.text, '경사로 확인');
    m.removePin(0, a);
    expect(m.allPins.map((r) => r.pin.number), [2]);
    m.addStroke(1, _line(const Offset(0.1, 0.1), const Offset(0.2, 0.2)));

    final restored = DocumentMemo.fromJson(jsonDecode(jsonEncode(m.toJson())) as Map<String, dynamic>);
    expect(restored.allPins.single.pin.text, '유효폭 900');
    expect(restored.allPins.single.pageIndex, 2);
    expect(restored.page(1).strokes.single.points.length, 2);
    // 새 핀 번호는 이어진다
    expect(restored.addPin(0, Offset.zero, 'x', const Color(0xFF000000)).number, 3);
  });

  test('파일 종류 분류', () {
    expect(kindOf('A-101 평면도.DWG'), DocKind.dwg);
    expect(kindOf('신청서.hwpx'), DocKind.hwp);
    expect(kindOf('평가표.xlsx'), DocKind.excel);
    expect(kindOf('사진.JPG'), DocKind.image);
    expect(kindOf('계산서.pdf'), DocKind.pdf);
    expect(kindOf('메모.TXT'), DocKind.text);
    expect(kindOf('면적표.csv'), DocKind.text);
    expect(kindOf('도구.LSP'), DocKind.text);
  });

  test('TXT: UTF-8과 한글 윈도우(CP949) 모두 읽기', () {
    expect(decodeText(utf8.encode('유효폭 900')), '유효폭 900');
    expect(decodeText([0xEF, 0xBB, 0xBF, ...utf8.encode('경사로')]), '경사로');
    expect(decodeText(cp949.encode('출입문 유효폭')), '출입문 유효폭');
  });

  test('PDF 사본에 메모가 합쳐지고 원본은 그대로', () async {
    final dir = await Directory.systemTemp.createTemp('memo_test');
    final src = File('${dir.path}/원본.pdf');
    final original = PdfDocument();
    original.pages.add();
    original.pages.add();
    await src.writeAsBytes(await original.save());
    original.dispose();
    final before = await src.readAsBytes();

    final memo = DocumentMemo()
      ..addStroke(1, _line(const Offset(0.1, 0.1), const Offset(0.9, 0.9)))
      ..addNote(1, TextNote(position: const Offset(0.1, 0.5), text: '경사로 기울기 확인', color: const Color(0xFFD63B1F)))
      ..addPin(1, const Offset(0.6, 0.3), '유효폭 900 확인', const Color(0xFF1F5FD1));
    final out = await CopyExporter.pdfWithMemo(src.path, memo);

    expect(await src.readAsBytes(), before, reason: '원본 파일은 바뀌면 안 된다');
    final copy = PdfDocument(inputBytes: out);
    expect(copy.pages.count, 2);
    final text = PdfTextExtractor(copy).extractText(startPageIndex: 1, endPageIndex: 1);
    expect(text, contains('경사로'));
    expect(copy.pages[1].annotations.count, 1, reason: '핀은 눌러서 내용을 볼 수 있는 주석으로도 들어간다');
    copy.dispose();
    await dir.delete(recursive: true);
  });

  group('치수 재기', () {
    // A4 세로 비율 페이지 (가로 1 : 세로 1.414)
    const aspect = 1.414;

    test('두 점 축척 → 거리·면적, 기울기는 축척 없이', () {
      // 페이지 가로의 절반 = 실제 5,000mm 로 맞춤 → 가로 전체 10,000mm
      final scale = MeasureMath.scaleFromPoints(const Offset(0.2, 0.3), const Offset(0.7, 0.3), aspect, 5000);
      expect(scale, closeTo(10000, 1e-6));
      final ps = (mmPerWidth: scale, label: '기준 5,000 mm');

      // 세로 방향 거리: 비율 0.1 × 1.414 × 10,000 = 1,414mm
      final d = Measure(kind: MeasureKind.distance, points: const [Offset(0.5, 0.1), Offset(0.5, 0.2)], color: const Color(0xFF000000));
      expect(MeasureMath.label(d, aspect, ps), '1,414 mm');
      expect(MeasureMath.label(d, aspect, null), '축척 없음');

      // 가로 0.3 × 세로 0.2/1.414 사각형 = 3,000mm × 2,000mm = 6.00㎡
      final h = 0.2 / aspect;
      final a = Measure(
        kind: MeasureKind.area,
        points: [const Offset(0.1, 0.1), const Offset(0.4, 0.1), Offset(0.4, 0.1 + h), Offset(0.1, 0.1 + h)],
        color: const Color(0xFF000000),
      );
      expect(MeasureMath.label(a, aspect, ps), '6.00 m²');

      // 수평 1.2 : 수직 0.1 → 1/12 (8.3%)
      final s = Measure(
        kind: MeasureKind.slope,
        points: [const Offset(0.1, 0.5), Offset(0.7, 0.5 - 0.05 / aspect)],
        color: const Color(0xFF000000),
      );
      expect(MeasureMath.label(s, aspect, null), '1/12.0 (8.3%)');
    });

    test('도면 축척 1/100: A4 가로 595pt = 실제 약 20,990mm', () {
      expect(MeasureMath.scaleFromRatio(595, 100), closeTo(595 * 25.4 / 72 * 100, 1e-6));
      expect(MeasureMath.mm(MeasureMath.scaleFromRatio(595, 100)), '20,990 mm');
    });

    test('축척·치수 저장, 되돌리기, 지우개', () {
      final m = DocumentMemo();
      m.setScales({0: (mmPerWidth: 10000, label: '1/100'), 1: (mmPerWidth: 20000, label: '1/100')});
      expect(m.isEmpty, isTrue, reason: '축척만으로는 사본 저장할 메모가 아니다');
      expect(m.isBlank, isFalse, reason: '그래도 기기에는 보관한다');
      m.addMeasure(0, Measure(kind: MeasureKind.distance, points: const [Offset(0.1, 0.1), Offset(0.5, 0.1)], color: const Color(0xFFD63B1F)));

      final r = DocumentMemo.fromJson(jsonDecode(jsonEncode(m.toJson())) as Map<String, dynamic>);
      expect(r.page(1).scale?.mmPerWidth, 20000);
      expect(r.page(0).measures.single.kind, MeasureKind.distance);

      expect(m.eraseAt(0, const Offset(0.3, 0.105)), isTrue);
      expect(m.page(0).measures, isEmpty);
      m.undo(); // 지운 것 되살리기
      expect(m.page(0).measures.length, 1);
      m.undo(); // 치수 추가 취소
      m.undo(); // 두 페이지 축척 한 번에 취소
      expect(m.page(0).scale, isNull);
      expect(m.page(1).scale, isNull);
      expect(m.isBlank, isTrue);
    });

    test('PDF 사본에 치수 글자가 들어간다', () async {
      final dir = await Directory.systemTemp.createTemp('measure_test');
      final src = File('${dir.path}/도면.pdf');
      final original = PdfDocument();
      original.pages.add();
      await src.writeAsBytes(await original.save());
      original.dispose();

      final memo = DocumentMemo()
        ..setScale(0, (mmPerWidth: 10000, label: '1/100'))
        ..addMeasure(0, Measure(kind: MeasureKind.distance, points: const [Offset(0.1, 0.2), Offset(0.34, 0.2)], color: const Color(0xFFD63B1F)));
      final copy = PdfDocument(inputBytes: await CopyExporter.pdfWithMemo(src.path, memo));
      final text = PdfTextExtractor(copy).extractText();
      expect(text.replaceAll(' ', ''), contains('2,400mm'));
      copy.dispose();
      await dir.delete(recursive: true);
    });
  });
}
