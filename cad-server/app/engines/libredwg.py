"""무료 엔진: GNU LibreDWG(dwg2dxf, GPL) + ezdxf(MIT)로 PDF 그리기.

1) DWG → DXF : LibreDWG의 dwg2dxf 프로그램
2) DXF → PDF : ezdxf drawing 기능(PyMuPDF 백엔드), 별도 프로세스(render_dxf.py)에서 실행
   - 시간 제한을 넘기면 프로세스를 끝내서 메모리를 바로 돌려받는다.
"""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

from .base import ConvertError, ConvertOptions, Engine

DWG2DXF = os.environ.get("DWG2DXF", shutil.which("dwg2dxf") or "dwg2dxf")


class LibreDwgEngine(Engine):
    name = "libredwg"

    def version(self) -> str:
        try:
            out = subprocess.run([DWG2DXF, "--version"], capture_output=True, text=True, errors="replace", timeout=10)
            return (out.stdout or out.stderr).strip().splitlines()[0]
        except Exception:
            return "unknown"

    def convert(self, src: Path, out_pdf: Path, workdir: Path, opts: ConvertOptions) -> None:
        deadline = time.monotonic() + opts.timeout
        ext = src.suffix.lower()
        if ext == ".dwg":
            dxf = workdir / "drawing.dxf"
            try:
                proc = subprocess.run(
                    [DWG2DXF, "-y", "-o", str(dxf), str(src)],
                    capture_output=True, text=True, errors="replace", timeout=max(5, deadline - time.monotonic()),
                    cwd=workdir,
                )
            except subprocess.TimeoutExpired:
                raise ConvertError("도면 읽기 시간이 너무 오래 걸려 멈췄어요.")
            if not dxf.exists() or dxf.stat().st_size == 0:
                print("dwg2dxf:", (proc.stderr or "")[-500:], file=sys.stderr)
                raise ConvertError("DWG를 읽지 못했어요. 파일이 손상됐거나 아직 지원하지 않는 버전일 수 있어요.")
            src.unlink(missing_ok=True)  # 원본은 더 필요 없으니 바로 지움
        elif ext == ".dxf":
            dxf = src
        else:
            raise ConvertError("DWG 또는 DXF 파일만 바꿀 수 있어요.")

        render = Path(__file__).resolve().parent.parent / "render_dxf.py"
        try:
            proc = subprocess.run(
                [sys.executable, "-I", str(render), str(dxf), str(out_pdf), opts.color, opts.pages],
                capture_output=True, text=True, errors="replace", timeout=max(5, deadline - time.monotonic()),
                cwd=workdir,
            )
        except subprocess.TimeoutExpired:
            raise ConvertError("PDF 그리기 시간이 너무 오래 걸려 멈췄어요. 도면이 너무 클 수 있어요.")
        if proc.returncode != 0 or not out_pdf.exists():
            msg = (proc.stderr or "").strip().splitlines()
            # render_dxf.py는 사용자용 메시지를 "ERROR: "로 시작해 남긴다
            user = [l[7:] for l in msg if l.startswith("ERROR: ")]
            if proc.returncode < 0 or proc.returncode == 137:
                raise ConvertError("서버 메모리가 모자라 멈췄어요. 도면이 너무 클 수 있어요.")
            raise ConvertError(user[-1] if user else "PDF를 만들지 못했어요.")
