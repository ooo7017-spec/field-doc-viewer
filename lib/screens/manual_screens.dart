import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../models/file_item.dart';
import '../models/manual.dart';
import '../services/manual_library.dart';
import '../widgets/memo_images.dart';
import 'viewer_screen.dart';

const _muted = Color(0xFF5B6875);
const _mark = Color(0xFFFFE066);

/// 해설서 찾기. [pick] 이면 고른 글·그림을 [ManualClip] 으로 돌려준다 (메모에 넣기).
class ManualSearchScreen extends StatefulWidget {
  const ManualSearchScreen({super.key, this.pick = false, this.allowImages = true, this.initialQuery = ''});

  final bool pick;

  /// 그림을 넣을 수 있는 메모인지 (글자 메모는 글만)
  final bool allowImages;
  final String initialQuery;

  @override
  State<ManualSearchScreen> createState() => _ManualSearchScreenState();
}

class _ManualSearchScreenState extends State<ManualSearchScreen> {
  final _lib = ManualLibrary.instance;
  late final TextEditingController _q = TextEditingController(text: widget.initialQuery);
  List<ManualInfo> _all = [];
  List<ManualInfo> _active = [];
  String? _only; // 해설서 하나만 볼 때 그 id
  List<ManualHit> _hits = [];
  LoadedManual? _toc; // 검색어 없이 해설서 하나 고르면 목차
  bool _loading = true;
  bool _searching = false;
  Timer? _debounce;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final all = await _lib.installed();
    final active = await _lib.activeManuals();
    if (!mounted) return;
    setState(() {
      _all = all;
      _active = active;
      if (_only != null && !active.any((m) => m.id == _only)) _only = null;
      _loading = false;
    });
    await _run();
  }

  List<ManualInfo> get _scope => _only == null ? _active : _active.where((m) => m.id == _only).toList();

  void _onChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _run);
  }

  Future<void> _run() async {
    final q = _q.text.trim();
    final seq = ++_seq;
    if (q.isEmpty) {
      LoadedManual? toc;
      if (_scope.length == 1) toc = await _lib.open(_scope.first);
      if (!mounted || seq != _seq) return;
      setState(() {
        _hits = [];
        _toc = toc;
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    final hits = await _lib.search(q, _scope);
    if (!mounted || seq != _seq) return;
    setState(() {
      _hits = hits;
      _toc = null;
      _searching = false;
    });
  }

  Future<void> _openManage() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ManualManageScreen()));
    await _reload();
  }

  Future<void> _openSection(ManualInfo m, ManualSection s, {ManualFigure? fig}) async {
    final lm = await _lib.open(m);
    if (!mounted) return;
    final clip = await Navigator.of(context).push<ManualClip>(MaterialPageRoute(
      builder: (_) => ManualSectionScreen(
        manual: lm,
        section: s,
        query: _q.text,
        pick: widget.pick,
        allowImages: widget.allowImages,
        focusFigure: fig?.id,
      ),
    ));
    if (clip != null && mounted) Navigator.of(context).pop(clip);
  }

  Future<void> _pickEdition(String id) async {
    final eds = _all.where((m) => m.id == id).toList();
    final chosen = await showModalBottomSheet<ManualInfo>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('${eds.first.name} — 볼 판 고르기', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
          for (final m in eds)
            ListTile(
              leading: Icon(_lib.isActive(m) ? Icons.radio_button_checked : Icons.radio_button_off),
              title: Text('${m.edition}판'),
              subtitle: Text('절 ${m.sections}개 · 그림·표 ${m.figures}개${m.note.isEmpty ? '' : ' · ${m.note}'}'),
              onTap: () => Navigator.pop(ctx, m),
            ),
          const SizedBox(height: 12),
        ]),
      ),
    );
    if (chosen == null) return;
    await _lib.setActive(chosen);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final terms = _q.text.trim().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.pick ? '해설서에서 메모에 넣기' : '해설서 찾기'),
        actions: [
          IconButton(tooltip: '해설서 넣기 · 판 관리', icon: const Icon(Icons.library_books_outlined), onPressed: _openManage),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _all.isEmpty
              ? _empty()
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    child: TextField(
                      controller: _q,
                      autofocus: widget.initialQuery.isEmpty,
                      onChanged: _onChanged,
                      onSubmitted: (_) => _run(),
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: '예: 열관류율 외벽, 경사로 기울기, 우수재활용',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _q.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.clear),
                                onPressed: () {
                                  _q.clear();
                                  _run();
                                }),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 48,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      children: [
                        ChoiceChip(
                          label: const Text('전체'),
                          selected: _only == null,
                          onSelected: (_) {
                            setState(() => _only = null);
                            _run();
                          },
                        ),
                        for (final m in _active) ...[
                          const SizedBox(width: 6),
                          InputChip(
                            label: Text('${m.name} ${m.edition}'),
                            selected: _only == m.id,
                            showCheckmark: false,
                            onSelected: (_) {
                              setState(() => _only = _only == m.id ? null : m.id);
                              _run();
                            },
                            // 판이 여러 개면 ▾ 눌러 판 고르기
                            onDeleted: _all.where((x) => x.id == m.id).length > 1 ? () => _pickEdition(m.id) : null,
                            deleteIcon: const Icon(Icons.arrow_drop_down, size: 20),
                            deleteButtonTooltipMessage: '판 고르기',
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (_searching) const LinearProgressIndicator(minHeight: 2),
                  Expanded(child: _q.text.trim().isEmpty ? _tocOrHint() : _results(terms)),
                ]),
    );
  }

  Widget _empty() => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.menu_book_outlined, size: 56, color: _muted),
            const SizedBox(height: 12),
            const Text('아직 넣은 해설서가 없어요.', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            const Text('변환된 해설서 파일(.fdvman)을 넣으면\n낱말로 찾고 메모에 넣을 수 있어요.',
                textAlign: TextAlign.center, style: TextStyle(color: _muted, height: 1.5)),
            const SizedBox(height: 16),
            FilledButton.icon(onPressed: _openManage, icon: const Icon(Icons.add), label: const Text('해설서 넣기')),
          ]),
        ),
      );

  Widget _tocOrHint() {
    final toc = _toc;
    if (toc == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Text('찾을 낱말을 넣어 보세요. 띄어 쓴 낱말은 모두 들어 있는 곳만 찾아요.\n'
            '해설서 하나를 고르면 목차가 보여요.', style: TextStyle(color: _muted, height: 1.6)),
      );
    }
    return ListView.builder(
      itemCount: toc.sections.length,
      itemBuilder: (_, i) {
        final s = toc.sections[i];
        return ListTile(
          dense: s.level > 2,
          contentPadding: EdgeInsets.only(left: 12.0 + 14.0 * (s.level - 1).clamp(0, 4), right: 12),
          title: Text(s.heading.isEmpty ? '(앞부분)' : s.heading,
              style: TextStyle(fontWeight: s.level <= 1 ? FontWeight.w700 : FontWeight.w500)),
          trailing: Text('${s.page}쪽', style: const TextStyle(color: _muted, fontSize: 12)),
          onTap: () => _openSection(toc.info, s),
        );
      },
    );
  }

  Widget _results(List<String> terms) {
    if (_hits.isEmpty && !_searching) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Text('찾은 곳이 없어요. 낱말을 줄이거나 다르게 써 보세요.', style: TextStyle(color: _muted)),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: _hits.length + 1,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (_, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('${_hits.length}곳${_hits.length >= 200 ? ' 이상' : ''}',
                style: const TextStyle(color: _muted, fontSize: 13)),
          );
        }
        final h = _hits[i - 1];
        final s = h.section;
        return ListTile(
          onTap: () => _openSection(h.manual, s, fig: h.figure),
          title: Text(s.heading.isEmpty ? '(앞부분)' : s.heading, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              [h.manual.label, ...s.path, '${s.page}쪽'].join(' › '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: _muted),
            ),
            const SizedBox(height: 4),
            if (h.figure != null)
              Row(children: [
                Icon(h.figure!.kind == 'table' ? Icons.table_chart_outlined : Icons.image_outlined, size: 16, color: _muted),
                const SizedBox(width: 4),
                Expanded(child: Text(h.figure!.label, maxLines: 1, overflow: TextOverflow.ellipsis)),
              ])
            else
              Text.rich(highlight(h.snippet, terms), maxLines: 3, overflow: TextOverflow.ellipsis),
          ]),
        );
      },
    );
  }
}

/// [text] 안의 [terms] 를 노랗게 칠함 (띄어쓰기 달라도 찾음).
TextSpan highlight(String text, List<String> terms, {TextStyle? style}) {
  final ranges = <(int, int)>[];
  for (final t in terms) {
    final n = ManualLibrary.normalize(t);
    if (n.isEmpty) continue;
    for (final m in ManualLibrary.termRegExp(n).allMatches(text)) {
      if (m.end > m.start) ranges.add((m.start, m.end));
    }
  }
  if (ranges.isEmpty) return TextSpan(text: text, style: style);
  ranges.sort((a, b) => a.$1.compareTo(b.$1));
  final spans = <TextSpan>[];
  var at = 0;
  for (final (a, b) in ranges) {
    if (b <= at) continue;
    final s = a < at ? at : a;
    if (s > at) spans.add(TextSpan(text: text.substring(at, s)));
    spans.add(TextSpan(text: text.substring(s, b), style: const TextStyle(backgroundColor: _mark)));
    at = b;
  }
  if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
  return TextSpan(style: style, children: spans);
}

/// 절 하나 보기. 글·그림을 고르면 메모에 넣는다.
class ManualSectionScreen extends StatefulWidget {
  const ManualSectionScreen({
    super.key,
    required this.manual,
    required this.section,
    this.query = '',
    this.pick = false,
    this.allowImages = true,
    this.focusFigure,
  });

  final LoadedManual manual;
  final ManualSection section;
  final String query;
  final bool pick;
  final bool allowImages;
  final String? focusFigure;

  @override
  State<ManualSectionScreen> createState() => _ManualSectionScreenState();
}

class _ManualSectionScreenState extends State<ManualSectionScreen> {
  late ManualSection _s = widget.section;
  String _selected = '';
  final _figKeys = <String, GlobalKey>{};
  final _scroll = ScrollController();

  LoadedManual get _m => widget.manual;

  @override
  void initState() {
    super.initState();
    if (widget.focusFigure != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = _figKeys[widget.focusFigure]?.currentContext;
        if (ctx != null) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 300), alignment: 0.1);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _go(int delta) {
    final i = _s.index + delta;
    if (i < 0 || i >= _m.sections.length) return;
    setState(() {
      _s = _m.sections[i];
      _selected = '';
    });
    _scroll.jumpTo(0);
  }

  void _insertText(String text) => Navigator.of(context).pop(ManualClip(text: text, ref: _m.refOf(_s)));

  /// 그림 넣기: 그림과 함께 메모에 들어갈 글을 고른 뒤 넣는다.
  Future<void> _insertFigure(ManualFigure f) async {
    final selected = _selected;
    final c = TextEditingController(text: _s.heading);
    final choices = <(String, String)>[
      if (_s.heading.isNotEmpty) ('절 제목', _s.heading),
      if (f.caption.isNotEmpty) ('그림 설명', f.caption),
      if (selected.isNotEmpty) ('고른 글', selected),
      if (f.table.isNotEmpty) ('표 내용', f.table),
    ];
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('그림과 함께 넣을 글'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (widget.allowImages)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 160),
                    child: StoredImage(_m.figPath(f)),
                  ),
                const SizedBox(height: 10),
                Wrap(spacing: 6, runSpacing: 4, children: [
                  for (final (label, value) in choices)
                    ActionChip(
                      label: Text(label),
                      onPressed: () => setState(() {
                        final cur = c.text.trim();
                        // 같은 글이 이미 있으면 그대로, 비어 있으면 바꿔 넣고, 아니면 아래에 붙임
                        if (cur.contains(value)) return;
                        c.text = cur.isEmpty ? value : '$cur\n$value';
                      }),
                    ),
                  ActionChip(label: const Text('글 지우기'), onPressed: () => setState(c.clear)),
                ]),
                const SizedBox(height: 8),
                TextField(
                  controller: c,
                  minLines: 2,
                  maxLines: 6,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: '비워 두면 그림만 들어가요',
                  ),
                ),
                const SizedBox(height: 6),
                Text('출처(${_m.info.name}(${_m.info.edition}) · ${f.page}쪽)는 메모 오른쪽 아래에 작게 붙어요.',
                    style: const TextStyle(fontSize: 12, color: _muted)),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
            FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('넣기')),
          ],
        ),
      ),
    );
    if (text == null || !mounted) return;
    Navigator.of(context).pop(ManualClip(
      text: text,
      ref: _m.refOf(_s, page: f.page, pdfPage: f.pdfPage > 0 ? f.pdfPage : null),
      imagePath: widget.allowImages ? _m.figPath(f) : null,
    ));
  }

  Future<void> _openOriginal() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ViewerScreen(
        document: OpenedDocument(localPath: _m.pdfPath, displayName: '${_m.info.label}.pdf'),
        initialPage: _s.pdfPage,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final terms = widget.query.trim().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final body = <Widget>[];
    // 본문을 그림 표시(⟦fig:…⟧) 기준으로 나눠 글·그림 차례로
    final parts = _s.text.split(RegExp(r'\n?⟦fig:([^⟧]+)⟧\n?'));
    final ids = ManualSection.figMark.allMatches(_s.text).map((m) => m.group(1)!).toList();
    for (var i = 0; i < parts.length; i++) {
      final t = parts[i].trim();
      if (t.isNotEmpty) {
        body.add(Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text.rich(highlight(t, terms), style: const TextStyle(fontSize: 16.5, height: 1.65)),
        ));
      }
      if (i < ids.length) {
        final f = _m.figById[ids[i]];
        if (f != null) body.add(_figure(f, terms));
      }
    }
    if (body.isEmpty) {
      body.add(const Text('이 절에는 본문이 없어요 (아래 절로 넘어가 보세요).', style: TextStyle(color: _muted)));
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(_s.heading.isEmpty ? _m.info.label : _s.heading, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (_m.info.hasPdf)
            IconButton(tooltip: '원문 쪽 보기', icon: const Icon(Icons.picture_as_pdf_outlined), onPressed: _openOriginal),
          IconButton(tooltip: '앞 절', icon: const Icon(Icons.chevron_left), onPressed: _s.index > 0 ? () => _go(-1) : null),
          IconButton(
              tooltip: '다음 절',
              icon: const Icon(Icons.chevron_right),
              onPressed: _s.index + 1 < _m.sections.length ? () => _go(1) : null),
        ],
      ),
      body: SelectionArea(
        onSelectionChanged: (c) => setState(() => _selected = c?.plainText.trim() ?? ''),
        child: ListView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 120),
          children: [
            Text([_m.info.label, ..._s.path].join(' › '), style: const TextStyle(color: _muted, fontSize: 13)),
            const SizedBox(height: 6),
            Text(_s.heading, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800, height: 1.35)),
            Text('${_s.page}쪽', style: const TextStyle(color: _muted, fontSize: 13)),
            const Divider(height: 24),
            ...body,
          ],
        ),
      ),
      bottomNavigationBar: widget.pick
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _s.plainText.isEmpty ? null : () => _insertText(_s.plainText),
                      icon: const Icon(Icons.notes),
                      label: const Text('이 절 글 모두 넣기'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _selected.isEmpty ? null : () => _insertText(_selected),
                      icon: const Icon(Icons.text_fields),
                      label: Text(_selected.isEmpty ? '글을 골라 주세요' : '고른 글 넣기'),
                    ),
                  ),
                ]),
              ),
            )
          : null,
    );
  }

  Widget _figure(ManualFigure f, List<String> terms) {
    final key = _figKeys.putIfAbsent(f.id, GlobalKey.new);
    final focused = f.id == widget.focusFigure;
    return Container(
      key: key,
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        border: Border.all(color: focused ? const Color(0xFFFFB300) : const Color(0xFFD5DBE1), width: focused ? 2 : 1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        GestureDetector(
          onTap: () => showImageFull(context, _m.figPath(f), caption: f.label),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: StoredImage(_m.figPath(f)),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 4, 4),
          child: Row(children: [
            Icon(f.kind == 'table' ? Icons.table_chart_outlined : Icons.image_outlined, size: 18, color: _muted),
            const SizedBox(width: 6),
            Expanded(child: Text.rich(highlight(f.label, terms), style: const TextStyle(fontSize: 14))),
            if (widget.pick)
              TextButton.icon(
                onPressed: () => _insertFigure(f),
                icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                label: Text(widget.allowImages ? '그림 넣기' : '설명 넣기'),
              ),
          ]),
        ),
      ]),
    );
  }
}

/// 해설서 넣기·지우기·판 고르기.
class ManualManageScreen extends StatefulWidget {
  const ManualManageScreen({super.key});

  @override
  State<ManualManageScreen> createState() => _ManualManageScreenState();
}

class _ManualManageScreenState extends State<ManualManageScreen> {
  final _lib = ManualLibrary.instance;
  List<ManualInfo> _all = [];
  bool _busy = false;
  String? _msg;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final all = await _lib.installed();
    if (mounted) setState(() => _all = all);
  }

  Future<void> _import() async {
    final picked = await FilePicker.pickFiles(type: FileType.any);
    if (picked.isEmpty || !mounted) return;
    setState(() {
      _busy = true;
      _msg = null;
    });
    final done = <String>[], failed = <String>[];
    for (final f in picked) {
      try {
        final info = await _lib.importPack(await f.xFile.readAsBytes());
        done.add(info.label);
      } catch (e) {
        failed.add('${f.name}: ${e is FormatException ? e.message : e}');
      }
    }
    await _reload();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _msg = [
        if (done.isNotEmpty) '넣었어요: ${done.join(', ')}',
        if (failed.isNotEmpty) '못 넣었어요:\n${failed.join('\n')}',
      ].join('\n\n');
    });
  }

  Future<void> _remove(ManualInfo m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('해설서 지우기'),
        content: Text('${m.label} 을(를) 이 기기에서 지울까요?\n메모에 이미 넣은 글·그림은 그대로 남아요.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('취소')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('지우기')),
        ],
      ),
    );
    if (ok != true) return;
    await _lib.remove(m);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final ids = <String>{for (final m in _all) m.id}.toList();
    return Scaffold(
      appBar: AppBar(title: const Text('해설서 넣기 · 판 관리')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            '변환된 해설서 파일(.fdvman)을 넣어요. 같은 해설서의 다른 판(예: 2023, 2024)을 함께 넣어 두고 '
            '볼 판을 고를 수 있어요.',
            style: TextStyle(color: _muted, height: 1.5),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _import,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.add),
            label: Text(_busy ? '넣는 중…' : '해설서 파일 넣기'),
          ),
          if (_msg != null && _msg!.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(_msg!, style: const TextStyle(height: 1.5)),
          ],
          const SizedBox(height: 20),
          for (final id in ids) ...[
            Text(_all.firstWhere((m) => m.id == id).name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            for (final m in _all.where((m) => m.id == id))
              Card(
                child: ListTile(
                  leading: IconButton(
                    tooltip: '이 판으로 보기',
                    icon: Icon(_lib.isActive(m) ? Icons.radio_button_checked : Icons.radio_button_off),
                    onPressed: () async {
                      await _lib.setActive(m);
                      await _reload();
                    },
                  ),
                  title: Text('${m.edition}판${_lib.isActive(m) ? ' (보는 중)' : ''}'),
                  subtitle: Text('절 ${m.sections}개 · 그림·표 ${m.figures}개 · ${m.pages}쪽'
                      '${m.note.isEmpty ? '' : '\n${m.note}'}'),
                  trailing: IconButton(tooltip: '지우기', icon: const Icon(Icons.delete_outline), onPressed: () => _remove(m)),
                ),
              ),
            const SizedBox(height: 16),
          ],
        ],
      ),
    );
  }
}

/// 메모에 달린 해설서 출처를 눌렀을 때: 원문이 있으면 그 쪽, 없으면 그 절을 연다.
Future<void> openManualRef(BuildContext context, ManualRef r) async {
  final lib = ManualLibrary.instance;
  final info = await lib.findForRef(r);
  if (!context.mounted) return;
  if (info == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${r.name}(${r.edition}) 해설서가 이 기기에 없어요. 해설서 찾기 → 해설서 넣기에서 넣어 주세요.')),
    );
    return;
  }
  final lm = await lib.open(info);
  if (!context.mounted) return;
  if (info.hasPdf && info.edition == r.edition) {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ViewerScreen(
        document: OpenedDocument(localPath: lm.pdfPath, displayName: '${info.label}.pdf'),
        initialPage: r.pdfPage,
      ),
    ));
    return;
  }
  // 원문이 없는 가벼운판이거나 다른 판이면: 같은 절(번호·제목이 같은 것)을 찾아 보여줌
  final sec = lm.sections.where((s) => s.heading == r.heading).firstOrNull ??
      (r.section < lm.sections.length && info.edition == r.edition ? lm.sections[r.section] : null);
  if (sec == null) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('${info.label}에서 "${r.heading}" 을(를) 찾지 못했어요.')));
    return;
  }
  await Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => ManualSectionScreen(manual: lm, section: sec),
  ));
}

/// 메모 오른쪽 아래에 작게 붙는 해설서 출처 (누르면 그 쪽 열기).
class ManualRefLinks extends StatelessWidget {
  const ManualRefLinks({super.key, required this.refs});

  final List<ManualRef> refs;

  @override
  Widget build(BuildContext context) {
    if (refs.isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerRight,
      child: Wrap(alignment: WrapAlignment.end, spacing: 8, children: [
        for (final r in refs)
          InkWell(
            onTap: () => openManualRef(context, r),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '※ ${r.label}',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: Color(0xFF3D5A80),
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
      ]),
    );
  }
}
