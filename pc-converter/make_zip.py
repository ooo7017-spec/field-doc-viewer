"""사무실 PC용 설치 묶음(zip) 만들기: python3 make_zip.py <출력.zip>
윈도우 PowerShell 5.1이 한글을 바르게 읽도록 .ps1/.txt는 UTF-8(BOM) + CRLF로 바꿔 넣는다."""
import sys, zipfile, pathlib

here = pathlib.Path(__file__).parent
out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else 'field-doc-pdf-converter.zip')
files = ['1_설치.bat', '2_상태보기.bat', '3_끄기.bat', '4_지우기.bat', '5_테스트.bat', '설치안내.txt',
         'install.ps1', 'watcher.ps1', 'convert-one.ps1', 'lib.ps1', 'dialog-watch.ps1', 'fdv_gray.ctb']
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for f in files:
        data = (here / f).read_bytes()
        if f.endswith(('.ps1', '.txt')):
            text = data.decode('utf-8').lstrip('﻿').replace('\r\n', '\n').replace('\n', '\r\n')
            data = '﻿'.encode('utf-8') + text.encode('utf-8')
        z.writestr('현장문서_PDF변환기/' + f, data)
print(out)
