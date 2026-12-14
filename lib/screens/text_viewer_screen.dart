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
                          child: SelectableText(
                            _text!,
                            style: TextStyle(fontSize: _fontSize, height: 1.6, color: const Color(0xFF16202B)),
                          ),
                        ),
                      ),
                    ),
                  ),
      ),
    );
  }
}

/// 바이트를 글자로. UTF-8이 아니면 한글 윈도우 형식으로 읽는다.
String decodeText(List<int> bytes) {
  var b = bytes;
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) b = b.sublist(3); // BOM
  try {
    return utf8.decode(b);
  } on FormatException {
    return cp949.decode(b);
  }
}
