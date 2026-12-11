import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../models/file_item.dart';
import '../services/dwg_convert.dart';
import '../services/nas_service.dart';

/// DWG를 눌렀을 때: 있는 PDF를 고르거나, 사무실 PC에 변환을 맡긴다.
/// 열 PDF를 돌려주고, 열 게 없으면 null.
Future<RemoteEntry?> resolveDwg(
  BuildContext context,
  NasService nas,
  RemoteEntry dwg,
  List<RemoteEntry> siblings,
) async {
  final pdfs = pdfsFor(dwg, siblings);
  final conv = DwgConverter(nas);

  if (pdfs.isNotEmpty) {
    final newest = pdfs.map((e) => e.modified).whereType<DateTime>().fold<DateTime?>(
          null,
          (a, b) => a == null || b.isAfter(a) ? b : a,
        );
    final dwgNewer =
        dwg.modified != null && newest != null && dwg.modified!.isAfter(newest.add(const Duration(minutes: 1)));
    if (dwgNewer) {
      final r = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('도면이 PDF보다 최근에 고쳐졌어요'),
          content: const Text('지금 있는 PDF는 예전 도면일 수 있어요. 사무실 PC에서 다시 변환할까요?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, 'old'), child: const Text('예전 PDF 보기')),
            FilledButton(onPressed: () => Navigator.pop(c, 'convert'), child: const Text('다시 변환')),
          ],
        ),
      );
      if (r == null || !context.mounted) return null;
      if (r == 'convert') return _convertAndPick(context, nas, conv, dwg, force: true);
    }
    if (!context.mounted) return null;
    return pickPdf(context, pdfs);
  }

  // PDF가 없으면 변환 제안
  final beat = await conv.lastHeartbeat(dwg.path);
  if (!context.mounted) return null;
  final alive = beat != null && DateTime.now().difference(beat).inMinutes < 3;
  final go = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('PDF로 변환할까요?'),
      content: Text(
        '${dwg.name}의 PDF가 아직 없어요.\n사무실 PC의 ZWCAD로 PDF를 만들어 같은 폴더에 저장한 뒤 바로 열어 드려요.\n\n'
        '${alive ? '✅ 사무실 PC 변환기가 켜져 있어요.' : beat == null ? '⚠️ 사무실 PC 변환기가 아직 연결된 적이 없어요. 요청은 남겨 두고, PC가 켜지면 변환돼요.' : '⚠️ 사무실 PC 변환기가 꺼져 있는 것 같아요 (마지막 응답 ${_ago(beat)}). 요청은 남겨 두고, PC가 켜지면 변환돼요.'}',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('취소')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('PDF로 변환')),
      ],
    ),
  );
  if (go != true || !context.mounted) return null;
  return _convertAndPick(context, nas, conv, dwg, force: false);
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 60) return '${d.inMinutes}분 전';
  if (d.inHours < 24) return '${d.inHours}시간 전';
  return '${d.inDays}일 전';
}

Future<RemoteEntry?> _convertAndPick(
  BuildContext context,
  NasService nas,
  DwgConverter conv,
  RemoteEntry dwg, {
  required bool force,
}) async {
  try {
    await conv.request(dwg.path, force: force);
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('변환 요청을 남기지 못했어요: ${NasService.describeError(e)}')));
    }
    return null;
  }
  if (!context.mounted) return null;
  final result = await showDialog<ConvertResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ConvertWaitDialog(conv: conv, dwg: dwg),
  );
  if (result == null || !context.mounted) return null;
  if (!result.ok) {
    await showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('변환하지 못했어요'),
        content: Text(result.message ?? '사무실 PC 변환기에서 알 수 없는 문제가 생겼어요.'),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('확인'))],
      ),
    );
    return null;
  }
  await conv.clearResult(dwg.path);
  if (result.message != null && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(result.message!), duration: const Duration(seconds: 6)),
    );
  }
  final entries = result.pdfs
      .map((path) => RemoteEntry(name: p.posix.basename(path), path: path, isDir: false))
      .toList();
  if (entries.isEmpty || !context.mounted) return null;
  return pickPdf(context, entries);
}

/// PDF가 여러 개(레이아웃별)면 고르게 한다.
Future<RemoteEntry?> pickPdf(BuildContext context, List<RemoteEntry> pdfs) async {
  if (pdfs.length == 1) return pdfs.first;
  return showModalBottomSheet<RemoteEntry>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.7),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('어느 도면을 볼까요?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          ),
          Flexible(
            child: ListView(shrinkWrap: true, children: [
              for (final e in pdfs)
                ListTile(
                  leading: const Icon(Icons.picture_as_pdf_outlined, color: Color(0xFFD63B1F)),
                  title: Text(e.name),
                  onTap: () => Navigator.pop(c, e),
                ),
            ]),
          ),
        ]),
      ),
    ),
  );
}

/// 사무실 PC가 변환을 끝낼 때까지 기다리는 창. 3초마다 결과를 확인한다.
class _ConvertWaitDialog extends StatefulWidget {
  const _ConvertWaitDialog({required this.conv, required this.dwg});
  final DwgConverter conv;
  final RemoteEntry dwg;

  @override
  State<_ConvertWaitDialog> createState() => _ConvertWaitDialogState();
}

class _ConvertWaitDialogState extends State<_ConvertWaitDialog> {
  static const _limit = Duration(minutes: 5);
  final _start = DateTime.now();
  Timer? _timer;
  bool _checking = false;
  int _seconds = 0;
  bool _timedOut = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _tick());
  }

  Future<void> _tick() async {
    if (_checking || !mounted) return;
    _checking = true;
    try {
      setState(() => _seconds = DateTime.now().difference(_start).inSeconds);
      final r = await widget.conv.checkResult(widget.dwg.path);
      if (r != null && mounted) {
        _timer?.cancel();
        Navigator.of(context).pop(r);
        return;
      }
      if (DateTime.now().difference(_start) > _limit && mounted) {
        _timer?.cancel();
        setState(() => _timedOut = true);
      }
    } catch (_) {
      // 잠깐 끊겨도 계속 기다린다
    } finally {
      _checking = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_timedOut) {
      return AlertDialog(
        title: const Text('아직 변환이 끝나지 않았어요'),
        content: const Text(
          '사무실 PC가 꺼져 있거나 변환기가 멈춰 있을 수 있어요.\n\n'
          '요청은 남겨 둘게요. PC가 켜지면 변환되고, 나중에 이 도면을 다시 누르면 PDF가 열려요.',
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('확인'))],
      );
    }
    return AlertDialog(
      title: const Text('사무실 PC에서 PDF로 바꾸는 중', style: TextStyle(fontSize: 18)),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(widget.dwg.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 16),
        const LinearProgressIndicator(),
        const SizedBox(height: 10),
        Text('$_seconds초 지남 · 보통 30초~2분 걸려요', style: const TextStyle(fontSize: 13, color: Color(0xFF5B6773))),
      ]),
      actions: [
        TextButton(
          onPressed: () {
            // 기다리기만 그만둔다. 요청은 남아 있어서 PC가 계속 변환한다.
            Navigator.pop(context);
          },
          child: const Text('그만 기다리기'),
        ),
      ],
    );
  }
}
