import 'dart:js_interop';

import '../services/local_fs.dart';
import 'dwg_read_exception.dart';
import 'dxf_prep.dart';
import 'dwv.dart';

extension type _DwgResult._(JSObject _) implements JSObject {
  external int get rc;
  external JSUint8Array? get data;
  external String? get msg;
}

@JS('fdvDwg.read')
external JSPromise<_DwgResult> _read(JSUint8Array dwg);

/// 웹: web/dwg/ 의 WebAssembly 읽기 부품(LibreDWG)을 웹 워커에서 돌린다.
class DwgReader {
  static bool get supported => true;

  static Future<DwvDrawing> read(String path) async {
    final raw = await LocalFs.readBytes(path);
    final bytes = prepareDxf(raw) ?? raw;
    final _DwgResult r;
    try {
      r = await _read(bytes.toJS).toDart;
    } catch (e) {
      throw DwgReadException('도면 읽기 부품을 불러오지 못했어요 ($e)');
    }
    final data = r.data;
    if (r.rc != 0 || data == null) {
      if (r.rc == -3 || r.rc == -100) {
        throw DwgReadException('도면이 너무 커서 이 기기 브라우저의 메모리가 모자라요${r.msg == null ? '' : ' (${r.msg})'}');
      }
      throw DwgReadException('도면을 읽지 못했어요 (오류 ${r.rc}). 손상되었거나 지원하지 않는 형식일 수 있어요.');
    }
    return DwvDrawing.parse(data.toDart);
  }
}
