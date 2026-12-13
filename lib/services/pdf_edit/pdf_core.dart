// 아주 작은 PDF 읽기·쓰기 도구 (메모 사본 만들기용).
//
// 원본 PDF는 한 바이트도 바꾸지 않고, 바뀐 페이지와 새 개체만 파일 끝에 덧붙인다(증분 저장).
// 그래서 원본의 선·글자·글꼴은 그대로 남는다. 원본의 그림·글자 내용(content stream)은 풀지 않는다.
import 'dart:convert';
import 'dart:typed_data';

/// PDF 이름 (/Type 등). 슬래시 없이, #xx 를 푼 글자로 보관한다.
class PdfName {
  const PdfName(this.name);
  final String name;
  @override
  bool operator ==(Object other) => other is PdfName && other.name == name;
  @override
  int get hashCode => name.hashCode;
  @override
  String toString() => '/$name';
}

/// 간접 참조 (12 0 R)
class PdfRef {
  const PdfRef(this.num, [this.gen = 0]);
  final int num;
  final int gen;
  @override
  bool operator ==(Object other) => other is PdfRef && other.num == num && other.gen == gen;
  @override
  int get hashCode => Object.hash(num, gen);
  @override
  String toString() => '$num $gen R';
}

/// 문자열 (바이트 그대로)
class PdfString {
  PdfString(this.bytes);
  final Uint8List bytes;

  /// 사람이 읽는 글자 → PDF 글자 (UTF-16BE, 앞에 FE FF)
  factory PdfString.text(String s) {
    final out = <int>[0xFE, 0xFF];
    for (final u in s.codeUnits) {
      out
        ..add(u >> 8)
        ..add(u & 0xFF);
    }
    return PdfString(Uint8List.fromList(out));
  }

  factory PdfString.ascii(String s) => PdfString(Uint8List.fromList(latin1.encode(s)));
}

/// 스트림 개체: 사전 + 바이트 (원래 압축된 그대로)
class PdfStream {
  PdfStream(this.dict, this.raw);
  final Map<String, Object?> dict;
  Uint8List raw;
}

typedef PdfDict = Map<String, Object?>;

class PdfFormatException implements Exception {
  PdfFormatException(this.message);
  final String message;
  @override
  String toString() => 'PDF 형식 오류: $message';
}

bool _isWs(int c) => c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32;
bool _isDelim(int c) =>
    c == 0x28 || c == 0x29 || c == 0x3C || c == 0x3E || c == 0x5B || c == 0x5D || c == 0x7B || c == 0x7D || c == 0x2F || c == 0x25;
bool _isRegular(int c) => !_isWs(c) && !_isDelim(c);

class _Keyword {
  const _Keyword(this.word);
  final String word;
}

/// 바이트에서 PDF 개체를 읽는 파서.
class PdfParser {
  PdfParser(this.data, [this.pos = 0]);
  final Uint8List data;
  int pos;

  int get length => data.length;

  void skipWs() {
    while (pos < data.length) {
      final c = data[pos];
      if (_isWs(c)) {
        pos++;
      } else if (c == 0x25) {
        // % 주석
        while (pos < data.length && data[pos] != 10 && data[pos] != 13) {
          pos++;
        }
      } else {
        break;
      }
    }
  }

  /// 다음 토큰을 개체로 (배열·사전 포함). 키워드는 _Keyword.
  Object? _token() {
    skipWs();
    if (pos >= data.length) throw PdfFormatException('파일 끝');
    final c = data[pos];
    if (c == 0x2F) return _name();
    if (c == 0x28) return _literalString();
    if (c == 0x3C) {
      if (pos + 1 < data.length && data[pos + 1] == 0x3C) {
        pos += 2;
        return _dict();
      }
      return _hexString();
    }
    if (c == 0x5B) {
      pos++;
      return _array();
    }
    if (c == 0x5D || c == 0x3E) {
      pos++;
      if (c == 0x3E && pos < data.length && data[pos] == 0x3E) pos++;
      return _Keyword(c == 0x5D ? ']' : '>>');
    }
    if (c == 0x7B || c == 0x7D) {
      pos++;
      return _Keyword(String.fromCharCode(c));
    }
    final start = pos;
    while (pos < data.length && _isRegular(data[pos])) {
      pos++;
    }
    if (pos == start) {
      pos++;
      return _Keyword(String.fromCharCode(c));
    }
    final word = latin1.decode(data.sublist(start, pos));
    final n = num.tryParse(word);
    if (n != null) return n;
    if (word.startsWith('.') || word.startsWith('-.') || word.startsWith('+')) {
      final m = num.tryParse(word.replaceFirst('+', '').replaceFirst(RegExp(r'^(-?)\.'), r'$10.'));
      if (m != null) return m;
    }
    if (word == 'true') return true;
    if (word == 'false') return false;
    if (word == 'null') return null;
    return _Keyword(word);
  }

  /// 개체 하나 (정수 두 개 + R 이면 참조)
  Object? readObject() {
    final t = _token();
    if (t is _Keyword) throw PdfFormatException('예상 못 한 "${t.word}" (위치 $pos)');
    return _maybeRef(t);
  }

  Object? _maybeRef(Object? t) {
    if (t is int && t >= 0) {
      final save = pos;
      try {
        final g = _token();
        if (g is int && g >= 0) {
          final r = _token();
          if (r is _Keyword && r.word == 'R') return PdfRef(t, g);
        }
      } catch (_) {}
      pos = save;
    }
    return t;
  }

  PdfName _name() {
    pos++; // '/'
    final bytes = <int>[];
    while (pos < data.length && _isRegular(data[pos])) {
      final c = data[pos];
      if (c == 0x23 && pos + 2 < data.length) {
        final h = int.tryParse(latin1.decode(data.sublist(pos + 1, pos + 3)), radix: 16);
        if (h != null) {
          bytes.add(h);
          pos += 3;
          continue;
        }
      }
      bytes.add(c);
      pos++;
    }
    return PdfName(latin1.decode(bytes));
  }

  PdfString _literalString() {
    pos++; // (
    final out = <int>[];
    var depth = 1;
    while (pos < data.length) {
      var c = data[pos++];
      if (c == 0x5C) {
        if (pos >= data.length) break;
        c = data[pos++];
        switch (c) {
          case 0x6E:
            out.add(10);
          case 0x72:
            out.add(13);
          case 0x74:
            out.add(9);
          case 0x62:
            out.add(8);
          case 0x66:
            out.add(12);
          case 0x0D:
            if (pos < data.length && data[pos] == 0x0A) pos++;
          case 0x0A:
            break;
          default:
            if (c >= 0x30 && c <= 0x37) {
              var v = c - 0x30;
              for (var k = 0; k < 2 && pos < data.length && data[pos] >= 0x30 && data[pos] <= 0x37; k++) {
                v = v * 8 + data[pos++] - 0x30;
              }
              out.add(v & 0xFF);
            } else {
              out.add(c);
            }
        }
        continue;
      }
      if (c == 0x28) depth++;
      if (c == 0x29) {
        depth--;
        if (depth == 0) break;
      }
      out.add(c);
    }
    return PdfString(Uint8List.fromList(out));
  }

  PdfString _hexString() {
    pos++; // <
    final digits = <int>[];
    while (pos < data.length && data[pos] != 0x3E) {
      final c = data[pos++];
      final v = c >= 0x30 && c <= 0x39
          ? c - 0x30
          : c >= 0x41 && c <= 0x46
              ? c - 0x37
              : c >= 0x61 && c <= 0x66
                  ? c - 0x57
                  : -1;
      if (v >= 0) digits.add(v);
    }
    pos++; // >
    if (digits.length.isOdd) digits.add(0);
    final out = Uint8List(digits.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = digits[i * 2] * 16 + digits[i * 2 + 1];
    }
    return PdfString(out);
  }

  List<Object?> _array() {
    final out = <Object?>[];
    while (true) {
      final t = _token();
      if (t is _Keyword) {
        if (t.word == ']') return out;
        throw PdfFormatException('배열 안에 "${t.word}"');
      }
      out.add(_maybeRef(t));
    }
  }

  PdfDict _dict() {
    final out = <String, Object?>{};
    while (true) {
      final k = _token();
      if (k is _Keyword && k.word == '>>') return out;
      if (k is! PdfName) throw PdfFormatException('사전 열쇠가 이름이 아님 (위치 $pos)');
      final v = _token();
      if (v is _Keyword) {
        if (v.word == '>>') {
          out[k.name] = null;
          return out;
        }
        throw PdfFormatException('사전 값 자리에 "${v.word}"');
      }
      out[k.name] = _maybeRef(v);
    }
  }

  /// "N G obj ... endobj" 하나. [streamLength]는 /Length 참조를 풀어 주는 함수.
  ({int num, int gen, Object? value}) readIndirect(int? Function(Object? lengthValue) streamLength) {
    final n = _token();
    final g = _token();
    final o = _token();
    if (n is! int || g is! int || o is! _Keyword || o.word != 'obj') {
      throw PdfFormatException('개체 시작이 아님 (위치 $pos)');
    }
    final v = readObject();
    if (v is PdfDict) {
      final save = pos;
      skipWs();
      if (_startsWith('stream')) {
        pos += 6;
        if (pos < data.length && data[pos] == 0x0D) pos++;
        if (pos < data.length && data[pos] == 0x0A) pos++;
        final start = pos;
        var len = streamLength(v['Length']);
        if (len == null || len < 0 || start + len > data.length || !_endstreamNear(start + len)) {
          len = _findEndstream(start) - start;
        }
        pos = start + len;
        return (num: n, gen: g, value: PdfStream(v, Uint8List.sublistView(data, start, start + len)));
      }
      pos = save;
    }
    return (num: n, gen: g, value: v);
  }

  bool _startsWith(String s) {
    if (pos + s.length > data.length) return false;
    for (var i = 0; i < s.length; i++) {
      if (data[pos + i] != s.codeUnitAt(i)) return false;
    }
    return true;
  }

  bool _endstreamNear(int at) {
    var p = at;
    while (p < data.length && _isWs(data[p])) {
      p++;
    }
    final save = pos;
    pos = p;
    final ok = _startsWith('endstream');
    pos = save;
    return ok;
  }

  int _findEndstream(int from) {
    final key = latin1.encode('endstream');
    outer:
    for (var i = from; i + key.length <= data.length; i++) {
      for (var k = 0; k < key.length; k++) {
        if (data[i + k] != key[k]) continue outer;
      }
      // 앞의 줄바꿈은 내용이 아님
      var end = i;
      if (end > from && data[end - 1] == 0x0A) end--;
      if (end > from && data[end - 1] == 0x0D) end--;
      return end;
    }
    throw PdfFormatException('endstream 없음');
  }
}

/// 개체 → PDF 글자(바이트)
class PdfSerializer {
  static void write(BytesBuilder out, Object? v) {
    if (v == null) {
      _s(out, 'null');
    } else if (v is bool) {
      _s(out, v ? 'true' : 'false');
    } else if (v is int) {
      _s(out, '$v');
    } else if (v is double) {
      _s(out, number(v));
    } else if (v is PdfName) {
      out.addByte(0x2F);
      for (final c in latin1.encode(v.name)) {
        if (c < 0x21 || c > 0x7E || c == 0x23 || _isDelim(c)) {
          _s(out, '#${c.toRadixString(16).padLeft(2, '0')}');
        } else {
          out.addByte(c);
        }
      }
    } else if (v is PdfRef) {
      _s(out, '${v.num} ${v.gen} R');
    } else if (v is PdfString) {
      out.addByte(0x3C);
      for (final b in v.bytes) {
        _s(out, b.toRadixString(16).padLeft(2, '0'));
      }
      out.addByte(0x3E);
    } else if (v is List) {
      out.addByte(0x5B);
      for (var i = 0; i < v.length; i++) {
        if (i > 0) out.addByte(0x20);
        write(out, v[i]);
      }
      out.addByte(0x5D);
    } else if (v is Map<String, Object?>) {
      _s(out, '<<');
      for (final e in v.entries) {
        write(out, PdfName(e.key));
        out.addByte(0x20);
        write(out, e.value);
        out.addByte(0x0A);
      }
      _s(out, '>>');
    } else if (v is PdfStream) {
      final d = {...v.dict, 'Length': v.raw.length};
      write(out, d);
      _s(out, '\nstream\n');
      out.add(v.raw);
      _s(out, '\nendstream');
    } else if (v is num) {
      _s(out, number(v.toDouble()));
    } else {
      throw ArgumentError('PDF로 쓸 수 없는 값: $v');
    }
  }

  static String number(double v) {
    if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
    var s = v.toStringAsFixed(5);
    s = s.replaceFirst(RegExp(r'0+$'), '');
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
    return s == '-0' ? '0' : s;
  }

  static void _s(BytesBuilder out, String s) => out.add(latin1.encode(s));
}
