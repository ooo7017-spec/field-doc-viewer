import 'dart:typed_data';

/// 한글 문서를 화면에 보여주기 위한 단순한 모양 (HWP 5.0 / HWPX 공통).
/// 쪽 나눔·머리말·각주는 빼고, 문단·글자 모양·표·그림을 차례대로 담는다.
/// 길이 단위는 pt (1pt = 1/72인치).
class HwpDoc {
  HwpDoc({required this.blocks, this.pageWidth = 595, this.marginLeft = 85, this.marginRight = 85});

  final List<HwpBlock> blocks;

  /// 종이 너비와 좌우 여백
  final double pageWidth;
  final double marginLeft;
  final double marginRight;

  double get bodyWidth => (pageWidth - marginLeft - marginRight).clamp(100, 4000).toDouble();

  /// 문서 안의 모든 글자 (검사·검색용)
  String get plainText {
    final b = StringBuffer();
    void walk(List<HwpBlock> bs) {
      for (final x in bs) {
        switch (x) {
          case HwpPara p:
            b.writeln(p.runs.map((r) => r.text).join());
          case HwpTable t:
            for (final c in t.cells) {
              walk(c.blocks);
            }
          case HwpImage _:
            break;
        }
      }
    }

    walk(blocks);
    return b.toString();
  }
}

sealed class HwpBlock {}

enum HwpAlign { justify, left, right, center }

class HwpPara extends HwpBlock {
  HwpPara(
    this.runs, {
    this.align = HwpAlign.justify,
    this.lineHeight = 1.6,
    this.spaceBefore = 0,
    this.spaceAfter = 0,
    this.indentLeft = 0,
    this.firstLine = 0,
  });

  final List<HwpRun> runs;
  final HwpAlign align;

  /// 줄 간격 (글자 크기의 몇 배)
  final double lineHeight;
  final double spaceBefore;
  final double spaceAfter;
  final double indentLeft;

  /// 첫 줄 들여쓰기(+)/내어쓰기(-)
  final double firstLine;

  bool get isEmpty => runs.every((r) => r.text.isEmpty);
}

class HwpRun {
  HwpRun(this.text, {this.size = 10, this.bold = false, this.italic = false, this.underline = false, this.color = 0xFF000000});

  final String text;
  final double size;
  final bool bold;
  final bool italic;
  final bool underline;

  /// ARGB
  final int color;
}

class HwpTable extends HwpBlock {
  HwpTable(this.cells, {required this.rows, required this.cols});

  final List<HwpCell> cells;
  final int rows;
  final int cols;
}

class HwpCell {
  HwpCell({
    required this.row,
    required this.col,
    this.rowSpan = 1,
    this.colSpan = 1,
    required this.width,
    required this.height,
    required this.blocks,
    this.fill,
    this.padding = const [1.4, 1.4, 0.7, 0.7],
    this.vAlign = 1,
  });

  final int row, col, rowSpan, colSpan;
  final double width, height;
  final List<HwpBlock> blocks;
  final int? fill;

  /// 왼쪽, 오른쪽, 위, 아래 (pt)
  final List<double> padding;

  /// 0 위, 1 가운데, 2 아래
  final int vAlign;
}

class HwpImage extends HwpBlock {
  HwpImage(this.bytes, {required this.width, required this.height});

  /// 그림 파일 그대로 (PNG·JPG·GIF·BMP). null이면 보여줄 수 없는 형식 (WMF 등)
  final Uint8List? bytes;
  final double width;
  final double height;
}
