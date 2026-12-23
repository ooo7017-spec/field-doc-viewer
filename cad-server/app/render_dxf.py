"""DXF → PDF (ezdxf + PyMuPDF). 서버가 별도 프로세스로 실행한다(시간 제한·메모리 회수용).

사용: python render_dxf.py in.dxf out.pdf info.json color pages [files_dir]
  color: gray | color | black
  pages: auto | model | layouts | all
  files_dir: 함께 올린 외부참조 파일(DWG/DXF)이 있는 폴더

출력 규칙은 사무실 PC 변환기(pc-converter/convert-one.ps1)와 같다 (pages=auto):
  1) 배치(레이아웃)에 그린 내용이 있으면: 배치마다 한 페이지 (배치의 용지 크기)
  2) 배치가 없으면: 모델에서 도곽을 찾아 도곽마다 한 페이지
     도곽이 A0~A4 x 표준 축척(1/100 등)과 맞으면 그 용지·축척 그대로
  3) 도곽을 못 찾으면: 모델 전체를 A1 한 장
외부참조는 함께 올린 파일에서 같은 이름을 찾아 넣고, 없으면 이름을 info.json에 남긴다.
사용자에게 보여 줄 오류는 stderr에 "ERROR: "로 시작해 적는다.
"""
from __future__ import annotations

import json
import logging
import math
import os
import re
import subprocess
import sys
import unicodedata
from pathlib import Path

import ezdxf
import pymupdf
from ezdxf import bbox as ezbbox
from ezdxf import recover, xref
from ezdxf.addons.drawing import Frontend, RenderContext, config, layout
from ezdxf.addons.drawing import pymupdf as mupdf_backend
from ezdxf.addons.drawing.recorder import Recorder
from ezdxf.fonts import font_manager as fm_module
from ezdxf.math import BoundingBox2d, Vec2, Vec3

# 한글 글꼴: 도면 글꼴(굴림, whgtxt.shx 등)이 서버에 없으면 나눔고딕으로 대신 그린다.
fm_module.DEFAULT_FONTS.insert(0, "NanumGothic.ttf")

DWG2DXF = os.environ.get("DWG2DXF", "dwg2dxf")
A1 = (841.0, 594.0)
MARGIN = 5.0
# gray = PC 변환기의 fdv_gray.ctb와 같게: 모든 선은 검정, 254번 색(꽉 찬 채움)만 옅은 회색(205)
FILL_GRAY = "#cdcdcd"
ACI254 = "#cccccc"
COLOR = {
    "gray": config.ColorPolicy.COLOR,
    "color": config.ColorPolicy.COLOR,
    "black": config.ColorPolicy.BLACK,
}

# PC 변환기(lib.ps1)와 같은 용지·축척 표
PAPERS = [("A0", 1189.0, 841.0), ("A1", 841.0, 594.0), ("A2", 594.0, 420.0), ("A3", 420.0, 297.0), ("A4", 297.0, 210.0)]
SCALES = [1, 2, 5, 10, 20, 25, 30, 40, 50, 60, 75, 100, 120, 150, 200, 250, 300, 400, 500,
          600, 700, 800, 1000, 1200, 1500, 2000, 2500, 3000, 5000]


def fail(msg: str) -> None:
    print("ERROR: " + msg, file=sys.stderr)
    sys.exit(2)


def log(msg: str) -> None:
    print(msg, file=sys.stderr)


def nfc(s: str) -> str:
    # 아이폰은 한글 파일 이름을 자모 분리(NFD)로 보내기도 한다
    return unicodedata.normalize("NFC", s).lower()


# ───────────────────────── 외부참조 ─────────────────────────

class XrefResolver:
    """함께 올린 파일에서 외부참조를 이름으로 찾아 블록 안에 넣는다(바인드)."""

    def __init__(self, files_dir: Path | None, workdir: Path) -> None:
        self.workdir = workdir
        self.by_name: dict[str, Path] = {}
        self.by_stem: dict[str, Path] = {}
        if files_dir and files_dir.is_dir():
            for p in sorted(files_dir.iterdir()):
                if p.suffix.lower() in (".dwg", ".dxf"):
                    self.by_name.setdefault(nfc(p.name), p)
                    self.by_stem.setdefault(nfc(p.stem), p)
        self.missing: list[str] = []
        self.found: list[str] = []
        self._dxf_cache: dict[Path, Path] = {}
        self._n = 0

    def find(self, xref_path: str) -> Path | None:
        name = re.split(r"[\\/]", xref_path.strip())[-1]
        if not name:
            return None
        key = nfc(name)
        if key in self.by_name:
            return self.by_name[key]
        stem = key.rsplit(".", 1)[0] if key.endswith((".dwg", ".dxf")) else key
        return self.by_stem.get(stem)

    def to_dxf(self, p: Path) -> Path:
        if p.suffix.lower() == ".dxf":
            return p
        if p in self._dxf_cache:
            return self._dxf_cache[p]
        self._n += 1
        out = self.workdir / f"xref_{self._n}.dxf"
        subprocess.run([DWG2DXF, "-y", "-o", str(out), str(p)], capture_output=True, timeout=300)
        if not out.exists() or out.stat().st_size == 0:
            raise IOError(f"외부참조 {p.name}을(를) 읽지 못함")
        self._dxf_cache[p] = out
        return out

    def bind_all(self, doc, depth: int = 0, chain: tuple = ()) -> None:
        for blk in list(doc.blocks):
            block = blk.block
            if block is None or not block.is_xref:
                continue
            xpath = block.dxf.get("xref_path", "") or blk.name
            label = re.split(r"[\\/]", xpath)[-1] or blk.name
            if depth > 0 and (block.dxf.flags & 8):
                continue  # 겹쳐 놓기(overlay)는 한 단계 아래부터는 보이지 않는 게 CAD 규칙
            src = self.find(xpath)
            if src is None or src in chain:
                if src is None and label not in self.missing:
                    self.missing.append(label)
                continue
            try:
                dxf = self.to_dxf(src)
                xdoc, _ = recover.readfile(str(dxf))
                self.bind_all(xdoc, depth + 1, chain + (src,))  # 외부참조 안의 외부참조
                if xdoc.dxfversion > doc.dxfversion:
                    doc.dxfversion = xdoc.dxfversion
                block.dxf.xref_path = str(dxf)
                xref.embed(blk, load_fn=lambda _f, d=xdoc: d)
                if src.name not in self.found:
                    self.found.append(src.name)
            except Exception as exc:  # 하나가 실패해도 나머지는 계속
                log(f"xref {label}: {exc!r}")
                if label not in self.missing:
                    self.missing.append(label)


# ───────────────────────── 도곽 찾기 (PC 변환기 FdvFrames와 같은 규칙) ─────────────────────────

class Box:
    __slots__ = ("x1", "y1", "x2", "y2", "kind", "name")

    def __init__(self, x1, y1, x2, y2, kind="", name=""):
        self.x1, self.y1, self.x2, self.y2 = x1, y1, x2, y2
        self.kind, self.name = kind, name

    @property
    def w(self):
        return self.x2 - self.x1

    @property
    def h(self):
        return self.y2 - self.y1

    @property
    def a(self):
        return self.w * self.h

    def ratio(self):
        return max(self.w, self.h) / min(self.w, self.h)

    def inside(self, o: "Box") -> bool:
        tx, ty = o.w * 0.01, o.h * 0.01
        return self.x1 >= o.x1 - tx and self.x2 <= o.x2 + tx and self.y1 >= o.y1 - ty and self.y2 <= o.y2 + ty


def paper_scale(w: float, h: float, tol_l=0.012, tol_s=0.012):
    """도곽 크기가 표준 용지 x 표준 축척과 맞으면 (용지이름, 긴변, 짧은변, N)"""
    L, S = max(w, h), min(w, h)
    best, best_err = None, 1.0
    for n in SCALES:
        for name, pl, ps in PAPERS:
            el, es = abs(L / n - pl) / pl, abs(S / n - ps) / ps
            if el <= tol_l and es <= tol_s and el + es < best_err:
                best, best_err = (name, pl, ps, n), el + es
    return best


def select_frames(c: list[Box], ext_w: float, ext_h: float) -> tuple[list[Box], bool]:
    valid = [b for b in c if b.w > 0 and b.h > 0 and math.isfinite(b.a)]
    exact = [b for b in valid if paper_scale(b.w, b.h)]
    if exact:
        mx = max(b.a for b in exact)
        r = _finish([b for b in exact if b.a >= 0.15 * mx], ext_w, ext_h)
        if r:
            return r, True
    groups: dict[str, list[Box]] = {}
    for b in valid:
        groups.setdefault(f"{round(math.log(b.w) * 80)}x{round(math.log(b.h) * 80)}", []).append(b)
    repeated = set()
    for g in groups.values():
        if len({(round(b.x1 / 10), round(b.y1 / 10)) for b in g}) >= 2:
            repeated.update(id(b) for b in g)
    p = [b for b in valid if 1.33 <= b.ratio() <= 1.52 or (id(b) in repeated and 1.15 <= b.ratio() <= 2.2)]
    if not p:
        return [], False
    q = []
    for o in p:  # 여러 장을 감싸는 큰 테두리는 뺀다
        inside = 0
        for cc in p:
            if cc is not o and 0.03 * o.a <= cc.a < 0.6 * o.a and cc.inside(o):
                inside += 1
                if inside >= 2:
                    break
        if inside < 2:
            q.append(o)
    if not q:
        return [], False
    mx = max(b.a for b in q)
    return _finish([b for b in q if b.a >= 0.15 * mx], ext_w, ext_h), False


def _finish(k: list[Box], ext_w: float, ext_h: float) -> list[Box]:
    keep = []
    for i, c in enumerate(k):  # 안쪽 테두리·표제란은 빼고, 같은 자리 겹침은 하나만
        drop = False
        for j, d in enumerate(k):
            if i != j and c.inside(d) and (not d.inside(c) or j < i):
                drop = True
                break
        if not drop:
            keep.append(c)
    if not keep:
        return []
    total = sum(b.a for b in keep)
    ext = max(ext_w * ext_h, 1e-9)
    if (len(keep) == 1 and total < 0.25 * ext) or (len(keep) >= 2 and total < 0.10 * ext):
        return []
    avg_h = sum(b.h for b in keep) / len(keep)
    keep.sort(key=lambda b: (-round(((b.y1 + b.y2) / 2) / (avg_h * 0.5)), b.x1))  # 위 줄부터, 왼쪽부터
    return keep


def rect_of(points) -> Box | None:
    pts = [(p[0], p[1]) for p in points]
    if len(pts) == 5 and abs(pts[0][0] - pts[4][0]) < 1e-6 and abs(pts[0][1] - pts[4][1]) < 1e-6:
        pts = pts[:4]
    if len(pts) != 4:
        return None
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    x1, x2, y1, y2 = min(xs), max(xs), min(ys), max(ys)
    tol = max(x2 - x1, y2 - y1) * 0.001
    for x, y in pts:
        if not ((abs(x - x1) <= tol or abs(x - x2) <= tol) and (abs(y - y1) <= tol or abs(y - y2) <= tol)):
            return None
    return Box(x1, y1, x2, y2, "rect")


def find_frames(doc, msp) -> tuple[list[Box], bool]:
    hdr = doc.header
    ext_w = ext_h = 0.0
    try:
        e1, e2 = Vec3(hdr["$EXTMIN"]), Vec3(hdr["$EXTMAX"])
        ext_w, ext_h = e2.x - e1.x, e2.y - e1.y
    except Exception:
        pass
    if not (0 < ext_w < 1e12 and 0 < ext_h < 1e12):
        e = ezbbox.extents(msp, fast=True)
        ext_w, ext_h = (e.size.x, e.size.y) if e.has_data else (1.0, 1.0)

    cands: list[Box] = []
    cache = ezbbox.Cache()
    defbox: dict[str, ezbbox.BoundingBox | None] = {}
    hidden = {l.dxf.name.lower() for l in doc.layers if l.is_off() or l.is_frozen()}

    def shown(e) -> bool:
        return e.dxf.get("layer", "0").lower() not in hidden

    for ins in msp.query("INSERT"):
        if not shown(ins):
            continue
        name = ins.dxf.name
        if name not in defbox:
            blk = doc.blocks.get(name)
            try:
                bb = ezbbox.extents(blk, fast=True, cache=cache) if blk is not None else None
                defbox[name] = bb if bb is not None and bb.has_data else None
            except Exception:
                defbox[name] = None
        bb = defbox[name]
        if bb is None:
            continue
        try:
            m = ins.matrix44()
            corners = [m.transform(Vec3(x, y, 0)) for x in (bb.extmin.x, bb.extmax.x) for y in (bb.extmin.y, bb.extmax.y)]
        except Exception:
            continue
        xs, ys = [p.x for p in corners], [p.y for p in corners]
        cands.append(Box(min(xs), min(ys), max(xs), max(ys), "block", name))

    # 도면 범위가 멀리 떨어진 개체 하나 때문에 엄청 커진 경우, 블록들로 범위를 다시 잡는다 (Get-RobustExtents)
    if len(cands) >= 2:
        sizes = sorted((max(b.w, b.h) for b in cands), reverse=True)[:10]
        med = sizes[len(sizes) // 2] if len(sizes) >= 3 else sizes[(len(sizes) - 1) // 2]
        if med > 0:
            keep = [b for b in cands if max(b.w, b.h) <= 20 * med]
            if keep:
                w = max(b.x2 for b in keep) - min(b.x1 for b in keep)
                h = max(b.y2 for b in keep) - min(b.y1 for b in keep)
                if max(ext_w, ext_h) > 5 * max(w, h) and w > 0 and h > 0:
                    cands, ext_w, ext_h = keep, w, h

    thr = 0.05 * max(ext_w, ext_h) if ext_w > 1 else 0
    cands = [b for b in cands if max(b.w, b.h) >= thr]
    frames, exact = select_frames(cands, ext_w, ext_h)
    if frames and exact:
        return frames, True
    for e in msp.query("LWPOLYLINE POLYLINE"):
        if not shown(e):
            continue
        try:
            pts = list(e.get_points("xy")) if e.dxftype() == "LWPOLYLINE" else [v.dxf.location for v in e.vertices]
        except Exception:
            continue
        r = rect_of(pts)
        if r and max(r.w, r.h) >= thr:
            cands.append(r)
    return select_frames(cands, ext_w, ext_h)


# ───────────────────────── 그리기 ─────────────────────────

def has_content(lay) -> bool:
    for e in lay:
        if e.dxftype() == "VIEWPORT" and getattr(e.dxf, "id", 0) == 1:
            continue  # 배치마다 있는 기본 뷰포트(종이 자체)는 내용으로 치지 않음
        return True
    return False


# 서버에 없는 글꼴은 모두 나눔고딕으로 그린다(위 DEFAULT_FONTS). 맑은 고딕·굴림 같은 MS 글꼴은
# 재배포가 안 돼 서버에 넣을 수 없다. CAD 한글 SHX(whgtxt 등)는 글자 칸이 정사각형(폭 ≈ 높이)인데
# 나눔고딕 한글은 같은 높이에서 약 1.27배 넓어 표·치수에서 넘치므로, SHX 글꼴 자리만 폭을 0.8배로 줄인다.
SHX_WIDTH = 0.8
# 바탕·명조 계열(삐침 있는 글꼴)은 나눔명조로 바꿔 모양을 비슷하게
SERIF_HINTS = ("batang", "바탕", "myeongjo", "명조", "gungsuh", "궁서", "h2mjsm", "hymjre", "times")


def substitute_fonts(doc) -> list[str]:
    """서버에 없어 나눔고딕으로 바꿔 그리는 글꼴 이름 목록을 돌려주고, SHX 자리는 글자 폭을 맞춘다."""
    from ezdxf.fonts import fonts

    replaced: list[str] = []
    shx_styles: set[str] = set()
    used: set[str] = set()  # 실제로 쓰인 글자 스타일만 알려 준다
    for e in doc.entitydb.values():
        try:
            t = e.dxftype()
            if t in ("TEXT", "MTEXT", "ATTRIB", "ATTDEF"):
                used.add(e.dxf.get("style", "Standard").lower())
            elif t == "DIMENSION":
                ds = doc.dimstyles.get(e.dxf.get("dimstyle", "Standard"))
                used.add((ds.dxf.get("dimtxsty", "Standard") if ds else "Standard").lower())
        except Exception:
            pass
    for st in doc.styles:
        names = [st.dxf.get("font", "") or "", st.dxf.get("bigfont", "") or ""]
        is_shx = False
        for raw in names:
            name = re.split(r"[\\/]", raw.strip())[-1]
            if not name:
                continue
            ext = name.rsplit(".", 1)[-1].lower() if "." in name else ""
            if ext in ("shx", ""):
                is_shx = True
            elif fonts.font_manager.has_font(name):
                continue
            elif raw is names[0] and any(h in name.lower() for h in SERIF_HINTS):
                st.dxf.font = "NanumMyeongjo.ttf"
            if name not in replaced and (st.dxf.name or "").lower() in used:
                replaced.append(name)
        if is_shx and st.dxf.name:
            shx_styles.add(st.dxf.name.lower())
            try:
                st.dxf.width = (st.dxf.get("width", 1) or 1) * SHX_WIDTH  # MTEXT·치수 글자
            except Exception:
                pass
    if shx_styles:
        for e in doc.entitydb.values():
            try:
                if e.dxftype() in ("TEXT", "ATTRIB", "ATTDEF") and e.dxf.get("style", "Standard").lower() in shx_styles:
                    e.dxf.width = (e.dxf.get("width", 1) or 1) * SHX_WIDTH
            except Exception:
                pass
    return replaced


def prepare(doc, color: str) -> None:
    # 출력 안 하는 레이어(Defpoints, 플롯 끔)는 숨김 — CAD에서 인쇄할 때와 같게
    for layer in doc.layers:
        try:
            if layer.dxf.name.lower() == "defpoints" or not layer.dxf.get("plot", 1):
                layer.off()
        except Exception:
            pass
    # 회색조 출력: 꽉 찬 채움(SOLID 해치·그라데이션·SOLID)은 선을 덮지 않게 옅은 회색(254번) — PC 변환기와 같음
    if color == "gray":
        for e in doc.entitydb.values():
            try:
                t = e.dxftype()
                if (t == "HATCH" and (e.dxf.solid_fill or e.dxf.get("pattern_name", "").upper() == "SOLID")) or t == "SOLID":
                    e.dxf.color = 254
                    if e.dxf.hasattr("true_color"):
                        e.dxf.discard("true_color")
                    if t == "HATCH" and getattr(e, "gradient", None) is not None:
                        e.gradient = None
                        e.dxf.solid_fill = 1
            except Exception:
                pass


def page_for(w: float, h: float):
    """도곽 크기 → (Page, 설명). 표준이면 그 용지(여백 0)에 꽉 채워 1/N 축척, 아니면 A1에 맞춤"""
    ps = paper_scale(w, h, 0.025, 0.035)
    land = w >= h
    if ps:
        name, pl, pss, n = ps
        pw, ph = (pl, pss) if land else (pss, pl)
        return layout.Page(pw, ph, layout.Units.mm, layout.Margins.all(0)), f"{name} 1/{n}"
    pw, ph = A1 if land else (A1[1], A1[0])
    return layout.Page(pw, ph, layout.Units.mm, layout.Margins.all(MARGIN)), "A1 맞춤"


def make_frontend(doc, backend, cfg, color: str) -> Frontend:
    fe = Frontend(RenderContext(doc), backend, config=cfg)
    if color == "gray":
        def ctb(entity, props) -> None:
            c = (props.color or "#000000")[:7].lower()
            props.color = FILL_GRAY if c == ACI254 else "#000000"
        fe.push_property_override_function(ctb)
    return fe


def pdf_from_recorder(rec: Recorder, page: layout.Page, box: BoundingBox2d | None) -> bytes:
    player = rec.player().copy()
    if box is not None:
        player.crop_rect(box.extmin, box.extmax, max(box.size.x, box.size.y) * 1e-4)
    out = mupdf_backend.PyMuPdfBackend()
    player.replay(out)
    return out.get_pdf_bytes(page, settings=layout.Settings(fit_page=True), render_box=box)


def main() -> None:
    src, dst, info_path = sys.argv[1], sys.argv[2], sys.argv[3]
    color = sys.argv[4] if len(sys.argv) > 4 else "gray"
    pages = sys.argv[5] if len(sys.argv) > 5 else "auto"
    files_dir = Path(sys.argv[6]) if len(sys.argv) > 6 and sys.argv[6] else None
    logging.disable(logging.WARNING)
    info: dict = {"pages": [], "missing_xrefs": [], "xrefs": [], "mode": ""}

    try:
        doc, _ = recover.readfile(src)
    except IOError:
        fail("파일을 열 수 없어요.")
    except ezdxf.DXFStructureError:
        fail("도면 구조가 손상되어 읽을 수 없어요.")

    res = XrefResolver(files_dir, Path(dst).parent)
    res.bind_all(doc)
    info["missing_xrefs"], info["xrefs"] = res.missing, res.found
    prepare(doc, color)
    try:
        info["fonts_replaced"] = substitute_fonts(doc)
    except Exception as exc:
        log(f"fonts: {exc!r}")

    cfg = config.Configuration(
        background_policy=config.BackgroundPolicy.WHITE,
        color_policy=COLOR.get(color, COLOR["gray"]),
        lineweight_policy=config.LineweightPolicy.ABSOLUTE,
    )

    layouts = []
    for name in doc.layout_names_in_taborder():
        if name.lower() != "model":
            psp = doc.paperspace(name)
            if has_content(psp):
                layouts.append((name, psp))
    msp = doc.modelspace()
    want_layouts = pages in ("layouts", "all") or (pages == "auto" and layouts)
    want_model = pages in ("model", "all") or (pages == "auto" and not layouts)

    out = pymupdf.open()
    toc = []

    def add(label: str, data: bytes, note: str) -> None:
        with pymupdf.open("pdf", data) as part:
            out.insert_pdf(part)
        toc.append([1, label, out.page_count])
        info["pages"].append({"label": label, "paper": note})

    if want_model and has_content(msp):
        rec = Recorder()
        make_frontend(doc, rec, cfg, color).draw_layout(msp, finalize=True)
        frames, exact = [], False
        try:
            frames, exact = find_frames(doc, msp)
        except Exception as exc:
            log(f"frames: {exc!r}")
        if frames:
            info["mode"] = "frames"
            for i, f in enumerate(frames, 1):
                page, note = page_for(f.w, f.h)
                try:
                    data = pdf_from_recorder(rec, page, BoundingBox2d([(f.x1, f.y1), (f.x2, f.y2)]))
                except Exception as exc:
                    log(f"frame {i}: {exc!r}")
                    continue
                add(f"도곽 {i:02d}", data, note)
        if not frames or out.page_count == 0:
            info["mode"] = "whole"
            try:
                bb = rec.player().bbox()
                land = bb.size.x >= bb.size.y
                pw, ph = A1 if land else (A1[1], A1[0])
                page = layout.Page(pw, ph, layout.Units.mm, layout.Margins.all(MARGIN))
                add("모델 전체", pdf_from_recorder(rec, page, None), "A1 맞춤")
            except Exception as exc:
                log(f"model: {exc!r}")
        del rec

    if want_layouts:
        info["mode"] = (info["mode"] + "+layouts") if info["mode"] else "layouts"
        for name, psp in layouts:
            try:
                page = layout.Page.from_dxf_layout(psp)
                fit = page.width > 1 and page.height > 1
                if not fit:
                    page = layout.Page(*A1, layout.Units.mm, layout.Margins.all(MARGIN))
                backend = mupdf_backend.PyMuPdfBackend()
                make_frontend(doc, backend, cfg, color).draw_layout(psp, finalize=True)
                data = backend.get_pdf_bytes(page, settings=layout.Settings(fit_page=not fit, scale=1))
                add(name, data, f"{page.width:.0f}x{page.height:.0f}mm")
            except MemoryError:
                fail("서버 메모리가 모자라요. 도면이 너무 커요.")
            except Exception as exc:
                log(f"layout {name}: {exc!r}")

    if out.page_count == 0:
        fail("도면에 그릴 내용이 없어요.")
    out.set_toc(toc)
    out.save(dst, garbage=3, deflate=True)
    Path(info_path).write_text(json.dumps(info, ensure_ascii=False), encoding="utf-8")


if __name__ == "__main__":
    main()
