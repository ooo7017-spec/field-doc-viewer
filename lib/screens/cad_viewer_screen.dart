import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cad/cad_loader.dart';
import '../cad/cad_render.dart';
import '../cad/dwv.dart';
import '../models/file_item.dart';
import '../services/nas_service.dart';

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
  _CadView(this.picture, this.bounds, this.fitBounds);
  final ui.Picture picture;
  final Rect bounds; // 그림 좌표 (y 위쪽)
  final Rect fitBounds; // 처음 보여줄 범위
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
  final Set<String> _hidden = {};

  // 화면 변환: 화면 = (x*s + tx, -y*s + ty)
  double _s = 1, _tx = 0, _ty = 0;
  Size _size = Size.zero;
  bool _fitPending = true;

  double _startS = 1;
  Offset _startFocal = Offset.zero;
  double _startTx = 0, _startTy = 0;

  @override
  void initState() {
    super.initState();
    _loadBackground();
    _load();
  }

  @override
  void dispose() {
    _renderer?.dispose();
    super.dispose();
  }

  Future<void> _loadBackground() async {
    final prefs = await SharedPreferences.getInstance();
    final dark = !(prefs.getBool(_kWhiteBg) ?? false);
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
      _view = _CadView(pic, Rect.fromLTWH(0, 0, b.width, b.height), main);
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
          Expanded(child: ColoredBox(color: bg, child: _body())),
          if (_doc != null && _layouts.isNotEmpty) _tabs(),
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
        _size = size;
        if (_fitPending) {
          _fitPending = false;
          _fit();
        }
      }
      return Listener(
        onPointerSignal: (e) {
          if (e is PointerScrollEvent) {
            _zoomAt(e.localPosition, e.scrollDelta.dy > 0 ? 1 / 1.2 : 1.2);
          }
        },
        child: GestureDetector(
          onDoubleTapDown: (d) => _startFocal = d.localPosition,
          onDoubleTap: () => _zoomAt(_startFocal, 2),
          onScaleStart: (d) {
            _startS = _s;
            _startFocal = d.localFocalPoint;
            _startTx = _tx;
            _startTy = _ty;
          },
          onScaleUpdate: (d) {
            final ns = (_startS * d.scale).clamp(1e-9, 1e9);
            final k = ns / _startS;
            setState(() {
              _s = ns;
              // 시작 초점 아래 점이 지금 초점 아래로 오게
              _tx = d.localFocalPoint.dx - (_startFocal.dx - _startTx) * k;
              _ty = d.localFocalPoint.dy - (_startFocal.dy - _startTy) * k;
            });
          },
          child: CustomPaint(
            size: size,
            painter: _CadPainter(v.picture, _s, _tx, _ty),
          ),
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
}

class _CadPainter extends CustomPainter {
  _CadPainter(this.picture, this.s, this.tx, this.ty);
  final ui.Picture picture;
  final double s, tx, ty;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(tx, ty);
    canvas.scale(s, -s);
    canvas.drawPicture(picture);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CadPainter old) => old.picture != picture || old.s != s || old.tx != tx || old.ty != ty;
}
