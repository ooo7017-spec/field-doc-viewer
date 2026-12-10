import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/annotation.dart';

const _sticky = Color(0xFFFFF4B8);
const _ink = Color(0xFF16202B);

/// 한 페이지의 핀 표식들을 페이지 위에 배치한다.
class PinLayer extends StatelessWidget {
  const PinLayer({
    super.key,
    required this.pins,
    required this.onTap,
    this.focusedNumber,
    this.wrap,
  });

  final List<PinNote> pins;
  final void Function(PinNote pin) onTap;
  final int? focusedNumber;

  /// 표식을 감싸는 위젯 (PDF 뷰어 안에서 누르기를 받기 위해 사용)
  final Widget Function(PinNote pin, Widget marker)? wrap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final d = (c.maxWidth * 0.04).clamp(18.0, 44.0);
      return Stack(
        clipBehavior: Clip.none,
        children: [
          for (final pin in pins)
            Positioned(
              left: pin.position.dx * c.maxWidth - d / 2,
              top: pin.position.dy * c.maxHeight - d / 2,
              width: d,
              height: d,
              child: () {
                final marker = PinMarker(
                  pin: pin,
                  size: d,
                  focused: pin.number == focusedNumber,
                  onTap: wrap == null ? () => onTap(pin) : null,
                );
                return wrap == null ? marker : wrap!(pin, marker);
              }(),
            ),
        ],
      );
    });
  }
}

/// 번호가 적힌 동그란 핀 표식.
class PinMarker extends StatelessWidget {
  const PinMarker({super.key, required this.pin, required this.size, this.focused = false, this.onTap});

  final PinNote pin;
  final double size;
  final bool focused;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final marker = AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      decoration: BoxDecoration(
        color: pin.color,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: size * 0.1),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: size * 0.2),
          if (focused) BoxShadow(color: const Color(0xFFFFD400), spreadRadius: size * 0.35),
        ],
      ),
      alignment: Alignment.center,
      child: FittedBox(
        child: Padding(
          padding: EdgeInsets.all(size * 0.12),
          child: Text(
            '${pin.number}',
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, height: 1),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      label: '메모 ${pin.number}: ${pin.text}',
      child: onTap == null
          ? marker
          : GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: marker),
    );
  }
}

enum PinAction { edit, delete }

/// 핀을 눌렀을 때 뜨는 포스트잇.
Future<PinAction?> showPinNote(BuildContext context, PinNote pin, int pageIndex, {bool editable = true}) {
  return showDialog<PinAction>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: _sticky,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                CircleAvatar(
                  radius: 14,
                  backgroundColor: pin.color,
                  child: Text('${pin.number}', style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800)),
                ),
                const SizedBox(width: 10),
                Text('${pageIndex + 1}페이지 · ${DateFormat('M월 d일 HH:mm').format(pin.createdAt)}',
                    style: const TextStyle(fontSize: 13, color: Color(0xFF5B5130))),
                const Spacer(),
                IconButton(
                  tooltip: '닫기',
                  onPressed: () => Navigator.pop(ctx),
                  icon: const Icon(Icons.close),
                ),
              ]),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: SingleChildScrollView(
                  child: SelectableText(pin.text, style: const TextStyle(fontSize: 17, height: 1.5, color: _ink)),
                ),
              ),
              const SizedBox(height: 8),
              if (editable)
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  TextButton.icon(
                    onPressed: () => Navigator.pop(ctx, PinAction.delete),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('삭제'),
                    style: TextButton.styleFrom(foregroundColor: const Color(0xFFB3261E)),
                  ),
                  TextButton.icon(
                    onPressed: () => Navigator.pop(ctx, PinAction.edit),
                    icon: const Icon(Icons.edit_outlined),
                    label: const Text('수정'),
                    style: TextButton.styleFrom(foregroundColor: _ink),
                  ),
                ]),
            ],
          ),
        ),
      ),
    ),
  );
}

/// 메모 글 입력 창 (핀·글자 공용).
Future<String?> askMemoText(BuildContext context, {String title = '메모', String initial = ''}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        minLines: 3,
        maxLines: 8,
        decoration: const InputDecoration(hintText: '예: 경사로 기울기 1/12 확인 필요', border: OutlineInputBorder()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('확인')),
      ],
    ),
  );
}

/// 메모 목록. 고른 핀을 돌려준다.
Future<PinRef?> showMemoList(BuildContext context, DocumentMemo memo) {
  final pins = memo.allPins;
  return showModalBottomSheet<PinRef>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('메모 목록 (${pins.length})', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            ),
            if (pins.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 8, 20, 32),
                child: Text('아직 위치 메모가 없어요.\n메모 → "핀" 도구로 도면을 누르면 위치에 메모가 남아요.',
                    style: TextStyle(height: 1.6, color: Color(0xFF5B6875))),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: pins.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (_, i) {
                    final r = pins[i];
                    return Material(
                      color: _sticky,
                      borderRadius: BorderRadius.circular(8),
                      child: ListTile(
                        onTap: () => Navigator.pop(ctx, r),
                        leading: CircleAvatar(
                          backgroundColor: r.pin.color,
                          child: Text('${r.pin.number}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                        ),
                        title: Text(r.pin.text, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _ink)),
                        subtitle: Text('${r.pageIndex + 1}페이지', style: const TextStyle(color: Color(0xFF5B5130))),
                        trailing: const Icon(Icons.my_location, color: _ink),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
