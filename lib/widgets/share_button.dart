import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../models/file_item.dart';
import '../services/local_fs.dart';
import '../services/web_share.dart';

/// 메모가 들어간 사본 만들기: (내용, 파일 이름)
typedef MemoCopyBuilder = Future<(Uint8List, String)> Function();

/// 보고 있는 자료를 카카오톡·메일 등으로 보내는 버튼.
/// 메모가 있으면 "원본"과 "메모 넣은 사본" 중에 고른다. 원본 파일은 바뀌지 않는다.
class ShareButton extends StatelessWidget {
  const ShareButton({super.key, required this.document, this.memoCopy});

  final OpenedDocument document;

  /// 메모가 있을 때만 넘긴다
  final MemoCopyBuilder? Function()? memoCopy;

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (btn) => IconButton(
        tooltip: '공유',
        icon: const Icon(Icons.share_outlined),
        onPressed: () => _onPressed(btn),
      ),
    );
  }

  Rect? _origin(BuildContext c) {
    final box = c.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Future<void> _onPressed(BuildContext c) async {
    final copy = memoCopy?.call();
    var choice = 'original';
    if (copy != null) {
      final picked = await showModalBottomSheet<String>(
        context: c,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('무엇을 보낼까요?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            ),
            ListTile(
              leading: const Icon(Icons.edit_note),
              title: const Text('메모 넣은 사본'),
              subtitle: const Text('핀·치수·도형이 들어간 새 파일'),
              onTap: () => Navigator.pop(ctx, 'memo'),
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: const Text('원본 파일'),
              subtitle: Text(document.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => Navigator.pop(ctx, 'original'),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      );
      if (picked == null) return;
      choice = picked;
    }
    if (!c.mounted) return;
    final origin = _origin(c);
    final messenger = ScaffoldMessenger.of(c);
    try {
      final Uint8List bytes;
      final String name;
      if (choice == 'memo') {
        messenger.showSnackBar(const SnackBar(content: Text('메모 넣은 사본을 만드는 중…'), duration: Duration(seconds: 2)));
        (bytes, name) = await copy!();
      } else {
        bytes = await LocalFs.readBytes(document.localPath);
        name = document.displayName;
      }
      await shareBytes(bytes, name, origin: origin);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('공유하지 못했어요: $e')));
    }
  }

  static String mimeOf(String name) => switch (p.extension(name).toLowerCase()) {
        '.pdf' => 'application/pdf',
        '.png' => 'image/png',
        '.jpg' || '.jpeg' => 'image/jpeg',
        '.gif' => 'image/gif',
        '.webp' => 'image/webp',
        '.txt' || '.csv' || '.log' || '.md' => 'text/plain',
        _ => 'application/octet-stream',
      };

  static Future<void> shareBytes(Uint8List bytes, String name, {Rect? origin}) async {
    final mime = mimeOf(name);
    if (LocalFs.isWeb) {
      if (WebShare.canShareFiles) {
        final r = await WebShare.share(bytes, name, mime);
        if (r == 'ok' || r == 'cancel') return;
      }
      WebShare.download(bytes, name, mime);
      return;
    }
    await SharePlus.instance.share(ShareParams(
      files: [XFile.fromData(bytes, name: name, mimeType: mime)],
      fileNameOverrides: [name],
      sharePositionOrigin: origin,
    ));
  }
}
