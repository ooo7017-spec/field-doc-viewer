import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show Rect, Size;

/// 화면 사진의 크기·배율.
/// [ratio] 논리 픽셀당 사진 픽셀, [dpr] 뜰 때 기기 배율, [pw]·[ph] 사진 픽셀 크기,
/// [mx]·[my] 화면 둘레 여유(논리 픽셀), [w]·[h] 여유 포함 사진 크기(논리 픽셀), [size] 뜰 때 화면 크기
typedef CadRasterSpec = ({
  double ratio,
  double dpr,
  int pw,
  int ph,
  double mx,
  double my,
  double w,
  double h,
  Size size,
});

// 도면 선·글자를 매번 다시 그리면 큰 도면은 움직일 때마다 버벅인다.
// 멈춰 있을 때 지금 화면(+둘레 여유)을 사진으로 떠 두고, 움직이는 동안은
// 그 사진만 옮기고 키운다. 손을 떼면 새 위치에서 다시 떠서 선명하게 바꾼다.

/// 뜬 화면 사진과 그때의 화면 변환
class CadRasterCache {
  CadRasterCache(this.image, this.picture, this.s, this.tx, this.ty, this.spec);

  final ui.Image image;

  /// 어떤 도면 그림을 뜬 것인지 (레이어·바탕색·탭이 바뀌면 다른 그림)
  final ui.Picture picture;
  final double s, tx, ty;
  final CadRasterSpec spec;

  /// 사진 크기 정하기: 화면 둘레로 여유를 두되, 기기 메모리를 생각해 픽셀 수를 제한한다.
  /// 가능하면 기기 픽셀 그대로(선명) 뜨고, 넘치면 여유부터 줄인다.
  static CadRasterSpec plan(Size size, double dpr) {
    const maxPixels = 12e6, maxSide = 8192.0, maxMargin = 0.5;
    final base = size.width * size.height * dpr * dpr;
    var ratio = dpr;
    double m;
    if (base * (1 + 2 * maxMargin) * (1 + 2 * maxMargin) <= maxPixels) {
      m = maxMargin;
    } else if (base * 1.2 * 1.2 <= maxPixels) {
      m = (math.sqrt(maxPixels / base) - 1) / 2;
    } else {
      m = 0.1;
      ratio = math.sqrt(maxPixels / (size.width * size.height * 1.2 * 1.2));
    }
    ratio = math.min(ratio, maxSide / (size.width * (1 + 2 * m)));
    ratio = math.min(ratio, maxSide / (size.height * (1 + 2 * m)));
    final mxPx = (size.width * m * ratio).round(), myPx = (size.height * m * ratio).round();
    final pw = (size.width * ratio).ceil() + 2 * mxPx, ph = (size.height * ratio).ceil() + 2 * myPx;
    return (
      ratio: ratio,
      dpr: dpr,
      pw: math.max(1, pw),
      ph: math.max(1, ph),
      mx: mxPx / ratio,
      my: myPx / ratio,
      w: pw / ratio,
      h: ph / ratio,
      size: size,
    );
  }

  /// 같은 위치·크기에서 뜬 사진인지
  bool matches(double s2, double tx2, double ty2, Size size) => s2 == s && tx2 == tx && ty2 == ty && size == spec.size;

  /// 기기 픽셀 그대로 떴는지 (멈춰 있을 때 그대로 써도 흐리지 않음)
  bool sharpFor(double dpr) => spec.dpr == dpr && spec.ratio >= dpr - 1e-6;

  /// 움직이는 중에 옮겨 써도 되는 확대 범위
  bool usableFor(double s2) {
    final r = s2 / s;
    return r > 1 / 6 && r < 6;
  }

  /// 크게 흐려지거나 빈 곳이 보이기 전인지 (아니면 움직이는 중에도 새로 뜬다)
  bool goodFor(double s2, double tx2, double ty2, Size size) {
    final r = s2 / s;
    if (r < 0.6 || r > 1.8) return false;
    // 지금 화면이 사진(여유 포함) 안에 들어가는지
    final dx = tx2 - tx * r, dy = ty2 - ty * r;
    final view = Rect.fromLTRB(-dx / r, -dy / r, (size.width - dx) / r, (size.height - dy) / r);
    final have = Rect.fromLTWH(-spec.mx, -spec.my, spec.w, spec.h).inflate(1);
    return have.contains(view.topLeft) && have.contains(view.bottomRight);
  }

  void dispose() => image.dispose();
}
