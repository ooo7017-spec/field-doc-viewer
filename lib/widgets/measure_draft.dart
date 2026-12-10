import 'package:material_ui/material_ui.dart';

import '../models/annotation.dart';

/// 치수 도구에서 지금 하는 일.
enum MeasureMode { calibrate, distance, slope, area }

extension MeasureModeInfo on MeasureMode {
  String get label => switch (this) {
        MeasureMode.calibrate => '축척',
        MeasureMode.distance => '거리',
        MeasureMode.slope => '기울기',
        MeasureMode.area => '면적',
      };

  /// 끝나는 점 개수 (면적은 정해지지 않음)
  int? get pointCount => this == MeasureMode.area ? null : 2;

  MeasureKind? get kind => switch (this) {
        MeasureMode.calibrate => null,
        MeasureMode.distance => MeasureKind.distance,
        MeasureMode.slope => MeasureKind.slope,
        MeasureMode.area => MeasureKind.area,
      };

  String hint(int placed) => switch (this) {
        MeasureMode.calibrate => placed == 0
            ? '길이를 아는 치수선의 한쪽 끝을 누르세요 (누른 채 밀면 위치 조정)'
            : '다른 쪽 끝을 누르세요',
        MeasureMode.distance => placed == 0 ? '잴 곳의 시작점을 누르세요' : '끝점을 누르세요',
        MeasureMode.slope => placed == 0
            ? '단면도의 경사로 아래쪽 끝을 누르세요'
            : '경사로 위쪽 끝을 누르세요',
        MeasureMode.area => placed < 3
            ? '구역의 꼭짓점을 차례로 누르세요 ($placed개)'
            : '꼭짓점 $placed개 · 첫 점을 다시 누르거나 [면적 완료]',
      };
}

/// 찍고 있는 점들. 도구 막대(완료·취소 버튼)와 그리기 층이 같이 본다.
class MeasureDraft extends ChangeNotifier {
  MeasureMode mode = MeasureMode.distance;
  final List<Offset> points = [];

  /// 손가락으로 위치를 조정 중인 점이 있는지 (십자선 표시용)
  bool dragging = false;

  void setMode(MeasureMode m) {
    mode = m;
    points.clear();
    dragging = false;
    notifyListeners();
  }

  void clear() {
    points.clear();
    dragging = false;
    notifyListeners();
  }

  void changed() => notifyListeners();
}
