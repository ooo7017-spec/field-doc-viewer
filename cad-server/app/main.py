"""CAD(DWG/DXF) → PDF 변환 서버 (시험용).

- POST /convert  : 파일 하나(form 필드 이름 file) → PDF
- GET  /         : 브라우저에서 바로 시험해 보는 올리기 화면
- GET  /health   : 상태 확인

보안·정리
- 파일 크기 제한(MAX_UPLOAD_MB, 기본 30MB)
- 올린 파일과 결과 PDF는 응답을 보낸 즉시 지움. 혹시 남은 것도 10분마다 지움
- 한 번에 1건만 변환(무료 서버 메모리 보호), IP당 시간당 횟수 제한
"""
from __future__ import annotations

import asyncio
import logging
import os
import shutil
import time
import uuid
from contextlib import asynccontextmanager
from collections import defaultdict, deque
from pathlib import Path
from urllib.parse import quote

from fastapi import FastAPI, File, Form, Request, UploadFile
from fastapi.concurrency import run_in_threadpool
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse
from starlette.background import BackgroundTask

from .engines import ConvertError, ConvertOptions, get_engine

MAX_MB = int(os.environ.get("MAX_UPLOAD_MB", "30"))
TIMEOUT = int(os.environ.get("CONVERT_TIMEOUT", "150"))
PER_HOUR = int(os.environ.get("CONVERTS_PER_HOUR", "30"))
JOBS = Path(os.environ.get("JOB_DIR", "/tmp/cad-jobs"))
ORIGINS = [o.strip() for o in os.environ.get("ALLOWED_ORIGINS", "*").split(",") if o.strip()]
ALLOWED_EXT = {".dwg", ".dxf"}

engine = get_engine()


@asynccontextmanager
async def lifespan(_app):
    shutil.rmtree(JOBS, ignore_errors=True)
    JOBS.mkdir(parents=True, exist_ok=True)

    async def loop() -> None:
        while True:
            await asyncio.sleep(600)
            sweep()

    task = asyncio.create_task(loop())
    yield
    task.cancel()


app = FastAPI(title="현장문서 CAD→PDF 변환 (시험)", docs_url=None, redoc_url=None, lifespan=lifespan)
app.add_middleware(
    CORSMiddleware,
    allow_origins=ORIGINS,
    allow_methods=["GET", "POST"],
    allow_headers=["*"],
    expose_headers=["Content-Disposition"],
)

busy = asyncio.Semaphore(1)
hits: dict[str, deque] = defaultdict(deque)


def err(status: int, msg: str) -> JSONResponse:
    return JSONResponse({"error": msg}, status_code=status)


def client_ip(req: Request) -> str:
    fwd = req.headers.get("x-forwarded-for", "")
    return fwd.split(",")[0].strip() if fwd else (req.client.host if req.client else "?")


def rate_ok(ip: str) -> bool:
    now = time.time()
    q = hits[ip]
    while q and now - q[0] > 3600:
        q.popleft()
    if len(q) >= PER_HOUR:
        return False
    q.append(now)
    return True


def sweep(max_age: float = 600) -> None:
    """10분 넘게 남은 작업 폴더를 지운다(서버가 중간에 멈췄을 때 대비)."""
    if not JOBS.exists():
        return
    now = time.time()
    for d in JOBS.iterdir():
        try:
            if now - d.stat().st_mtime > max_age:
                shutil.rmtree(d, ignore_errors=True)
        except FileNotFoundError:
            pass


@app.get("/health")
async def health() -> dict:
    return {"ok": True, "engine": engine.name, "engine_version": engine.version(), "max_upload_mb": MAX_MB}


@app.post("/convert")
async def convert(
    request: Request,
    file: UploadFile = File(...),
    color: str = Form("gray"),
    pages: str = Form("all"),
):
    name = Path(file.filename or "drawing.dwg").name
    ext = Path(name).suffix.lower()
    if ext not in ALLOWED_EXT:
        return err(415, "DWG 또는 DXF 파일만 바꿀 수 있어요.")
    if not rate_ok(client_ip(request)):
        return err(429, f"한 시간에 {PER_HOUR}번까지 바꿀 수 있어요. 잠시 뒤에 다시 해 주세요.")

    job = JOBS / uuid.uuid4().hex
    job.mkdir(parents=True)
    src = job / f"input{ext}"
    out = job / "output.pdf"
    keep = False
    try:
        # 크기 제한을 넘으면 끝까지 받지 않고 바로 멈춘다
        size = 0
        with src.open("wb") as fh:
            while chunk := await file.read(1024 * 1024):
                size += len(chunk)
                if size > MAX_MB * 1024 * 1024:
                    return err(413, f"파일이 너무 커요. {MAX_MB}MB까지 올릴 수 있어요.")
                fh.write(chunk)
        if size == 0:
            return err(400, "빈 파일이에요.")

        try:
            await asyncio.wait_for(busy.acquire(), timeout=60)
        except asyncio.TimeoutError:
            return err(503, "다른 도면을 바꾸는 중이에요. 잠시 뒤에 다시 해 주세요.")
        try:
            opts = ConvertOptions(color=color, pages=pages, timeout=TIMEOUT)
            started = time.monotonic()
            await run_in_threadpool(engine.convert, src, out, job, opts)
            took = time.monotonic() - started
        except ConvertError as exc:
            return err(422, str(exc))
        except Exception:
            logging.exception("convert failed")
            return err(500, "변환 중 알 수 없는 문제가 생겼어요.")
        finally:
            busy.release()

        pdf_name = Path(name).stem + ".pdf"
        keep = True  # 응답을 다 보낸 뒤 BackgroundTask가 지운다
        return FileResponse(
            out,
            media_type="application/pdf",
            headers={
                "Content-Disposition": f"inline; filename*=UTF-8''{quote(pdf_name)}",
                "X-Convert-Seconds": f"{took:.1f}",
                "X-Engine": engine.name,
                "Cache-Control": "no-store",
            },
            background=BackgroundTask(shutil.rmtree, job, ignore_errors=True),
        )
    finally:
        await file.close()
        if not keep:
            shutil.rmtree(job, ignore_errors=True)


@app.get("/", response_class=HTMLResponse)
async def index() -> str:
    return (Path(__file__).parent / "index.html").read_text(encoding="utf-8").replace("{{MAX_MB}}", str(MAX_MB))
