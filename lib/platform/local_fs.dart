/// 기기 안 파일 보관함.
///
/// 안드로이드는 앱 폴더의 진짜 파일, 웹(아이폰·아이패드)은 브라우저 저장소(IndexedDB)에
/// 같은 "경로" 이름으로 넣어 둔다. 앱 코드는 dart:io 대신 이것만 쓴다.
library;

export 'local_fs_io.dart' if (dart.library.js_interop) 'local_fs_web.dart';
