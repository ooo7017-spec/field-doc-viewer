import 'dart:js_interop';
import 'dart:typed_data';

@JS('fdvDrop.listen')
external void _listen(JSFunction onHover, JSFunction onFiles);

/// 바탕화면·탐색기에서 브라우저 창으로 파일을 끌어다 놓으면 받는다.
class FileDrop {
  static bool _started = false;
  static void Function(bool)? _onHover;
  static void Function(List<(String, Uint8List)>)? _onFiles;

  /// 마지막에 부른 쪽이 받는다 (화면이 다시 만들어져도 한 번만 등록)
  static void listen({
    required void Function(bool hovering) onHover,
    required void Function(List<(String, Uint8List)> files) onFiles,
  }) {
    _onHover = onHover;
    _onFiles = onFiles;
    if (_started) return;
    _started = true;
    try {
      _listen(
        ((JSBoolean on) => _onHover?.call(on.toDart)).toJS,
        ((JSArray<JSString> names, JSArray<JSUint8Array> datas) {
          final n = names.toDart, d = datas.toDart;
          _onFiles?.call([for (var i = 0; i < n.length; i++) (n[i].toDart, d[i].toDart)]);
        }).toJS,
      );
    } catch (_) {
      // fdv.js가 없는 옛 페이지: 끌어다 놓기만 안 됨
    }
  }
}
