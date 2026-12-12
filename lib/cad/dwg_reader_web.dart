import 'dart:js_interop';
import 'dart:typed_data';

import '../platform/local_fs.dart';
import 'dwg_read_exception.dart';
import 'dwv.dart';

@JS('fieldDocDwg.exportDwg')
external JSPromise<_ExportResult> _exportDwg(JSUint8Array dwg);

extension type _ExportResult._(JSObject _) implements JSObject {
  external int get rc;
  external JSUint8Array? get data;
  external String? get error;
}

/// 웹: 같은 읽기 부품(dwgview.c + LibreDWG)을 WebAssembly로 만든 것을 웹 워커에서 부른다.
class DwgReader {
  static bool get supported => true;

  static Future<DwvDrawing> read(String path) async {
    final Uint8List bytes = await LocalFs.readBytes(path);
    final _ExportResult r;
    try {
      r = await _exportDwg(bytes.toJS).toDart;
    } catch (e) {
      throw DwgReadException('도면 읽기 부품을 불러오지 못했어요 ($e)');
    }
    final err = r.error;
    if (err != null) throw DwgReadException(err);
    final data = r.data;
    if (r.rc != 0 || data == null) throw DwgReadException.fromCode(r.rc);
    return DwvDrawing.parse(data.toDart);
  }
}
