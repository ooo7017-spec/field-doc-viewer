// DWG → 도면 자료(DWV). 안드로이드는 네이티브(FFI), 웹은 WebAssembly(웹 워커).
// 둘 다 같은 dv_export 함수와 DWV 형식을 쓴다. 읽기 엔진을 바꿀 때는 native/ 만 바꾸면 된다.
export 'dwg_reader_ffi.dart' if (dart.library.js_interop) 'dwg_reader_web.dart';
export 'dwg_read_exception.dart';
