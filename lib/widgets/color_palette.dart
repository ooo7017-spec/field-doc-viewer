import 'package:material_ui/material_ui.dart';

/// 색상표. 고른 색을 돌려준다.
Future<Color?> showColorPalette(BuildContext context, {required Color current, bool highlighter = false}) {
  final colors = highlighter ? _highlight : _pen;
  return showDialog<Color>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(highlighter ? '형광펜 색' : '펜 색'),
      content: SizedBox(
        width: 360,
        child: Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final c in colors)
              Semantics(
                button: true,
                selected: c == current,
                label: '색상',
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => Navigator.pop(ctx, c),
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: c,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: c == current ? const Color(0xFF16202B) : const Color(0x22000000),
                        width: c == current ? 3 : 1,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('닫기'))],
    ),
  );
}

// 줄마다 진한 것 → 밝은 것
const _pen = [
  Color(0xFFC92A2A), Color(0xFFE03131), Color(0xFFFA5252), Color(0xFFFF8787), // 빨강
  Color(0xFFD9480F), Color(0xFFF08C00), Color(0xFFFAB005), Color(0xFFFFD43B), // 주황·노랑
  Color(0xFF2B8A3E), Color(0xFF37B24D), Color(0xFF74B816), Color(0xFF8CE99A), // 초록
  Color(0xFF087F5B), Color(0xFF0CA678), Color(0xFF1098AD), Color(0xFF66D9E8), // 청록
  Color(0xFF1864AB), Color(0xFF1F5FD1), Color(0xFF4DABF7), Color(0xFFA5D8FF), // 파랑
  Color(0xFF5F3DC4), Color(0xFF7048E8), Color(0xFF9775FA), Color(0xFFD0BFFF), // 보라
  Color(0xFFA61E4D), Color(0xFFD6336C), Color(0xFFF06595), Color(0xFFFCC2D7), // 분홍
  Color(0xFF5C3D2E), Color(0xFF8D6E63), Color(0xFFBCAAA4), Color(0xFFFFFFFF), // 갈색·흰색
  Color(0xFF000000), Color(0xFF343A40), Color(0xFF868E96), Color(0xFFCED4DA), // 검정·회색
];

const _highlight = [
  Color(0xFFFFD400), Color(0xFFFFE066), Color(0xFFFFA94D), Color(0xFFFF8787),
  Color(0xFF3FD17A), Color(0xFF8CE99A), Color(0xFF63E6BE), Color(0xFF66D9E8),
  Color(0xFF4DABF7), Color(0xFFA5D8FF), Color(0xFFB197FC), Color(0xFFFF7EB6),
];
