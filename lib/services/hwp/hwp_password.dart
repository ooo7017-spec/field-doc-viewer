import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as c;
import 'package:pointycastle/export.dart' as pc;

export 'aes128.dart' show HwpPasswordCipher;

/// 암호가 걸린 한글 문서인데 암호를 받지 않았을 때
class HwpPasswordRequired implements Exception {
  const HwpPasswordRequired();
}

/// 한글 문서 암호가 틀렸을 때
class HwpWrongPassword implements Exception {
  const HwpWrongPassword();
}

/// 암호 건 한글 새 형식(.hwpx) 풀기.
/// 암호를 걸면 본문·그림 같은 항목이 하나씩 암호화되고, 그 방법이
/// META-INF/manifest.xml의 encryption-data에 적힌다 (ODF 문서와 같은 방식):
/// 암호의 SHA-256 → PBKDF2(HMAC-SHA1, 보통 1024번) → AES-256-CBC → 압축(deflate) 풀기 →
/// 앞 1024바이트의 SHA-256이 checksum과 같으면 맞은 암호.
class HwpxCrypto {
  static const _manifest = 'META-INF/manifest.xml';

  static String? _manifestText(Archive zip) {
    final f = zip.findFile(_manifest);
    return f == null ? null : utf8.decode(f.content, allowMalformed: true);
  }

  /// 암호가 걸린 HWPX인지
  static bool isEncrypted(Archive zip) => _manifestText(zip)?.contains('encryption-data') ?? false;

  /// 압축 파일 바이트로 암호 여부 확인
  static bool isEncryptedBytes(Uint8List bytes) {
    try {
      return isEncrypted(ZipDecoder().decodeBytes(bytes));
    } catch (_) {
      return false;
    }
  }

  /// 암호 걸린 항목을 모두 풀어 새 압축 묶음으로 돌려준다. 틀리면 [HwpWrongPassword].
  static Archive decrypt(Archive zip, String password) {
    final entries = _entries(_manifestText(zip) ?? '');
    final startKey = Uint8List.fromList(c.sha256.convert(utf8.encode(password)).bytes);
    final keys = <String, Uint8List>{}; // 같은 소금·반복이면 열쇠도 같아서 한 번만 만든다
    final out = Archive();
    for (final f in zip.files) {
      final e = entries[f.name];
      if (e == null) {
        out.add(f);
        continue;
      }
      out.add(ArchiveFile.bytes(f.name, _decryptEntry(e, Uint8List.fromList(f.content), startKey, keys)));
      entries.remove(f.name);
    }
    if (entries.isNotEmpty) throw const FormatException('한글(HWPX) 파일에 빠진 내용이 있어요. 손상된 파일일 수 있어요.');
    return out;
  }

  static Map<String, _Entry> _entries(String xml) {
    final out = <String, _Entry>{};
    for (final m in RegExp(r'<(?:\w+:)?file-entry\b([^>]*)>(.*?)</(?:\w+:)?file-entry>', dotAll: true).allMatches(xml)) {
      final body = m.group(2)!;
      if (!body.contains('encryption-data')) continue;
      String? attr(String src, String name) => RegExp('(?:^|\\s)(?:\\w+:)?$name="([^"]*)"').firstMatch(src)?.group(1);
      String? tagAttr(String tag, String name) {
        final t = RegExp('<(?:\\w+:)?$tag\\b([^>]*)>').firstMatch(body);
        return t == null ? null : attr(t.group(1)!, name);
      }

      final path = attr(m.group(1)!, 'full-path');
      final alg = tagAttr('algorithm', 'algorithm-name') ?? '';
      final start = tagAttr('start-key-generation', 'start-key-generation-name') ?? '';
      final iv = tagAttr('algorithm', 'initialisation-vector');
      final salt = tagAttr('key-derivation', 'salt');
      final iter = int.tryParse(tagAttr('key-derivation', 'iteration-count') ?? '');
      final keySize = int.tryParse(tagAttr('key-derivation', 'key-size') ?? '32') ?? 32;
      final checksum = tagAttr('encryption-data', 'checksum');
      if (path == null || iv == null || salt == null || iter == null || checksum == null) {
        throw const FormatException('한글(HWPX) 암호 정보를 읽을 수 없어요.');
      }
      if (!alg.endsWith('aes256-cbc') || !start.endsWith('sha256') || keySize != 32 || iter < 1 || iter > 1000000) {
        throw const FormatException('지원하지 않는 한글(HWPX) 암호 방식이에요. 한글에서 암호를 풀고 저장해 주세요.');
      }
      out[path] = _Entry(base64.decode(iv), base64.decode(salt), iter, base64.decode(checksum));
    }
    return out;
  }

  static Uint8List _decryptEntry(_Entry e, Uint8List data, Uint8List startKey, Map<String, Uint8List> keys) {
    if (data.isEmpty || data.length % 16 != 0) throw const HwpWrongPassword();
    // 한컴은 HMAC-SHA1을 쓰지만, 혹시 SHA-256으로 만든 파일도 열리게 둘 다 해 본다
    for (final sha1 in [true, false]) {
      final id = '$sha1/${base64.encode(e.salt)}/${e.iterations}';
      final key = keys[id] ??= _pbkdf2(startKey, e.salt, e.iterations, sha1);
      final cbc = pc.CBCBlockCipher(pc.AESEngine())..init(false, pc.ParametersWithIV(pc.KeyParameter(key), e.iv));
      final plain = Uint8List(data.length);
      for (var o = 0; o < data.length; o += 16) {
        cbc.processBlock(data, o, plain, o);
      }
      final Uint8List body;
      try {
        body = Uint8List.fromList(Inflate(plain).getBytes());
      } catch (_) {
        continue;
      }
      final head = body.length > 1024 ? Uint8List.sublistView(body, 0, 1024) : body;
      if (_eq(c.sha256.convert(head).bytes, e.checksum)) return body;
    }
    throw const HwpWrongPassword();
  }

  static Uint8List _pbkdf2(Uint8List pw, Uint8List salt, int iterations, bool sha1) {
    final d = pc.PBKDF2KeyDerivator(pc.HMac(sha1 ? pc.SHA1Digest() : pc.SHA256Digest(), 64))
      ..init(pc.Pbkdf2Parameters(salt, iterations, 32));
    return d.process(pw);
  }

  static bool _eq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var x = 0;
    for (var i = 0; i < a.length; i++) {
      x |= a[i] ^ b[i];
    }
    return x == 0;
  }
}

class _Entry {
  _Entry(this.iv, this.salt, this.iterations, this.checksum);
  final Uint8List iv, salt, checksum;
  final int iterations;
}
