import 'dart:io';

import 'package:field_doc_viewer/models/annotation.dart';
import 'package:field_doc_viewer/models/file_item.dart';
import 'package:field_doc_viewer/services/copy_exporter.dart';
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

  test('파일 종류 분류', () {
    expect(kindOf('A-101 평면도.DWG'), DocKind.dwg);
    expect(kindOf('신청서.hwpx'), DocKind.hwp);
    expect(kindOf('평가표.xlsx'), DocKind.excel);
    expect(kindOf('사진.JPG'), DocKind.image);
    expect(kindOf('계산서.pdf'), DocKind.pdf);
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
      ..addNote(1, TextNote(position: const Offset(0.1, 0.5), text: '경사로 기울기 확인', color: const Color(0xFFD63B1F)));
    final out = await CopyExporter.pdfWithMemo(src.path, memo);

    expect(await src.readAsBytes(), before, reason: '원본 파일은 바뀌면 안 된다');
    final copy = PdfDocument(inputBytes: out);
    expect(copy.pages.count, 2);
    final text = PdfTextExtractor(copy).extractText(startPageIndex: 1, endPageIndex: 1);
    expect(text, contains('경사로'));
    copy.dispose();
    await dir.delete(recursive: true);
  });
}
