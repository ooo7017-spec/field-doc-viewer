import 'dart:typed_data';

/// 마이크로소프트 복합 문서(OLE/CFB) 읽기. 한글(.hwp) 5.0 파일이 이 형식이다.
/// 스트림 이름은 'BodyText/Section0' 처럼 폴더/이름으로 찾는다.
class CfbFile {
  CfbFile._(this._b, this._streams);

  final Uint8List _b;
  final Map<String, _Entry> _streams;

  static const _end = 0xFFFFFFFE;

  static bool isCfb(Uint8List b) =>
      b.length >= 512 && b[0] == 0xD0 && b[1] == 0xCF && b[2] == 0x11 && b[3] == 0xE0 && b[4] == 0xA1 && b[5] == 0xB1;

  static CfbFile parse(Uint8List b) {
    if (!isCfb(b)) throw const FormatException('복합 문서 형식이 아니에요.');
    final d = ByteData.sublistView(b);
    final secSize = 1 << d.getUint16(30, Endian.little);
    final miniSize = 1 << d.getUint16(32, Endian.little);
    final dirStart = d.getUint32(48, Endian.little);
    final cutoff = d.getUint32(56, Endian.little);
    final miniFatStart = d.getUint32(60, Endian.little);
    var difatSector = d.getUint32(68, Endian.little);
    final difatCount = d.getUint32(72, Endian.little);
    final nSectors = (b.length - secSize) ~/ secSize + 1;

    int off(int s) => (s + 1) * secSize;

    // FAT 위치 목록 (DIFAT)
    final fatSectors = <int>[];
    for (var i = 0; i < 109; i++) {
      final s = d.getUint32(76 + i * 4, Endian.little);
      if (s < nSectors) fatSectors.add(s);
    }
    for (var n = 0; n < difatCount && difatSector < nSectors; n++) {
      final base = off(difatSector);
      final per = secSize ~/ 4 - 1;
      for (var i = 0; i < per; i++) {
        final s = d.getUint32(base + i * 4, Endian.little);
        if (s < nSectors) fatSectors.add(s);
      }
      difatSector = d.getUint32(base + per * 4, Endian.little);
    }
    final fat = <int>[];
    for (final s in fatSectors) {
      final base = off(s);
      if (base + secSize > b.length) break;
      for (var i = 0; i < secSize ~/ 4; i++) {
        fat.add(d.getUint32(base + i * 4, Endian.little));
      }
    }

    List<int> chain(int start, List<int> table) {
      final out = <int>[];
      final seen = <int>{};
      var s = start;
      while (s < table.length && s != _end && seen.add(s)) {
        out.add(s);
        s = table[s];
      }
      return out;
    }

    Uint8List readBig(int start, int size) {
      final out = BytesBuilder(copy: false);
      for (final s in chain(start, fat)) {
        final o = off(s);
        if (o >= b.length) break;
        out.add(Uint8List.sublistView(b, o, (o + secSize).clamp(0, b.length)));
      }
      final all = out.takeBytes();
      return size < all.length ? Uint8List.sublistView(all, 0, size) : all;
    }

    // 디렉터리
    final dir = readBig(dirStart, 1 << 30);
    final dd = ByteData.sublistView(dir);
    final entries = <_Entry>[];
    for (var o = 0; o + 128 <= dir.length; o += 128) {
      final nameLen = dd.getUint16(o + 64, Endian.little);
      final units = <int>[];
      for (var i = 0; i + 2 < nameLen && i < 64; i += 2) {
        units.add(dd.getUint16(o + i, Endian.little));
      }
      entries.add(_Entry(
        name: String.fromCharCodes(units),
        type: dir[o + 66],
        left: dd.getUint32(o + 68, Endian.little),
        right: dd.getUint32(o + 72, Endian.little),
        child: dd.getUint32(o + 76, Endian.little),
        start: dd.getUint32(o + 116, Endian.little),
        size: dd.getUint32(o + 120, Endian.little),
      ));
    }
    if (entries.isEmpty) throw const FormatException('복합 문서 목록이 비어 있어요.');

    // 작은 스트림 (64바이트 단위)
    final root = entries.first;
    final miniStream = readBig(root.start, root.size);
    final miniFatBytes = miniFatStart < nSectors ? readBig(miniFatStart, 1 << 30) : Uint8List(0);
    final mfd = ByteData.sublistView(miniFatBytes);
    final miniFat = [for (var i = 0; i + 4 <= miniFatBytes.length; i += 4) mfd.getUint32(i, Endian.little)];

    final streams = <String, _Entry>{};
    void walk(int idx, String prefix, Set<int> seen) {
      if (idx >= entries.length || !seen.add(idx)) return;
      final e = entries[idx];
      walk(e.left, prefix, seen);
      walk(e.right, prefix, seen);
      final path = prefix.isEmpty ? e.name : '$prefix/${e.name}';
      if (e.type == 2) {
        e.data = () {
          if (e.size < cutoff) {
            final out = BytesBuilder(copy: false);
            for (final s in chain(e.start, miniFat)) {
              final o = s * miniSize;
              if (o >= miniStream.length) break;
              out.add(Uint8List.sublistView(miniStream, o, (o + miniSize).clamp(0, miniStream.length)));
            }
            final all = out.takeBytes();
            return e.size < all.length ? Uint8List.sublistView(all, 0, e.size) : all;
          }
          return readBig(e.start, e.size);
        };
        streams[path] = e;
      } else if (e.type == 1) {
        walk(e.child, path, seen);
      }
    }

    walk(root.child, '', <int>{});
    return CfbFile._(b, streams);
  }

  Iterable<String> get names => _streams.keys;

  bool has(String path) => _streams.containsKey(path);

  Uint8List? read(String path) => _streams[path]?.data?.call();

  int get length => _b.length;
}

class _Entry {
  _Entry({
    required this.name,
    required this.type,
    required this.left,
    required this.right,
    required this.child,
    required this.start,
    required this.size,
  });

  final String name;
  final int type, left, right, child, start, size;
  Uint8List Function()? data;
}
