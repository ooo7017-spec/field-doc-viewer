import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../models/annotation.dart';
import '../models/file_item.dart';
import '../widgets/memo_layer.dart';
import '../widgets/memo_painter.dart';
import '../widgets/save_copy_sheet.dart';

/// 문서 보기 + 메모 화면.
///
/// - 보기 모드: 페이지를 넘기고 확대해서 본다. 메모가 있으면 위에 겹쳐 보인다.
/// - 메모 모드: 한 페이지씩, 손가락 하나로 그리고 두 손가락으로 확대한다.
class ViewerScreen extends StatefulWidget {
  const ViewerScreen({super.key, required this.document, this.notice});

  final OpenedDocument document;
  final String? notice;

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen> {
  final DocumentMemo _memo = DocumentMemo();
  final PdfViewerController _pdfController = PdfViewerController();

  PdfDocument? _pdf;
  Size? _imageSize;
  String? _loadError;

  bool _memoMode = false;
  bool _dirty = false;
  int _page = 1; // 1부터
  MemoTool _tool = MemoTool.pen;
  Color _color = penColors.first;
  int _repaint = 0;

  static const penColors = [Color(0xFFD63B1F), Color(0xFF1F5FD1), Color(0xFF16202B)];
  static const highlightColors = [Color(0xFFFFD400), Color(0xFF3FD17A), Color(0xFFFF7EB6)];

  bool get _isPdf => widget.document.kind == DocKind.pdf;
  int get _pageCount => _isPdf ? (_pdf?.pages.length ?? 1) : 1;

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.notice != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(widget.notice!)));
      });
    }
  }

  Future<void> _load() async {
    try {
      if (_isPdf) {
        final doc = await PdfDocument.openFile(widget.document.localPath);
        if (!mounted) {
          doc.dispose();
          return;
        }
        setState(() => _pdf = doc);
      } else {
        final bytes = await File(widget.document.localPath).readAsBytes();
        final img = await decodeImageFromList(bytes);
        if (!mounted) return;
        setState(() => _imageSize = Size(img.width.toDouble(), img.height.toDouble()));
        img.dispose();
      }
    } catch (e) {
      if (mounted) setState(() => _loadError = '파일을 열 수 없어요.\n$e');
    }
  }

  @override
  void dispose() {
    _pdf?.dispose();
    super.dispose();
  }

  void _changed() => setState(() {
        _dirty = true;
        _repaint++;
      });

  void _toggleMemo() {
    if (_memoMode && _isPdf) {
      // 메모를 마치면 보던 페이지로 돌아간다
      final target = _page;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_pdfController.isReady) _pdfController.goToPage(pageNumber: target);
      });
    }
    if (!_memoMode && _isPdf && _pdfController.isReady) {
      _page = _pdfController.pageNumber ?? _page;
    }
    setState(() => _memoMode = !_memoMode);
  }

  void _selectTool(MemoTool t) {
    setState(() {
      final wasHl = _tool == MemoTool.highlighter;
      _tool = t;
      final isHl = t == MemoTool.highlighter;
      if (isHl != wasHl) _color = isHl ? highlightColors.first : penColors.first;
    });
  }

  Future<String?> _askText() {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('글자 메모'),
        content: TextField(
          controller: c,
          autofocus: true,
          minLines: 2,
          maxLines: 5,
          decoration: const InputDecoration(hintText: '예: 경사로 기울기 1/12 확인 필요', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('넣기')),
        ],
      ),
    );
  }

  Future<void> _save() async {
    final saved = await showSaveCopySheet(context, widget.document, _memo);
    if (saved == true) setState(() => _dirty = false);
  }

  Future<bool> _confirmLeave() async {
    if (!_dirty) return true;
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('저장하지 않은 메모가 있어요'),
        content: const Text('사본으로 저장할까요? 나가면 메모가 사라져요.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'leave'), child: const Text('저장 안 함')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('사본 저장')),
        ],
      ),
    );
    if (r == 'save') {
      await _save();
      return !_dirty;
    }
    return r == 'leave';
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF2A333D),
        appBar: AppBar(
          backgroundColor: const Color(0xFF16202B),
          foregroundColor: Colors.white,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.document.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16)),
              Text(
                '${kindLabel(widget.document.kind)} · $_page / $_pageCount 페이지 · ${widget.document.fromNas ? 'NAS 원본' : '기기 파일'}',
                style: const TextStyle(fontSize: 12, color: Color(0xFFB8C2CC)),
              ),
            ],
          ),
          actions: [
            if (!_memo.isEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white54)),
                  onPressed: _save,
                  icon: const Icon(Icons.save_alt),
                  label: const Text('사본 저장'),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: _memoMode ? const Color(0xFFFFE066) : const Color(0xFF1F5FD1),
                  foregroundColor: _memoMode ? const Color(0xFF16202B) : Colors.white,
                ),
                onPressed: _loadError == null ? _toggleMemo : null,
                icon: Icon(_memoMode ? Icons.check : Icons.edit),
                label: Text(_memoMode ? '메모 끝' : '메모'),
              ),
            ),
          ],
        ),
        body: SafeArea(child: _body()),
        bottomNavigationBar: _memoMode ? _toolbar() : null,
      ),
    );
  }

  Widget _body() {
    if (_loadError != null) {
      return Center(child: Text(_loadError!, style: const TextStyle(color: Colors.white), textAlign: TextAlign.center));
    }
    if (_isPdf) {
      final doc = _pdf;
      if (doc == null) return const Center(child: CircularProgressIndicator());
      return _memoMode ? _pdfMemoPage(doc) : _pdfViewer(doc);
    }
    final size = _imageSize;
    if (size == null) return const Center(child: CircularProgressIndicator());
    return _pageFrame(
      aspect: size.width / size.height,
      pageIndex: 0,
      page: Image.file(File(widget.document.localPath), fit: BoxFit.fill),
    );
  }

  /// 보기 모드: 스크롤·확대가 되는 PDF 뷰어. 메모는 각 페이지 위에 겹쳐 그린다.
  Widget _pdfViewer(PdfDocument doc) {
    return PdfViewer(
      PdfDocumentRefDirect(doc, autoDispose: false),
      controller: _pdfController,
      initialPageNumber: _page,
      params: PdfViewerParams(
        backgroundColor: const Color(0xFF2A333D),
        onPageChanged: (n) {
          if (n != null && n != _page) setState(() => _page = n);
        },
        pageOverlaysBuilder: (context, pageRect, page) {
          final pm = _memo.pageIfAny(page.pageNumber - 1);
          if (pm == null || pm.isEmpty) return const [];
          return [
            SizedBox.expand(
              child: IgnorePointer(
                child: CustomPaint(
                  key: ValueKey('memo-${page.pageNumber}-$_repaint'),
                  painter: MemoPainter(pm),
                ),
              ),
            ),
          ];
        },
      ),
    );
  }

  /// 메모 모드: 한 페이지를 화면에 맞춰 띄우고 위에 그리기 층을 얹는다.
  Widget _pdfMemoPage(PdfDocument doc) {
    final page = doc.pages[_page - 1];
    return _pageFrame(
      aspect: page.width / page.height,
      pageIndex: _page - 1,
      page: PdfPageView(
        key: ValueKey('page-$_page'),
        document: doc,
        pageNumber: _page,
        maximumDpi: 400,
        decoration: const BoxDecoration(color: Colors.white),
      ),
    );
  }

  Widget _pageFrame({required double aspect, required int pageIndex, required Widget page}) {
    return InteractiveViewer(
      // 메모 모드에서는 손가락 하나로 그려야 하므로 한 손가락 이동을 막는다 (두 손가락 확대는 가능)
      panEnabled: !_memoMode,
      minScale: 1,
      maxScale: 8,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: AspectRatio(
            aspectRatio: aspect,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: const BoxDecoration(color: Colors.white, boxShadow: [BoxShadow(color: Colors.black38, blurRadius: 12)]),
                  child: page,
                ),
                if (_memoMode)
                  MemoLayer(
                    key: ValueKey('layer-$pageIndex'),
                    memo: _memo,
                    pageIndex: pageIndex,
                    tool: _tool,
                    color: _color,
                    onChanged: _changed,
                    onRequestText: _askText,
                  )
                else
                  IgnorePointer(
                    child: CustomPaint(
                      key: ValueKey('view-$pageIndex-$_repaint'),
                      painter: MemoPainter(_memo.pageIfAny(pageIndex)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _toolbar() {
    final colors = _tool == MemoTool.highlighter ? highlightColors : penColors;
    final tools = [
      (MemoTool.pen, Icons.edit, '펜'),
      (MemoTool.highlighter, Icons.border_color, '형광펜'),
      (MemoTool.text, Icons.text_fields, '글자'),
      (MemoTool.eraser, Icons.auto_fix_normal, '지우개'),
    ];
    return Material(
      color: Colors.white,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 8,
            spacing: 12,
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                for (final t in tools)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: _ToolButton(
                      icon: t.$2,
                      label: t.$3,
                      selected: _tool == t.$1,
                      onTap: () => _selectTool(t.$1),
                    ),
                  ),
              ]),
              Row(mainAxisSize: MainAxisSize.min, children: [
                for (final c in colors)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: _ColorDot(color: c, selected: _color == c, onTap: () => setState(() => _color = c)),
                  ),
              ]),
              Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  tooltip: '되돌리기',
                  iconSize: 28,
                  onPressed: _memo.canUndo
                      ? () {
                          _memo.undo();
                          _changed();
                        }
                      : null,
                  icon: const Icon(Icons.undo),
                ),
                if (_pageCount > 1) ...[
                  IconButton(
                    tooltip: '이전 페이지',
                    iconSize: 28,
                    onPressed: _page > 1 ? () => setState(() => _page--) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text('$_page / $_pageCount', style: const TextStyle(fontWeight: FontWeight.w600)),
                  IconButton(
                    tooltip: '다음 페이지',
                    iconSize: 28,
                    onPressed: _page < _pageCount ? () => setState(() => _page++) : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _memo.isEmpty ? null : _save,
                  icon: const Icon(Icons.save_alt),
                  label: const Text('사본 저장'),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({required this.icon, required this.label, required this.selected, required this.onTap});
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const blue = Color(0xFF1F5FD1);
    return Material(
      color: selected ? const Color(0xFFEEF3FC) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: selected ? blue : const Color(0xFFE3E7EC), width: selected ? 2 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: SizedBox(
          width: 64,
          height: 56,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 22, color: selected ? blue : const Color(0xFF3D4A57)),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 12, color: selected ? blue : const Color(0xFF3D4A57))),
          ]),
        ),
      ),
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({required this.color, required this.selected, required this.onTap});
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '색상',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          alignment: Alignment.center,
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: selected ? const Color(0xFF16202B) : Colors.white, width: 3),
              boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 2)],
            ),
          ),
        ),
      ),
    );
  }
}
