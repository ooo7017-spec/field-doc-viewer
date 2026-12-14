import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../models/annotation.dart';
import '../models/file_item.dart';
import '../services/app_state.dart';
import '../services/copy_exporter.dart';
import '../services/local_fs.dart';
import '../services/web_share.dart';

enum SaveDestination { sameNasFolder, nasMemoFolder, device }

/// "메모 사본 저장" 시트. 저장에 성공하면 true.
/// [pdfBuilder]가 있으면 그걸로 PDF 사본을 만든다 (캐드 도면 메모).
Future<bool?> showSaveCopySheet(BuildContext context, OpenedDocument doc, DocumentMemo? memo,
    {Future<Uint8List> Function()? pdfBuilder}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _SaveCopySheet(doc: doc, memo: memo, pdfBuilder: pdfBuilder),
  );
}

class _SaveCopySheet extends StatefulWidget {
  const _SaveCopySheet({required this.doc, required this.memo, this.pdfBuilder});
  final OpenedDocument doc;
  final DocumentMemo? memo;
  final Future<Uint8List> Function()? pdfBuilder;

  @override
  State<_SaveCopySheet> createState() => _SaveCopySheetState();
}

class _SaveCopySheetState extends State<_SaveCopySheet> {
  late final TextEditingController _name;
  late SaveDestination _dest;
  bool _busy = false;
  String? _error;

  /// 웹: 만들어 둔 사본. 공유 시트는 버튼을 누른 순간에만 열 수 있어 두 단계로 저장한다.
  (Uint8List, String)? _ready;

  bool get _isPdf => widget.pdfBuilder != null || widget.doc.kind == DocKind.pdf;
  String get _ext => _isPdf ? '.pdf' : '.png';

  @override
  void initState() {
    super.initState();
    final base = p.basenameWithoutExtension(widget.doc.displayName);
    final date = DateFormat('yyyy-MM-dd').format(DateTime.now());
    _name = TextEditingController(text: '${base}_메모_$date');
    final nas = AppState.instance.nas.value;
    _dest = widget.doc.fromNas
        ? SaveDestination.sameNasFolder
        : (nas != null ? SaveDestination.nasMemoFolder : SaveDestination.device);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  String _fileName() {
    var n = _name.text.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    if (n.isEmpty) n = '메모_사본';
    if (!n.toLowerCase().endsWith(_ext)) n = '$n$_ext';
    return n;
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final bytes = widget.pdfBuilder != null
          ? await widget.pdfBuilder!()
          : _isPdf
              ? await CopyExporter.pdfWithMemo(widget.doc.localPath, widget.memo!)
              : await CopyExporter.imageWithMemo(widget.doc.localPath, widget.memo!);
      final fileName = _fileName();
      final nas = AppState.instance.nas.value;
      String where;
      switch (_dest) {
        case SaveDestination.sameNasFolder:
        case SaveDestination.nasMemoFolder:
          if (nas == null) throw Exception('NAS가 연결되어 있지 않아요.');
          final folder = _dest == SaveDestination.sameNasFolder
              ? p.posix.dirname(widget.doc.remotePath!)
              : nas.settings.memoFolder;
          final remote = await nas.uniquePath(p.posix.join(folder, fileName));
          await nas.upload(remote, bytes);
          where = 'NAS $remote';
        case SaveDestination.device:
          if (LocalFs.isWeb) {
            if (WebShare.canShareFiles) {
              setState(() {
                _ready = (bytes, fileName);
                _busy = false;
              });
              return;
            }
            WebShare.download(bytes, fileName, _isPdf ? 'application/pdf' : 'image/png');
            where = '내려받기';
            break;
          }
          final uri = await FilePicker.saveFile(
            fileName: fileName,
            bytes: bytes,
            mimeType: _isPdf ? 'application/pdf' : 'image/png',
            dialogTitle: '메모 사본 저장',
          );
          if (uri == null) {
            setState(() => _busy = false);
            return; // 사용자가 취소
          }
          where = '내 기기';
      }
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop(true);
      messenger.showSnackBar(SnackBar(content: Text('사본을 저장했어요 · $where')));
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _shareReady() async {
    final r = _ready!;
    final res = await WebShare.share(r.$1, r.$2, _isPdf ? 'application/pdf' : 'image/png');
    if (!mounted) return;
    if (res == 'ok') {
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop(true);
      messenger.showSnackBar(const SnackBar(content: Text('사본을 내보냈어요')));
    } else if (res != 'cancel') {
      setState(() => _error = '공유 시트를 열지 못했어요 ($res)');
    }
  }

  @override
  Widget build(BuildContext context) {
    final nas = AppState.instance.nas.value;
    final options = <(SaveDestination, String, String)>[
      if (widget.doc.fromNas && nas != null)
        (SaveDestination.sameNasFolder, '원본과 같은 NAS 폴더', p.posix.dirname(widget.doc.remotePath!)),
      if (nas != null) (SaveDestination.nasMemoFolder, 'NAS 메모 폴더', nas.settings.memoFolder),
      (SaveDestination.device, '내 기기', LocalFs.isWeb ? '공유 시트에서 \'파일에 저장\' (NAS 폴더도 가능)' : '저장할 위치를 직접 고르기'),
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('메모 사본 저장', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _name,
                    decoration: InputDecoration(
                      labelText: '파일 이름',
                      suffixText: _ext,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text('저장 위치', style: TextStyle(fontSize: 13, color: Color(0xFF3D4A57))),
                  const SizedBox(height: 4),
                  RadioGroup<SaveDestination>(
                    groupValue: _dest,
                    onChanged: (v) => setState(() => _dest = v!),
                    child: Column(children: [
                      for (final o in options)
                        RadioListTile<SaveDestination>(
                          value: o.$1,
                          title: Text(o.$2),
                          subtitle: Text(o.$3, maxLines: 1, overflow: TextOverflow.ellipsis),
                          contentPadding: EdgeInsets.zero,
                        ),
                    ]),
                  ),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0xFFEEF3FC), borderRadius: BorderRadius.circular(10)),
                    child: Text(
                      _isPdf
                          ? '원본 파일은 바뀌지 않아요. 메모가 합쳐진 PDF가 새로 만들어져요. 같은 이름이 있으면 (2)를 붙여요.'
                          : '원본 사진은 바뀌지 않아요. 메모가 합쳐진 PNG 사진이 새로 만들어져요.',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: const TextStyle(color: Color(0xFFC4321F))),
                  ],
                  const SizedBox(height: 16),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _busy ? null : () => Navigator.of(context).pop(false),
                        child: const Text('취소'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: _busy ? null : (_ready != null ? _shareReady : _save),
                        child: _busy
                            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                            : Text(_ready != null ? '사본 준비됨 · 저장/공유' : '저장'),
                      ),
                    ),
                  ]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
