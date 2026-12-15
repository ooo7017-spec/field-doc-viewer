import 'package:material_ui/material_ui.dart';

import '../services/app_state.dart';
import '../widgets/split_pane_scope.dart';
import 'home_screen.dart';

/// 화면 두 개로 나눠 보기.
///
/// 칸마다 따로 화면 쌓기(Navigator)가 있어서, 칸 안에서 고른 파일은 그 칸에서만 열린다.
/// 처음엔 두 칸 모두 파일 목록(첫 화면과 같은 것)이고, 칸 왼쪽 위 ← 로 그 칸만 목록으로 돌아간다.
/// 가운데 경계선을 끌어 비율을 바꾸고, 경계선 가운데 버튼으로 좌우↔위아래 · 자리 바꾸기 · 끝내기.
class SplitScreen extends StatefulWidget {
  const SplitScreen({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context, rootNavigator: true).push(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) => const SplitScreen(),
          transitionDuration: const Duration(milliseconds: 150),
          reverseTransitionDuration: const Duration(milliseconds: 100),
          transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
        ),
      );

  @override
  State<SplitScreen> createState() => _SplitScreenState();
}

enum _Axis { auto, sideBySide, stacked }

class _SplitScreenState extends State<SplitScreen> {
  final _navs = [GlobalKey<NavigatorState>(), GlobalKey<NavigatorState>()];
  final _paneKeys = [GlobalKey(), GlobalKey()];

  /// [0]이 왼쪽(위) 칸에 놓인 칸 번호. 자리 바꾸기는 칸 내용을 그대로 두고 놓는 자리만 바꾼다
  List<int> _order = [0, 1];

  /// 첫 칸이 차지하는 비율
  double _ratio = double.tryParse(AppState.instance.store.uiString('split.ratio') ?? '') ?? 0.5;

  _Axis _axisPref = switch (AppState.instance.store.uiString('split.axis')) {
    'side' => _Axis.sideBySide,
    'stack' => _Axis.stacked,
    _ => _Axis.auto,
  };

  /// 마지막으로 손댄 칸 (안드로이드 뒤로 버튼이 이 칸에 간다)
  int _active = 0;

  static const _bar = 14.0;
  static const _minPane = 160.0;

  bool _sideBySide(Size size) => switch (_axisPref) {
        _Axis.sideBySide => true,
        _Axis.stacked => false,
        // 가로가 더 긴 화면(태블릿 가로·PC)은 좌우, 세로 화면(휴대폰)은 위아래
        _Axis.auto => size.width >= size.height,
      };

  void _toggleAxis(bool sideNow) {
    setState(() => _axisPref = sideNow ? _Axis.stacked : _Axis.sideBySide);
    AppState.instance.store.setUiString('split.axis', sideNow ? 'stack' : 'side');
  }

  void _swap() => setState(() {
        _order = [_order[1], _order[0]];
        _ratio = 1 - _ratio;
      });

  void _saveRatio() => AppState.instance.store.setUiString('split.ratio', _ratio.toStringAsFixed(3));

  /// 두 칸에서 메모 중이거나 저장 안 한 메모가 있으면 그 칸이 직접 묻게 하고, 없으면 나누기를 끝낸다
  Future<void> _close() async {
    for (final i in [_active, 1 - _active]) {
      final nav = _navs[i].currentState;
      if (nav == null) continue;
      while (nav.canPop()) {
        final popped = await nav.maybePop();
        if (!popped || !mounted) return; // 그 칸이 닫기를 막음 (저장 묻기 등)
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
    }
    if (mounted) Navigator.of(context).pop();
  }

  /// 안드로이드 뒤로 버튼: 마지막으로 손댄 칸에서 한 단계 뒤로. 그 칸이 맨 처음 목록이면 나누기를 끝낸다
  Future<void> _back() async {
    final nav = _navs[_active].currentState;
    if (nav != null && await nav.maybePop()) return;
    // 맨 처음 목록의 폴더 안이면 목록이 스스로 위 폴더로 간다(maybePop이 true) → 여기 안 옴
    if (mounted) await _close();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFCBD3DC),
        body: LayoutBuilder(builder: (context, c) {
          final size = Size(c.maxWidth, c.maxHeight);
          final side = _sideBySide(size);
          final total = (side ? size.width : size.height) - _bar;
          final lo = total <= 2 * _minPane ? 0.5 : _minPane / total;
          final r = _ratio.clamp(lo, 1 - lo);
          final first = total * r;
          final second = total - first;
          final mq = MediaQuery.of(context);

          Widget pane(int slot, double extent) {
            final id = _order[slot];
            final paneSize = side ? Size(extent, size.height) : Size(size.width, extent);
            // 칸 안 화면들이 칸 크기를 화면 크기로 알도록. 안쪽 경계선 쪽 여백(상태줄 등)은 없앤다
            var data = mq.copyWith(size: paneSize);
            data = side
                ? (slot == 0 ? data.removePadding(removeRight: true) : data.removePadding(removeLeft: true))
                : (slot == 0 ? data.removePadding(removeBottom: true) : data.removePadding(removeTop: true));
            return SizedBox(
              key: _paneKeys[id],
              width: paneSize.width,
              height: paneSize.height,
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (_) {
                  if (_active != id) setState(() => _active = id);
                },
                child: ClipRect(
                  child: MediaQuery(
                    data: data,
                    child: _Pane(navKey: _navs[id], index: id),
                  ),
                ),
              ),
            );
          }

          final divider = _Divider(
            side: side,
            onDrag: (d) => setState(() => _ratio = ((first + d) / total).clamp(lo, 1 - lo)),
            onDragEnd: _saveRatio,
            onReset: () {
              setState(() => _ratio = 0.5);
              _saveRatio();
            },
          );
          final children = [pane(0, first), divider, pane(1, second)];
          // 버튼 묶음은 경계선 가운데에 두 칸 위로 살짝 걸쳐 띄운다
          final tools = _Tools(side: side, onAxis: () => _toggleAxis(side), onSwap: _swap, onClose: _close);
          return Stack(children: [
            side ? Row(children: children) : Column(children: children),
            if (side)
              Positioned(left: first + _bar / 2 - 24, top: 0, bottom: 0, child: Center(child: tools))
            else
              // 위아래일 때는 아래 칸 제목줄을 가리지 않게 위 칸 쪽으로 붙인다
              Positioned(top: first + _bar - 48, left: 0, right: 0, child: Center(child: tools)),
          ]);
        }),
      ),
    );
  }
}

/// 칸 하나: 맨 아래는 파일 목록, 그 위로 연 문서가 쌓인다
class _Pane extends StatelessWidget {
  const _Pane({required this.navKey, required this.index});
  final GlobalKey<NavigatorState> navKey;
  final int index;

  @override
  Widget build(BuildContext context) {
    return SplitPaneScope(
      index: index,
      child: Navigator(
        key: navKey,
        onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => const HomeScreen(inSplit: true)),
      ),
    );
  }
}

/// 가운데 경계선: 끌어서 비율, 두 번 눌러 반반
class _Divider extends StatelessWidget {
  const _Divider({required this.side, required this.onDrag, required this.onDragEnd, required this.onReset});

  final bool side;
  final ValueChanged<double> onDrag;
  final VoidCallback onDragEnd;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final grip = Container(
      width: side ? 4 : 36,
      height: side ? 36 : 4,
      decoration: BoxDecoration(color: const Color(0xFF7F8C99), borderRadius: BorderRadius.circular(2)),
    );
    // 손가락으로 잡기 쉽게, 보이는 선보다 넓은 곳까지 끌기를 받는다
    return MouseRegion(
      cursor: side ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: side ? (d) => onDrag(d.delta.dx) : null,
        onHorizontalDragEnd: side ? (_) => onDragEnd() : null,
        onVerticalDragUpdate: side ? null : (d) => onDrag(d.delta.dy),
        onVerticalDragEnd: side ? null : (_) => onDragEnd(),
        onDoubleTap: onReset,
        child: Container(
          width: side ? _SplitScreenState._bar : double.infinity,
          height: side ? double.infinity : _SplitScreenState._bar,
          color: const Color(0xFFCBD3DC),
          alignment: side ? const Alignment(0, -0.5) : const Alignment(-0.5, 0),
          child: grip,
        ),
      ),
    );
  }
}

/// 경계선 가운데 버튼 묶음: 좌우↔위아래, 자리 바꾸기, 끝내기
class _Tools extends StatelessWidget {
  const _Tools({required this.side, required this.onAxis, required this.onSwap, required this.onClose});

  final bool side;
  final VoidCallback onAxis;
  final VoidCallback onSwap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    Widget btn(IconData icon, String tip, VoidCallback onTap) => Tooltip(
          message: tip,
          child: InkResponse(
            onTap: onTap,
            radius: 22,
            child: SizedBox(width: 44, height: 44, child: Icon(icon, size: 21, color: const Color(0xFF16202B))),
          ),
        );
    final buttons = <Widget>[
      btn(side ? Icons.view_agenda_outlined : Icons.view_column_outlined, side ? '위아래로 나누기' : '좌우로 나누기', onAxis),
      btn(side ? Icons.swap_horiz : Icons.swap_vert, '두 칸 자리 바꾸기', onSwap),
      btn(Icons.close, '나누기 끝내기', onClose),
    ];
    return Material(
      color: Colors.white,
      elevation: 3,
      shape: const StadiumBorder(side: BorderSide(color: Color(0xFFB8C2CD))),
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: side
            ? Column(mainAxisSize: MainAxisSize.min, children: buttons)
            : Row(mainAxisSize: MainAxisSize.min, children: buttons),
      ),
    );
  }
}
