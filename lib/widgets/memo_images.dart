import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../services/local_fs.dart';

/// 메모에 붙인 그림 보관. 메모에는 앱 폴더 기준 경로(memo_images/…)만 적는다
/// (백업으로 다른 기기에 옮겨도 그대로 찾도록).
class MemoImages {
  static const folder = 'memo_images';

  /// [fullPath] 파일을 메모 그림 폴더로 복사하고 메모에 적을 경로를 돌려준다.
  static Future<String> addFromFile(String fullPath) async {
    final bytes = await LocalFs.readBytes(fullPath);
    final name = '${sha1.convert(bytes).toString().substring(0, 20)}${p.extension(fullPath)}';
    final rel = '$folder/$name';
    final dst = p.join(await LocalFs.appDir(), folder, name);
    if (!await LocalFs.exists(dst)) await LocalFs.writeBytes(dst, bytes);
    return rel;
  }

  static Future<Uint8List?> read(String rel) async {
    final f = p.isAbsolute(rel) ? rel : p.join(await LocalFs.appDir(), rel);
    if (!await LocalFs.exists(f)) return null;
    return LocalFs.readBytes(f);
  }
}

/// 기기 안 그림 파일을 보여줌 (웹에서는 브라우저 저장소에서 읽음).
/// [path] 가 앱 폴더 기준 경로면 앱 폴더를 붙여 찾는다.
class StoredImage extends StatelessWidget {
  const StoredImage(this.path, {super.key, this.fit = BoxFit.contain, this.height});

  final String path;
  final BoxFit fit;
  final double? height;

  static final Map<String, Future<Uint8List?>> _cache = {};

  @override
  Widget build(BuildContext context) {
    final fut = _cache.putIfAbsent(path, () => MemoImages.read(path));
    if (_cache.length > 60) _cache.remove(_cache.keys.first);
    return FutureBuilder<Uint8List?>(
      future: fut,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return SizedBox(height: height ?? 80, child: const Center(child: CircularProgressIndicator(strokeWidth: 2)));
        }
        final b = snap.data;
        if (b == null) {
          return SizedBox(
            height: height ?? 60,
            child: const Center(child: Text('그림을 찾을 수 없어요', style: TextStyle(color: Color(0xFF8A94A0)))),
          );
        }
        return Image.memory(b, fit: fit, height: height, gaplessPlayback: true);
      },
    );
  }
}

/// 그림을 화면 가득 띄워 손가락으로 키워 봄.
Future<void> showImageFull(BuildContext context, String path, {String? caption}) {
  return Navigator.of(context).push(MaterialPageRoute<void>(
    fullscreenDialog: true,
    builder: (ctx) => Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(caption ?? '그림', style: const TextStyle(fontSize: 15)),
      ),
      body: InteractiveViewer(
        maxScale: 8,
        child: Center(child: Container(color: Colors.white, child: StoredImage(path))),
      ),
    ),
  ));
}

/// 메모 그림 줄 (작은 그림들). [onRemove] 가 있으면 지우기 단추가 붙는다.
class MemoImageStrip extends StatelessWidget {
  const MemoImageStrip({super.key, required this.images, this.onRemove, this.height = 84});

  final List<String> images;
  final void Function(String path)? onRemove;
  final double height;

  @override
  Widget build(BuildContext context) {
    if (images.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: height,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: images.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final path = images[i];
          return Stack(children: [
            GestureDetector(
              onTap: () => showImageFull(context, path),
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: const Color(0xFFD5DBE1)),
                  borderRadius: BorderRadius.circular(6),
                ),
                padding: const EdgeInsets.all(2),
                child: StoredImage(path, height: height - 6, fit: BoxFit.contain),
              ),
            ),
            if (onRemove != null)
              Positioned(
                right: 0,
                top: 0,
                child: InkWell(
                  onTap: () => onRemove!(path),
                  child: Container(
                    decoration: const BoxDecoration(color: Color(0xCC000000), shape: BoxShape.circle),
                    padding: const EdgeInsets.all(3),
                    child: const Icon(Icons.close, size: 14, color: Colors.white),
                  ),
                ),
              ),
          ]);
        },
      ),
    );
  }
}
