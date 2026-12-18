import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../models/file_item.dart';
import '../services/app_state.dart';
import '../services/local_fs.dart';
import '../services/nas_service.dart';
import '../widgets/doc_pane.dart';
import '../widgets/split_pane_scope.dart';
import '../cad/dwg_reader.dart';
import 'cad_viewer_screen.dart';
import 'dwg_flow.dart';
import 'excel_viewer_screen.dart';
import 'hwp_viewer_screen.dart';
import 'pptx_viewer_screen.dart';
import 'text_viewer_screen.dart';
import 'viewer_screen.dart';

/// 파일을 여는 공통 흐름 (NAS 파일, 기기 파일, 최근 파일).
class OpenHelper {
  static const _viewable = {DocKind.pdf, DocKind.image, DocKind.text};

  /// 앱 안에서 바로 보는 형식인지 (도면 제외)
  static bool _canView(String name) => _viewable.contains(kindOf(name)) || isExcelFile(name) || isHwpFile(name) || isDocxFile(name) || isPptxFile(name);

  /// 두 번 눌러 같은 파일을 동시에 받다가 깨지는 일을 막는다.
  /// 받는 동안만 잡고, 문서 화면을 띄우기 직전에 놓는다. 문서를 닫을 때까지 잡고 있으면
  /// 화면 나눠 보기에서 한 칸에 문서를 연 동안 다른 칸의 NAS 파일이 눌러도 열리지 않는다.
  static Object? _busy;

  static void _release(Object token) {
    if (identical(_busy, token)) _busy = null;
  }

  /// NAS 목록에서 파일을 눌렀을 때.
  /// PDF·사진은 바로 열고, 도면·한글·엑셀·PPT는 같은 폴더의 같은 이름 PDF(출력본)를 찾아 연다.
  static Future<void> openNas(
    BuildContext context,
    NasService nas,
    RemoteEntry entry,
    List<RemoteEntry> siblings,
  ) async {
    if (_busy != null) return;
    final token = Object();
    _busy = token;
    try {
      await _openNas(context, nas, entry, siblings, token);
    } finally {
      _release(token);
    }
  }

  static Future<void> _openNas(
    BuildContext context,
    NasService nas,
    RemoteEntry entry,
    List<RemoteEntry> siblings,
    Object token,
  ) async {
    var target = entry;
    String? notice;
    if (isCadFile(entry.name) && DwgReader.supported) {
      // 도면은 앱 안 캐드 뷰어로 바로. PDF(메모용)는 뷰어 안 버튼으로
      final local = await _withProgress(
        context,
        '${entry.name} 내려받는 중',
        (progress) => nas.download(entry.path, onProgress: progress),
      );
      if (local == null || !context.mounted) return;
      _release(token);
      await _open(
        context,
        OpenedDocument(localPath: local, displayName: entry.name, remotePath: entry.path),
        onOpenPdf: (c) => _openDwgPdf(c, nas, entry, siblings),
      );
      return;
    }
    if (entry.kind == DocKind.dwg) {
      final pdf = await resolveDwg(context, nas, entry, siblings);
      if (pdf == null) return;
      target = pdf;
      notice = '도면의 PDF(${target.name})를 보여드려요.';
    } else if (!_canView(entry.name)) {
      final base = p.basenameWithoutExtension(entry.name).toLowerCase();
      final pdf = siblings.where((e) =>
          !e.isDir &&
          e.kind == DocKind.pdf &&
          p.basenameWithoutExtension(e.name).toLowerCase() == base);
      if (pdf.isEmpty) {
        await _explainUnsupported(context, entry);
        return;
      }
      target = pdf.first;
      notice = '${kindLabel(entry.kind)} 파일의 PDF 출력본(${target.name})을 보여드려요.';
    }
    if (!context.mounted) return;
    final local = await _withProgress(
      context,
      '${target.name} 내려받는 중',
      (progress) => nas.download(target.path, onProgress: progress),
    );
    if (local == null || !context.mounted) return;
    _release(token);
    await _open(
      context,
      OpenedDocument(localPath: local, displayName: target.name, remotePath: target.path),
      notice: notice,
    );
  }

  /// 캐드 뷰어에서 "PDF로 보기": 예전처럼 같은 이름 PDF(사무실 PC 변환본)를 찾아 메모 화면으로
  static Future<void> _openDwgPdf(BuildContext context, NasService nas, RemoteEntry dwg, List<RemoteEntry> siblings) async {
    final pdf = await resolveDwg(context, nas, dwg, siblings);
    if (pdf == null || !context.mounted) return;
    final local = await _withProgress(
      context,
      '${pdf.name} 내려받는 중',
      (progress) => nas.download(pdf.path, onProgress: progress),
    );
    if (local == null || !context.mounted) return;
    await _open(
      context,
      OpenedDocument(localPath: local, displayName: pdf.name, remotePath: pdf.path),
      notice: '도면의 PDF(${pdf.name})를 보여드려요.',
    );
  }

  /// 다른 앱에서 받은 파일 열기 (이미 앱 폴더에 복사되어 있음)
  static Future<void> openIncoming(BuildContext context, String path) async {
    final name = p.basename(path);
    if (!isCadFile(name) && !_canView(name)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$name 형식은 아직 열 수 없어요.')));
      return;
    }
    await _open(context, OpenedDocument(localPath: path, displayName: name));
  }

  /// 기기 파일 고르기.
  static const _deviceExts = ['pdf', 'dwg', 'dxf', 'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'heic', 'heif', 'tif', 'tiff', 'txt', 'csv', 'log', 'md', 'ini', 'json', 'xml', 'lsp', 'scr', 'xlsx', 'xlsm', 'hwp', 'hwpx', 'docx', 'pptx'];

  static Future<void> pickFromDevice(BuildContext context) async {
    // 웹(아이폰): 확장자 제한을 걸면 DWG가 회색으로 막히는 경우가 있어 모든 파일을 보여준다.
    // 외부참조가 있는 도면은 도면과 외부참조 파일을 한 번에 여러 개 고르면 함께 불러온다.
    final picked = LocalFs.isWeb
        ? await FilePicker.pickFiles(type: FileType.any)
        : await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: _deviceExts);
    if (picked.isEmpty || !context.mounted) return;
    final files = <(String, Uint8List)>[for (final f in picked) (f.name, await f.xFile.readAsBytes())];
    if (!context.mounted) return;
    await openFiles(context, files);
  }

  /// 기기에서 고르거나 PC 브라우저 창에 끌어다 놓은 파일들을 연다.
  /// 여러 개면 모두 같은 폴더에 넣어(도면 외부참조) 열 수 있는 것 중 하나를 고르게 한다.
  static Future<void> openFiles(BuildContext context, List<(String, Uint8List)> files) async {
    if (files.isEmpty) return;
    final dir = p.join(await LocalFs.appDir(), 'device_files');
    final saved = <String, String>{};
    for (final (fileName, bytes) in files) {
      final local = p.join(dir, fileName);
      await LocalFs.writeBytes(local, bytes);
      saved[fileName] = local;
    }
    if (!context.mounted) return;
    var name = files.first.$1;
    final openable = saved.keys.where((n) => isCadFile(n) || _canView(n)).toList();
    if (openable.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$name 형식은 아직 열 수 없어요.')));
      return;
    }
    if (openable.length > 1) {
      final chosen = await showDialog<String>(
        context: context,
        builder: (c) => SimpleDialog(
          title: const Text('어느 파일을 열까요?'),
          children: [
            for (final n in openable) SimpleDialogOption(onPressed: () => Navigator.pop(c, n), child: Text(n)),
          ],
        ),
      );
      if (chosen == null || !context.mounted) return;
      name = chosen;
    } else {
      name = openable.first;
    }
    await _open(context, OpenedDocument(localPath: saved[name]!, displayName: name));
  }

  /// 최근 파일 다시 열기 (기기에 보관된 사본을 연다).
  static Future<void> openRecent(BuildContext context, OpenedDocument d) async {
    if (!await LocalFs.exists(d.localPath)) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('기기에 보관된 파일이 없어요. NAS에서 다시 열어 주세요.')),
      );
      return;
    }
    if (!context.mounted) return;
    await _open(context, d);
  }

  static Future<void> _open(
    BuildContext context,
    OpenedDocument d, {
    String? notice,
    void Function(BuildContext)? onOpenPdf,
  }) async {
    await AppState.instance.store.addRecent(d);
    if (!context.mounted) return;
    Widget page(BuildContext c) => isCadFile(d.displayName)
          ? CadViewerScreen(
              document: d,
              nas: AppState.instance.nas.value,
              onOpenPdf: onOpenPdf == null ? null : () => onOpenPdf(c),
            )
          : d.kind == DocKind.text
              ? TextViewerScreen(document: d)
              : isExcelFile(d.displayName)
                  ? ExcelViewerScreen(document: d)
                  : isHwpFile(d.displayName) || isDocxFile(d.displayName)
                      ? HwpViewerScreen(document: d)
                      : isPptxFile(d.displayName)
                          ? PptxViewerScreen(document: d)
                          : ViewerScreen(document: d, notice: notice);
    // 넓은 화면(PC 브라우저): 오른쪽 보기 칸에 연다
    // 단, 화면 나눠 보기 칸 안에서 연 파일은 그 칸에 연다
    if (DocPane.active && !SplitPaneScope.inside(context)) {
      // 새로고침해도 이 파일을 다시 열어 주려고 기억
      AppState.instance.store.setUiString('pane.doc', jsonEncode(d.toJson()));
      DocPane.open(context, d.remotePath ?? d.localPath, page);
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(builder: page));
  }

  /// 앱 안 캐드 뷰어로 여는 파일
  static bool isCadFile(String name) => const {'.dwg', '.dxf'}.contains(p.extension(name).toLowerCase());

  /// 앱 안 엑셀 보기로 여는 파일 (옛날 .xls는 아직 PDF 흐름)
  /// 앱 안 한글 보기로 여는 파일
  static bool isHwpFile(String name) => const {'.hwp', '.hwpx'}.contains(p.extension(name).toLowerCase());

  /// 앱 안 워드 보기 (한글 보기 화면을 같이 쓴다). 옛날 .doc는 아직 안 됨
  static bool isDocxFile(String name) => p.extension(name).toLowerCase() == '.docx';

  /// 앱 안 파워포인트 보기. 옛날 .ppt는 아직 안 됨
  static bool isPptxFile(String name) => p.extension(name).toLowerCase() == '.pptx';

  static bool isExcelFile(String name) => const {'.xlsx', '.xlsm'}.contains(p.extension(name).toLowerCase());

  static Future<void> _explainUnsupported(BuildContext context, RemoteEntry e) {
    final label = kindLabel(e.kind);
    final msg = switch (e.kind) {
      DocKind.excel =>
        '옛날 엑셀 형식(.xls)은 아직 바로 볼 수 없어요. 엑셀에서 .xlsx로 저장하면 열려요.\n\n같은 폴더에 같은 이름의 PDF가 있으면 그걸 열어드려요.',
      DocKind.word =>
        '옛날 워드 형식(.doc)은 아직 바로 볼 수 없어요. 워드에서 .docx로 저장하면 열려요.\n\n같은 폴더에 같은 이름의 PDF가 있으면 그걸 열어드려요.',
      DocKind.ppt =>
        '옛날 파워포인트 형식(.ppt)은 아직 바로 볼 수 없어요. 파워포인트에서 .pptx로 저장하면 열려요.\n\n같은 폴더에 같은 이름의 PDF가 있으면 그걸 열어드려요.',
      _ => '이 형식은 아직 열 수 없어요.',
    };
    return showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('$label 파일'),
        content: Text(msg),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('확인'))],
      ),
    );
  }

  /// 진행률 대화상자를 띄우고 작업을 실행한다. 실패하면 이유를 보여주고 null.
  ///
  /// 대화상자는 맨 위(전체 화면) 층에 뜬다. 넓은 화면의 오른쪽 보기 칸(도면 → PDF로 보기)에서
  /// 부르면 [context]의 가까운 Navigator는 보기 칸의 것이라, 그걸로 닫으면 대화상자 대신
  /// 도면 화면이 닫힌다. 그래서 대화상자 자기 화면(route)을 찾아 그것만 닫는다.
  ///
  /// 받은 양(MB)을 보여주고, 오래 걸리면 "닫기"를 보여 줘서 창에 갇히지 않게 한다.
  static Future<T?> _withProgress<T>(
    BuildContext context,
    String title,
    Future<T> Function(void Function(int, int) progress) job,
  ) async {
    final value = ValueNotifier<double?>(null);
    final status = ValueNotifier<String>('NAS에 연결하는 중…');
    final canClose = ValueNotifier<bool>(false);
    // showDialog가 대화상자를 올리는 바로 그 Navigator (맨 위 층)
    final nav = Navigator.of(context, rootNavigator: true);
    Route<dynamic>? route;
    var open = true;
    var abandoned = false;
    void closeDialog() {
      if (!open) return;
      open = false;
      if (!nav.mounted) return;
      final r = route;
      if (r == null || r.isCurrent) {
        nav.pop();
      } else if (r.isActive) {
        nav.removeRoute(r);
      }
    }

    final closeLater = Timer(const Duration(seconds: 15), () => canClose.value = true);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (c) {
        route = ModalRoute.of(c);
        return AlertDialog(
          title: Text(title, style: const TextStyle(fontSize: 16)),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ValueListenableBuilder<double?>(
              valueListenable: value,
              builder: (_, v, _) => LinearProgressIndicator(value: v),
            ),
            const SizedBox(height: 10),
            ValueListenableBuilder<String>(
              valueListenable: status,
              builder: (_, t, _) => Text(t, style: const TextStyle(fontSize: 13, color: Color(0xFF5B6773))),
            ),
          ]),
          actions: [
            ValueListenableBuilder<bool>(
              valueListenable: canClose,
              builder: (_, show, _) => show
                  ? TextButton(
                      onPressed: () {
                        abandoned = true;
                        closeDialog();
                      },
                      child: const Text('닫기'),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        );
      },
    );
    String mb(int n) => (n / 1024 / 1024).toStringAsFixed(1);
    try {
      final r = await job((count, total) {
        if (total > 0) {
          value.value = count / total;
          status.value = count >= total ? '다 받았어요. 여는 중…' : '${mb(count)} / ${mb(total)} MB';
        } else {
          status.value = '${mb(count)} MB 받음';
        }
      });
      closeLater.cancel();
      closeDialog();
      return abandoned ? null : r;
    } catch (e) {
      closeLater.cancel();
      closeDialog();
      if (!abandoned && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
      }
      return null;
    }
  }
}
