import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// InteractiveViewer 안쪽에 두면 마우스 휠이 확대 대신 위아래 이동이 된다.
/// InteractiveViewer에는 scaleFactor: double.infinity 를 줘서 휠 확대를 끈다.
/// (트랙패드 스크롤은 InteractiveViewer가 원래 이동으로 처리하고, 두 손가락 확대는 그대로)
class WheelPan extends StatelessWidget {
  const WheelPan({super.key, required this.controller, required this.child});
  final TransformationController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: (e) {
        if (e is! PointerScrollEvent || e.kind == PointerDeviceKind.trackpad) return;
        final d = e.scrollDelta;
        controller.value = Matrix4.translationValues(-d.dx, -d.dy, 0) * controller.value;
      },
      child: child,
    );
  }
}
