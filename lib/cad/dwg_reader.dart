/// DWG → 도면 자료(DWV). 안드로이드는 FFI(libdwgview.so), 웹은 WebAssembly(web/dwgview/).
library;

export 'dwg_reader_io.dart' if (dart.library.js_interop) 'dwg_reader_web.dart';
export 'dwg_read_exception.dart';
