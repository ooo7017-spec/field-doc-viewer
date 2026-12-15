import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../models/annotation.dart';
import '../models/file_item.dart';
import '../services/image_decode.dart';
import '../services/local_fs.dart';
import '../services/memo_store.dart';
import '../services/pdf_passwords.dart';
import '../widgets/color_palette.dart';
import '../widgets/measure_draft.dart';
import '../widgets/memo_layer.dart';
import '../widgets/memo_painter.dart';
import '../widgets/pin_widgets.dart';
import '../widgets/save_copy_sheet.dart';
import '../widgets/scale_dialogs.dart';
import '../widgets/shape_options.dart';
import '../services/copy_exporter.dart';
import '../widgets/measure_delete_dialog.dart';
import '../widgets/share_button.dart';
import '../widgets/split_pane_scope.dart';

/// 문서 보기 + 메모 화면.
///
/// - 보기 모드: 페이지를 넘기고 확대해서 본다. 메모와 핀이 위에 겹쳐 보이고, 핀을 누르면 포스트잇이 열린다.
/// - 메모 모드: 한 페이지씩, 손가락 하나로 그리고 두 손가락으로 확대한다.
/// - 메모는 기기에 자동 보관되어 같은 문서를 다시 열면 이어진다.
class ViewerScreen extends StatefulWidget {
  const ViewerScreen({super.key, required this.document, this.notice, this.initialPage});

  final OpenedDocument document;

  /// 처음 열 쪽 (1부터). 해설서 원문 쪽 보기 등
  final int? initialPage;
  final String? notice;

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen> {
  DocumentMemo _memo = DocumentMemo();

  /// 열 때 이미 있던 메모 (JSON). "저장 안 함"으로 닫으면 이 상태로 되돌린다
  String? _openedMemo;

  /// "저장 안 함"으로 닫는 중: 닫을 때 자동 보관하지 않음
  bool _discarding = false;
  final PdfViewerController _pdfController = PdfViewerController();

  PdfDocument? _pdf;
  Size? _imageSize;
  Uint8List? _imageBytes;
  String? _loadError;

  bool _memoMode = false;
  bool _unsavedCopy = false; // 사본으로 아직 저장 안 한 변경이 있는지
  late int _page = widget.initialPage ?? 1; // 1부터
  MemoTool _tool = MemoTool.pen;
  Color _color = penColors.first;
  final ShapeSettings _shape = ShapeSettings();
  int _repaint = 0;
  int? _focusedPin;
  Timer? _focusTimer;
  Timer? _saveTimer;
  final TransformationController _zoom = TransformationController();
  final MeasureDraft _draft = MeasureDraft();

  static const penColors = [
    Color(0xFFD63B1F), // 빨강
    Color(0xFFF08C00), // 주황
    Color(0xFF2B8A3E), // 초록
    Color(0xFF1F5FD1), // 파랑
    Color(0xFF7048E8), // 보라
    Color(0xFFD6336C), // 분홍
    Color(0xFF16202B), // 검정
    Color(0xFF868E96), // 회색
  ];
  static const highlightColors = [
    Color(0xFFFFD400), // 노랑
    Color(0xFF3FD17A), // 연두
    Color(0xFFFF7EB6), // 분홍
    Color(0xFF4DABF7), // 하늘
  ];

  bool get _isPdf => widget.document.kind == DocKind.pdf;
  int get _pageCount => _isPdf ? (_pdf?.pages.length ?? 1) : 1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final memo = await MemoStore.load(widget.document);
    _openedMemo = memo.isBlank ? null : jsonEncode(memo.toJson());
    if (mounted) setState(() => _memo = memo);
    try {
      if (_isPdf) {
        final doc = await _openPdfWithRetry(widget.document.localPath);
        if (!mounted) {
          doc.dispose();
          return;
        }
        setState(() => _pdf = doc);
      } else {
        final bytes = await ImageDecode.displayable(
            widget.document.displayName, await LocalFs.readBytes(widget.document.localPath));
        _imageBytes = bytes;
        final img = await decodeImageFromList(bytes).catchError(
            (Object _) => throw FormatException(ImageDecode.explain(widget.document.displayName)));
        if (!mounted) return;
        setState(() => _imageSize = Size(img.width.toDouble(), img.height.toDouble()));
        img.dispose();
      }
    } catch (e) {
      if (mounted) setState(() => _loadError = _describeOpenError(e));
    }
    if (!mounted) return;
    final messages = [
      ?widget.notice,
      if (!_memo.isEmpty) '이전에 남긴 메모를 불러왔어요 (위치 메모 ${_memo.allPins.length}개).',
    ];
    if (messages.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(messages.join('\n'))));
    }
  }

  /// PDF 열기. 기기가 바쁠 때 가끔 실패하는 경우가 있어 한 번 더 시도한다.
  /// 암호가 걸린 PDF면 암호 입력 창을 띄우고, 맞은 암호는 앱이 켜져 있는 동안 기억한다.
  Future<PdfDocument> _openPdfWithRetry(String path) async {
    final asker = PdfPasswords.asker(context, path, fileName: widget.document.displayName);
    Future<PdfDocument> open() async {
      if (LocalFs.isWeb) {
        return PdfDocument.openData(await LocalFs.readBytes(path), sourceName: path, passwordProvider: asker.call);
      }
      return PdfDocument.openFile(path, passwordProvider: asker.call);
    }

    PdfDocument doc;
    try {
      doc = await open();
    } on PdfPasswordException {
      rethrow; // 취소했으면 다시 묻지 않는다
    } catch (_) {
      if (LocalFs.isWeb) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      doc = await open();
    }
    final pw = asker.lastTried;
    if (pw != null && pw.isNotEmpty) PdfPasswords.remember(path, pw);
    return doc;
  }

  String _describeOpenError(Object e) {
    if (e is FormatException) return e.message;
    final s = '$e';
    if (e is PdfPasswordException || s.contains('assword')) {
      return '암호를 입력하지 않아 열지 않았어요.\n다시 열면 암호를 입력할 수 있어요.';
    }
    if (s.contains('format') || s.contains('FPDF_ERR_FORMAT') || s.contains('corrupt')) {
      return '파일이 손상되었거나 끝까지 받지 못했어요.\nNAS 목록에서 다시 열어 주세요.';
    }
    return '파일을 열 수 없어요.\n$s';
  }

  @override
  void dispose() {
    _focusTimer?.cancel();
    _saveTimer?.cancel();
    if (!_discarding) MemoStore.save(widget.document, _memo);
    _pdf?.dispose();
    _zoom.dispose();
    _draft.dispose();
    super.dispose();
  }

  /// 메모가 바뀔 때마다: 화면 갱신 + 잠시 뒤 기기에 자동 보관
  void _changed() {
    setState(() {
      _unsavedCopy = true;
      _repaint++;
    });
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () {
      if (!_discarding) MemoStore.save(widget.document, _memo);
    });
  }

  /// 이번에 쓴 메모를 버리고 열 때 상태로 되돌려 보관
  Future<void> _discardChanges() async {
    _discarding = true;
    _saveTimer?.cancel();
    final before = _openedMemo;
    await MemoStore.save(
      widget.document,
      before == null ? DocumentMemo() : DocumentMemo.fromJson(jsonDecode(before) as Map<String, dynamic>),
    );
  }

  void _toggleMemo() {
    if (_memoMode && _isPdf) {
      final target = _page;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_pdfController.isReady) _pdfController.goToPage(pageNumber: target);
      });
    }
    if (!_memoMode && _isPdf && _pdfController.isReady) {
      _page = _pdfController.pageNumber ?? _page;
    }
    _zoom.value = Matrix4.identity();
    _draft.clear();
    setState(() => _memoMode = !_memoMode);
  }

  void _selectTool(MemoTool t) {
    _draft.clear();
    if (t == MemoTool.measure && _tool != MemoTool.measure) {
      final hasScale = _memo.pageIfAny(_page - 1)?.scale != null;
      _draft.setMode(hasScale ? MeasureMode.distance : MeasureMode.calibrate);
      if (!hasScale) WidgetsBinding.instance.addPostFrameCallback((_) => _chooseScale());
    }
    setState(() {
      final wasHl = _tool == MemoTool.highlighter;
      _tool = t;
      final isHl = t == MemoTool.highlighter;
      if (isHl != wasHl) _color = isHl ? highlightColors.first : penColors.first;
    });
  }

  Future<void> _place(MemoTool tool, Offset pos) async {
    final pageIndex = _page - 1;
    if (tool == MemoTool.pin) {
      final r = await askMemoContent(context, title: '위치 메모 ${_memo.allPins.length + 1}');
      if (r == null || (r.text.trim().isEmpty && r.images.isEmpty)) return;
      final text = r.text;
      // 흰색·아주 밝은 색 핀은 도면에서 안 보이므로 빨강으로
      final pinColor = _color.computeLuminance() > 0.7 ? penColors.first : _color;
      final pin = _memo.addPin(pageIndex, pos, text.trim(), pinColor, images: r.images, refs: r.refs);
      _changed();
      _flash(pin.number);
    } else {
      final text = await askMemoText(context, title: '글자 메모');
      if (text == null || text.trim().isEmpty) return;
      _memo.addNote(pageIndex, TextNote(position: pos, text: text.trim(), color: _color));
      _changed();
    }
  }

  // ───────────── 치수 재기 ─────────────

  /// 페이지 세로 / 가로 (화면 방향 기준)
  double _aspect(int pageIndex) {
    if (_isPdf) {
      final p = _pdf!.pages[pageIndex];
      return p.height / p.width;
    }
    final s = _imageSize!;
    return s.height / s.width;
  }

  void _selectMeasureMode(MeasureMode m) {
    if (m == MeasureMode.calibrate) {
      _chooseScale();
      return;
    }
    final needsScale = m != MeasureMode.slope;
    if (needsScale && _memo.pageIfAny(_page - 1)?.scale == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('먼저 축척을 맞춰 주세요. 기울기는 축척 없이도 잴 수 있어요.')),
      );
      _chooseScale();
      return;
    }
    _draft.setMode(m);
    setState(() {});
  }

  Future<void> _chooseScale() async {
    final pageIndex = _page - 1;
    final choice = await askScaleMethod(
      context,
      current: _memo.pageIfAny(pageIndex)?.scale,
      canUseRatio: _isPdf,
      multiPage: _pageCount > 1,
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case ScaleByPoints():
        _draft.setMode(MeasureMode.calibrate);
      case ScaleByRatio(:final n, :final allPages):
        final label = '1/${_trim(n)}';
        final pages = allPages ? List.generate(_pageCount, (i) => i) : [pageIndex];
        _memo.setScales({
          for (final i in pages)
            i: (mmPerWidth: MeasureMath.scaleFromRatio(_pdf!.pages[i].width, n), label: label),
        });
        _changed();
        _draft.setMode(MeasureMode.distance);
        _snack('축척 $label 적용. 아는 치수를 한 번 재서 맞는지 확인해 보세요.');
      case ScaleClear():
        _memo.setScale(pageIndex, null);
        _changed();
        _draft.setMode(MeasureMode.calibrate);
    }
    setState(() {});
  }

  String _trim(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  void _snack(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _measureTap(int pageIndex, Measure m) async {
    final value = MeasureMath.value(m, _aspect(pageIndex), _memo.pageIfAny(pageIndex)?.scale);
    final act = await showMeasureDialog(context,
        value: value, name: m.name, color: m.color, title: m.kind == MeasureKind.area ? '면적' : '치수');
    if (act == null || !mounted) return;
    switch (act) {
      case MeasureDelete():
        _memo.removeMeasure(pageIndex, m);
      case MeasureRename(:final name):
        _memo.renameMeasure(m, name);
    }
    _changed();
  }

  List<MeasureRow> _measureRows() => [
        for (final i in _memo.annotatedPages)
          for (final m in _memo.pageIfAny(i)!.measures)
            (
              key: (i, m),
              name: m.name,
              value: MeasureMath.value(m, _aspect(i), _memo.pageIfAny(i)!.scale),
              color: m.color,
              m2: MeasureMath.areaM2(m, _aspect(i), _memo.pageIfAny(i)!.scale),
              page: _pageCount > 1 ? '${i + 1} 페이지' : null,
            ),
      ];

  void _showMeasureList() => showMeasureList(context, _measureRows, (key) async {
        final (i, m) = key as (int, Measure);
        await _measureTap(i, m);
      });

  Future<void> _measureDone(MeasureMode mode, List<Offset> pts) async {
    final pageIndex = _page - 1;
    final aspect = _aspect(pageIndex);
    if (mode == MeasureMode.calibrate) {
      if (MeasureMath.length(pts[0], pts[1], aspect) < 0.002) {
        _snack('두 점이 너무 가까워요. 길게 떨어진 치수선을 골라 주세요.');
        return;
      }
      final r = await askRealLength(context, multiPage: _isPdf && _pageCount > 1);
      if (r == null || !mounted) return;
      final (realMm, allPages) = r;
      final perWidth = MeasureMath.scaleFromPoints(pts[0], pts[1], aspect, realMm);
      final label = '기준 ${MeasureMath.mm(realMm)}';
      if (allPages) {
        // 용지 크기가 다른 페이지도 같은 축척이 되도록 "1pt당 실제 mm"로 옮겨 계산
        final perPt = perWidth / _pdf!.pages[pageIndex].width;
        _memo.setScales({
          for (var i = 0; i < _pageCount; i++) i: (mmPerWidth: perPt * _pdf!.pages[i].width, label: label),
        });
      } else {
        _memo.setScale(pageIndex, (mmPerWidth: perWidth, label: label));
      }
      _changed();
      _draft.setMode(MeasureMode.distance);
      _snack('축척을 맞췄어요. 이제 거리·면적을 잴 수 있어요.');
      return;
    }
    _memo.addMeasure(pageIndex, Measure(kind: mode.kind!, points: pts, color: _color));
    _changed();
  }

  void _flash(int number) {
    _focusTimer?.cancel();
    setState(() => _focusedPin = number);
    _focusTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _focusedPin = null);
    });
  }

  Future<void> _openPin(PinNote pin, int pageIndex) async {
    final action = await showPinNote(context, pin, pageIndex);
    if (!mounted) return;
    switch (action) {
      case PinAction.edit:
        final r = await askMemoContent(context,
            title: '위치 메모 ${pin.number} 수정', initial: pin.text, initialImages: pin.images, initialRefs: pin.refs);
        if (r != null && (r.text.trim().isNotEmpty || r.images.isNotEmpty)) {
          _memo.editPin(pin, r.text.trim(), images: r.images, refs: r.refs);
          _changed();
        }
      case PinAction.delete:
        _memo.removePin(pageIndex, pin);
        _changed();
      case null:
        break;
    }
  }

  Future<void> _showList() async {
    final r = await showMemoList(context, _memo);
    if (r == null || !mounted) return;
    await _goToPin(r);
  }

  Future<void> _goToPin(PinRef r) async {
    final pageNumber = r.pageIndex + 1;
    if (_memoMode || !_isPdf) {
      setState(() => _page = pageNumber);
      _zoom.value = Matrix4.identity();
    } else {
      setState(() => _page = pageNumber);
      if (_pdfController.isReady) {
        // 뷰어가 실제로 배치한 페이지 자리(문서 좌표)를 기준으로 핀 주변을 크게 보여준다
        final rect = _pdfController.layout.pageLayouts[r.pageIndex];
        final view = _pdfController.viewSize;
        final w = rect.width * 0.35;
        final h = w * view.height / view.width; // 화면 비율에 맞춰 핀이 정가운데 오도록
        final c = Offset(rect.left + r.pin.position.dx * rect.width, rect.top + r.pin.position.dy * rect.height);
        await _pdfController.goToArea(
          rect: Rect.fromCenter(center: c, width: w, height: h),
          anchor: PdfPageAnchor.all,
          duration: const Duration(milliseconds: 400),
        );
      }
    }
    _flash(r.pin.number);
  }

  /// 공유용 메모 사본 (메모가 없으면 null)
  MemoCopyBuilder? _memoCopy() {
    if (_memo.isEmpty) return null;
    final path = widget.document.localPath;
    final memo = _memo;
    final base = p.basenameWithoutExtension(widget.document.displayName);
    final pdf = _isPdf;
    return () async => pdf
        ? (await CopyExporter.pdfWithMemo(path, memo), '${base}_메모.pdf')
        : (await CopyExporter.imageWithMemo(path, memo), '${base}_메모.png');
  }

  Future<void> _save() async {
    MemoStore.save(widget.document, _memo);
    final saved = await showSaveCopySheet(context, widget.document, _memo);
    if (saved == true) {
      // 사본에 담긴 상태까지는 "저장 안 함"으로 닫아도 남긴다
      _openedMemo = _memo.isBlank ? null : jsonEncode(_memo.toJson());
      setState(() => _unsavedCopy = false);
    }
  }

  Future<bool> _confirmLeave() async {
    if (!_unsavedCopy) return true;
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('메모를 사본으로 저장할까요?'),
        content: const Text('저장하지 않으면 이번에 쓴 메모는 지워지고 닫혀요.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'leave'),
            style: TextButton.styleFrom(foregroundColor: const Color(0xFFB3261E)),
            child: const Text('저장 안 함'),
          ),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('사본 저장')),
        ],
      ),
    );
    if (r == 'save') {
      await _save();
      return !_unsavedCopy;
    }
    if (r == 'leave') {
      await _discardChanges();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final pinCount = _memo.allPins.length;
    return PopScope(
      canPop: !_unsavedCopy && !_memoMode,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_memoMode) {
          // 뒤로: 메모 모드부터 끝낸다
          _toggleMemo();
          return;
        }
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
            if (_loadError == null)
              ShareButton(document: widget.document, memoCopy: _memoCopy),
            IconButton(
              tooltip: '메모 목록',
              onPressed: _loadError == null ? _showList : null,
              icon: Badge(
                isLabelVisible: pinCount > 0,
                label: Text('$pinCount'),
                child: const Icon(Icons.sticky_note_2_outlined),
              ),
            ),
            if (!_memo.isEmpty)
              IconButton(
                tooltip: '사본 저장',
                onPressed: _save,
                icon: const Icon(Icons.save_alt),
              ),
            Padding(
              padding: const EdgeInsets.only(right: 12, left: 4),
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
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_loadError!, style: const TextStyle(color: Colors.white, height: 1.5), textAlign: TextAlign.center),
        ),
      );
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
      page: Image.memory(_imageBytes!, fit: BoxFit.fill),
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
        // 나눠 보기 칸: 경계선을 끌거나 좌우·위아래를 바꿔 칸 너비가 바뀌면 보던 쪽을 칸에 맞춰 다시 맞춘다
        onViewSizeChanged: (size, old, controller) {
          if (old == null || (size.width - old.width).abs() < 1 || !SplitPaneScope.inside(context)) return;
          final page = _page;
          Future.delayed(const Duration(milliseconds: 120), () {
            if (!mounted || !controller.isReady) return;
            controller.goTo(controller.calcMatrixForFit(pageNumber: page), duration: Duration.zero);
          });
        },
        onPageChanged: (n) {
          if (n != null && n != _page) setState(() => _page = n);
        },
        pageOverlaysBuilder: (context, pageRect, page) {
          final index = page.pageNumber - 1;
          final pm = _memo.pageIfAny(index);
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
            if (pm.pins.isNotEmpty)
              SizedBox.expand(
                child: PinLayer(
                  key: ValueKey('pins-${page.pageNumber}-$_repaint-$_focusedPin'),
                  pins: pm.pins,
                  focusedNumber: _focusedPin,
                  onTap: (pin) => _openPin(pin, index),
                  wrap: (pin, marker) => PdfOverlayInteractionRegion(
                    onTap: (_) {
                      _openPin(pin, index);
                      return true;
                    },
                    child: marker,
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
      page: _SharpPage(
        key: ValueKey('page-$_page'),
        document: doc,
        pageNumber: _page,
      ),
    );
  }

  Widget _pageFrame({required double aspect, required int pageIndex, required Widget page}) {
    final pm = _memo.pageIfAny(pageIndex);
    return InteractiveViewer(
      transformationController: _zoom,
      // 메모 모드에서는 손가락 하나로 그려야 하므로 한 손가락 이동을 막는다 (두 손가락 확대는 가능)
      panEnabled: !_memoMode,
      minScale: 1,
      maxScale: 10,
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
                    onPlace: _place,
                    draft: _draft,
                    onMeasureDone: _measureDone,
                    onMeasureTap: (m) => _measureTap(pageIndex, m),
                    shape: _shape,
                  )
                else
                  IgnorePointer(
                    child: CustomPaint(
                      key: ValueKey('view-$pageIndex-$_repaint'),
                      painter: MemoPainter(pm),
                    ),
                  ),
                if (pm != null && pm.pins.isNotEmpty)
                  PinLayer(
                    key: ValueKey('pinlayer-$pageIndex-$_repaint-$_focusedPin'),
                    pins: pm.pins,
                    focusedNumber: _focusedPin,
                    onTap: (pin) => _openPin(pin, pageIndex),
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
      (MemoTool.shape, Icons.category_outlined, '도형'),
      (MemoTool.text, Icons.text_fields, '글자'),
      (MemoTool.pin, Icons.push_pin_outlined, '핀'),
      (MemoTool.measure, Icons.straighten, '치수'),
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
              Wrap(spacing: 0, runSpacing: 6, children: [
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
              if (_tool == MemoTool.measure)
                _measureBar()
              else if (_tool == MemoTool.shape)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ShapeOptionsBar(
                    settings: _shape,
                    lineColor: _color,
                    onChanged: () => setState(() {}),
                    onLineColor: (c) => setState(() => _color = c),
                  ),
                )
              else if (_tool != MemoTool.eraser)
                Wrap(spacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  for (final c in colors)
                    _ColorDot(color: c, selected: _color == c, onTap: () => setState(() => _color = c)),
                  // 색상표에서 고른 색은 여기 추가로 보인다
                  if (!colors.contains(_color))
                    _ColorDot(color: _color, selected: true, onTap: () {}),
                  IconButton(
                    tooltip: '색상표에서 더 고르기',
                    icon: const Icon(Icons.palette_outlined),
                    onPressed: () async {
                      final c = await showColorPalette(context,
                          current: _color, highlighter: _tool == MemoTool.highlighter);
                      if (c != null) setState(() => _color = c);
                    },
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
                    onPressed: _page > 1
                        ? () => setState(() {
                              _page--;
                              _zoom.value = Matrix4.identity();
                              _draft.clear();
                            })
                        : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Text('$_page / $_pageCount', style: const TextStyle(fontWeight: FontWeight.w600)),
                  IconButton(
                    tooltip: '다음 페이지',
                    iconSize: 28,
                    onPressed: _page < _pageCount
                        ? () => setState(() {
                              _page++;
                              _zoom.value = Matrix4.identity();
                              _draft.clear();
                            })
                        : null,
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

extension on _ViewerScreenState {
  /// 치수 도구 막대: 종류 고르기 + 지금 축척 + 안내 + 완료/취소
  Widget _measureBar() {
    final scale = _memo.pageIfAny(_page - 1)?.scale;
    return ListenableBuilder(
      listenable: _draft,
      builder: (context, _) {
        final d = _draft;
        return ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                SegmentedButton<MeasureMode>(
                  showSelectedIcon: false,
                  segments: [
                    for (final m in MeasureMode.values) ButtonSegment(value: m, label: Text(m.label)),
                  ],
                  selected: {d.mode},
                  onSelectionChanged: (s) => _selectMeasureMode(s.first),
                ),
                ActionChip(
                  avatar: Icon(scale == null ? Icons.warning_amber : Icons.straighten, size: 18),
                  label: Text(scale == null ? '축척 없음' : '축척 ${scale.label}'),
                  onPressed: _chooseScale,
                ),
                ActionChip(
                  avatar: const Icon(Icons.format_list_numbered, size: 18),
                  label: const Text('치수 목록'),
                  onPressed: _showMeasureList,
                ),
              ]),
              const SizedBox(height: 6),
              Row(children: [
                Expanded(
                  child: Text(
                    d.points.isEmpty && d.mode != MeasureMode.calibrate
                        ? '${d.mode.hint(0)} · 넣은 치수는 숫자를 누르면 이름 붙이기·지우기'
                        : d.mode.hint(d.points.length),
                    style: const TextStyle(fontSize: 13, color: Color(0xFF3D4A57)),
                  ),
                ),
                if (d.mode == MeasureMode.area && d.points.length >= 3)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: FilledButton.tonal(
                      onPressed: () {
                        final pts = List<Offset>.of(d.points);
                        d.clear();
                        _measureDone(MeasureMode.area, pts);
                      },
                      child: const Text('면적 완료'),
                    ),
                  ),
                if (d.points.isNotEmpty) ...[
                  TextButton.icon(
                    onPressed: () {
                      d.points.removeLast();
                      d.dragging = false;
                      d.changed();
                    },
                    icon: const Icon(Icons.undo, size: 18),
                    label: const Text('한 점 뒤로'),
                  ),
                  TextButton(onPressed: d.clear, child: const Text('취소')),
                ],
              ]),
            ],
          ),
        );
      },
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
          width: 54,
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
            width: selected ? 34 : 28,
            height: selected ? 34 : 28,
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


/// 메모 모드 페이지: 화면 크기 그대로 그리면 두 손가락으로 확대했을 때 글자·선이 흐려지므로,
/// 화면보다 크게(최대 가로 4096픽셀) 그려 두고 줄여서 보여 준다. 확대해도 선명하게 보인다.
class _SharpPage extends StatelessWidget {
  const _SharpPage({super.key, required this.document, required this.pageNumber});
  final PdfDocument document;
  final int pageNumber;

  static const double maxPixels = 4096;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth, h = c.maxHeight;
      if (!w.isFinite || !h.isFinite || w <= 0 || h <= 0) {
        return PdfPageView(document: document, pageNumber: pageNumber, maximumDpi: 400);
      }
      final longest = (w > h ? w : h) * dpr;
      final k = (maxPixels / longest).clamp(1.0, 3.0);
      return FittedBox(
        fit: BoxFit.fill,
        child: SizedBox(
          width: w * k,
          height: h * k,
          child: PdfPageView(
            document: document,
            pageNumber: pageNumber,
            maximumDpi: 600,
            decoration: const BoxDecoration(color: Colors.white),
          ),
        ),
      );
    });
  }
}
