import 'package:material_ui/material_ui.dart';

/// 넣은 치수를 눌렀을 때: 값을 보여주고 지울지 묻는다. 지우면 true.
Future<bool> askDeleteMeasure(BuildContext context, {required String label, required Color color, String title = '치수'}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Row(children: [
        Icon(Icons.straighten, color: color),
        const SizedBox(width: 10),
        Text(title, style: const TextStyle(fontSize: 18)),
      ]),
      content: Text(label, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: color)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('닫기')),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB3261E)),
          onPressed: () => Navigator.pop(ctx, true),
          icon: const Icon(Icons.delete_outline),
          label: const Text('이 치수 지우기'),
        ),
      ],
    ),
  );
  return r == true;
}
