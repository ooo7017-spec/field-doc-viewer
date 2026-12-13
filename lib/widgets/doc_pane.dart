import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

/// 넓은 화면(PC·태블릿 가로 브라우저)용 오른쪽 문서 칸.
///
/// 웹에서 창이 [minWidth] 이상이면 첫 화면이 "왼쪽 파일 목록 + 오른쪽 큰 보기 칸"으로 바뀐다.
/// 파일을 고르면 새 화면을 덮어 띄우는 대신 이 칸 안에서 연다.
/// 휴대폰 화면과 안드로이드 앱은 그대로 (이 칸이 없으면 예전처럼 화면을 띄운다).
class DocPane {
  DocPane._();

  /// 이 너비부터 넓은 화면 배치
  static const minWidth = 960.0;

  static bool isWide(BuildContext context) => kIsWeb && MediaQuery.sizeOf(context).width >= minWidth;

  static final navigatorKey = GlobalKey<NavigatorState>();

  /// 지금 오른쪽 칸에 열린 파일 (NAS 경로 또는 기기 안 경로). 목록에서 강조 표시용
  static final current = ValueNotifier<String?>(null);

  static Route<void>? _top;

  /// 오른쪽 칸에 쌓인 화면들 (맨 아래 안내 화면 제외)
  static final _stack = <Route<void>>[];

  /// 오른쪽 칸이 화면에 있는지
  static bool get active => navigatorKey.currentState != null;

  /// 오른쪽 칸에 문서를 연다. [from]이 이미 오른쪽 칸 안이면(예: 도면 → PDF로 보기) 그 위에 겹쳐 연다.
  /// 열려 있던 문서에 저장 안 한 메모가 있으면 먼저 물어보고, 이번에는 열지 않는다.
  static void open(BuildContext from, String id, WidgetBuilder builder) {
    final nav = navigatorKey.currentState;
    if (nav == null) return;
    // 오른쪽 칸 맨 아래 안내 화면에서 연 건 새로 여는 것으로 본다
    // 오른쪽 칸 안에서 겹쳐 연 화면이 아니면 왼쪽 위 버튼을 '닫기(X)'로
    final inside = Navigator.maybeOf(from) == nav && ModalRoute.of(from)?.isFirst == false;
    final route = PageRouteBuilder<void>(
      fullscreenDialog: !inside,
      pageBuilder: (c, _, _) => builder(c),
      transitionDuration: const Duration(milliseconds: 120),
      reverseTransitionDuration: const Duration(milliseconds: 80),
      transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    );
    if (!inside) {
      _stack.removeWhere((r) => !r.isActive);
      if (_stack.isNotEmpty) {
        if (_stack.last.popDisposition == RoutePopDisposition.doNotPop) {
          // 메모 중이거나 저장 안 한 메모: 보기 화면이 직접 물어보게 한다
          nav.maybePop();
          return;
        }
        // 오른쪽 칸에 쌓인 화면을 모두 닫고 새 문서로
        nav.popUntil((r) => r.isFirst);
      }
      _top = route;
    }
    final previous = current.value;
    current.value = id;
    _stack.add(route);
    nav.push(route).then((_) {
      _stack.remove(route);
      if (_top == route) {
        _top = null;
        current.value = null;
      } else if (inside && current.value == id) {
        current.value = previous;
      }
    });
  }
}
