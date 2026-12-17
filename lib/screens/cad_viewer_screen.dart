import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cad/cad_loader.dart';
import '../cad/cad_render.dart';
import '../cad/cad_snap.dart';
import '../cad/dwv.dart';
import '../models/cad_memo.dart';
import '../models/file_item.dart';
import '../models/memo_shape.dart';
import '../services/cad_exporter.dart';
import '../services/cad_memo_store.dart';
import '../services/nas_service.dart';
import '../widgets/cad_memo_painter.dart';
import '../widgets/color_palette.dart';
import '../widgets/memo_images.dart';
import 'manual_screens.dart' show ManualRefLinks;
import '../widgets/pin_widgets.dart' show askMemoText, askMemoContent;
import '../widgets/save_copy_sheet.dart';
import '../widgets/shape_options.dart';
import '../widgets/measure_delete_dialog.dart';
import '../widgets/share_button.dart';
import '../widgets/split_pane_scope.dart';

/// 메모·치수 도구
enum _Tool { hand, distance, area, pin, text, pen, shape, eraser }

/// DWG 도면 보기 (확대·이동, 외부참조, 모델/배치 탭).
class CadViewerScreen extends StatefulWidget {
  const CadViewerScreen({super.key, required this.document, this.nas, this.onOpenPdf});

  final OpenedDocument document;
  final NasService? nas;

  /// "PDF로 보기" (사무실 PC 변환본·메모). 없으면 버튼을 숨긴다
  final VoidCallback? onOpenPdf;

  @override
  State<CadViewerScreen> createState() => _CadViewerScreenState();
}

class _CadView {
  _CadView(this.picture, this.bounds, this.fitBounds, [this.origin = Offset.zero]);
  final ui.Picture picture;
  final Rect bounds; // 그림 좌표 (y 위쪽)
  final Rect fitBounds; // 처음 보여줄 범위

  /// 그림 좌표 (0,0)에 해당하는 도면 좌표 (도면 = 그림 + origin)
  final Offset origin;
}

/// 지금 화면(과 둘레 여유)을 그림(비트맵)으로 떠 둔 것.
/// 확대·이동하는 동안에는 수만 개의 선·글자를 매 화면 다시 그리지 않고 이 그림을 옮겨 보여 준다.
class _Raster {
  _Raster(this.image, this.picture, this.s, this.tx, this.ty, this.rect, this.size);
  final ui.Image image;
  final ui.Picture picture; // 어느 도면 그림을 뜬 것인지
  final double s, tx, ty; // 뜰 때의 화면 변환
  final Rect rect; // 그림이 덮는 화면 영역 (뜰 때 기준, 논리 픽셀)
  final Size size; // 뜰 때의 화면 크기

  bool sameView(double s2, double tx2, double ty2) => s == s2 && tx == tx2 && ty == ty2;

  /// 지금 변환에서 화면을 얼마나 덮는지 (0~1)
  double coverage(double s2, double tx2, double ty2, Size view) {
    final k = s2 / s;
    final r = Rect.fromLTRB(
      (rect.left - tx) * k + tx2,
      (rect.top - ty) * k + ty2,
      (rect.right - tx) * k + tx2,
      (rect.bottom - ty) * k + ty2,
    );
    final i = r.intersect(Offset.zero & view);
    if (i.width <= 0 || i.height <= 0 || view.isEmpty) return 0;
    return i.width * i.height / (view.width * view.height);
  }
}

class _CadViewerScreenState extends State<CadViewerScreen> {
  String _status = '도면 여는 중';
  String? _error;
  CadDoc? _doc;
  CadRenderer? _renderer;
  List<String> _missing = [];

  /// -1: 모델, 그 밖: 배치 목록 번호
  int _tab = -1;
  List<DwvLayout> _layouts = [];
  _CadView? _view;

  /// 캐드처럼 검은 바탕이 기본. 흰 바탕(출력용)으로 바꾸면 기억해 둔다
  bool _dark = true;
  static const _kWhiteBg = 'cad.whiteBackground';
  static const _kOrtho = 'cad.ortho';
  final Set<String> _hidden = {};

  // 화면 변환: 화면 = (x*s + tx, -y*s + ty)
  double _s = 1, _tx = 0, _ty = 0;
  Size _size = Size.zero;
  bool _fitPending = true;

  double _startS = 1;
  Offset _startFocal = Offset.zero;
  double _startTx = 0, _startTy = 0;

  // ---------- 메모·치수 ----------
  bool _memoMode = false;
  _Tool _tool = _Tool.hand;
  Color _color = const Color(0xFFE53935);
  CadMemo _memo = CadMemo();
  CadMemoStore? _store;
  int _rev = 0;
  final List<String> _undo = [];
  Timer? _saveTimer, _nasTimer;
  bool _nasErrorShown = false;
  bool _dirty = false;

  CadSnap? _snap;
  bool _snapBuilding = false;
  int _snapGen = 0;
  final List<Offset> _mPts = [];
  Offset? _aim;
  int? _aimKind;
  CadItem? _drawing; // 그리는 중인 펜 선
  CadItem? _shapeDraft; // 그리는 중인 도형
  final ShapeSettings _shapeSet = ShapeSettings();
  bool _toolGesture = false; // 한 손가락 도구 동작 중 (확대·이동 아님)
  Offset _downAt = Offset.zero;
  bool _moved = false;

  // ---------- 화면 그림(비트맵) 캐시 ----------
  _Raster? _raster;
  Timer? _rasterTimer;
  int _lastRasterMs = 0;
  final _clock = Stopwatch()..start();

  /// 그림 하나의 최대 픽셀 수 (약 40MB). 넘으면 둘레 여유부터 줄인다
  static const _rasterBudget = 10e6;

  CadXform get _x => CadXform(_s, _tx, _ty, _view?.origin.dx ?? 0, _view?.origin.dy ?? 0);

  @override
  void initState() {
    super.initState();
    _loadBackground();
    _load();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _nasTimer?.cancel();
    final store = _store;
    if (store != null && _dirty) {
      final m = _memo;
      store.saveLocal(m).catchError((_) {});
      if (store.nasPath != null) store.saveNas(m).catchError((_) => m);
    }
    _rasterTimer?.cancel();
    _raster?.image.dispose();
    _raster = null;
    _renderer?.dispose();
    super.dispose();
  }

  /// 지금 쓸 수 있는 화면 그림. 없거나 화면을 너무 적게 덮으면 null (그때는 선을 바로 그린다)
  _Raster? _usableRaster(_CadView v, Size size) {
    final r = _raster;
    if (r == null || r.picture != v.picture || r.size != size) return null;
    if (r.sameView(_s, _tx, _ty)) return r;
    return r.coverage(_s, _tx, _ty, size) >= 0.6 ? r : null;
  }

  /// 화면이 멈추면 (또는 그림이 화면을 덜 덮게 되면) 새로 뜬다
  void _planRaster(_CadView v, Size size, double dpr) {
    final r = _raster;
    if (r != null && r.picture == v.picture && r.size == size && r.sameView(_s, _tx, _ty)) {
      _rasterTimer?.cancel();
      _rasterTimer = null;
      return;
    }
    final stale = r == null || r.picture != v.picture || r.size != size;
    final thin = !stale && r.coverage(_s, _tx, _ty, size) < 0.85;
    // 움직이는 중에는 기다렸다가, 그림이 모자라 보이면 (자주는 말고) 바로
    final now = _clock.elapsedMilliseconds;
    final soon = stale || (thin && now - _lastRasterMs > 300);
    _rasterTimer?.cancel();
    _rasterTimer = Timer(Duration(milliseconds: soon ? 0 : 160), () {
      _rasterTimer = null;
      if (!mounted) return;
      final cur = _view;
      if (cur == null || _size.isEmpty) return;
      if (_makeRaster(cur, _size, dpr)) setState(() {});
    });
  }

  bool _makeRaster(_CadView v, Size size, double dpr) {
    final w = size.width, h = size.height;
    final base = w * h * dpr * dpr;
    // 둘레 여유: 기본 화면의 1/4씩. 메모리 한도를 넘으면 여유를 줄이고, 그래도 넘으면 해상도를 낮춘다
    var f = 0.25;
    final fit = math.sqrt(_rasterBudget / base);
    if (fit < 1.5) f = math.max(0, (fit - 1) / 2);
    var ratio = dpr;
    if (f == 0 && base > _rasterBudget) ratio = math.sqrt(_rasterBudget / (w * h));
    // 물리 픽셀 경계에 맞춰 선명하게
    final mx = (w * f * ratio).roundToDouble() / ratio, my = (h * f * ratio).roundToDouble() / ratio;
    final aw = w + 2 * mx, ah = h + 2 * my;
    ratio = math.min(ratio, math.min(8192 / aw, 8192 / ah));
    final pw = (aw * ratio).ceil(), ph = (ah * ratio).ceil();
    if (pw <= 0 || ph <= 0 || !_s.isFinite || !_tx.isFinite || !_ty.isFinite) return false;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.scale(ratio);
    c.translate(mx, my);
    c.translate(_tx, _ty);
    c.scale(_s, -_s);
    c.drawPicture(v.picture);
    final pic = rec.endRecording();
    final img = pic.toImageSync(pw, ph);
    pic.dispose();
    _raster?.image.dispose();
    _raster = _Raster(img, v.picture, _s, _tx, _ty, Rect.fromLTWH(-mx, -my, pw / ratio, ph / ratio), size);
    _lastRasterMs = _clock.elapsedMilliseconds;
    return true;
  }

  Future<void> _loadBackground() async {
    final prefs = await SharedPreferences.getInstance();
    final dark = !(prefs.getBool(_kWhiteBg) ?? false);
    final ortho = prefs.getBool(_kOrtho) ?? true;
    if (mounted && ortho != _ortho) setState(() => _ortho = ortho);
    if (mounted && dark != _dark) {
      setState(() {
        _dark = dark;
        if (_renderer != null) _rebuild();
      });
    }
  }

  Future<void> _load() async {
    final loader = CadLoader(
      nas: widget.document.fromNas ? widget.nas : null,
      onStatus: (s) {
        if (mounted) setState(() => _status = s);
      },
    );
    try {
      final sw = Stopwatch()..start();
      final doc = await loader.load(widget.document.localPath, widget.document.remotePath ?? widget.document.localPath);
      if (!mounted) return;
      _doc = doc;
      _missing = loader.missing;
      _rebuild();
      final r = _renderer!;
      _layouts = doc.drawing.layouts
          .where((l) => l.block != doc.drawing.modelBlock && l.name.toLowerCase() != 'model' && r.layoutHasContent(l))
          .toList()
        ..sort((a, b) => a.tabOrder.compareTo(b.tabOrder));
      setState(() {});
      debugPrint('도면 열기 ${sw.elapsedMilliseconds}ms');
      _loadMemo();
      if (_missing.isNotEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('외부참조 ${_missing.length}개를 찾지 못해 빼고 보여드려요: ${_missing.join(', ')}'),
          duration: const Duration(seconds: 6),
        ));
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  void _rebuild() {
    final doc = _doc;
    if (doc == null) return;
    _renderer?.dispose();
    final r = CadRenderer(doc, dark: _dark, hiddenLayers: {..._hidden});
    _renderer = r;
    if (_tab < 0) {
      final mb = doc.drawing.modelBlock;
      final b = r.boundsOf(doc, mb);
      if (b == null) {
        _view = null;
        return;
      }
      final pic = r.topPicture(mb, b.left, b.top);
      final main = (r.mainBounds(doc, mb) ?? b).shift(Offset(-b.left, -b.top));
      _view = _CadView(pic, Rect.fromLTWH(0, 0, b.width, b.height), main, Offset(b.left, b.top));
    } else {
      final l = _layouts[_tab];
      final paper = r.layoutPaperRect(l) ?? const Rect.fromLTWH(0, 0, 420, 297);
      _view = _CadView(r.layoutPicture(l), paper, paper);
    }
  }

  bool _fitAll = false;

  /// 전체 보기. 누를 때마다 "주요 부분"과 "멀리 떨어진 것까지 전부"를 번갈아
  void _fit({bool toggle = false}) {
    final v = _view;
    if (v == null || _size.isEmpty) return;
    if (toggle) {
      _fitAll = !_fitAll && v.fitBounds != v.bounds;
    } else {
      _fitAll = false;
    }
    final b = _fitAll ? v.bounds : v.fitBounds;
    final w = b.width <= 0 ? 1.0 : b.width, h = b.height <= 0 ? 1.0 : b.height;
    _s = math.min(_size.width / w, _size.height / h) * 0.95;
    _tx = _size.width / 2 - b.center.dx * _s;
    _ty = _size.height / 2 + b.center.dy * _s;
  }

  void _zoomAt(Offset focal, double factor) {
    final ns = (_s * factor).clamp(1e-9, 1e9);
    final k = ns / _s;
    setState(() {
      _tx = focal.dx - (focal.dx - _tx) * k;
      _ty = focal.dy - (focal.dy - _ty) * k;
      _s = ns;
    });
  }

  void _selectTab(int t) {
    if (t == _tab) return;
    setState(() {
      _tab = t;
      if (t >= 0) _memoMode = false;
      _resetDraft();
      _rebuild();
      _fitPending = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final bg = _dark ? const Color(0xFF000000) : const Color(0xFFF2F3F5);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.document.displayName, overflow: TextOverflow.ellipsis),
        actions: [
          if (_doc != null) ...[
            if (_tab < 0)
              IconButton(
                tooltip: _memoMode ? '메모·치수 닫기' : '메모·치수',
                isSelected: _memoMode,
                icon: const Icon(Icons.straighten),
                selectedIcon: const Icon(Icons.edit_off_outlined),
                onPressed: () => setState(() {
                  _memoMode = !_memoMode;
                  // 메모·치수를 켜면 미리 도면의 점을 준비해 둔다 (뒤에서)
                  if (_memoMode) WidgetsBinding.instance.addPostFrameCallback((_) => _ensureSnap());
                  _tool = _Tool.hand;
                  _resetDraft();
                }),
              ),
            ShareButton(document: widget.document, memoCopy: _memoCopy),
            IconButton(
              tooltip: '전체 보기',
              icon: const Icon(Icons.fit_screen),
              onPressed: () => setState(() => _fit(toggle: true)),
            ),
            IconButton(
              tooltip: '레이어',
              icon: const Icon(Icons.layers_outlined),
              onPressed: _showLayers,
            ),
            IconButton(
              tooltip: _dark ? '흰 바탕' : '검은 바탕',
              icon: Icon(_dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
              onPressed: () {
                setState(() {
                  _dark = !_dark;
                  _rebuild();
                });
                SharedPreferences.getInstance()
                    .then((p) => p.setBool(_kWhiteBg, !_dark));
              },
            ),
          ],
          if (widget.onOpenPdf != null)
            IconButton(
              tooltip: 'PDF로 보기 (메모)',
              icon: const Icon(Icons.picture_as_pdf_outlined),
              onPressed: widget.onOpenPdf,
            ),
        ],
      ),
      body: Column(
        children: [
          if (_memoMode && _doc != null) _hintBar(),
          Expanded(child: ColoredBox(color: bg, child: _body())),
          if (_memoMode && _doc != null && _tool == _Tool.shape)
            Material(
              elevation: 2,
              child: SizedBox(
                height: 48,
                child: ShapeOptionsBar(
                  settings: _shapeSet,
                  lineColor: _color,
                  onChanged: () => setState(() {}),
                  onLineColor: (c) => setState(() => _color = c),
                ),
              ),
            ),
          if (_memoMode && _doc != null) _memoBar(),
          if (_doc != null && _layouts.isNotEmpty && !_memoMode) _tabs(),
        ],
      ),
    );
  }

  Widget _body() {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline, size: 40),
            const SizedBox(height: 12),
            Text(_error!, textAlign: TextAlign.center),
            if (widget.onOpenPdf != null) ...[
              const SizedBox(height: 16),
              FilledButton(onPressed: widget.onOpenPdf, child: const Text('PDF로 보기')),
            ],
          ]),
        ),
      );
    }
    if (_doc == null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(_status, textAlign: TextAlign.center),
        ]),
      );
    }
    final v = _view;
    if (v == null) return const Center(child: Text('이 화면에는 그릴 내용이 없어요'));
    return LayoutBuilder(builder: (context, c) {
      final size = Size(c.maxWidth, c.maxHeight);
      if (size != _size || _fitPending) {
        // 나눠 보기 칸: 경계선을 끌어 칸 크기가 바뀌면 보던 가운데를 그대로 칸 가운데에 둔다
        if (!_fitPending && !_size.isEmpty && SplitPaneScope.inside(context)) {
          _tx += (size.width - _size.width) / 2;
          _ty += (size.height - _size.height) / 2;
        }
        _size = size;
        if (_fitPending) {
          _fitPending = false;
          _fit();
        }
      }
      _planRaster(v, size, MediaQuery.devicePixelRatioOf(context));
      return Listener(
        onPointerSignal: (e) {
          if (e is PointerScrollEvent) {
            _zoomAt(e.localPosition, e.scrollDelta.dy > 0 ? 1 / 1.2 : 1.2);
          }
        },
        child: GestureDetector(
          onDoubleTapDown: _memoMode && _tool != _Tool.hand ? null : (d) => _startFocal = d.localPosition,
          onDoubleTap: _memoMode && _tool != _Tool.hand ? null : () => _zoomAt(_startFocal, 2),
          onTapUp: (d) => _onTap(d.localPosition),
          onScaleStart: (d) {
            _startS = _s;
            _startFocal = d.localFocalPoint;
            _startTx = _tx;
            _startTy = _ty;
            _toolGesture = false;
            if (_memoMode && d.pointerCount == 1 && _isDragTool) {
              _toolGesture = true;
              _downAt = d.localFocalPoint;
              _moved = false;
              _toolDragStart(d.localFocalPoint);
            }
          },
          onScaleEnd: (d) {
            if (_toolGesture) {
              _toolGesture = false;
              _toolDragEnd();
            }
          },
          onScaleUpdate: (d) {
            if (_toolGesture) {
              if (d.pointerCount > 1) {
                // 두 손가락이 되면 그리던 것을 멈추고 확대·이동으로
                _toolGesture = false;
                _cancelDrag();
                _startS = _s;
                _startFocal = d.localFocalPoint;
                _startTx = _tx;
                _startTy = _ty;
                return;
              }
              if ((d.localFocalPoint - _downAt).distance > 8) _moved = true;
              _toolDragUpdate(d.localFocalPoint);
              return;
            }
            final ns = (_startS * d.scale).clamp(1e-9, 1e9);
            final k = ns / _startS;
            setState(() {
              _s = ns;
              // 시작 초점 아래 점이 지금 초점 아래로 오게
              _tx = d.localFocalPoint.dx - (_startFocal.dx - _startTx) * k;
              _ty = d.localFocalPoint.dy - (_startFocal.dy - _startTy) * k;
            });
          },
          // 도면과 메모를 따로 그려, 펜으로 긋는 동안 도면까지 다시 그리지 않게 한다
          child: Stack(children: [
            RepaintBoundary(
              child: CustomPaint(
                size: size,
                painter: _CadPainter(v.picture, _s, _tx, _ty, _usableRaster(v, size)),
              ),
            ),
            if (_tab < 0)
              Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: size,
                    painter: CadMemoPainter(
                      memo: _memo,
                      x: _x,
                      revision: _rev,
                      draft: _draftView(),
                      activeShape: _shapeDraft,
                    ),
                  ),
                ),
              ),
          ]),
        ),
      );
    });
  }

  Widget _tabs() {
    final items = <(int, String)>[(-1, '모델'), for (var i = 0; i < _layouts.length; i++) (i, _layouts[i].name)];
    return Material(
      elevation: 4,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 52,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            children: [
              for (final (i, name) in items)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(label: Text(name), selected: _tab == i, onSelected: (_) => _selectTab(i)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showLayers() {
    final doc = _doc;
    if (doc == null) return;
    final keys = <String>{};
    void collect(CadDoc d) {
      for (var i = 0; i < d.layerKey.length; i++) {
        if (!d.layerHidden[i]) keys.add(d.layerKey[i]);
      }
      d.xrefs.values.forEach(collect);
    }

    collect(doc);
    final list = keys.toList()..sort();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(builder: (c, setSheet) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.6,
          builder: (c, scroll) => Column(children: [
            ListTile(
              title: Text('레이어 ${list.length}개'),
              trailing: TextButton(
                onPressed: () {
                  setSheet(() => _hidden.clear());
                  _resetSnap();
                  setState(_rebuild);
                },
                child: const Text('모두 켜기'),
              ),
            ),
            Expanded(
              child: ListView.builder(
                controller: scroll,
                itemCount: list.length,
                itemBuilder: (c, i) {
                  final k = list[i];
                  return CheckboxListTile(
                    dense: true,
                    value: !_hidden.contains(k),
                    title: Text(k, overflow: TextOverflow.ellipsis),
                    onChanged: (v) {
                      setSheet(() => v == true ? _hidden.remove(k) : _hidden.add(k));
                      _resetSnap();
                      setState(_rebuild);
                    },
                  );
                },
              ),
            ),
          ]),
        );
      }),
    );
  }
  // =================== 메모·치수 ===================

  Future<void> _loadMemo() async {
    final store = CadMemoStore(widget.document, widget.document.fromNas ? widget.nas : null);
    _store = store;
    final m = await store.load();
    if (!mounted) return;
    setState(() {
      _memo = CadMemo.merge(_memo, m);
      _rev++;
    });
    if (store.lastNasError != null && store.nasPath != null) _nasError(store.lastNasError!);
  }

  void _nasError(String e) {
    if (_nasErrorShown || !mounted) return;
    _nasErrorShown = true;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('NAS 메모 파일을 읽거나 저장하지 못했어요. 메모는 이 기기에 저장돼요. ($e)'),
      duration: const Duration(seconds: 6),
    ));
  }

  bool get _isDragTool => _tool == _Tool.pen || _tool == _Tool.shape || _tool == _Tool.distance || _tool == _Tool.area;

  /// 바꾸기 전 상태를 되돌리기 목록에 넣는다
  void _pushUndo() {
    _undo.add(jsonEncode(_memo.toJson()));
    if (_undo.length > 60) _undo.removeAt(0);
  }

  void _changed() {
    _dirty = true;
    setState(() => _rev++);
    final store = _store;
    if (store == null) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () {
      _saveTimer = null;
      store.saveLocal(_memo).catchError((_) {});
    });
    if (store.nasPath != null) {
      _nasTimer?.cancel();
      _nasTimer = Timer(const Duration(seconds: 3), () async {
        _nasTimer = null;
        try {
          final merged = await store.saveNas(_memo);
          if (!mounted) return;
          // 다른 기기에서 그사이 남긴 메모가 있으면 화면에도 보여 준다
          if (merged.items.length != _memo.items.length) {
            setState(() {
              _memo = merged;
              _rev++;
            });
          }
        } catch (e) {
          _nasError('$e');
        }
      });
    }
  }

  void _undoLast() {
    if (_undo.isEmpty) return;
    final snap = CadMemo.fromJson(jsonDecode(_undo.removeLast()) as Map<String, dynamic>);
    final cur = _memo;
    final out = CadMemo()..deleted.addAll(cur.deleted);
    final snapIds = snap.items.map((e) => e.id).toSet();
    // 되돌리면서 사라지는 메모는 지운 것으로 남긴다 (다른 기기와 합칠 때 되살아나지 않게)
    for (final e in cur.items) {
      if (!snapIds.contains(e.id)) out.deleted.add(e.id);
    }
    for (final e in snap.items) {
      if (out.deleted.contains(e.id)) {
        // 지웠다가 되살린 메모는 새 번호로
        final j = e.toJson()..['id'] = CadItem.newId();
        out.items.add(CadItem.fromJson(j));
      } else {
        out.items.add(e);
      }
    }
    _memo = out;
    _resetDraft();
    _changed();
  }

  void _resetDraft() {
    _mPts.clear();
    _aim = null;
    _aimKind = null;
    _drawing = null;
    _shapeDraft = null;
  }

  CadDraft? _draftView() {
    if (!_memoMode) return null;
    if (_drawing != null) return null;
    if (_tool != _Tool.distance && _tool != _Tool.area) return null;
    if (_mPts.isEmpty && _aim == null) return null;
    return CadDraft(
      kind: _tool == _Tool.distance ? CadItemKind.distance : CadItemKind.area,
      points: List.of(_mPts),
      aim: _aim,
      aimKind: _aimKind,
      color: _color,
    );
  }

  /// 도면의 점(끝점·중점·중심) 찾기 준비. 큰 도면은 몇 초 걸려서 화면이 멈추지 않게
  /// 조금씩 나눠 만들고, 그동안에도 치수는 그냥(붙이지 않고) 잴 수 있다.
  Future<void> _ensureSnap() async {
    final doc = _doc;
    if (_snap != null || _snapBuilding || doc == null) return;
    final gen = ++_snapGen;
    setState(() => _snapBuilding = true);
    CadSnap? built;
    try {
      final sw = Stopwatch()..start();
      built = await CadSnap.buildInSlices(doc, hiddenLayers: {..._hidden}, cancelled: () => !mounted || gen != _snapGen);
      debugPrint('스냅 점 ${built?.pointCount}개 ${sw.elapsedMilliseconds}ms');
    } catch (e) {
      debugPrint('스냅 준비 실패: $e');
    }
    if (!mounted) return;
    setState(() {
      _snapBuilding = false;
      // 만드는 사이에 레이어를 바꿨으면 버리고 다시 만든다
      if (gen == _snapGen) _snap = built;
    });
    if (gen != _snapGen && _memoMode) _ensureSnap();
  }

  /// 레이어를 바꾸면 점 목록을 다시 만든다
  void _resetSnap() {
    _snap = null;
    _snapGen++;
    if (_memoMode) WidgetsBinding.instance.addPostFrameCallback((_) => _ensureSnap());
  }

  /// 직교: 치수 두 번째 점부터, 붙을 점(끝점·중점·중심)이 없으면 수직·수평으로만
  bool _ortho = true;

  /// 화면 점 → 도면 점.
  /// 1) 근처에 선 끝점·중점·중심이 있으면 그 점
  /// 2) 치수를 재는 중(앞 점이 있음)이고 직교가 켜져 있으면 앞 점에서 수직·수평으로 (그 줄 위에 선이 있으면 선과 만나는 점)
  /// 3) 근처에 선·원호가 있으면 그 선 위 가장 가까운 점 (근처점)
  (Offset, int?) _snapAt(Offset screen, {bool measuring = false}) {
    final w = _x.toWorld(screen);
    final r = 22 / _s;
    final snap = _snap;
    final hit = snap?.nearest(w, r);
    if (hit != null) return (hit.point, hit.kind);
    if (measuring && _ortho && _mPts.isNotEmpty) {
      final from = _mPts.last;
      final horizontal = (w.dx - from.dx).abs() >= (w.dy - from.dy).abs();
      final o = horizontal ? Offset(w.dx, from.dy) : Offset(from.dx, w.dy);
      final on = snap?.axisHit(from, horizontal, o, r);
      if (on != null) return (on, CadSnap.orthoOnLine);
      return (o, null);
    }
    final near = snap?.nearestOnLine(w, r);
    if (near != null) return (near, CadSnap.nearPoint);
    return (w, null);
  }

  static const _aimLift = Offset(0, 70); // 끌 때는 손가락 위쪽에 십자선

  void _toolDragStart(Offset p) {
    if (_tool == _Tool.shape) {
      // 도형 끝점도 도면의 끝점·중점에 붙인다 (선을 벽 모서리에 정확히 대기 좋게)
      final (a, _) = _snapAt(p);
      setState(() => _shapeDraft = CadItem(
            id: CadItem.newId(),
            kind: CadItemKind.shape,
            points: [a, a],
            color: _color,
            size: shapeWidthsPx[_shapeSet.width] / _s,
            shape: _shapeSet.kind,
            fill: _shapeSet.fillWithAlpha,
          ));
      return;
    }
    if (_tool == _Tool.pen) {
      _drawing = CadItem(id: CadItem.newId(), kind: CadItemKind.stroke, points: [_x.toWorld(p)], color: _color, size: 3 / _s);
      setState(() {});
    } else {
      final (w, k) = _snapAt(p - _aimLift, measuring: true);
      setState(() {
        _aim = w;
        _aimKind = k;
      });
    }
  }

  void _toolDragUpdate(Offset p) {
    if (_tool == _Tool.shape) {
      final d = _shapeDraft;
      if (d == null) return;
      final (b, _) = _snapAt(p);
      d.points[1] = b;
      setState(() => _rev++);
      return;
    }
    if (_tool == _Tool.pen) {
      final d = _drawing;
      if (d == null) return;
      final w = _x.toWorld(p);
      if ((_x.toScreen(d.points.last) - p).distance >= 2) {
        d.points.add(w);
        setState(() => _rev++);
      }
      if (!_memo.items.contains(d) && d.points.length == 2) {
        _pushUndo();
        _memo.add(d);
      }
    } else {
      final (w, k) = _snapAt(p - _aimLift, measuring: true);
      setState(() {
        _aim = w;
        _aimKind = k;
      });
    }
  }

  void _toolDragEnd() {
    if (_tool == _Tool.shape) {
      final d = _shapeDraft;
      setState(() => _shapeDraft = null);
      if (d != null && (_x.toScreen(d.points[0]) - _x.toScreen(d.points[1])).distance > 4) {
        _pushUndo();
        _memo.add(d);
        _changed();
      }
      return;
    }
    if (_tool == _Tool.pen) {
      final d = _drawing;
      _drawing = null;
      if (d != null && _memo.items.contains(d)) _changed();
      return;
    }
    if (!_moved) {
      // 끌지 않았으면 탭으로 처리 (onTapUp이 받음)
      setState(() => _aim = null);
      return;
    }
    final a = _aim;
    if (a != null) _addMeasurePoint(a);
  }

  void _cancelDrag() {
    _shapeDraft = null;
    if (_tool == _Tool.pen) {
      final d = _drawing;
      _drawing = null;
      if (d != null && _memo.items.contains(d)) {
        _memo.items.remove(d);
        if (_undo.isNotEmpty) _undo.removeLast();
      }
    }
    setState(() => _aim = null);
  }

  void _addMeasurePoint(Offset w) {
    if (_tool == _Tool.distance) {
      _mPts.add(w);
      if (_mPts.length == 2) {
        if ((_mPts[1] - _mPts[0]).distance > 0) {
          _pushUndo();
          _memo.add(CadItem(id: CadItem.newId(), kind: CadItemKind.distance, points: List.of(_mPts), color: _color));
          _mPts.clear();
          _aim = null;
          _changed();
          return;
        }
        _mPts.removeLast();
      }
    } else if (_tool == _Tool.area) {
      if (_mPts.length >= 3 && (_x.toScreen(_mPts.first) - _x.toScreen(w)).distance < 18) {
        _finishArea();
        return;
      }
      _mPts.add(w);
    }
    setState(() => _aim = null);
  }

  void _finishArea() {
    if (_mPts.length >= 3) {
      _pushUndo();
      _memo.add(CadItem(id: CadItem.newId(), kind: CadItemKind.area, points: List.of(_mPts), color: _color));
      _mPts.clear();
      _aim = null;
      _changed();
    } else {
      setState(_resetDraft);
    }
  }

  CadItem? _pinAt(Offset screen) {
    for (final e in _memo.items.reversed) {
      if (e.kind != CadItemKind.pin) continue;
      final tip = _x.toScreen(e.points.first);
      final head = tip - const Offset(0, 23);
      if ((head - screen).distance < 20 || (tip - screen).distance < 12) return e;
    }
    return null;
  }

  CadItem? _itemAt(Offset screen) {
    final pin = _pinAt(screen);
    if (pin != null) return pin;
    CadItem? best;
    var bestD = 22.0;
    for (final e in _memo.items) {
      final pts = e.points.map(_x.toScreen).toList();
      double d = double.infinity;
      switch (e.kind) {
        case CadItemKind.text:
          d = (pts.first - screen).distance;
          final fs = (e.size * _s).clamp(7.0, 400.0);
          final box = Rect.fromLTWH(pts.first.dx, pts.first.dy, fs * e.text.length * 0.9, fs * 1.3);
          if (box.inflate(6).contains(screen)) d = 0;
        case CadItemKind.pin:
          continue;
        case CadItemKind.shape:
          if (e.shape == null || pts.length < 2) continue;
          d = shapeDistance(e.shape!, pts[0], pts[1], screen, filled: e.fill != null);
        default:
          final closed = e.kind == CadItemKind.area;
          for (var i = 0; i + 1 < pts.length || (closed && i < pts.length); i++) {
            final a = pts[i], b = pts[(i + 1) % pts.length];
            d = math.min(d, _distToSeg(screen, a, b));
          }
          if (pts.length == 1) d = (pts.first - screen).distance;
      }
      if (d < bestD) {
        bestD = d;
        best = e;
      }
    }
    return best;
  }

  static double _distToSeg(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  Future<void> _onTap(Offset p) async {
    if (_tab >= 0) return;
    // 핀은 어느 도구에서든 누르면 열린다 (지우개 제외)
    if (_tool != _Tool.eraser) {
      final pin = _pinAt(p);
      if (pin != null) {
        await _openPin(pin);
        return;
      }
    }
    if (!_memoMode) return;
    switch (_tool) {
      case _Tool.hand:
        final hit = _itemAt(p);
        if (hit != null && (hit.kind == CadItemKind.distance || hit.kind == CadItemKind.area)) await _openMeasure(hit);
      case _Tool.pen:
      case _Tool.shape:
        break;
      case _Tool.distance:
      case _Tool.area:
        if (_mPts.isEmpty) {
          final hit = _measureLabelAt(p);
          if (hit != null) {
            await _openMeasure(hit);
            return;
          }
        }
        final (w, _) = _snapAt(p, measuring: true);
        _addMeasurePoint(w);
      case _Tool.pin:
        final w = _x.toWorld(p);
        final r = await askMemoContent(context, title: '위치 메모 ${_memo.nextPinNumber}');
        if (r == null || (r.text.trim().isEmpty && r.images.isEmpty) || !mounted) return;
        _pushUndo();
        _memo.add(CadItem(
            id: CadItem.newId(),
            kind: CadItemKind.pin,
            points: [w],
            color: _color,
            text: r.text.trim(),
            number: _memo.nextPinNumber,
            images: r.images,
            refs: r.refs));
        _changed();
      case _Tool.text:
        final w = _x.toWorld(p);
        final text = await askMemoText(context, title: '글자 메모');
        if (text == null || text.trim().isEmpty || !mounted) return;
        _pushUndo();
        _memo.add(CadItem(id: CadItem.newId(), kind: CadItemKind.text, points: [w], color: _color, text: text.trim(), size: 16 / _s));
        _changed();
      case _Tool.eraser:
        final hit = _itemAt(p);
        if (hit == null) return;
        _pushUndo();
        _memo.remove(hit);
        _changed();
    }
  }

  /// 치수 숫자(값 표시)가 있는 곳을 눌렀는지. 선 대신 숫자로 고르는 건
  /// 기존 치수 끝에서 새로 재기 시작하는 것과 헷갈리지 않게 하려고.
  CadItem? _measureLabelAt(Offset screen) {
    CadItem? best;
    var bestD = 36.0;
    for (final e in _memo.items) {
      if (e.kind != CadItemKind.distance && e.kind != CadItemKind.area) continue;
      if (e.points.length < 2) continue;
      final pts = e.points.map(_x.toScreen).toList();
      Offset anchor;
      if (e.kind == CadItemKind.distance) {
        anchor = (pts[0] + pts[1]) / 2;
        // 거리 숫자는 선 바로 위에 있다
        final dir = pts[1] - pts[0];
        if (dir.distance > 0) {
          var n = Offset(dir.dy, -dir.dx) / dir.distance;
          if (n.dy > 0) n = -n;
          anchor += n * 10;
        }
      } else {
        anchor = pts.reduce((a, b) => a + b) / pts.length.toDouble();
      }
      final d = (anchor - screen).distance;
      if (d < bestD) {
        bestD = d;
        best = e;
      }
    }
    return best;
  }

  Future<void> _openMeasure(CadItem m) async {
    final act = await showMeasureDialog(context,
        value: CadMeasure.value(m), name: m.text, color: m.color, title: m.kind == CadItemKind.area ? '면적' : '거리');
    if (act == null || !mounted) return;
    _pushUndo();
    _memo.remove(m);
    if (act is MeasureRename) {
      // 다른 기기와 합칠 때 새 이름이 이기도록 새 번호로 바꿔 넣는다
      _memo.add(CadItem(id: CadItem.newId(), kind: m.kind, points: m.points, color: m.color, text: act.name, created: m.created));
    }
    _resetDraft();
    _changed();
  }

  List<MeasureRow> _measureRows() => [
        for (final e in _memo.items)
          if (e.kind == CadItemKind.distance || e.kind == CadItemKind.area)
            (
              key: e.id,
              name: e.text,
              value: CadMeasure.value(e),
              color: e.color,
              m2: e.kind == CadItemKind.area ? CadMeasure.area(e.points) / 1e6 : null,
              page: null,
            ),
      ];

  void _showMeasureList() => showMeasureList(context, _measureRows, (key) async {
        final m = _memo.items.where((e) => e.id == key).firstOrNull;
        if (m != null) await _openMeasure(m);
      });

  Future<void> _openPin(CadItem pin) async {
    final act = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFFFFF6C7),
        title: Row(children: [
          CircleAvatar(
            radius: 14,
            backgroundColor: pin.color,
            child: Text('${pin.number}', style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(width: 10),
          const Text('위치 메모', style: TextStyle(fontSize: 18)),
        ]),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 320),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SelectableText(pin.text, style: const TextStyle(fontSize: 17, height: 1.5)),
              if (pin.images.isNotEmpty) ...[
                const SizedBox(height: 8),
                MemoImageStrip(images: pin.images, height: 110),
              ],
              if (pin.refs.isNotEmpty) ...[
                const SizedBox(height: 6),
                ManualRefLinks(refs: pin.refs),
              ],
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'delete'), child: const Text('삭제', style: TextStyle(color: Color(0xFFB3261E)))),
          TextButton(onPressed: () => Navigator.pop(ctx, 'edit'), child: const Text('수정')),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('닫기')),
        ],
      ),
    );
    if (!mounted) return;
    if (act == 'delete') {
      _pushUndo();
      _memo.remove(pin);
      _changed();
    } else if (act == 'edit') {
      final r = await askMemoContent(context, title: '위치 메모 ${pin.number}', initial: pin.text, initialImages: pin.images, initialRefs: pin.refs);
      if (r == null || (r.text.trim().isEmpty && r.images.isEmpty) || !mounted) return;
      final t = r.text;
      _pushUndo();
      // 다른 기기와 합칠 때 새 내용이 이기도록 새 번호로 바꿔 넣는다
      _memo.remove(pin);
      _memo.add(CadItem(
          id: CadItem.newId(),
          kind: CadItemKind.pin,
          points: pin.points,
          color: pin.color,
          text: t.trim(),
          number: pin.number,
          images: r.images,
          refs: r.refs));
      _changed();
    }
  }

  void _selectTool(_Tool t) {
    setState(() {
      _tool = t;
      _resetDraft();
    });
    if (t == _Tool.distance || t == _Tool.area || t == _Tool.shape) _ensureSnap();
  }

  /// 공유용 메모 사본 (메모가 없으면 null)
  MemoCopyBuilder? _memoCopy() {
    final doc = _doc, v = _view;
    if (doc == null || v == null || _size.isEmpty || _memo.isEmpty) return null;
    final x = _x;
    final size = _size;
    final memo = _memo.copy();
    final hidden = {..._hidden};
    final base = p.basenameWithoutExtension(widget.document.displayName);
    return () async => (
          await CadExporter.pdf(
            doc: doc,
            hiddenLayers: hidden,
            block: doc.drawing.modelBlock,
            x: x,
            viewSize: size,
            memo: memo,
            title: widget.document.displayName,
          ),
          '${base}_메모.pdf',
        );
  }

  Future<void> _saveCopy() async {
    final doc = _doc, v = _view;
    if (doc == null || v == null || _size.isEmpty) return;
    final x = _x;
    final size = _size;
    final memo = _memo.copy();
    await showSaveCopySheet(
      context,
      widget.document,
      null,
      pdfBuilder: () => CadExporter.pdf(
        doc: doc,
        hiddenLayers: {..._hidden},
        block: doc.drawing.modelBlock,
        x: x,
        viewSize: size,
        memo: memo,
        title: widget.document.displayName,
      ),
    );
  }

  String get _hint {
    if (_snapBuilding && (_tool == _Tool.distance || _tool == _Tool.area || _tool == _Tool.shape)) {
      return '도면의 끝점·중점을 준비하는 중이에요 (그동안은 누른 곳 그대로 재요).';
    }
    switch (_tool) {
      case _Tool.hand:
        return '손: 도면 이동·확대. 핀을 누르면 메모가, 치수를 누르면 이름 붙이기·지우기가 열려요.';
      case _Tool.distance:
        return _mPts.isEmpty
            ? '거리: 첫 점을 누르세요. 끌면 십자선으로 맞추고, 선 근처면 선 위에 붙어요. 넣은 치수는 숫자를 누르면 고쳐요.'
            : _ortho ? '거리: 두 번째 점을 누르세요. 직교가 켜져 있어 수직·수평으로 움직여요.' : '거리: 두 번째 점을 누르세요.';
      case _Tool.area:
        return _mPts.isEmpty
            ? '면적: 꼭짓점을 차례로 누르세요. 넣은 치수는 숫자를 누르면 이름 붙이기·지우기.'
            : _mPts.length < 3 ? '면적: 꼭짓점을 차례로 누르세요 (${_mPts.length}개).' : '면적: 더 누르거나 첫 점을 누르면/완료를 누르면 끝나요.';
      case _Tool.pin:
        return '핀: 메모를 붙일 곳을 누르세요.';
      case _Tool.text:
        return '글자: 글자를 넣을 곳을 누르세요.';
      case _Tool.pen:
        return '펜: 한 손가락으로 그리고, 두 손가락으로 이동·확대해요.';
      case _Tool.shape:
        return '도형: 한 손가락으로 끌어서 그려요. 끝점은 도면의 끝점·중점에 붙어요.';
      case _Tool.eraser:
        return '지우개: 지울 메모·치수를 누르세요.';
    }
  }

  Widget _hintBar() {
    final nas = _store?.nasPath != null;
    return Material(
      color: const Color(0xFFEEF3FC),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(children: [
          Expanded(child: Text(_hint, style: const TextStyle(fontSize: 13, color: Color(0xFF16202B)))),
          if (_tool == _Tool.distance || _tool == _Tool.area)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: FilterChip(
                label: const Text('직교'),
                tooltip: '켜면 두 번째 점부터 수직·수평으로만 움직여요 (끝점·중점에는 그대로 붙어요)',
                selected: _ortho,
                showCheckmark: false,
                avatar: Icon(_ortho ? Icons.square_foot : Icons.open_in_full, size: 16),
                onSelected: (v) {
                  setState(() => _ortho = v);
                  SharedPreferences.getInstance().then((p) => p.setBool(_kOrtho, v));
                },
              ),
            ),
          if ((_tool == _Tool.distance || _tool == _Tool.area) && _mPts.isNotEmpty) ...[
            TextButton.icon(
              onPressed: () => setState(() {
                _mPts.removeLast();
                _aim = null;
              }),
              icon: const Icon(Icons.undo, size: 18),
              label: const Text('한 점 뒤로'),
            ),
            TextButton(onPressed: () => setState(_resetDraft), child: const Text('취소')),
          ],
          if (_tool == _Tool.area && _mPts.isNotEmpty)
            FilledButton(onPressed: _mPts.length >= 3 ? _finishArea : null, child: const Text('완료')),
          if ((_tool == _Tool.distance || _tool == _Tool.area) && _mPts.isEmpty)
            IconButton(
              tooltip: '치수 목록',
              onPressed: _showMeasureList,
              icon: const Icon(Icons.format_list_numbered),
            ),
          if ((_tool == _Tool.distance || _tool == _Tool.area) && _mPts.isEmpty)
            TextButton.icon(
              onPressed: _undo.isEmpty ? null : _undoLast,
              icon: const Icon(Icons.undo, size: 18),
              label: const Text('되돌리기'),
            ),
          const SizedBox(width: 6),
          Tooltip(
            message: nas ? 'NAS에 같이 저장돼서 다른 기기에서도 보여요' : '이 기기에만 저장돼요',
            child: Icon(nas ? Icons.cloud_done_outlined : Icons.phone_android, size: 18, color: const Color(0xFF3D4A57)),
          ),
        ]),
      ),
    );
  }

  Widget _memoBar() {
    Widget tool(_Tool t, IconData icon, String label) {
      final on = _tool == t;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Tooltip(
          message: label,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _selectTool(t),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: on ? const Color(0xFF185FA5) : null,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, color: on ? Colors.white : const Color(0xFF16202B)),
                Text(label, style: TextStyle(fontSize: 11, color: on ? Colors.white : const Color(0xFF16202B))),
              ]),
            ),
          ),
        ),
      );
    }

    return Material(
      elevation: 6,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 60,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            children: [
              tool(_Tool.hand, Icons.pan_tool_outlined, '손'),
              tool(_Tool.distance, Icons.straighten, '거리'),
              tool(_Tool.area, Icons.pentagon_outlined, '면적'),
              tool(_Tool.pin, Icons.push_pin_outlined, '핀'),
              tool(_Tool.text, Icons.text_fields, '글자'),
              tool(_Tool.pen, Icons.edit_outlined, '펜'),
              tool(_Tool.shape, Icons.category_outlined, '도형'),
              tool(_Tool.eraser, Icons.auto_fix_normal_outlined, '지우개'),
              const VerticalDivider(width: 12),
              IconButton(
                tooltip: '색',
                onPressed: () async {
                  final c = await showColorPalette(context, current: _color);
                  if (c != null) setState(() => _color = c);
                },
                icon: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(color: _color, shape: BoxShape.circle, border: Border.all(color: Colors.black26)),
                ),
              ),
              IconButton(tooltip: '되돌리기', onPressed: _undo.isEmpty ? null : _undoLast, icon: const Icon(Icons.undo)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: FilledButton.icon(
                  onPressed: _saveCopy,
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: const Text('사본 저장'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CadPainter extends CustomPainter {
  _CadPainter(this.picture, this.s, this.tx, this.ty, this.raster);
  final ui.Picture picture;
  final double s, tx, ty;
  final _Raster? raster;

  static final _imgPaint = Paint()..filterQuality = FilterQuality.low;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final r = raster;
    if (r != null) {
      // 떠 둔 그림을 지금 변환에 맞춰 옮기고 키운다 (뜰 때 화면 → 지금 화면)
      final k = s / r.s;
      canvas.translate(tx, ty);
      canvas.scale(k);
      canvas.translate(-r.tx, -r.ty);
      final img = r.image;
      canvas.drawImageRect(img, Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()), r.rect, _imgPaint);
    } else {
      canvas.translate(tx, ty);
      canvas.scale(s, -s);
      canvas.drawPicture(picture);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CadPainter old) =>
      old.picture != picture || old.s != s || old.tx != tx || old.ty != ty || old.raster != raster;
}
