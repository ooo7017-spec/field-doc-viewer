import 'dart:async';
import 'dart:convert';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../models/file_item.dart';
import '../services/app_state.dart';
import '../services/file_drop.dart';
import '../services/incoming_files.dart';
import '../services/local_fs.dart';
import '../services/nas_service.dart';
import '../widgets/doc_pane.dart';
import 'backup_screen.dart';
import 'manual_screens.dart';
import 'nas_settings_screen.dart';
import 'open_helper.dart';
import 'split_screen.dart';

enum _Source { nas, device }

/// 첫 화면: NAS와 내 기기 파일을 고른다.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.inSplit = false});

  /// 화면 나눠 보기의 한 칸 안에 들어간 파일 목록
  final bool inSplit;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  // 웹(아이폰)은 NAS를 아직 연결하지 않았으면 기기 파일부터 (NAS는 이 사이트의 중계를 거쳐 연결)
  // 마지막에 보던 탭 (새로고침해도 그대로). 처음이면 웹은 NAS를 아직 연결하지 않았을 때 기기 파일부터
  _Source _source = switch (AppState.instance.store.uiString('home.source')) {
    'nas' => _Source.nas,
    'device' => _Source.device,
    _ => LocalFs.isWeb && AppState.instance.nas.value == null ? _Source.device : _Source.nas,
  };

  void _setSource(_Source s) {
    setState(() => _source = s);
    AppState.instance.store.setUiString('home.source', s.name);
  }

  @override
  void initState() {
    super.initState();
    // 나눠 보기 칸 안의 목록은 받은 파일·끌어다 놓기를 맡지 않는다 (원래 첫 화면이 맡음)
    if (widget.inSplit) return;
    // 카톡·메일에서 "다음 앱으로 열기"로 받은 파일
    WidgetsBinding.instance.addPostFrameCallback((_) {
      IncomingFiles.listen((path) {
        if (mounted) OpenHelper.openIncoming(context, path);
      });
    });
    // PC 브라우저: 바탕화면·탐색기에서 파일을 끌어다 놓으면 연다
    if (LocalFs.isWeb) {
      FileDrop.listen(
        onHover: (on) {
          if (mounted) setState(() => _dragging = on);
        },
        onFiles: (files) async {
          if (!mounted) return;
          await OpenHelper.openFiles(context, files);
          if (mounted) setState(() {});
        },
      );
    }
  }

  /// 파일을 창 위로 끌고 있는 중
  bool _dragging = false;

  Widget _dropOverlay() {
    return IgnorePointer(
      child: Material(
        color: const Color(0xE61F5FD1),
        child: Container(
          margin: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white, width: 3),
          ),
          alignment: Alignment.center,
          child: const Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.file_download_outlined, size: 64, color: Colors.white),
            SizedBox(height: 16),
            Text('여기에 놓으면 바로 열려요',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: Colors.white)),
            SizedBox(height: 8),
            Text('도면 · PDF · 한글 · 엑셀 · 워드 · 파워포인트 · 사진',
                style: TextStyle(fontSize: 14, color: Color(0xFFDCE6F8))),
          ]),
        ),
      ),
    );
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const NasSettingsScreen()),
    );
    setState(() {});
  }

  Future<void> _openManuals() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ManualSearchScreen()));
  }

  Future<void> _openBackup() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BackupScreen()));
    if (mounted) setState(() {});
  }

  Widget _sourceBody() => _source == _Source.nas
      ? ValueListenableBuilder<NasService?>(
          valueListenable: AppState.instance.nas,
          builder: (_, nas, _) => nas == null
              ? _NasEmpty(onSetup: _openSettings)
              : _NasBrowser(key: ValueKey(nas), nas: nas),
        )
      : const _DeviceTab();

  @override
  Widget build(BuildContext context) {
    final page = _page(context);
    if (!_dragging) return page;
    return Stack(fit: StackFit.expand, children: [page, _dropOverlay()]);
  }

  Widget _page(BuildContext context) {
    // PC·태블릿 가로 브라우저: 왼쪽 파일 목록 + 오른쪽 큰 보기 칸
    if (widget.inSplit) return _splitPage(context);
    if (DocPane.isWide(context)) {
      return _WideHome(
        source: _source,
        onSource: _setSource,
        onSettings: _openSettings,
        onBackup: _openBackup,
        onSplit: () => SplitScreen.open(context),
        body: _sourceBody(),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: LocalFs.isWeb
            ? const Text('EcoViewer', style: TextStyle(fontWeight: FontWeight.w700))
            : Image.asset(
                'assets/brand/logo_horizontal.png',
                height: 32,
                semanticLabel: 'ecoviewer',
                errorBuilder: (_, _, _) => const Text('ecoviewer', style: TextStyle(fontWeight: FontWeight.w700)),
              ),
        actions: [
          IconButton(
            tooltip: '해설서 찾기',
            icon: const Icon(Icons.menu_book_outlined),
            onPressed: _openManuals,
          ),
          IconButton(
            tooltip: '화면 나누기 (두 문서 같이 보기)',
            icon: const Icon(Icons.vertical_split_outlined),
            onPressed: () => SplitScreen.open(context),
          ),
          if (LocalFs.isWeb)
            IconButton(
              tooltip: '백업 · 이사',
              icon: const Icon(Icons.move_up_outlined),
              onPressed: _openBackup,
            ),
          IconButton(
            tooltip: 'NAS 설정',
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
          const SizedBox(width: 8),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<_Source>(
                segments: const [
                  ButtonSegment(value: _Source.nas, label: Text('사무실 NAS'), icon: Icon(Icons.dns_outlined)),
                  ButtonSegment(value: _Source.device, label: Text('내 기기'), icon: Icon(Icons.tablet_android_outlined)),
                ],
                selected: {_source},
                onSelectionChanged: (s) => _setSource(s.first),
              ),
            ),
          ),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: _sourceBody(),
          ),
        ),
      ),
    );
  }
}

extension on _HomeScreenState {
  /// 나눠 보기 칸 안의 파일 목록: 칸이 작으니 제목줄을 낮게, 출처 고르기만
  Widget _splitPage(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 0,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(56),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<_Source>(
                showSelectedIcon: false,
                segments: [
                  const ButtonSegment(value: _Source.nas, label: Text('사무실 NAS'), icon: Icon(Icons.dns_outlined, size: 18)),
                  ButtonSegment(
                      value: _Source.device,
                      label: Text(LocalFs.isWeb ? '내 PC·기기' : '내 기기'),
                      icon: const Icon(Icons.tablet_android_outlined, size: 18)),
                ],
                selected: {_source},
                onSelectionChanged: (s) => _setSource(s.first),
              ),
            ),
          ),
        ),
      ),
      body: SafeArea(top: false, child: _sourceBody()),
    );
  }
}

class _NasEmpty extends StatelessWidget {
  const _NasEmpty({required this.onSetup});
  final VoidCallback onSetup;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.dns_outlined, size: 56, color: Color(0xFF8A96A3)),
            const SizedBox(height: 16),
            const Text('아직 NAS가 연결되지 않았어요', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            const Text('NAS 주소와 계정을 한 번만 입력하면 다음부터 바로 열려요.', textAlign: TextAlign.center),
            const SizedBox(height: 24),
            FilledButton.icon(onPressed: onSetup, icon: const Icon(Icons.link), label: const Text('NAS 연결하기')),
          ],
        ),
      ),
    );
  }
}

/// NAS 폴더 탐색.
class _NasBrowser extends StatefulWidget {
  const _NasBrowser({super.key, required this.nas});
  final NasService nas;

  @override
  State<_NasBrowser> createState() => _NasBrowserState();
}

class _NasBrowserState extends State<_NasBrowser> {
  String _dir = '/';
  List<RemoteEntry>? _entries;
  String? _error;
  bool _loading = false;
  final _scroll = ScrollController();
  Timer? _saveScroll;

  /// 지나온 폴더 (뒤로 버튼) / 뒤로 갔다가 다시 갈 폴더 (앞으로 버튼).
  /// 아이패드(웹)는 기기 뒤로 버튼이 없어 목록 위 버튼으로 폴더를 오간다.
  final List<String> _back = [];
  final List<String> _forward = [];

  /// 폴더마다 내려 본 위치 (같은 창 안에서 폴더를 오갈 때)
  static final Map<String, double> _offsets = {};

  /// 새로고침·설정 다녀와도 보던 폴더와 위치를 이어서 보여주려고 NAS 주소별로 기억한다
  String get _key => 'nas.view:${widget.nas.settings.url}';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    var dir = '/';
    try {
      final saved = jsonDecode(AppState.instance.store.uiString(_key) ?? '{}') as Map<String, dynamic>;
      dir = saved['dir'] as String? ?? '/';
      final off = (saved['offset'] as num?)?.toDouble();
      if (off != null) _offsets[dir] = off;
    } catch (_) {}
    _load(dir, fallbackToRoot: true, record: false);
  }

  @override
  void dispose() {
    _saveScroll?.cancel();
    _remember();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    _offsets[_dir] = _scroll.offset;
    _saveScroll?.cancel();
    _saveScroll = Timer(const Duration(milliseconds: 400), _remember);
  }

  void _remember() {
    AppState.instance.store.setUiString(_key, jsonEncode({'dir': _dir, 'offset': _offsets[_dir] ?? 0}));
  }

  /// [record]: 다른 폴더로 옮겨 가면 지금 폴더를 '뒤로' 기록에 넣고 '앞으로' 기록은 비운다.
  /// 뒤로·앞으로 버튼은 기록을 직접 옮기므로 false로 부른다.
  Future<bool> _load(String dir, {bool fallbackToRoot = false, bool record = true}) async {
    if (_scroll.hasClients) _offsets[_dir] = _scroll.offset;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.nas.list(dir);
      if (!mounted) return false;
      setState(() {
        if (record && dir != _dir) {
          _back.add(_dir);
          _forward.clear();
        }
        _dir = dir;
        _entries = list;
      });
      _remember();
      // 이 폴더에서 보던 위치로
      final off = _offsets[dir] ?? 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scroll.hasClients) return;
        _scroll.jumpTo(off.clamp(0, _scroll.position.maxScrollExtent));
      });
      return true;
    } catch (e) {
      if (!mounted) return false;
      // 기억해 둔 폴더가 없어졌으면 맨 위에서 다시
      if (fallbackToRoot && dir != '/') {
        _loading = false;
        return _load('/', record: false);
      }
      setState(() => _error = e.toString());
      return false;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<(String, String)> get _crumbs {
    final parts = _dir.split('/').where((s) => s.isNotEmpty).toList();
    final out = <(String, String)>[('NAS', '/')];
    var acc = '';
    for (final part in parts) {
      acc = '$acc/$part';
      out.add((part, '$acc/'));
    }
    return out;
  }

  String get _parent {
    final segs = _dir.split('/').where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) return '/';
    segs.removeLast();
    return segs.isEmpty ? '/' : '/${segs.join('/')}/';
  }

  /// 뒤로: 바로 전에 보던 폴더로
  Future<void> _goBack() async {
    if (_back.isEmpty || _loading) return;
    final from = _dir;
    final to = _back.last;
    if (await _load(to, record: false)) {
      setState(() {
        _back.removeLast();
        _forward.add(from);
      });
    }
  }

  /// 앞으로: 뒤로 가기 전에 보던 폴더로
  Future<void> _goForward() async {
    if (_forward.isEmpty || _loading) return;
    final from = _dir;
    final to = _forward.last;
    if (await _load(to, record: false)) {
      setState(() {
        _forward.removeLast();
        _back.add(from);
      });
    }
  }

  /// 목록 위 폴더 이동 버튼 (뒤로 · 앞으로 · 위 폴더)
  Widget _navButtons() {
    Widget btn(IconData icon, String tip, VoidCallback? onTap) => IconButton(
          tooltip: tip,
          onPressed: onTap,
          icon: Icon(icon, size: 22),
          visualDensity: VisualDensity.compact,
          color: const Color(0xFF1F5FD1),
          disabledColor: const Color(0xFFC2CAD3),
        );
    return Row(mainAxisSize: MainAxisSize.min, children: [
      btn(Icons.arrow_back, '뒤로 (전에 보던 폴더)', _back.isEmpty ? null : _goBack),
      btn(Icons.arrow_forward, '앞으로', _forward.isEmpty ? null : _goForward),
      btn(Icons.arrow_upward, '위 폴더', _dir == '/' ? null : () => _load(_parent)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final crumbs = _crumbs;
    // 뒤로 버튼: 폴더 안이면 한 칸 위 폴더로, 맨 위에서만 앱 나가기
    return PopScope(
      canPop: _dir == '/',
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _load(_parent);
      },
      child: _content(crumbs),
    );
  }

  Widget _content(List<(String, String)> crumbs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(children: [
            const Icon(Icons.circle, size: 10, color: Color(0xFF1E8E5A)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '연결됨 · ${Uri.tryParse(widget.nas.settings.url)?.host ?? widget.nas.settings.url}',
                style: const TextStyle(fontSize: 13, color: Color(0xFF3D4A57)),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ]),
        ),
        SizedBox(
          height: 48,
          child: Row(children: [
            Padding(padding: const EdgeInsets.only(left: 4), child: _navButtons()),
            Container(width: 1, height: 24, color: const Color(0xFFDDE3EA)),
            Expanded(child: _crumbList(crumbs)),
          ]),
        ),
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        Expanded(child: _body()),
      ],
    );
  }

  /// 경로 (NAS > 폴더 > 폴더)
  Widget _crumbList(List<(String, String)> crumbs) => ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            scrollDirection: Axis.horizontal,
            itemCount: crumbs.length,
            separatorBuilder: (_, _) => const Center(child: Icon(Icons.chevron_right, size: 18, color: Color(0xFF8A96A3))),
            itemBuilder: (_, i) => TextButton(
              onPressed: i == crumbs.length - 1 ? null : () => _load(crumbs[i].$2),
              child: Text(crumbs[i].$1),
            ),
          );

  Widget _body() {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: () => _load(_dir), child: const Text('다시 시도')),
          ]),
        ),
      );
    }
    final entries = _entries;
    if (entries == null) return const SizedBox.shrink();
    if (entries.isEmpty) return const Center(child: Text('빈 폴더예요'));
    return RefreshIndicator(
      onRefresh: () => _load(_dir),
      child: ListView.separated(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        itemCount: entries.length,
        separatorBuilder: (_, _) => SizedBox(height: DocPane.isWide(context) ? 2 : 6),
        itemBuilder: (_, i) {
          final e = entries[i];
          return _FileTile(
            id: e.isDir ? null : e.path,
            name: e.name,
            kind: e.isDir ? null : e.kind,
            meta: e.isDir ? '폴더' : _meta(e.size, e.modified),
            onTap: () => e.isDir
                ? _load(e.path.endsWith('/') ? e.path : '${e.path}/')
                : OpenHelper.openNas(context, widget.nas, e, entries),
          );
        },
      ),
    );
  }
}

String _meta(int? size, DateTime? modified) {
  final parts = <String>[];
  if (size != null) {
    parts.add(size > 1024 * 1024
        ? '${(size / 1024 / 1024).toStringAsFixed(1)}MB'
        : '${(size / 1024).ceil()}KB');
  }
  if (modified != null) parts.add(DateFormat('yyyy.MM.dd HH:mm').format(modified.toLocal()));
  return parts.join(' · ');
}

/// 기기 파일 + 최근 파일.
class _DeviceTab extends StatefulWidget {
  const _DeviceTab();

  @override
  State<_DeviceTab> createState() => _DeviceTabState();
}

class _DeviceTabState extends State<_DeviceTab> {
  @override
  Widget build(BuildContext context) {
    // 넓은 화면에서는 오른쪽 칸에 파일이 열릴 때마다 최근 목록을 새로 그린다
    return ValueListenableBuilder<String?>(
      valueListenable: DocPane.current,
      builder: (context, _, _) => _list(context),
    );
  }

  Widget _list(BuildContext context) {
    final wide = DocPane.isWide(context);
    final recent = AppState.instance.store.recent();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        FilledButton.icon(
          onPressed: () async {
            await OpenHelper.pickFromDevice(context);
            if (mounted) setState(() {});
          },
          icon: const Icon(Icons.folder_open),
          label: Text(wide
              ? '내 PC에서 파일 열기'
              : LocalFs.isWeb
                  ? '파일 열기 (도면 · PDF · 한글 · 오피스 · 사진)'
                  : '기기에서 파일 열기 (PDF · 한글 · 오피스 · 사진)'),
        ),
        if (wide) ...[
          const SizedBox(height: 10),
          const Text(
            '도면 · PDF · 한글 · 엑셀 · 워드 · 파워포인트 · 사진\n파일을 이 창에 끌어다 놓아도 열려요.\n외부참조가 있는 도면은 도면과 참조 파일을 함께 고르거나 끌어다 놓으세요.',
            style: TextStyle(fontSize: 12.5, height: 1.5, color: Color(0xFF5B6875)),
          ),
        ] else if (LocalFs.isWeb) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: const Color(0xFFEEF3FC), borderRadius: BorderRadius.circular(10)),
            child: const Text(
              '• 사무실 NAS: 위 \'사무실 NAS\' 탭에서 NAS 주소를 한 번 넣으면 바로 열 수 있어요. 아이폰 \'파일\' 앱에 연결한 NAS에서 골라도 돼요.\n'
              '• 외부참조가 있는 도면: 도면과 외부참조 파일을 함께 골라 주세요 (\'선택\'으로 여러 개).\n'
              '• 사파리 공유 버튼 → \'홈 화면에 추가\'를 하면 앱처럼 쓸 수 있어요.',
              style: TextStyle(fontSize: 13, height: 1.5),
            ),
          ),
        ],
        SizedBox(height: wide ? 20 : 24),
        const Text('최근 연 파일', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        if (recent.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text('아직 연 파일이 없어요.', style: TextStyle(color: Color(0xFF5B6875))),
          ),
        for (final d in recent) ...[
          _FileTile(
            id: d.remotePath ?? d.localPath,
            name: d.displayName,
            kind: kindOf(d.displayName),
            meta: d.fromNas ? 'NAS · ${p.posix.dirname(d.remotePath!)}' : '내 기기',
            onTap: () async {
              await OpenHelper.openRecent(context, d);
              if (mounted) setState(() {});
            },
          ),
          SizedBox(height: wide ? 2 : 6),
        ],
      ],
    );
  }
}

class _FileTile extends StatelessWidget {
  const _FileTile({this.id, required this.name, required this.kind, required this.meta, required this.onTap});

  /// 오른쪽 칸에 열린 파일과 같으면 강조 (넓은 화면)
  final String? id;
  final String name;
  final DocKind? kind; // null이면 폴더
  final String meta;
  final VoidCallback onTap;

  static const _colors = {
    DocKind.pdf: Color(0xFFC4321F),
    DocKind.dwg: Color(0xFF1F5FD1),
    DocKind.excel: Color(0xFF1E7A4C),
    DocKind.hwp: Color(0xFF0E7C86),
    DocKind.ppt: Color(0xFFC45A12),
    DocKind.word: Color(0xFF2B579A),
    DocKind.image: Color(0xFF6B4FBB),
    DocKind.text: Color(0xFF495057),
    DocKind.other: Color(0xFF5B6875),
  };

  Widget _badge(double size) {
    final k = kind;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: k == null ? const Color(0xFFEDF0F3) : _colors[k],
        borderRadius: BorderRadius.circular(size < 40 ? 8 : 10),
      ),
      child: k == null
          ? Icon(Icons.folder, color: const Color(0xFFE0A100), size: size < 40 ? 19 : null)
          : Text(kindLabel(k),
              style: TextStyle(color: Colors.white, fontSize: size < 40 ? 10.5 : 12, fontWeight: FontWeight.w700)),
    );
  }

  /// 넓은 화면 왼쪽 목록: 마우스로 쓰기 좋은 촘촘한 한 줄
  Widget _compact(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: DocPane.current,
      builder: (context, open, _) {
        final selected = id != null && id == open;
        return Material(
          color: selected ? const Color(0xFFE3ECFB) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            hoverColor: const Color(0xFFEEF2F7),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              child: Row(children: [
                _badge(34),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected ? const Color(0xFF1F5FD1) : const Color(0xFF16202B),
                        )),
                    const SizedBox(height: 2),
                    Text(meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, color: Color(0xFF6A7783))),
                  ]),
                ),
                if (kind == null) const Icon(Icons.chevron_right, size: 18, color: Color(0xFF8A96A3)),
              ]),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (DocPane.isWide(context)) return _compact(context);
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFE3E7EC)),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        onTap: onTap,
        leading: _badge(48),
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
        subtitle: Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right),
      ),
    );
  }
}

/// 넓은 화면(PC 브라우저) 첫 화면: 왼쪽 파일 목록 + 오른쪽 큰 보기 칸.
class _WideHome extends StatefulWidget {
  const _WideHome({
    required this.source,
    required this.onSource,
    required this.onSettings,
    required this.onBackup,
    required this.onSplit,
    required this.body,
  });

  final _Source source;
  final ValueChanged<_Source> onSource;
  final VoidCallback onSettings;
  final VoidCallback onBackup;
  final VoidCallback onSplit;
  final Widget body;

  @override
  State<_WideHome> createState() => _WideHomeState();
}

class _WideHomeState extends State<_WideHome> {
  static const _sideWidth = 360.0;
  bool _collapsed = AppState.instance.store.uiString('pane.collapsed') == '1';

  /// 새로고침 뒤 한 번만 마지막에 보던 파일을 다시 연다
  static bool _restored = false;

  @override
  void initState() {
    super.initState();
    DocPane.current.addListener(_onPaneChanged);
    if (!_restored) {
      _restored = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _restoreDoc());
    }
  }

  @override
  void dispose() {
    DocPane.current.removeListener(_onPaneChanged);
    super.dispose();
  }

  /// 오른쪽 칸 파일을 닫으면 다음에 다시 열지 않게 잊는다
  void _onPaneChanged() {
    if (DocPane.current.value == null) AppState.instance.store.setUiString('pane.doc', null);
  }

  Future<void> _restoreDoc() async {
    final raw = AppState.instance.store.uiString('pane.doc');
    if (raw == null || !mounted) return;
    try {
      final d = OpenedDocument.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      if (!await LocalFs.exists(d.localPath) || !mounted) return;
      await OpenHelper.openRecent(context, d);
    } catch (_) {}
  }

  void _setCollapsed(bool v) {
    setState(() => _collapsed = v);
    AppState.instance.store.setUiString('pane.collapsed', v ? '1' : null);
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    // 마우스로 쓰는 화면이라 버튼·목록을 한 단계 촘촘하게
    final theme = base.copyWith(
      visualDensity: VisualDensity.compact,
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: const Size(64, 40))),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(minimumSize: const Size(64, 40))),
      listTileTheme: const ListTileThemeData(minVerticalPadding: 6),
    );
    return Theme(
      data: theme,
      child: Scaffold(
        body: Row(children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            width: _collapsed ? 56 : _sideWidth,
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(right: BorderSide(color: Color(0xFFE3E7EC))),
            ),
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: 0,
                maxWidth: _collapsed ? 56 : _sideWidth,
                child: _collapsed ? _rail() : _sidebar(),
              ),
            ),
          ),
          Expanded(
            child: Navigator(
              key: DocPane.navigatorKey,
              onGenerateRoute: (_) => PageRouteBuilder<void>(pageBuilder: (_, _, _) => const _PaneWelcome()),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _sidebar() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
          child: Row(children: [
            const SizedBox(width: 4),
            const Expanded(child: EcoViewerWordmark()),
            IconButton(
                tooltip: '해설서 찾기',
                icon: const Icon(Icons.menu_book_outlined, size: 20),
                onPressed: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => const ManualSearchScreen()))),
            IconButton(
                tooltip: '화면 나누기 (두 문서 같이 보기)',
                icon: const Icon(Icons.vertical_split_outlined, size: 20),
                onPressed: widget.onSplit),
            IconButton(tooltip: '백업 · 이사', icon: const Icon(Icons.move_up_outlined, size: 20), onPressed: widget.onBackup),
            IconButton(tooltip: 'NAS 설정', icon: const Icon(Icons.settings_outlined, size: 20), onPressed: widget.onSettings),
            IconButton(
              tooltip: '목록 접기',
              icon: const Icon(Icons.keyboard_double_arrow_left, size: 20),
              onPressed: () => _setCollapsed(true),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
          child: SegmentedButton<_Source>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: _Source.nas, label: Text('사무실 NAS'), icon: Icon(Icons.dns_outlined, size: 18)),
              ButtonSegment(value: _Source.device, label: Text('내 PC'), icon: Icon(Icons.computer_outlined, size: 18)),
            ],
            selected: {widget.source},
            onSelectionChanged: (s) => widget.onSource(s.first),
          ),
        ),
        const Divider(height: 1, color: Color(0xFFEDF0F3)),
        Expanded(child: widget.body),
      ],
    );
  }

  /// 접은 목록: 아이콘만 세로로
  Widget _rail() {
    Widget btn(IconData icon, String tip, VoidCallback onTap, {bool on = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: IconButton(
            tooltip: tip,
            isSelected: on,
            style: IconButton.styleFrom(
              backgroundColor: on ? const Color(0xFFE3ECFB) : null,
              foregroundColor: on ? const Color(0xFF1F5FD1) : const Color(0xFF3D4A57),
            ),
            icon: Icon(icon, size: 21),
            onPressed: onTap,
          ),
        );
    void open(_Source s) {
      widget.onSource(s);
      _setCollapsed(false);
    }

    return Column(children: [
      const SizedBox(height: 12),
      btn(Icons.keyboard_double_arrow_right, '목록 펼치기', () => _setCollapsed(false)),
      const SizedBox(height: 8),
      btn(Icons.dns_outlined, '사무실 NAS', () => open(_Source.nas), on: widget.source == _Source.nas),
      btn(Icons.computer_outlined, '내 PC', () => open(_Source.device), on: widget.source == _Source.device),
      const Spacer(),
      btn(Icons.vertical_split_outlined, '화면 나누기', widget.onSplit),
      btn(Icons.move_up_outlined, '백업 · 이사', widget.onBackup),
      btn(Icons.settings_outlined, 'NAS 설정', widget.onSettings),
      const SizedBox(height: 12),
    ]);
  }
}

/// 오른쪽 칸 첫 화면: 아직 연 파일이 없을 때
class _PaneWelcome extends StatelessWidget {
  const _PaneWelcome();

  static const _kinds = [
    ('도면', Color(0xFF1F5FD1)),
    ('PDF', Color(0xFFC4321F)),
    ('한글', Color(0xFF0E7C86)),
    ('엑셀', Color(0xFF1E7A4C)),
    ('워드', Color(0xFF2B579A)),
    ('파워포인트', Color(0xFFC45A12)),
    ('사진', Color(0xFF6B4FBB)),
  ];

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFFF4F6F8),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(color: const Color(0xFFE3ECFB), borderRadius: BorderRadius.circular(24)),
              child: const Icon(Icons.find_in_page_outlined, size: 44, color: Color(0xFF1F5FD1)),
            ),
            const SizedBox(height: 22),
            const Text('왼쪽 목록에서 파일을 고르세요',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Color(0xFF16202B))),
            const SizedBox(height: 8),
            const Text('고른 파일이 이 자리에 크게 열려요. PC의 파일을 이 창에 끌어다 놓아도 돼요.',
                style: TextStyle(fontSize: 14, color: Color(0xFF5B6875))),
            const SizedBox(height: 22),
            Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
              for (final (label, color) in _kinds)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: const Color(0xFFE3E7EC)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                    const SizedBox(width: 6),
                    Text(label, style: const TextStyle(fontSize: 13, color: Color(0xFF3D4A57))),
                  ]),
                ),
            ]),
            const SizedBox(height: 26),
            FilledButton.icon(
              onPressed: () => OpenHelper.pickFromDevice(context),
              icon: const Icon(Icons.folder_open),
              label: const Text('내 PC에서 파일 열기'),
            ),
          ]),
        ),
      ),
    );
  }
}

/// 글씨만으로 된 EcoViewer 로고: "Eco"는 초록, "Viewer"는 남색
class EcoViewerWordmark extends StatelessWidget {
  const EcoViewerWordmark({super.key, this.size = 21});
  final double size;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(fontSize: size, fontWeight: FontWeight.w800, letterSpacing: -0.4, height: 1.1);
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: 'Eco', style: base.copyWith(color: const Color(0xFF17A06B))),
        TextSpan(text: 'Viewer', style: base.copyWith(color: const Color(0xFF16202B))),
      ]),
      maxLines: 1,
      overflow: TextOverflow.clip,
    );
  }
}
