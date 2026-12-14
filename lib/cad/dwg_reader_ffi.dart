import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'dwg_read_exception.dart';
import 'dxf_prep.dart';
import 'dwv.dart';

typedef _ExportC = Int32 Function(Pointer<Utf8>, Pointer<Pointer<Uint8>>, Pointer<Uint32>);
typedef _ExportDart = int Function(Pointer<Utf8>, Pointer<Pointer<Uint8>>, Pointer<Uint32>);
typedef _FreeC = Void Function(Pointer<Uint8>);
typedef _FreeDart = void Function(Pointer<Uint8>);


/// DWG 파일을 읽어 도면 자료로. 네이티브 읽기 부품(libdwgview)을 별도 isolate에서 부른다.
class DwgReader {
  /// 테스트나 PC에서 쓸 라이브러리 경로 (없으면 플랫폼 기본)
  static String? libraryPath = Platform.environment['DWGVIEW_LIB'];

  static bool get supported => Platform.isAndroid || libraryPath != null;

  static Future<DwvDrawing> read(String path) {
    final lib = libraryPath;
    return Isolate.run(() => _readSync(path, lib));
  }

  static DwvDrawing _readSync(String path, String? libPath) {
    // 한글 옛 DXF(CP949)는 읽기 엔진이 알아듣는 표기로 바꾼 임시 파일로 읽는다
    if (path.toLowerCase().endsWith('.dxf')) {
      final fixed = prepareDxf(File(path).readAsBytesSync());
      if (fixed != null) {
        final dir = Directory.systemTemp.createTempSync('fdv_dxf');
        final tmp = File('${dir.path}/in.dxf')..writeAsBytesSync(fixed);
        try {
          return _readSync(tmp.path, libPath);
        } finally {
          try {
            dir.deleteSync(recursive: true);
          } catch (_) {}
        }
      }
    }
    final DynamicLibrary lib;
    try {
      lib = DynamicLibrary.open(libPath ?? 'libdwgview.so');
    } catch (e) {
      throw DwgReadException('도면 읽기 부품을 불러오지 못했어요 ($e)');
    }
    final export = lib.lookupFunction<_ExportC, _ExportDart>('dv_export');
    final free = lib.lookupFunction<_FreeC, _FreeDart>('dv_free');
    final cPath = path.toNativeUtf8();
    final out = calloc<Pointer<Uint8>>();
    final len = calloc<Uint32>();
    try {
      final rc = export(cPath, out, len);
      if (rc != 0) {
        throw DwgReadException(rc == -3 ? '도면이 너무 커서 메모리가 모자라요' : '도면을 읽지 못했어요 (오류 $rc). 손상되었거나 지원하지 않는 형식일 수 있어요.');
      }
      final bytes = Uint8List.fromList(out.value.asTypedList(len.value));
      free(out.value);
      return DwvDrawing.parse(bytes);
    } finally {
      calloc.free(cPath);
      calloc.free(out);
      calloc.free(len);
    }
  }
}
