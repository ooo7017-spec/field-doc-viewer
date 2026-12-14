import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// 암호 걸린 PDF의 열기 암호.
///
/// 앱이 켜져 있는 동안만 기억한다(기기에 저장하지 않음). 같은 파일을 다시 열거나
/// 메모 사본을 만들 때 암호를 또 묻지 않으려고 쓴다.
class PdfPasswords {
  PdfPasswords._();

  static final Map<String, String> _byPath = {};

  /// [path] 파일에 맞았던 암호. 없으면 null.
  static String? of(String path) => _byPath[path];

  static void remember(String path, String password) => _byPath[path] = password;

  static void forget(String path) => _byPath.remove(path);

  /// pdfrx용 암호 공급자. 암호가 필요하면 입력 창을 띄운다.
  ///
  /// pdfrx는 암호가 맞을 때까지 이 함수를 다시 부르고, null을 받으면 포기한다
  /// (그때 [PdfPasswordException]). 처음에는 기억해 둔 암호를 먼저 써 본다.
  /// 맞은 암호는 [lastTried]로 꺼내 [remember]에 넘긴다.
  static PasswordAsker asker(BuildContext context, String path, {String? fileName}) =>
      PasswordAsker._(context, path, fileName);
}

class PasswordAsker {
  PasswordAsker._(this._context, this._path, this._fileName);

  final BuildContext _context;
  final String _path;
  final String? _fileName;
  int _asked = 0;
  bool _triedSaved = false;

  /// 마지막으로 pdfrx에 건넨 암호 (열기에 성공했다면 이것이 맞은 암호)
  String? lastTried;

  Future<String?> call() async {
    final saved = PdfPasswords.of(_path);
    if (!_triedSaved && saved != null) {
      _triedSaved = true;
      return lastTried = saved;
    }
    if (!_context.mounted) return null;
    final wrong = _asked > 0 || saved != null;
    _asked++;
    final pw = await askPdfPassword(_context, fileName: _fileName, wrong: wrong);
    return lastTried = pw;
  }
}

/// 암호 입력 창. 취소하면 null.
Future<String?> askPdfPassword(BuildContext context, {String? fileName, bool wrong = false}) {
  final c = TextEditingController();
  var hidden = true;
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: const Text('암호가 걸린 파일이에요'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (fileName != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(fileName, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            TextField(
              controller: c,
              autofocus: true,
              obscureText: hidden,
              enableSuggestions: false,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              onSubmitted: (v) => Navigator.pop(ctx, v),
              decoration: InputDecoration(
                labelText: '암호',
                border: const OutlineInputBorder(),
                errorText: wrong ? '암호가 맞지 않아요.' : null,
                suffixIcon: IconButton(
                  tooltip: hidden ? '암호 보기' : '암호 숨기기',
                  icon: Icon(hidden ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => hidden = !hidden),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('열기')),
        ],
      ),
    ),
  );
}
