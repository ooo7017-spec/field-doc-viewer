import 'package:material_ui/material_ui.dart';

import '../models/memo_shape.dart';
import 'color_palette.dart';

/// 도형 도구 설정: 종류, 선 두께, 선 색, 채우기 색
class ShapeSettings {
  ShapeKind kind = ShapeKind.rect;
  int width = 1; // shapeWidthsPx 번호
  Color? fill; // null이면 채우기 없음 (불투명 색, 그릴 때 투명도를 넣는다)

  Color? get fillWithAlpha => (fill == null || !kind.fillable) ? null : fill!.withValues(alpha: shapeFillAlpha);
}

/// 도형 도구 막대
class ShapeOptionsBar extends StatelessWidget {
  const ShapeOptionsBar({
    super.key,
    required this.settings,
    required this.lineColor,
    required this.onChanged,
    required this.onLineColor,
  });

  final ShapeSettings settings;
  final Color lineColor;
  final VoidCallback onChanged;
  final ValueChanged<Color> onLineColor;

  @override
  Widget build(BuildContext context) {
    final s = settings;
    Widget dot(Color? c, {bool crossed = false}) => Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: c ?? Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.black26),
          ),
          child: crossed ? const Icon(Icons.block, size: 18, color: Color(0xFF868E96)) : null,
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(children: [
        for (final k in ShapeKind.values)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: ChoiceChip(
              visualDensity: VisualDensity.compact,
              avatar: Icon(k.icon, size: 18),
              label: Text(k.label),
              selected: s.kind == k,
              onSelected: (_) {
                s.kind = k;
                onChanged();
              },
            ),
          ),
        const SizedBox(width: 8),
        PopupMenuButton<int>(
          tooltip: '선 두께',
          initialValue: s.width,
          onSelected: (v) {
            s.width = v;
            onChanged();
          },
          itemBuilder: (_) => [
            for (var i = 0; i < shapeWidthsPx.length; i++)
              PopupMenuItem(
                value: i,
                child: Row(children: [
                  SizedBox(width: 40, child: Divider(thickness: shapeWidthsPx[i], color: Colors.black87)),
                  const SizedBox(width: 12),
                  Text(shapeWidthLabels[i]),
                ]),
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(children: [
              const Icon(Icons.line_weight, size: 20),
              const SizedBox(width: 4),
              Text('두께 ${shapeWidthLabels[s.width]}'),
            ]),
          ),
        ),
        TextButton.icon(
          onPressed: () async {
            final c = await showColorPalette(context, current: lineColor);
            if (c != null) onLineColor(c);
          },
          icon: dot(lineColor),
          label: const Text('선 색'),
        ),
        if (s.kind.fillable)
          TextButton.icon(
            onPressed: () async {
              final c = await showFillPalette(context, current: s.fill);
              if (c == null) return;
              s.fill = c.$1;
              onChanged();
            },
            icon: dot(s.fill?.withValues(alpha: shapeFillAlpha), crossed: s.fill == null),
            label: Text(s.fill == null ? '채우기 없음' : '채우기'),
          ),
      ]),
    );
  }
}

/// 채우기 색 고르기. "없음"이면 (null,)
Future<(Color?,)?> showFillPalette(BuildContext context, {Color? current}) {
  return showDialog<(Color?,)>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('채우기 색'),
      content: SizedBox(
        width: 360,
        child: Wrap(spacing: 6, runSpacing: 6, children: [
          InkWell(
            customBorder: const CircleBorder(),
            onTap: () => Navigator.pop(ctx, (null,)),
            child: Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                border: Border.all(color: current == null ? const Color(0xFF16202B) : const Color(0x22000000), width: current == null ? 3 : 1),
              ),
              child: const Icon(Icons.block, color: Color(0xFF868E96)),
            ),
          ),
          for (final c in fillColors)
            InkWell(
              customBorder: const CircleBorder(),
              onTap: () => Navigator.pop(ctx, (c,)),
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: c.withValues(alpha: shapeFillAlpha),
                  shape: BoxShape.circle,
                  border: Border.all(color: c == current ? const Color(0xFF16202B) : c, width: c == current ? 3 : 1.5),
                ),
              ),
            ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('닫기'))],
    ),
  );
}

const fillColors = [
  Color(0xFFE03131), Color(0xFFF08C00), Color(0xFFFAB005), Color(0xFF37B24D),
  Color(0xFF1098AD), Color(0xFF1F5FD1), Color(0xFF7048E8), Color(0xFFD6336C),
  Color(0xFF868E96), Color(0xFF000000),
];
