import 'package:material_ui/material_ui.dart';

/// 이 화면이 나눠 보기 칸 안에 있는지 알려 준다 (칸 안에서 연 파일은 그 칸에 연다)
class SplitPaneScope extends InheritedWidget {
  const SplitPaneScope({super.key, required this.index, required super.child});
  final int index;

  static bool inside(BuildContext context) => context.getInheritedWidgetOfExactType<SplitPaneScope>() != null;

  @override
  bool updateShouldNotify(SplitPaneScope oldWidget) => oldWidget.index != index;
}
