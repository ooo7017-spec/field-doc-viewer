import 'dart:io';
import 'dart:typed_data';

import 'package:field_doc_viewer/screens/office_password.dart';
import 'package:field_doc_viewer/services/office_crypto.dart';
import 'package:field_doc_viewer/services/pptx_reader.dart';
import 'package:field_doc_viewer/services/xlsx_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// 시험 파일 암호는 모두 '비번1234' (encrypted/ 폴더, msoffcrypto-tool로 만든 것)
Uint8List fx(String n) => File('test/fixtures/$n').readAsBytesSync();

void main() {
  test('암호 걸린 xlsx·docx·pptx(오피스 2010 이후 방식)를 풀면 원래 파일과 똑같다', () {
    for (final n in ['xlsx', 'docx', 'pptx']) {
      final enc = fx('encrypted/enc.$n');
      expect(OfficeCrypto.isEncrypted(enc), isTrue, reason: n);
      expect(OfficeCrypto.decrypt(enc, '비번1234'), fx('sample.$n'), reason: n);
    }
    expect(OfficeCrypto.isEncrypted(fx('sample.xlsx')), isFalse);
    // 푼 파일이 실제로 읽힌다
    XlsxBook.parse(OfficeCrypto.decrypt(fx('encrypted/enc.xlsx'), '비번1234'));
    PptxReader.parse(OfficeCrypto.decrypt(fx('encrypted/enc.pptx'), '비번1234'));
  });

  test('암호가 틀리면 알려 준다', () {
    expect(() => OfficeCrypto.decrypt(fx('encrypted/enc.xlsx'), '1234'), throwsA(isA<OfficeWrongPassword>()));
    expect(() => OfficeCrypto.decryptStreams(fx('encrypted/std_info.bin'), fx('encrypted/std_pkg.bin'), 'x'),
        throwsA(isA<OfficeWrongPassword>()));
  });

  test('오피스 2007 방식(Standard)도 푼다', () {
    expect(OfficeCrypto.decryptStreams(fx('encrypted/std_info.bin'), fx('encrypted/std_pkg.bin'), '비번1234'), fx('sample.xlsx'));
  });

  testWidgets('암호 창: 틀리면 다시 묻고, 맞으면 풀린다', (tester) async {
    Uint8List? got;
    var done = false;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => TextButton(
          onPressed: () async {
            got = await unlockOfficeFile(ctx, fx('encrypted/enc.xlsx'), 'enc.xlsx');
            done = true;
          },
          child: const Text('열기'),
        ),
      ),
    ));
    await tester.tap(find.text('열기'));
    await tester.pumpAndSettle();
    expect(find.text('암호가 걸린 파일이에요'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '틀림');
    await tester.tap(find.text('열기').last);
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 3)));
    await tester.pumpAndSettle();
    expect(find.text('암호가 맞지 않아요.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '비번1234');
    await tester.tap(find.text('열기').last);
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 3)));
    await tester.pumpAndSettle();
    expect(done, isTrue);
    expect(got, fx('sample.xlsx'));
  });
}
