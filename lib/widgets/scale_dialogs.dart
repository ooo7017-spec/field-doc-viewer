import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../models/annotation.dart';

/// 축척을 정하는 방법.
sealed class ScaleChoice {}

/// 두 점을 찍고 실제 길이 입력
class ScaleByPoints extends ScaleChoice {}

/// 도면 축척 1/N 입력
class ScaleByRatio extends ScaleChoice {
  ScaleByRatio(this.n, this.allPages);
  final double n;
  final bool allPages;
}

class ScaleClear extends ScaleChoice {}

Future<ScaleChoice?> askScaleMethod(
  BuildContext context, {
  required PageScale? current,
  required bool canUseRatio,
  required bool multiPage,
}) {
  final n = TextEditingController(text: '100');
  var all = true;
  return showDialog<ScaleChoice>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: const Text('축척 맞추기'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                current == null ? '이 페이지는 아직 축척이 없어요.' : '지금 축척: ${current.label}',
                style: const TextStyle(color: Color(0xFF5B6773)),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, ScaleByPoints()),
                icon: const Icon(Icons.straighten),
                label: const Text('두 점으로 맞추기 (권장)'),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 6, 4, 0),
                child: Text(
                  '도면에서 길이를 아는 치수선(예: 2,400) 양 끝을 찍고 실제 길이를 입력해요. '
                  'PDF를 어떻게 출력했든 맞아요.',
                  style: TextStyle(fontSize: 13, height: 1.4),
                ),
              ),
              if (canUseRatio) ...[
                const Divider(height: 28),
                Row(children: [
                  const Text('도면 축척  1 / ', style: TextStyle(fontSize: 16)),
                  SizedBox(
                    width: 90,
                    child: TextField(
                      controller: n,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
                      decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                    ),
                  ),
                  const Spacer(),
                  OutlinedButton(
                    onPressed: () {
                      final v = double.tryParse(n.text);
                      if (v == null || v <= 0) return;
                      Navigator.pop(ctx, ScaleByRatio(v, multiPage && all));
                    },
                    child: const Text('적용'),
                  ),
                ]),
                if (multiPage)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: all,
                    onChanged: (v) => setLocal(() => all = v ?? false),
                    title: const Text('모든 페이지에 적용'),
                  ),
                const Text(
                  '캐드에서 축척대로(“용지에 맞춤” 없이) 출력한 PDF일 때만 맞아요. '
                  '적용한 뒤 아는 치수를 한 번 재서 확인해 보세요.',
                  style: TextStyle(fontSize: 13, height: 1.4, color: Color(0xFF5B6773)),
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (current != null)
            TextButton(onPressed: () => Navigator.pop(ctx, ScaleClear()), child: const Text('축척 지우기')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('닫기')),
        ],
      ),
    ),
  );
}

/// 두 점 사이 실제 길이(mm) 입력. 두 번째 값은 "모든 페이지에 적용" 여부.
Future<(double, bool)?> askRealLength(BuildContext context, {required bool multiPage}) {
  final c = TextEditingController();
  var all = true;
  return showDialog<(double, bool)>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: const Text('실제 길이 입력'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
            decoration: const InputDecoration(
              hintText: '예: 2400',
              suffixText: 'mm',
              border: OutlineInputBorder(),
            ),
          ),
          if (multiPage)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: all,
              onChanged: (v) => setLocal(() => all = v ?? false),
              title: const Text('같은 축척을 모든 페이지에 적용'),
            ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
          FilledButton(
            onPressed: () {
              final v = double.tryParse(c.text);
              if (v == null || v <= 0) return;
              Navigator.pop(ctx, (v, multiPage && all));
            },
            child: const Text('확인'),
          ),
        ],
      ),
    ),
  );
}
