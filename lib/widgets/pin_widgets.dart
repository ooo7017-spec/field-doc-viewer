import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/annotation.dart';
import '../models/manual.dart';
import '../screens/manual_screens.dart';
import 'memo_images.dart';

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
              if (pin.images.isNotEmpty) ...[
                const SizedBox(height: 8),
                MemoImageStrip(images: pin.images, height: 110),
              ],
              if (pin.refs.isNotEmpty) ...[
                const SizedBox(height: 6),
                ManualRefLinks(refs: pin.refs),
              ],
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
Future<String?> askMemoText(BuildContext context, {String title = '메모', String initial = ''}) async {
  final r = await askMemoContent(context, title: title, initial: initial, allowImages: false);
  return r?.text;
}

/// 메모 입력 결과: 글 + 붙인 그림(앱 폴더 기준 경로).
class MemoContent {
  MemoContent(this.text, this.images, [this.refs = const []]);
  final String text;
  final List<String> images;

  /// 해설서 출처 (핀 메모만)
  final List<ManualRef> refs;
}

/// 메모 글 입력 창. "해설서에서 찾기"로 해설서 글·그림을 넣을 수 있다.
/// [allowImages] 가 false 면 그림 대신 그림 설명 글만 넣는다 (글자 메모).
Future<MemoContent?> askMemoContent(
  BuildContext context, {
  String title = '메모',
  String initial = '',
  List<String> initialImages = const [],
  List<ManualRef> initialRefs = const [],
  bool allowImages = true,
}) {
  final c = TextEditingController(text: initial);
  final images = [...initialImages];
  final refs = [...initialRefs];
  return showDialog<MemoContent>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        Future<void> fromManual() async {
          final clip = await Navigator.of(ctx).push<ManualClip>(MaterialPageRoute(
            builder: (_) => ManualSearchScreen(pick: true, allowImages: allowImages),
          ));
          if (clip == null) return;
          String? img;
          if (clip.imagePath != null) {
            try {
              img = await MemoImages.addFromFile(clip.imagePath!);
            } catch (_) {}
          }
          setState(() {
            // 핀 메모: 고른 글만 넣고 출처는 따로(오른쪽 아래). 글자 메모: 글 끝에 출처 한 줄
            final add = allowImages ? clip.text.trim() : clip.textWithSource;
            final cur = c.text.trimRight();
            if (add.isNotEmpty) c.text = cur.isEmpty ? add : '$cur\n\n$add';
            c.selection = TextSelection.collapsed(offset: c.text.length);
            if (img != null && !images.contains(img)) images.add(img);
            if (allowImages && !refs.any((r) => r.id == clip.ref.id && r.edition == clip.ref.edition && r.page == clip.ref.page)) {
              refs.add(clip.ref);
            }
          });
        }

        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 480,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                controller: c,
                autofocus: initial.isEmpty,
                minLines: 3,
                maxLines: 10,
                decoration: const InputDecoration(hintText: '예: 경사로 기울기 1/12 확인 필요', border: OutlineInputBorder()),
              ),
              if (images.isNotEmpty) ...[
                const SizedBox(height: 8),
                MemoImageStrip(images: images, onRemove: (p) => setState(() => images.remove(p))),
              ],
              for (final r in [...refs])
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  Flexible(
                    child: Text('※ ${r.label}',
                        style: const TextStyle(fontSize: 12, color: Color(0xFF3D5A80)), overflow: TextOverflow.ellipsis),
                  ),
                  IconButton(
                    tooltip: '출처 빼기',
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: () => setState(() => refs.remove(r)),
                    icon: const Icon(Icons.close),
                  ),
                ]),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: fromManual,
                  icon: const Icon(Icons.menu_book_outlined, size: 20),
                  label: const Text('해설서에서 찾아 넣기'),
                ),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
            FilledButton(onPressed: () => Navigator.pop(ctx, MemoContent(c.text, images, refs)), child: const Text('확인')),
          ],
        );
      },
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
