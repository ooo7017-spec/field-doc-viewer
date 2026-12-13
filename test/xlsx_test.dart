import 'dart:io';

import 'package:field_doc_viewer/services/xlsx_reader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('엑셀: 시트·값·병합·서식', () {
    final book = XlsxBook.parse(File('test/fixtures/sample.xlsx').readAsBytesSync());
    expect(book.sheets.map((s) => s.name), ['공정표', '인원']); // 숨긴 시트는 뺀다
    final s = book.sheets.first;
    expect(s.cell(0, 0)!.text, '여수 현장 자재 집계표');
    expect(s.cell(0, 0)!.style.bold, isTrue);
    expect(s.merges.single.c2, 4);
    expect(s.cell(2, 0)!.style.fill, 0xFF1F5FBF);
    expect(s.cell(2, 0)!.style.border, 15);
    expect(s.cell(3, 2)!.text, '120.0');
    expect(s.cell(4, 3)!.text, '1,020,000');
    expect(s.cell(7, 1)!.text, '2026-12-13');
    expect(s.cell(8, 1)!.text, '37.5%');
    expect(s.cell(10, 0)!.style.wrap, isTrue);
    expect(s.colPx(0), greaterThan(s.colPx(5)));
    expect(book.sheets[1].rows, 199);
  });

  test('엑셀 숫자 형식', () {
    expect(XlsxBook.formatNumber(1234.5, ''), '1234.5');
    expect(XlsxBook.formatNumber(0.1 + 0.2, 'General'), '0.3');
    expect(XlsxBook.formatNumber(-1234.5, '#,##0.00'), '-1,234.50');
    expect(XlsxBook.formatNumber(-5, '#,##0;(#,##0)'), '(5)');
    expect(XlsxBook.formatNumber(45000.5, 'yyyy-mm-dd h:mm'), '2023-03-15 12:00');
    expect(XlsxBook.formatNumber(1500, '#,##0"원"'), '1,500원');
    expect(XlsxBook.colName(0), 'A');
    expect(XlsxBook.colName(27), 'AB');
  });

  test('엑셀이 아닌 파일', () {
    expect(() => XlsxBook.parse(File('test/fixtures/sample.xlsx').readAsBytesSync().sublist(0, 100)), throwsFormatException);
  });
}
