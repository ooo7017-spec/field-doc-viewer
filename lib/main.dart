import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'screens/home_screen.dart';
import 'services/app_state.dart';
import 'services/local_fs.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await pdfrxFlutterInitialize();
    await LocalFs.init();
    await AppState.init();
  } catch (e, st) {
    // 시작 준비에 실패해도 앱이 그냥 꺼지지 않고 이유를 보여준다
    runApp(_StartupError(error: '$e\n\n$st'));
    return;
  }
  runApp(const FieldDocApp());
}

class _StartupError extends StatelessWidget {
  const _StartupError({required this.error});
  final String error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: SelectableText('앱을 시작하지 못했어요. 이 화면을 캡처해서 보내 주세요.\n\n$error'),
          ),
        ),
      ),
    );
  }
}

/// 현장 문서 뷰어 앱.
class FieldDocApp extends StatelessWidget {
  const FieldDocApp({super.key});

  // ecoviewer 브랜드 색 (아이콘과 같은 파랑)
  static const brand = Color(0xFF185FA5);

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(seedColor: brand, primary: brand);
    return MaterialApp(
      // 웹 사이트 이름은 EcoViewer, 안드로이드 앱 이름은 ecoviewer
      title: LocalFs.isWeb ? 'EcoViewer' : 'ecoviewer',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xFFF4F6F8),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          foregroundColor: Color(0xFF16202B),
          elevation: 0,
          scrolledUnderElevation: 1,
        ),
        // 현장에서 장갑 낀 손으로도 누르기 쉽게 버튼을 크게
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(minimumSize: const Size(64, 48)),
        ),
        listTileTheme: const ListTileThemeData(minVerticalPadding: 12),
      ),
      home: const HomeScreen(),
    );
  }
}
