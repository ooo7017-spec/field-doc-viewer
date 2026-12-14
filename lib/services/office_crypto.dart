import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:pointycastle/export.dart' as pc;

import 'hwp/cfb.dart';

/// 암호가 틀렸을 때
class OfficeWrongPassword implements Exception {
  const OfficeWrongPassword();
}

/// 암호 걸린 엑셀·워드·파워포인트(xlsx·docx·pptx) 풀기.
/// 암호를 걸면 원래 zip 파일이 복합 문서(CFB) 안의 "EncryptedPackage"로 들어간다.
/// - Agile (오피스 2010 이후 기본): SHA-512 + AES-256-CBC
/// - Standard (오피스 2007): SHA-1 + AES-128-ECB
class OfficeCrypto {
  /// 암호 걸린 오피스 파일인지
  static bool isEncrypted(Uint8List b) {
    if (!CfbFile.isCfb(b)) return false;
    try {
      final f = CfbFile.parse(b);
      return f.has('EncryptionInfo') && f.has('EncryptedPackage');
    } catch (_) {
      return false;
    }
  }

  /// [password]로 풀어서 원래의 zip(xlsx·docx·pptx) 바이트를 돌려준다. 틀리면 [OfficeWrongPassword].
  static Uint8List decrypt(Uint8List file, String password) {
    final f = CfbFile.parse(file);
    final info = f.read('EncryptionInfo');
    final pkg = f.read('EncryptedPackage');
    if (info == null || pkg == null) throw const FormatException('암호 정보가 없는 파일이에요.');
    return decryptStreams(info, pkg, password);
  }

  /// EncryptionInfo·EncryptedPackage 스트림으로 풀기
  static Uint8List decryptStreams(Uint8List info, Uint8List pkg, String password) {
    final d = ByteData.sublistView(info);
    final major = d.getUint16(0, Endian.little), minor = d.getUint16(2, Endian.little);
    if (major == 4 && minor == 4) return _agile(info, pkg, password);
    if ((major == 2 || major == 3 || major == 4) && minor == 2) return _standard(info, pkg, password);
    throw FormatException('지원하지 않는 암호 방식이에요 ($major.$minor).');
  }

  // ---------- Agile ----------

  static final _blkVerifierInput = Uint8List.fromList([0xfe, 0xa7, 0xd2, 0x76, 0x3b, 0x4b, 0x9e, 0x79]);
  static final _blkVerifierValue = Uint8List.fromList([0xd7, 0xaa, 0x0f, 0x6d, 0x30, 0x61, 0x34, 0x4e]);
  static final _blkKey = Uint8List.fromList([0x14, 0x6e, 0x0b, 0xe7, 0xab, 0xac, 0xd0, 0xd6]);

  static Uint8List _agile(Uint8List info, Uint8List pkg, String password) {
    final xml = utf8.decode(info.sublist(8), allowMalformed: true);
    String? attr(String tag, String name) {
      final m = RegExp('<(?:\\w+:)?$tag\\b[^>]*>', dotAll: true).firstMatch(xml);
      if (m == null) return null;
      return RegExp('\\b$name="([^"]*)"').firstMatch(m.group(0)!)?.group(1);
    }

    final keySalt = base64.decode(attr('keyData', 'saltValue')!);
    final keyHash = attr('keyData', 'hashAlgorithm') ?? 'SHA512';
    final blockSize = int.parse(attr('keyData', 'blockSize') ?? '16');

    final spin = int.parse(attr('encryptedKey', 'spinCount')!);
    final pwSalt = base64.decode(attr('encryptedKey', 'saltValue')!);
    final pwHash = attr('encryptedKey', 'hashAlgorithm') ?? 'SHA512';
    final pwKeyBits = int.parse(attr('encryptedKey', 'keyBits')!);
    final encVerInput = base64.decode(attr('encryptedKey', 'encryptedVerifierHashInput')!);
    final encVerValue = base64.decode(attr('encryptedKey', 'encryptedVerifierHashValue')!);
    final encKey = base64.decode(attr('encryptedKey', 'encryptedKeyValue')!);

    final h = _hashFn(pwHash);
    var hv = h(_cat([pwSalt, _utf16le(password)]));
    final it = ByteData(4);
    for (var i = 0; i < spin; i++) {
      it.setUint32(0, i, Endian.little);
      hv = h(_cat([it.buffer.asUint8List(), hv]));
    }
    Uint8List keyFor(Uint8List blk) => _fit(h(_cat([hv, blk])), pwKeyBits ~/ 8, 0x36);

    final verInput = _cbc(keyFor(_blkVerifierInput), _fit(pwSalt, blockSize, 0x36), encVerInput);
    final verValue = _cbc(keyFor(_blkVerifierValue), _fit(pwSalt, blockSize, 0x36), encVerValue);
    final want = h(verInput.sublist(0, pwSalt.length));
    if (!_eq(want, verValue.sublist(0, want.length))) throw const OfficeWrongPassword();

    final keyBits = int.parse(attr('keyData', 'keyBits') ?? '$pwKeyBits');
    final secret = _cbc(keyFor(_blkKey), _fit(pwSalt, blockSize, 0x36), encKey).sublist(0, keyBits ~/ 8);

    final size = ByteData.sublistView(pkg).getUint64(0, Endian.little);
    final data = pkg.sublist(8);
    final out = BytesBuilder(copy: false);
    final kh = _hashFn(keyHash);
    final seg = ByteData(4);
    for (var i = 0, off = 0; off < data.length; i++, off += 4096) {
      final end = (off + 4096).clamp(0, data.length);
      var chunk = data.sublist(off, end);
      // 블록 크기의 배수가 아니면 (보통 없음) 0으로 채워 맞춘다
      if (chunk.length % blockSize != 0) {
        chunk = Uint8List(chunk.length + blockSize - chunk.length % blockSize)..setAll(0, chunk);
      }
      seg.setUint32(0, i, Endian.little);
      final iv = _fit(kh(_cat([keySalt, seg.buffer.asUint8List()])), blockSize, 0x36);
      out.add(_cbc(secret, iv, chunk));
    }
    final all = out.takeBytes();
    if (size > all.length) throw const FormatException('암호를 푼 내용이 모자라요. 파일이 손상되었을 수 있어요.');
    return Uint8List.sublistView(all, 0, size);
  }

  // ---------- Standard ----------

  static Uint8List _standard(Uint8List info, Uint8List pkg, String password) {
    final d = ByteData.sublistView(info);
    final headerSize = d.getUint32(8, Endian.little);
    const h0 = 12;
    final algId = d.getUint32(h0 + 8, Endian.little);
    final keyBits = d.getUint32(h0 + 16, Endian.little);
    if (algId != 0x660E && algId != 0x660F && algId != 0x6610) {
      throw const FormatException('지원하지 않는 옛 암호 방식(RC4)이에요.');
    }
    final v = h0 + headerSize;
    final saltSize = d.getUint32(v, Endian.little);
    final salt = info.sublist(v + 4, v + 4 + saltSize);
    final encVerifier = info.sublist(v + 4 + saltSize, v + 20 + saltSize);
    final verHashSize = d.getUint32(v + 20 + saltSize, Endian.little);
    final encVerHash = info.sublist(v + 24 + saltSize, v + 24 + saltSize + 32);

    var hv = _sha1(_cat([salt, _utf16le(password)]));
    final it = ByteData(4);
    for (var i = 0; i < 50000; i++) {
      it.setUint32(0, i, Endian.little);
      hv = _sha1(_cat([it.buffer.asUint8List(), hv]));
    }
    final hFinal = _sha1(_cat([hv, Uint8List(4)]));
    final b1 = Uint8List(64)..fillRange(0, 64, 0x36);
    final b2 = Uint8List(64)..fillRange(0, 64, 0x5c);
    for (var i = 0; i < hFinal.length; i++) {
      b1[i] ^= hFinal[i];
      b2[i] ^= hFinal[i];
    }
    final key = _cat([_sha1(b1), _sha1(b2)]).sublist(0, keyBits ~/ 8);

    final verifier = _ecb(key, encVerifier);
    final verHash = _ecb(key, encVerHash);
    if (!_eq(_sha1(verifier), verHash.sublist(0, verHashSize))) throw const OfficeWrongPassword();

    final size = ByteData.sublistView(pkg).getUint64(0, Endian.little);
    var data = pkg.sublist(8);
    if (data.length % 16 != 0) data = Uint8List(data.length + 16 - data.length % 16)..setAll(0, data);
    final all = _ecb(key, data);
    if (size > all.length) throw const FormatException('암호를 푼 내용이 모자라요. 파일이 손상되었을 수 있어요.');
    return Uint8List.sublistView(all, 0, size);
  }

  // ---------- 도구 ----------

  static Uint8List Function(Uint8List) _hashFn(String name) {
    final h = switch (name.toUpperCase().replaceAll('-', '')) {
      'SHA1' => c.sha1,
      'SHA256' => c.sha256,
      'SHA384' => c.sha384,
      'SHA512' => c.sha512,
      _ => throw FormatException('지원하지 않는 암호 방식이에요 ($name).'),
    };
    return (b) => Uint8List.fromList(h.convert(b).bytes);
  }

  static Uint8List _sha1(Uint8List b) => Uint8List.fromList(c.sha1.convert(b).bytes);

  static Uint8List _utf16le(String s) {
    final out = Uint8List(s.length * 2);
    for (var i = 0; i < s.length; i++) {
      final u = s.codeUnitAt(i);
      out[2 * i] = u & 0xFF;
      out[2 * i + 1] = u >> 8;
    }
    return out;
  }

  static Uint8List _cat(List<List<int>> parts) {
    final b = BytesBuilder(copy: false);
    for (final p in parts) {
      b.add(p);
    }
    return b.takeBytes();
  }

  /// 길이를 [n]으로: 길면 자르고, 짧으면 [pad]로 채운다
  static Uint8List _fit(List<int> b, int n, int pad) {
    final out = Uint8List(n)..fillRange(0, n, pad);
    out.setRange(0, b.length < n ? b.length : n, b);
    return out;
  }

  static bool _eq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var x = 0;
    for (var i = 0; i < a.length; i++) {
      x |= a[i] ^ b[i];
    }
    return x == 0;
  }

  static Uint8List _cbc(Uint8List key, Uint8List iv, Uint8List data) {
    final cipher = pc.CBCBlockCipher(pc.AESEngine())..init(false, pc.ParametersWithIV(pc.KeyParameter(key), iv));
    final out = Uint8List(data.length);
    for (var off = 0; off + 16 <= data.length; off += 16) {
      cipher.processBlock(data, off, out, off);
    }
    return out;
  }

  static Uint8List _ecb(Uint8List key, Uint8List data) {
    final aes = pc.AESEngine()..init(false, pc.KeyParameter(key));
    final out = Uint8List(data.length);
    for (var off = 0; off + 16 <= data.length; off += 16) {
      aes.processBlock(data, off, out, off);
    }
    return out;
  }
}
