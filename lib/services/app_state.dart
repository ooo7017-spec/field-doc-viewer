import 'package:material_ui/material_ui.dart';

import 'app_store.dart';
import 'nas_service.dart';

/// 앱 전체에서 함께 쓰는 상태 (설정 저장소, NAS 연결).
class AppState {
  AppState._(this.store);

  static late final AppState instance;

  static Future<void> init() async {
    final store = await AppStore.load();
    instance = AppState._(store);
    final nas = await store.readNas();
    if (nas != null && nas.isComplete) instance.nas.value = NasService(nas);
  }

  final AppStore store;

  /// NAS 설정이 있으면 접속 도구, 없으면 null.
  final ValueNotifier<NasService?> nas = ValueNotifier(null);
}
