import 'package:material_ui/material_ui.dart';

/// 넣은 치수를 눌렀을 때 고른 일
sealed class MeasureAction {}

class MeasureDelete extends MeasureAction {}

class MeasureRename extends MeasureAction {
  MeasureRename(this.name);
  final String name;
}

/// 넣은 치수를 눌렀을 때: 값을 보여주고, 이름(예: 거실)을 붙이거나 지운다.
Future<MeasureAction?> showMeasureDialog(BuildContext context,
    {required String value, required String name, required Color color, String title = '치수'}) async {
  final ctrl = TextEditingController(text: name);
  final r = await showDialog<MeasureAction>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Row(children: [
        Icon(Icons.straighten, color: color),
        const SizedBox(width: 10),
        Text(title, style: const TextStyle(fontSize: 18)),
      ]),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: color)),
        const SizedBox(height: 14),
        TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: '이름 (선택)',
            hintText: '예: 거실, 복도 폭, 주차 1',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, MeasureRename(v.trim())),
        ),
      ]),
      actions: [
        TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: const Color(0xFFB3261E)),
          onPressed: () => Navigator.pop(ctx, MeasureDelete()),
          icon: const Icon(Icons.delete_outline),
          label: const Text('지우기'),
        ),
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('닫기')),
        FilledButton(onPressed: () => Navigator.pop(ctx, MeasureRename(ctrl.text.trim())), child: const Text('저장')),
      ],
    ),
  );
  // ctrl은 창이 닫히는 동안에도 쓰여서 여기서 dispose하지 않는다 (가비지 수집에 맡김)
  if (r is MeasureRename && r.name == name.trim()) return null;
  return r;
}

/// 치수 목록 한 줄
typedef MeasureRow = ({Object key, String name, String value, Color color, double? m2, String? page});

/// 넣은 치수 전부와 면적 합계. 줄을 누르면 [onPick]이 불린다 (이름 붙이기·지우기).
Future<void> showMeasureList(BuildContext context, List<MeasureRow> Function() rows, Future<void> Function(Object key) onPick) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
      final list = rows();
      final areas = list.where((r) => r.m2 != null).toList();
      final total = areas.fold<double>(0, (s, r) => s + r.m2!);
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text('치수 목록 (${list.length}개)', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ),
            if (areas.length >= 2)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                child: Text('면적 ${areas.length}개 합계: ${total.toStringAsFixed(2)} m²',
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Color(0xFF185FA5))),
              ),
            if (list.isEmpty)
              const Padding(padding: EdgeInsets.all(24), child: Text('아직 넣은 치수가 없어요.', textAlign: TextAlign.center)),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (var i = 0; i < list.length; i++)
                  ListTile(
                    leading: CircleAvatar(
                      radius: 14,
                      backgroundColor: list[i].color,
                      child: Text('${i + 1}', style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800)),
                    ),
                    title: Text(list[i].name.isEmpty ? list[i].value : '${list[i].name}  ${list[i].value}'),
                    subtitle: list[i].page == null ? null : Text(list[i].page!),
                    trailing: const Icon(Icons.edit_outlined, size: 20),
                    onTap: () async {
                      await onPick(list[i].key);
                      if (ctx.mounted) setSheet(() {});
                    },
                  ),
              ]),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      );
    }),
  );
}
