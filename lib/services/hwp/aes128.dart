import 'dart:typed_data';

/// AES-128 풀기 (ECB). 한글 "배포용 문서"의 본문을 여는 데만 쓴다.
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
