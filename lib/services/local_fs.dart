// 기기 안 파일 읽기·쓰기. 안드로이드는 실제 파일, 웹(아이폰)은 브라우저 저장소(IndexedDB).
export 'local_fs_io.dart' if (dart.library.js_interop) 'local_fs_web.dart';
