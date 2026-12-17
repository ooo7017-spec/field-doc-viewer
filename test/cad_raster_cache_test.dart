import 'dart:ui' as ui;
import 'dart:ui' show Size;

import 'package:field_doc_viewer/cad/cad_raster_cache.dart';
import 'package:flutter_test/flutter_test.dart';

Future<CadRasterCache> _cache(Size size, double dpr, double s, double tx, double ty) async {
  final spec = CadRasterCache.plan(size, dpr);
  final rec = ui.PictureRecorder();
  ui.Canvas(rec);
  final pic = rec.endRecording();
  final img = await pic.toImage(4, 4); // 크기는 계산에 쓰지 않음
  return CadRasterCache(img, pic, s, tx, ty, spec);
}

void main() {
  group('사진 크기', () {
    test('PC 화면: 기기 픽셀 그대로, 둘레 여유 절반', () {
      final s = CadRasterCache.plan(const Size(1600, 900), 1);
      expect(s.ratio, 1);
      expect(s.mx, 800);
      expect(s.my, 450);
      expect(s.pw, 3200);
      expect(s.ph, 1800);
      expect(s.w, 3200);
    });

    test('아이패드(2배): 픽셀 수 제한 안에서 선명함 유지, 여유만 줄임', () {
      final s = CadRasterCache.plan(const Size(1366, 1024), 2);
      expect(s.ratio, 2);
      expect(s.pw * s.ph, lessThanOrEqualTo(12e6 * 1.01));
      expect(s.mx, greaterThan(100));
      expect(s.pw, lessThanOrEqualTo(8192));
    });

    test('아주 큰 화면은 배율을 낮춰서라도 제한을 지킴', () {
      final s = CadRasterCache.plan(const Size(3840, 2160), 2);
      expect(s.ratio, lessThan(2));
      expect(s.pw * s.ph, lessThanOrEqualTo(12e6 * 1.01));
      expect(s.pw, lessThanOrEqualTo(8192));
    });
  });

  group('다시 뜰 때', () {
    const size = Size(1000, 800);

    test('같은 위치면 그대로, 선명함은 기기 배율로 판단', () async {
      final c = await _cache(size, 1, 2, 10, 20);
      expect(c.matches(2, 10, 20, size), isTrue);
      expect(c.matches(2, 11, 20, size), isFalse);
      expect(c.matches(2, 10, 20, const Size(999, 800)), isFalse);
      expect(c.sharpFor(1), isTrue);
      expect(c.sharpFor(2), isFalse);
    });

    test('여유 안에서 옮기면 다시 뜨지 않고, 벗어나면 다시 뜸', () async {
      final c = await _cache(size, 1, 1, 0, 0); // 여유 500 × 400
      expect(c.goodFor(1, 300, -200, size), isTrue);
      expect(c.goodFor(1, 499, 399, size), isTrue);
      expect(c.goodFor(1, 520, 0, size), isFalse);
      expect(c.goodFor(1, 0, -420, size), isFalse);
    });

    test('확대·축소가 많이 되면 다시 뜸', () async {
      final c = await _cache(size, 1, 1, 0, 0);
      // 화면 가운데를 중심으로 1.5배: 아직 괜찮음
      expect(c.goodFor(1.5, 500 - 500 * 1.5, 400 - 400 * 1.5, size), isTrue);
      expect(c.goodFor(2, 500 - 500 * 2, 400 - 400 * 2, size), isFalse);
      // 가운데 기준 0.7배 축소는 여유 안
      expect(c.goodFor(0.7, 500 - 500 * 0.7, 400 - 400 * 0.7, size), isTrue);
      expect(c.goodFor(0.5, 500 - 500 * 0.5, 400 - 400 * 0.5, size), isFalse);
      expect(c.usableFor(4), isTrue);
      expect(c.usableFor(10), isFalse);
    });
  });
}
