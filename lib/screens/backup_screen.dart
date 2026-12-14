import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../services/site_backup.dart';
import '../services/web_share.dart';

/// 웹 버전: 이 브라우저에 있는 설정·메모·최근 파일을 백업 파일로 저장하거나 불러온다.
/// 사이트 주소(도메인)를 옮기거나 기기를 바꿀 때 쓴다.
class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key});

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  bool _busy = false;
  (Uint8List, String)? _ready;
  String? _msg;

  static const _mime = 'application/octet-stream';

  Future<void> _make() async {
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final bytes = await SiteBackup.pack();
      final name = '현장문서_백업_${DateFormat('yyyy-MM-dd').format(DateTime.now())}.fdvbak';
      if (!WebShare.canShareFiles) {
        WebShare.download(bytes, name, _mime);
        setState(() => _msg = '백업 파일을 내려받았어요 ($name).');
      } else {
        setState(() => _ready = (bytes, name));
      }
    } catch (e) {
      setState(() => _msg = '백업을 만들지 못했어요: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // 아이폰 공유 시트는 버튼을 누른 그 순간에 불러야 열린다
  Future<void> _share() async {
    final r = _ready!;
    final res = await WebShare.share(r.$1, r.$2, _mime);
    if (!mounted) return;
    setState(() {
      if (res == 'ok') {
        _ready = null;
        _msg = '백업 파일을 저장했어요.';
      } else if (res != 'cancel') {
        _msg = '저장하지 못했어요: $res';
      }
    });
  }

  Future<void> _restore() async {
    final picked = await FilePicker.pickFiles(type: FileType.any);
    if (picked.isEmpty || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('백업 불러오기'),
        content: Text('${picked.first.name}\n\n이 기기에 있는 같은 설정·메모는 백업 내용으로 바뀌어요. 불러올까요?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('취소')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('불러오기')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final r = await SiteBackup.unpack(await picked.first.xFile.readAsBytes());
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('불러왔어요'),
          content: Text('파일·메모 ${r.files}개를 옮겼어요.'
              '${r.hadPassword ? '' : '\n\nNAS 비밀번호는 백업에 넣지 않아요. 설정에서 비밀번호만 다시 넣어 주세요.'}'
              '\n\n화면을 새로 불러올게요.'),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('확인'))],
        ),
      );
      SiteBackup.reload();
    } catch (e) {
      if (mounted) setState(() => _msg = '불러오지 못했어요: ${e.toString().replaceFirst('Error: ', '')}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('백업 · 이사')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'NAS 설정, 작업 중인 메모, 최근 연 파일은 이 브라우저(이 사이트 주소)에만 저장돼요. '
            '사이트 주소가 바뀌거나 다른 기기로 옮길 때 백업 파일로 옮기세요.\n'
            'NAS 비밀번호는 안전을 위해 백업 파일에 넣지 않아요.',
            style: TextStyle(fontSize: 14, height: 1.6),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _busy ? null : (_ready != null ? _share : _make),
            icon: const Icon(Icons.save_alt),
            label: Text(_ready != null ? '백업 준비됨 · 파일에 저장' : '백업 파일 만들기'),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _busy ? null : _restore,
            icon: const Icon(Icons.restore),
            label: const Text('백업 파일 불러오기'),
          ),
          if (_busy) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
          if (_msg != null) Padding(padding: const EdgeInsets.only(top: 16), child: Text(_msg!)),
        ],
      ),
    );
  }
}
