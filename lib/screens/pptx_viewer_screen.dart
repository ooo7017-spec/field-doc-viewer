import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'office_password.dart';
import '../models/file_item.dart';
import '../services/hwp/hwp_doc.dart';
import '../services/local_fs.dart';
import '../services/pptx_reader.dart';
import '../widgets/wheel_pan.dart';
import '../widgets/share_button.dart';

/// 파워포인트(.pptx) 보기: 슬라이드를 위에서 아래로 이어서 보여주고, 두 손가락으로 확대한다.
class PptxViewerScreen extends StatefulWidget {
  const PptxViewerScreen({super.key, required this.document});
  final OpenedDocument document;

  @override
  State<PptxViewerScreen> createState() => _PptxViewerScreenState();
}

class _PptxViewerScreenState extends State<PptxViewerScreen> {
  PptxDeck? _deck;
  String? _error;
  final _ctrl = TransformationController();
  double? _fitFor;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final raw = await LocalFs.readBytes(widget.document.localPath);
      if (!mounted) return;
      final bytes = await unlockOfficeFile(context, raw, widget.document.displayName);
      if (bytes == null) {
        if (mounted) setState(() => _error = officePasswordCancelled);
        return;
      }
      final deck = await compute(PptxReader.parse, bytes);
      if (mounted) setState(() => _deck = deck);
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '파워포인트 파일을 읽을 수 없어요.\n$e');
    }
  }

  static const _gap = 16.0;

  @override
  Widget build(BuildContext context) {
    final d = _deck;
    return Scaffold(
      backgroundColor: const Color(0xFFE9ECEF),
      appBar: AppBar(
        title: Text(widget.document.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          ShareButton(document: widget.document),
          if (d != null)
            IconButton(tooltip: '폭 맞춤', onPressed: () => setState(() => _fitFor = null), icon: const Icon(Icons.fit_screen_outlined)),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: _error != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
            : d == null
                ? const Center(child: CircularProgressIndicator())
                : LayoutBuilder(builder: (context, box) {
                    if (_fitFor != box.maxWidth) {
                      final s = (box.maxWidth - 24) / (d.width + _gap * 2);
                      _ctrl.value = Matrix4.identity()
                        ..translateByDouble(12, 12, 0, 1)
                        ..scaleByDouble(s, s, 1, 1);
                      _fitFor = box.maxWidth;
                    }
                    return InteractiveViewer(
                      transformationController: _ctrl,
                      constrained: false,
                      minScale: 0.1,
                      maxScale: 8,
                      scaleFactor: double.infinity, // 휠은 확대 대신 이동 (WheelPan)
                      boundaryMargin: const EdgeInsets.all(400),
                      child: WheelPan(
                        controller: _ctrl,
                        child: Padding(
                          padding: const EdgeInsets.all(_gap),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < d.slides.length; i++) ...[
                                _SlideView(deck: d, slide: d.slides[i]),
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                  child: Text('${i + 1} / ${d.slides.length}', style: const TextStyle(fontSize: 12, color: Color(0xFF5B6875))),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
      ),
    );
  }
}

class _SlideView extends StatelessWidget {
  const _SlideView({required this.deck, required this.slide});
  final PptxDeck deck;
  final PptxSlide slide;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: deck.width,
      height: deck.height,
      decoration: BoxDecoration(
        color: Color(slide.background),
        boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 6)],
      ),
      child: ClipRect(
        child: Stack(children: [for (final s in slide.shapes) _shape(s)]),
      ),
    );
  }

  Widget _shape(PptxShape s) {
    Widget child;
    if (s.isImage) {
      child = s.image == null
          ? const ColoredBox(color: Color(0xFFF1F3F5))
          : Image.memory(s.image!, fit: BoxFit.fill, gaplessPlayback: true, errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFFF1F3F5)));
    } else {
      child = Container(
        decoration: BoxDecoration(
          color: s.fill != null ? Color(s.fill!) : null,
          border: s.line != null ? Border.all(color: Color(s.line!), width: 0.75) : null,
        ),
        padding: EdgeInsets.fromLTRB(s.insets[0], s.insets[2], s.insets[1], s.insets[3]),
        child: ClipRect(
          child: OverflowBox(
            alignment: switch (s.anchor) {
              1 => Alignment.center,
              2 => Alignment.bottomCenter,
              _ => Alignment.topCenter,
            },
            minHeight: 0,
            maxHeight: double.infinity,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final p in s.paragraphs) _para(p)],
            ),
          ),
        ),
      );
    }
    return Positioned(left: s.x, top: s.y, width: s.w, height: s.h, child: child);
  }

  Widget _para(PptxPara p) {
    return Padding(
      padding: EdgeInsets.only(left: p.indent, top: p.spaceBefore),
      child: Text.rich(
        TextSpan(children: [
          for (final r in p.runs)
            TextSpan(
              text: r.text.isEmpty ? ' ' : r.text,
              style: TextStyle(
                fontSize: r.size,
                fontWeight: r.bold ? FontWeight.w700 : FontWeight.w400,
                fontStyle: r.italic ? FontStyle.italic : FontStyle.normal,
                decoration: r.underline ? TextDecoration.underline : null,
                color: Color(r.color),
              ),
            ),
        ]),
        textAlign: switch (p.align) {
          HwpAlign.center => TextAlign.center,
          HwpAlign.right => TextAlign.right,
          HwpAlign.justify => TextAlign.justify,
          HwpAlign.left => TextAlign.left,
        },
        textScaler: TextScaler.noScaling,
        style: TextStyle(height: p.lineHeight, fontSize: p.runs.isEmpty ? 18 : p.runs.first.size),
      ),
    );
  }
}
