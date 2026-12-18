import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;

/// AES-128 풀기 (ECB). 한글 "배포용 문서"의 본문을 여는 데 쓴다.
class Aes128 {
  Aes128(Uint8List key) : _rk = _expand(key);

  final Uint8List _rk;

  static final Uint8List _sbox = _makeSbox();
  static final Uint8List _inv = () {
    final inv = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      inv[_sbox[i]] = i;
    }
    return inv;
  }();

  static int _xt(int a) => ((a << 1) ^ ((a & 0x80) != 0 ? 0x1B : 0)) & 0xFF;

  static int _mul(int a, int b) {
    var r = 0;
    while (b > 0) {
      if (b & 1 != 0) r ^= a;
      a = _xt(a);
      b >>= 1;
    }
    return r;
  }

  static Uint8List _makeSbox() {
    final s = Uint8List(256);
    var p = 1, q = 1;
    do {
      p = p ^ _xt(p); // p * 3
      q = (q ^ (q << 1)) & 0xFF;
      q = (q ^ (q << 2)) & 0xFF;
      q = (q ^ (q << 4)) & 0xFF;
      if (q & 0x80 != 0) q ^= 0x09;
      final x = q ^ _rotl(q, 1) ^ _rotl(q, 2) ^ _rotl(q, 3) ^ _rotl(q, 4);
      s[p] = (x ^ 0x63) & 0xFF;
    } while (p != 1);
    s[0] = 0x63;
    return s;
  }

  static int _rotl(int x, int n) => ((x << n) | (x >> (8 - n))) & 0xFF;

  static Uint8List _expand(Uint8List key) {
    final w = Uint8List(176)..setRange(0, 16, key);
    var rcon = 1;
    for (var i = 16; i < 176; i += 4) {
      var t0 = w[i - 4], t1 = w[i - 3], t2 = w[i - 2], t3 = w[i - 1];
      if (i % 16 == 0) {
        final tmp = t0;
        t0 = _sbox[t1] ^ rcon;
        t1 = _sbox[t2];
        t2 = _sbox[t3];
        t3 = _sbox[tmp];
        rcon = _xt(rcon);
      }
      w[i] = w[i - 16] ^ t0;
      w[i + 1] = w[i - 15] ^ t1;
      w[i + 2] = w[i - 14] ^ t2;
      w[i + 3] = w[i - 13] ^ t3;
    }
    return w;
  }

  /// 16바이트 단위로 푼다. 남는 끝부분은 그대로 둔다.
  Uint8List decryptEcb(Uint8List data) {
    final out = Uint8List.fromList(data);
    final s = Uint8List(16);
    for (var o = 0; o + 16 <= out.length; o += 16) {
      for (var i = 0; i < 16; i++) {
        s[i] = out[o + i] ^ _rk[160 + i];
      }
      for (var round = 9; round >= 0; round--) {
        _invShiftSub(s);
        for (var i = 0; i < 16; i++) {
          s[i] ^= _rk[round * 16 + i];
        }
        if (round > 0) _invMix(s);
      }
      out.setRange(o, o + 16, s);
    }
    return out;
  }

  static void _invShiftSub(Uint8List s) {
    final t = Uint8List.fromList(s);
    for (var c = 0; c < 4; c++) {
      for (var r = 0; r < 4; r++) {
        s[((c + r) % 4) * 4 + r] = _inv[t[c * 4 + r]];
      }
    }
  }

  static void _invMix(Uint8List s) {
    for (var c = 0; c < 4; c++) {
      final a0 = s[c * 4], a1 = s[c * 4 + 1], a2 = s[c * 4 + 2], a3 = s[c * 4 + 3];
      s[c * 4] = _mul(a0, 14) ^ _mul(a1, 11) ^ _mul(a2, 13) ^ _mul(a3, 9);
      s[c * 4 + 1] = _mul(a0, 9) ^ _mul(a1, 14) ^ _mul(a2, 11) ^ _mul(a3, 13);
      s[c * 4 + 2] = _mul(a0, 13) ^ _mul(a1, 9) ^ _mul(a2, 14) ^ _mul(a3, 11);
      s[c * 4 + 3] = _mul(a0, 11) ^ _mul(a1, 13) ^ _mul(a2, 9) ^ _mul(a3, 14);
    }
  }
}

/// 암호 건 한글 5.0(.hwp) 문서의 스트림 풀기.
/// 한글 7.0 이후 방식(EncryptVersion 4): 암호의 SHA-1 앞 16바이트를 열쇠로 한
/// AES-128 "1비트 CFB"(IV는 0). 한 비트마다 AES를 한 번 돌리므로 빨리 돌도록
/// 32비트 표(T-table)로 암호화하고, 마지막 라운드는 필요한 맨 앞 비트만 구한다.
class HwpPasswordCipher {
  HwpPasswordCipher(Uint8List key) : _rk = _words(Aes128._expand(key));

  /// 한글 암호(글자)로 만든 열쇠
  factory HwpPasswordCipher.fromPassword(String password) => HwpPasswordCipher(keyFor(password));

  final Uint32List _rk;

  /// 암호 → 열쇠. 각 바이트 앞에 바로 앞 바이트(처음은 0xEC)를 왼쪽으로 1비트 돌려 끼운 뒤 SHA-1.
  static Uint8List keyFor(String password) {
    final pw = utf8.encode(password);
    final input = Uint8List(pw.length * 2);
    for (var i = 0; i < pw.length; i++) {
      final prev = i == 0 ? 0xEC : pw[i - 1];
      input[i * 2] = ((prev << 1) | (prev >> 7)) & 0xFF;
      input[i * 2 + 1] = pw[i];
    }
    return Uint8List.fromList(c.sha1.convert(input).bytes.sublist(0, 16));
  }

  static Uint32List _words(Uint8List b) {
    final w = Uint32List(b.length ~/ 4);
    for (var i = 0; i < w.length; i++) {
      w[i] = (b[i * 4] << 24) | (b[i * 4 + 1] << 16) | (b[i * 4 + 2] << 8) | b[i * 4 + 3];
    }
    return w;
  }

  static final List<Uint32List> _te = () {
    final t0 = Uint32List(256), t1 = Uint32List(256), t2 = Uint32List(256), t3 = Uint32List(256);
    for (var x = 0; x < 256; x++) {
      final s = Aes128._sbox[x];
      final s2 = Aes128._xt(s), s3 = s2 ^ s;
      final v = (s2 << 24) | (s << 16) | (s << 8) | s3;
      t0[x] = v;
      t1[x] = ((v >> 8) | (v << 24)) & 0xFFFFFFFF;
      t2[x] = ((v >> 16) | (v << 16)) & 0xFFFFFFFF;
      t3[x] = ((v >> 24) | (v << 8)) & 0xFFFFFFFF;
    }
    return [t0, t1, t2, t3];
  }();

  /// 스트림 하나를 푼다 (길이는 그대로)
  Uint8List decrypt(Uint8List data) {
    final out = Uint8List(data.length);
    final te0 = _te[0], te1 = _te[1], te2 = _te[2], te3 = _te[3];
    final sbox = Aes128._sbox;
    final rk = _rk;
    final last = rk[40] >> 24;
    // 128비트 시프트 레지스터 (r0이 맨 앞)
    var r0 = 0, r1 = 0, r2 = 0, r3 = 0;
    for (var i = 0; i < data.length; i++) {
      final inByte = data[i];
      var outByte = 0;
      for (var bit = 7; bit >= 0; bit--) {
        // AES-128 암호화 (마지막 라운드는 첫 바이트만)
        var s0 = r0 ^ rk[0], s1 = r1 ^ rk[1], s2 = r2 ^ rk[2], s3 = r3 ^ rk[3];
        var k = 4;
        for (var round = 1; round < 10; round++, k += 4) {
          final t0 = te0[s0 >> 24] ^ te1[(s1 >> 16) & 0xFF] ^ te2[(s2 >> 8) & 0xFF] ^ te3[s3 & 0xFF] ^ rk[k];
          final t1 = te0[s1 >> 24] ^ te1[(s2 >> 16) & 0xFF] ^ te2[(s3 >> 8) & 0xFF] ^ te3[s0 & 0xFF] ^ rk[k + 1];
          final t2 = te0[s2 >> 24] ^ te1[(s3 >> 16) & 0xFF] ^ te2[(s0 >> 8) & 0xFF] ^ te3[s1 & 0xFF] ^ rk[k + 2];
          final t3 = te0[s3 >> 24] ^ te1[(s0 >> 16) & 0xFF] ^ te2[(s1 >> 8) & 0xFF] ^ te3[s2 & 0xFF] ^ rk[k + 3];
          s0 = t0;
          s1 = t1;
          s2 = t2;
          s3 = t3;
        }
        final msb = (sbox[s0 >> 24] ^ last) >> 7;
        final inBit = (inByte >> bit) & 1;
        outByte |= (inBit ^ msb) << bit;
        // 푸는 쪽은 암호문 비트를 레지스터에 밀어 넣는다
        r0 = ((r0 << 1) | (r1 >> 31)) & 0xFFFFFFFF;
        r1 = ((r1 << 1) | (r2 >> 31)) & 0xFFFFFFFF;
        r2 = ((r2 << 1) | (r3 >> 31)) & 0xFFFFFFFF;
        r3 = ((r3 << 1) | inBit) & 0xFFFFFFFF;
      }
      out[i] = outByte;
    }
    return out;
  }
}
