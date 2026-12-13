"""출력 스타일(fdv_gray.ctb) 만들기: python3 make_ctb.py  (ezdxf 필요)
모든 색은 검정 선, 254번 색(변환기가 꽉 찬 채움에 입히는 색)만 옅은 회색으로 찍는다.
ezdxf의 CTB 저장은 리눅스에서 머리 크기가 틀어져서(long 8바이트) 직접 쓴다."""
import sys, zlib, struct, pathlib
from ezdxf.addons import acadctb

GRAY = int(sys.argv[1]) if len(sys.argv) > 1 else 205

def _compress(stream, content):
    body = content.encode()
    if not body.endswith(b'\0'):
        body += b'\0'
    cb = zlib.compress(body)
    stream.write(b'PIAFILEVERSION_2.0,CTBVER1,compress\r\npmzlibcodec')
    stream.write(struct.pack('<III', zlib.adler32(cb), len(body), len(cb)))
    stream.write(cb)

acadctb._compress = _compress
c = acadctb.new_ctb()
c.description = 'Field Doc Viewer: black lines, light gray solid fills (ACI 254)'
for i in range(1, 256):
    c[i].color = (0, 0, 0)
c[254].color = (GRAY, GRAY, GRAY)
c[254].dithering = False
out = pathlib.Path(__file__).parent / 'fdv_gray.ctb'
c.save(str(out))
r = acadctb.load(str(out))
assert r[1].color == (0, 0, 0) and r[254].color == (GRAY, GRAY, GRAY)
print(out, GRAY)
