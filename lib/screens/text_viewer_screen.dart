import 'dart:convert';

import 'package:cp949_codec/cp949_codec.dart';
import 'package:material_ui/material_ui.dart';

import '../models/file_item.dart';
import '../services/local_fs.dart';
import '../widgets/share_button.dart';

/// TXT 문서 보기. UTF-8과 한글 윈도우 형식(CP949/EUC-KR)을 모두 읽는다.
class TextViewerScreen extends StatefulWidget {
  const TextViewerScreen({super.key, required this.document});
  final OpenedDocument document;

  @override
  State<TextViewerScreen> createState() => _TextViewerScreenState();
}

class _TextViewerScreenState extends State<TextViewerScreen> {
  String? _text;
  String? _error;
  double _fontSize = 16;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await LocalFs.readBytes(widget.document.localPath);
      final text = decodeText(bytes);
      if (mounted) setState(() => _text = text);
    } catch (e) {
      if (mounted) setState(() => _error = '파일을 읽을 수 없어요.\n$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.document.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          ShareButton(document: widget.document),
          IconButton(
            tooltip: '글자 작게',
            onPressed: _fontSize > 10 ? () => setState(() => _fontSize -= 2) : null,
            icon: const Icon(Icons.text_decrease),
          ),
          IconButton(
            tooltip: '글자 크게',
            onPressed: _fontSize < 40 ? () => setState(() => _fontSize += 2) : null,
            icon: const Icon(Icons.text_increase),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: _error != null
            ? Center(child: Text(_error!, textAlign: TextAlign.center))
            : _text == null
                ? const Center(child: CircularProgressIndicator())
                : Scrollbar(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 900),
                          // 짧은 글도 가운데에 뜨지 않고 왼쪽부터 보이게 폭을 채운다
                          child: SizedBox(
                            width: double.infinity,
                            child: SelectableText(
                              _text!,
                              style: TextStyle(fontSize: _fontSize, height: 1.6, color: const Color(0xFF16202B)),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
      ),
    );
  }
}

/// 바이트를 글자로. UTF-8 · UTF-16(윈도우 메모장 '유니코드') · 한글 윈도우 형식(CP949/EUC-KR)을 읽는다.
///
/// 중간에 깨진 글자가 섞여 있어도 파일 전체를 못 여는 대신 그 글자만 '�'로 보여준다.
String decodeText(List<int> bytes) {
  var b = bytes;
  // 글자 형식 표시(BOM)
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    return utf8.decode(b.sublist(3), allowMalformed: true);
  }
  if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xFE) return _utf16(b.sublist(2), little: true);
  if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) return _utf16(b.sublist(2), little: false);
  // 표시 없는 UTF-16: 영문·숫자가 섞이면 두 바이트 중 한쪽이 0인 경우가 많다
  final guess = _guessUtf16(b);
  if (guess != null) return _utf16(b, little: guess);
  try {
    return utf8.decode(b);
  } on FormatException {
    // UTF-8이 아님
  }
  try {
    return cp949.decode(b);
  } on FormatException {
    // 한글 윈도우 형식인데 깨진 글자가 섞였거나, UTF-8인데 일부가 깨짐 → 덜 깨지는 쪽
    final a = utf8.decode(b, allowMalformed: true);
    final c = _cp949Loose(b);
    return _broken(c) <= _broken(a) ? c : a;
  }
}

int _broken(String s) => '\uFFFD'.allMatches(s).length;

String _utf16(List<int> b, {required bool little}) {
  final units = <int>[
    for (var i = 0; i + 1 < b.length; i += 2) little ? b[i] | (b[i + 1] << 8) : (b[i] << 8) | b[i + 1],
  ];
  return String.fromCharCodes(units);
}

/// 표시 없는 UTF-16인지 짐작: 짝수(또는 홀수) 자리에 0이 많으면. 맞으면 little endian 여부, 아니면 null
bool? _guessUtf16(List<int> b) {
  final n = b.length < 4096 ? b.length : 4096;
  if (n < 4) return null;
  var evenZero = 0, oddZero = 0;
  for (var i = 0; i + 1 < n; i += 2) {
    if (b[i] == 0) evenZero++;
    if (b[i + 1] == 0) oddZero++;
  }
  final pairs = n ~/ 2;
  if (oddZero > pairs * 0.3 && evenZero < pairs * 0.05) return true;
  if (evenZero > pairs * 0.3 && oddZero < pairs * 0.05) return false;
  return null;
}

/// 한글 윈도우 형식을 한 글자씩 읽고, 읽을 수 없는 바이트는 '�'로.
String _cp949Loose(List<int> b) {
  final out = StringBuffer();
  var start = 0; // 아직 내보내지 않은, 문제없는 구간의 시작
  var i = 0;
  void flush(int end) {
    if (end > start) out.write(cp949.decode(b.sublist(start, end)));
  }

  while (i < b.length) {
    final x = b[i];
    if (x < 0x80) {
      i++;
      continue;
    }
    if (x >= 0x81 && x <= 0xFE && i + 1 < b.length) {
      try {
        cp949.decode([x, b[i + 1]]);
        i += 2;
        continue;
      } on FormatException {
        // 아래에서 깨진 글자로
      }
    }
    flush(i);
    out.write('\uFFFD');
    i++;
    start = i;
  }
  flush(b.length);
  return out.toString();
}
