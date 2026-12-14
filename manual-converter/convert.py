#!/usr/bin/env python3
"""해설서 PDF → 앱에서 검색·메모 넣기용 묶음(.fdvman) 변환기.

모든 해설서가 같은 변환기를 쓰고, 해설서마다 다른 점(장·절·조 번호 모양, 머리말 위치 등)만
profiles/<이름>.toml 설정 파일에 적는다. 새 해설서·새 판은 설정 파일만 추가·복사하면 된다.

    python convert.py 해설서.pdf --profile profiles/energy.toml --edition 2024
    python convert.py 해설서.pdf --profile profiles/energy.toml --edition 2024 --report-only

결과:  out/<id>_<edition>.fdvman  (zip)
  manifest.json   해설서 이름·판·원본 정보
  sections.json   절(조항) 목록: 번호, 제목, 상위 경로, 쪽, 본문(그림 자리는 ⟦fig:ID⟧ 줄)
  figures.json    그림·표: 파일, 쪽, 설명(캡션), 그림 안 글자
  img/…           그림·표 이미지 (JPEG/PNG)
  source.pdf      원본 (앱에서 원문 쪽 바로 열기용, --no-pdf 로 뺄 수 있음)
  report.md       변환 점검표 (사람·Claude가 설정을 고칠 때 봄)

무료 부품만 쓴다: PyMuPDF(글자·그림), 선택으로 tesseract(스캔 쪽 글자 읽기).
읽기 엔진은 extract_page() 한 곳만 바꾸면 다른 것(유료 OCR 등)으로 갈아 끼울 수 있다.
"""
from __future__ import annotations

import argparse
import collections
import datetime as _dt
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tomllib
import zipfile
from dataclasses import dataclass, field

import pymupdf

CONVERTER_VERSION = "1.0"
FORMAT_VERSION = 1

# ---------------------------------------------------------------- 설정 ----

DEFAULT_PROFILE = {
    "id": "manual",
    "name": "해설서",
    "edition": "",
    # 원문 쪽 번호 = PDF 쪽 번호 - page_offset (표지·목차가 앞에 있을 때)
    "page_offset": 0,
    # 건너뛸 PDF 쪽 (1부터). 예: "1-6, 120"
    "skip_pages": "",
    # 목차처럼 보이는 쪽(점선+쪽 번호 줄이 많은 쪽)은 자동으로 건너뜀
    "auto_skip_toc": True,
    # 제목을 찾지 않을 쪽 (요약표처럼 제목 번호가 잔뜩 나오는 쪽). 글은 앞 절에 붙음
    "no_heading_pages": "",
    # 제목(장·항목)이 테두리 상자나 표 안에 찍혀 있는 해설서면 true (G-SEED)
    "headings_in_boxes": False,
    # 위·아래 몇 %를 머리말·꼬리말 후보로 볼지
    "margin_top": 0.07,
    "margin_bottom": 0.07,
    # 옆 여백(쪽 옆에 세로로 찍힌 장 이름 등). 0이면 안 봄. 이 안의 짧은 줄은 버림
    "margin_left": 0.0,
    "margin_right": 0.0,
    # PDF 책갈피(목차)가 있으면 그것으로 장·절을 나눌지
    "use_outline": "auto",  # auto | yes | no
    "outline_max_level": 4,
    # 그림·표
    "min_figure_pt": 60,  # 이보다 작은 그림은 무시 (아이콘·글머리 기호)
    "figure_dpi": 160,
    "tables": True,
    "caption_pattern": r"^\s*[<〈《\[［【(（]?\s*(그림|표|사진|도|Fig\.?|Table)\s*[\d０-９.\-–]+",
    # 버릴 줄 (머리말·꼬리말에 늘 나오는 글 등). 정규식 목록
    "drop_patterns": [r"^\s*-?\s*\d{1,4}\s*-?\s*$", r"^\s*\d{1,4}\s*/\s*\d{1,4}\s*$"],
    # 스캔 쪽 글자 읽기 (tesseract 가 설치돼 있을 때만)
    "ocr": "auto",  # auto | no
    "ocr_lang": "kor+eng",
    # 제목(장·절·조) 규칙. 위에서부터 맞춰 봄. level 이 작을수록 큰 단위.
    #   pattern: 줄 첫머리에 맞출 정규식. (?P<no>…) 번호, (?P<title>…) 제목
    #   min_size: 본문 글자 크기 대비 최소 배율 (본문 속 "1." 목록을 제목으로 잘못 잡지 않게)
    #   max_len: 이보다 긴 줄은 제목이 아님
    "headings": [
        {"level": 1, "pattern": r"(?P<no>제\s*\d+\s*편)\s*(?P<title>.*)"},
        {"level": 2, "pattern": r"(?P<no>제\s*\d+\s*장)\s*(?P<title>.*)"},
        {"level": 3, "pattern": r"(?P<no>제\s*\d+\s*절)\s*(?P<title>.*)"},
        {"level": 4, "pattern": r"(?P<no>제\s*\d+\s*조(?:의\s*\d+)?)\s*(?P<title>[(（][^)）]*[)）])?(?P<rest>.*)", "max_len": 200},
    ],
}


@dataclass
class Heading:
    level: int
    regex: re.Pattern
    min_size: float = 0.0
    max_len: int = 80
    bold: bool | None = None


def load_profile(path: str | None, edition: str | None) -> dict:
    prof = json.loads(json.dumps(DEFAULT_PROFILE))
    if path:
        with open(path, "rb") as f:
            user = tomllib.load(f)
        prof.update(user)
    if edition:
        prof["edition"] = edition
    if not prof["edition"]:
        prof["edition"] = _dt.date.today().strftime("%Y")
    return prof


def parse_ranges(s: str) -> set[int]:
    out: set[int] = set()
    for part in re.split(r"[,\s]+", s or ""):
        if not part:
            continue
        if "-" in part:
            a, b = part.split("-", 1)
            out.update(range(int(a), int(b) + 1))
        else:
            out.add(int(part))
    return out


# ------------------------------------------------------------- 읽기 ----

@dataclass
class Line:
    page: int  # 0부터
    y0: float
    y1: float
    x0: float
    text: str
    size: float
    bold: bool
    block: int


@dataclass
class Figure:
    id: str
    page: int
    bbox: pymupdf.Rect
    kind: str  # figure | table | page
    caption: str = ""
    text: str = ""  # 그림 안 글자 (검색용)
    table_text: str = ""
    file: str = ""
    w: int = 0
    h: int = 0


def _norm_space(s: str) -> str:
    s = s.replace(" ", " ").replace("　", " ")
    return re.sub(r"[ \t]+", " ", s).strip()


def extract_lines(page: pymupdf.Page, pno: int) -> list[Line]:
    d = page.get_text("dict", sort=True, flags=pymupdf.TEXT_PRESERVE_WHITESPACE | pymupdf.TEXT_MEDIABOX_CLIP)
    out: list[Line] = []
    for bi, b in enumerate(d["blocks"]):
        if b.get("type") != 0:
            continue
        for ln in b["lines"]:
            spans = [s for s in ln["spans"] if s["text"].strip()]
            if not spans:
                continue
            text = _norm_space("".join(s["text"] for s in ln["spans"]))
            if not text:
                continue
            size = max(s["size"] for s in spans)
            bold = any((s["flags"] & 16) or "bold" in s["font"].lower() or s["font"].endswith(("B", "Bd")) for s in spans)
            x0, y0, x1, y1 = ln["bbox"]
            out.append(Line(pno, y0, y1, x0, text, round(size, 1), bold, bi))
    # 같은 높이에 따로 잡힌 조각(표 칸이 아닌 것)을 한 줄로 합침
    out.sort(key=lambda l: (round(l.y0 / 3), l.x0))
    merged: list[Line] = []
    for l in out:
        if merged and abs(merged[-1].y0 - l.y0) < 2.5 and merged[-1].block == l.block:
            m = merged[-1]
            m.text = m.text + " " + l.text
            m.size = max(m.size, l.size)
            m.bold = m.bold or l.bold
            continue
        merged.append(l)
    return merged


def ocr_page(page: pymupdf.Page, lang: str) -> str:
    pix = page.get_pixmap(dpi=300)
    r = subprocess.run(["tesseract", "stdin", "stdout", "-l", lang], input=pix.tobytes("png"),
                       capture_output=True, timeout=300)
    return r.stdout.decode("utf-8", "replace")


def figure_regions(page: pymupdf.Page, prof: dict) -> list[tuple[pymupdf.Rect, str, str]]:
    """그림(사진·벡터 그림)과 표가 차지하는 영역. (영역, 종류, 표 글자)"""
    pr = page.rect
    minpt = prof["min_figure_pt"]
    rects: list[tuple[pymupdf.Rect, str, str]] = []
    if prof.get("tables"):
        try:
            for t in page.find_tables().tables:
                r = pymupdf.Rect(t.bbox)
                if r.width < minpt or r.height < 20:
                    continue
                rows = []
                for row in t.extract():
                    cells = [_norm_space((c or "").replace("\n", " ")) for c in row]
                    if any(cells):
                        rows.append(" | ".join(cells))
                if len(rows) >= 2:
                    rects.append((r, "table", "\n".join(rows)))
        except Exception:
            pass
    cand: list[pymupdf.Rect] = []
    for info in page.get_image_info():
        r = pymupdf.Rect(info["bbox"]) & pr
        if r.width >= minpt and r.height >= minpt:
            cand.append(r)
    try:
        for r in page.cluster_drawings(x_tolerance=6, y_tolerance=6):
            r = pymupdf.Rect(r) & pr
            if r.width >= minpt and r.height >= minpt and r.get_area() < pr.get_area() * 0.9:
                cand.append(r)
    except Exception:
        pass
    # 겹치거나 아주 가까운 영역은 하나로
    changed = True
    while changed:
        changed = False
        for i in range(len(cand)):
            for j in range(i + 1, len(cand)):
                a, b = cand[i], cand[j]
                if (a + (-8, -8, 8, 8)).intersects(b):
                    cand[i] = a | b
                    del cand[j]
                    changed = True
                    break
            if changed:
                break
    for r in cand:
        # 표 안에 들어 있는 테두리선 묶음은 표로 처리
        if any((r & t).get_area() > r.get_area() * 0.6 for t, k, _ in rects if k == "table"):
            continue
        # 쪽 전체를 감싼 테두리(장식틀)는 그림이 아님
        if r.width > pr.width * 0.85 and r.height > pr.height * 0.8:
            continue
        rects.append((r, "figure", ""))
    rects.sort(key=lambda x: (x[0].y0, x[0].x0))
    return rects


# ------------------------------------------------------------- 변환 ----

FIG_MARK = "⟦fig:{}⟧"


@dataclass
class Section:
    level: int
    no: str
    title: str
    page0: int
    path: list[str] = field(default_factory=list)
    parts: list[str] = field(default_factory=list)
    figs: list[str] = field(default_factory=list)
    page1: int = 0


class Converter:
    def __init__(self, pdf: str, prof: dict, out_dir: str, include_pdf: bool = True):
        self.pdf_path = pdf
        self.prof = prof
        self.out_dir = out_dir
        self.include_pdf = include_pdf
        self.doc = pymupdf.open(pdf)
        self.headings = [Heading(h["level"], re.compile(r"^\s*" + h["pattern"]), h.get("min_size", 0.0),
                                 h.get("max_len", 80), h.get("bold")) for h in prof["headings"]]
        self.drop = [re.compile(p) for p in prof.get("drop_patterns", [])]
        self.caption_re = re.compile(prof["caption_pattern"])
        self.warnings: list[str] = []
        self.figures: list[Figure] = []
        self.sections: list[Section] = []
        self.skipped: list[tuple[int, str]] = []
        self.ocr_pages: list[int] = []
        self.has_ocr = prof.get("ocr") != "no" and shutil.which("tesseract") is not None

    # 쪽 번호 표기 (원문 쪽)
    def label(self, pno: int) -> int:
        return pno + 1 - int(self.prof.get("page_offset", 0))

    def run(self) -> str:
        doc, prof = self.doc, self.prof
        skip = parse_ranges(prof.get("skip_pages", ""))
        no_head = parse_ranges(prof.get("no_heading_pages", ""))
        pages_lines: dict[int, list[Line]] = {}
        page_figs: dict[int, list[Figure]] = {}
        for pno in range(doc.page_count):
            if pno + 1 in skip:
                self.skipped.append((pno + 1, "설정에서 건너뜀"))
                continue
            page = doc[pno]
            lines = extract_lines(page, pno)
            if not lines and self.has_ocr and page.get_images():
                txt = ocr_page(page, prof["ocr_lang"])
                h = page.rect.height
                lines = [Line(pno, h * 0.1 + i, h * 0.1 + i + 1, 0, _norm_space(t), 10, False, 0)
                         for i, t in enumerate(txt.splitlines()) if t.strip()]
                self.ocr_pages.append(pno + 1)
            if prof.get("auto_skip_toc") and (self._looks_like_toc(lines) or self._looks_like_list(lines)):
                self.skipped.append((pno + 1, "목차로 보여 건너뜀"))
                continue
            pages_lines[pno] = lines
            figs = []
            for k, (r, kind, ttext) in enumerate(figure_regions(page, prof)):
                figs.append(Figure(f"p{pno + 1:04d}_{k + 1}", pno, r, kind, table_text=ttext))
            if not lines and not figs:
                # 글자가 없는 쪽(스캔): 쪽 전체를 그림으로 남겨 볼 수는 있게
                figs.append(Figure(f"p{pno + 1:04d}_page", pno, page.rect, "page"))
                self.warnings.append(f"{pno + 1}쪽: 글자가 없음(스캔 쪽). 쪽 전체를 그림으로 넣음"
                                     + ("" if self.has_ocr else " — tesseract 가 있으면 글자 읽기 가능"))
            page_figs[pno] = figs

        self._strip_running(pages_lines)
        body = self._body_size(pages_lines)
        outline = self._outline_entries()

        cur: list[Section | None] = [None] * 10
        root = Section(0, "", "머리말", 0)
        self.sections.append(root)
        current = root

        def open_section(level: int, no: str, title: str, pno: int):
            nonlocal current
            current.page1 = max(current.page1, pno)
            # 번호가 "1.2.3" 꼴이면 위 단계도 번호가 맞아야 함 (1.2 는 "1 …" 아래). 안 맞는 위 단계는 떼어냄
            if re.fullmatch(r"\d+(\.\d+)+", no):
                for k in range(1, level):
                    a = cur[k]
                    if a is not None and re.fullmatch(r"\d+(\.\d+)*", a.no) and not no.startswith(a.no + "."):
                        cur[k] = None
            path = [f"{s.no} {s.title}".strip() for s in cur[1:level] if s is not None]
            s = Section(level, no, title, pno, path)
            cur[level] = s
            for k in range(level + 1, len(cur)):
                cur[k] = None
            self.sections.append(s)
            current = s

        for pno in sorted(set(pages_lines) | set(page_figs)):
            lines = pages_lines.get(pno, [])
            figs = page_figs.get(pno, [])
            page = doc[pno]
            # 그림 설명(캡션) 찾기, 그림 안 글자 모으기
            used: set[int] = set()
            keep_figs = []
            for f in figs:
                inside = [i for i, l in enumerate(lines)
                          if f.kind != "page" and pymupdf.Rect(l.x0, l.y0, l.x0 + 1, l.y1).intersects(f.bbox + (-1, -1, 1, 1))]
                # 제목 줄은 그림(제목 띠·테두리 상자) 안에 있어도 제목으로 씀
                can_head = not outline and pno + 1 not in no_head
                photo = any(pymupdf.Rect(x["bbox"]).intersects(f.bbox) for x in page.get_image_info())
                if can_head and self.prof.get("headings_in_boxes"):
                    # 제목이 상자·표 안에 찍힌 해설서: 상자 안 제목 줄은 제목으로 쓰고, 제목만 든 상자는 버림
                    heads = {i for i in inside if self._match_heading(lines[i], body)}
                    if heads:
                        inside = [i for i in inside if i not in heads]
                        if not inside and not photo:
                            continue
                elif f.kind in ("figure", "table") and inside and can_head and not photo \
                        and all(self._match_heading(lines[i], body) for i in inside):
                    continue  # 제목만 든 장식 상자(제목 띠)는 그림으로 남기지 않고, 그 줄은 제목으로 씀
                f.text = " ".join(lines[i].text for i in inside)
                used.update(inside)
                f.caption = self._find_caption(lines, f, used)
                keep_figs.append(f)
            figs = keep_figs
            # 흐름: 줄과 그림을 위→아래 순서로
            events: list[tuple[float, int, object]] = []
            for i, l in enumerate(lines):
                if i not in used:
                    events.append((l.y0, 1, l))
            for f in figs:
                events.append((f.bbox.y0, 0, f))
            events.sort(key=lambda e: (e[0], e[1]))
            ol = [o for o in outline if o[2] == pno]
            prev: Line | None = None
            for _, _, ev in events:
                if isinstance(ev, Figure):
                    self._save_figure(page, ev)
                    self.figures.append(ev)
                    current.figs.append(ev.id)
                    current.parts.append("\n" + FIG_MARK.format(ev.id) + "\n")
                    prev = None
                    continue
                l: Line = ev
                hit = None
                if outline:
                    for o in ol:
                        if _same_title(o[1], l.text):
                            hit = (o[0], *_split_no(o[1]), "")
                            ol.remove(o)
                            break
                elif pno + 1 not in no_head:
                    hit = self._match_heading(l, body)
                if hit and not outline:
                    same = cur[hit[0]]
                    if same is not None and same.no == hit[1] and same.title == hit[2]:
                        continue  # 쪽마다 위에 다시 찍힌 같은 제목
                if hit:
                    open_section(hit[0], hit[1], hit[2], pno)
                    prev = None
                    if hit[3]:
                        current.parts.append(hit[3])
                        prev = l
                    continue
                self._append_line(current, l, prev)
                prev = l
            # 책갈피 제목을 쪽에서 못 찾았으면 쪽 처음에서 시작
            for o in ol:
                open_section(o[0], *_split_no(o[1]), pno)
            current.page1 = max(current.page1, pno)

        return self._write()

    # ---- 도우미 ----

    def _looks_like_toc(self, lines: list[Line]) -> bool:
        if len(lines) < 6:
            return False
        dots = sum(1 for l in lines if re.search(r"(\.{3,}|·{3,}|…{2,}|\s{3,})\s*\d{1,4}\s*$", l.text))
        head = any(re.match(r"^\s*(목\s*차|차\s*례|CONTENTS)\s*$", l.text, re.I) for l in lines[:5])
        return dots >= len(lines) * 0.4 or (head and dots >= 3)

    def _looks_like_list(self, lines: list[Line]) -> bool:
        """장·편 첫 장처럼 제목만 줄줄이 늘어놓은 쪽 (본문 없음)."""
        if len(lines) < 6:
            return False
        n = sum(1 for l in lines if any(h.regex.match(l.text) and len(l.text) <= h.max_len for h in self.headings))
        return n >= 4 and n >= len(lines) * 0.5

    def _strip_running(self, pages_lines: dict[int, list[Line]]):
        """머리말·꼬리말: 위·아래 여백에서 여러 쪽에 되풀이되는 줄, 쪽 번호."""
        n = len(pages_lines)
        if not n:
            return
        cnt: collections.Counter[str] = collections.Counter()
        def key(t: str) -> str:
            return re.sub(r"\d+", "#", t.replace(" ", ""))
        for pno, lines in pages_lines.items():
            h = self.doc[pno].rect.height
            seen = {key(l.text) for l in lines
                    if l.y1 < h * self.prof["margin_top"] or l.y0 > h * (1 - self.prof["margin_bottom"])}
            cnt.update(seen)
        repeat = {k for k, c in cnt.items() if n >= 4 and c >= max(3, n * 0.25)}
        for pno, lines in pages_lines.items():
            h = self.doc[pno].rect.height
            keep = []
            w = self.doc[pno].rect.width
            ml, mr = self.prof.get("margin_left", 0) or 0, self.prof.get("margin_right", 0) or 0
            for l in lines:
                if len(l.text) < 40 and ((ml and l.x0 < w * ml) or (mr and l.x0 > w * (1 - mr))):
                    continue
                in_margin = l.y1 < h * self.prof["margin_top"] or l.y0 > h * (1 - self.prof["margin_bottom"])
                if in_margin and key(l.text) in repeat:
                    continue
                if any(d.match(l.text) for d in self.drop):
                    continue  # 설정의 버릴 줄 (어디에 있든)
                keep.append(l)
            pages_lines[pno] = keep

    def _body_size(self, pages_lines) -> float:
        c: collections.Counter[float] = collections.Counter()
        for lines in pages_lines.values():
            for l in lines:
                c[l.size] += len(l.text)
        return c.most_common(1)[0][0] if c else 10.0

    def _outline_entries(self) -> list[tuple[int, str, int]]:
        mode = self.prof.get("use_outline", "auto")
        if mode == "no":
            return []
        toc = self.doc.get_toc(simple=True)
        toc = [(lv, _norm_space(t), p - 1) for lv, t, p in toc if lv <= self.prof["outline_max_level"] and p >= 1]
        if mode == "auto" and len(toc) < 5:
            return []
        return toc

    def _match_heading(self, l: Line, body: float):
        t = l.text
        for h in self.headings:
            if len(t) > h.max_len:
                continue
            if h.min_size and l.size < body * h.min_size:
                continue
            if h.bold is not None and l.bold != h.bold:
                continue
            m = h.regex.match(t)
            if m:
                gd = m.groupdict()
                no = _norm_space(gd.get("no") or "")
                if gd.get("title") is not None and "title" in h.regex.groupindex:
                    title = _norm_space(gd["title"]).strip("()（）") if gd["title"].startswith(("(", "（")) else _norm_space(gd["title"])
                    # 제목 뒤 글은 (?P<rest>…) 로 잡은 것만 본문으로 (예: 조문 첫 줄)
                    rest = _norm_space(gd.get("rest") or "")
                else:
                    title, rest = _norm_space(t[m.end("no"):] if gd.get("no") else t), ""
                if rest and len(title) > 60:
                    title, rest = title[:60], ""
                return (h.level, no, title, rest)
        return None

    def _find_caption(self, lines: list[Line], f: Figure, used: set[int]) -> str:
        best = None
        for i, l in enumerate(lines):
            if i in used or not self.caption_re.match(l.text):
                continue
            d = min(abs(l.y0 - f.bbox.y1), abs(f.bbox.y0 - l.y1))
            if d < 40 and (best is None or d < best[0]):
                best = (d, i)
        if best:
            used.add(best[1])
            return lines[best[1]].text
        return ""

    def _append_line(self, s: Section, l: Line, prev: Line | None):
        t = l.text
        new_para = (
            prev is None
            or l.block != prev.block
            or l.y0 - prev.y1 > max(l.size, prev.size) * 0.9
            or re.match(r"^\s*([○●◦•▪■□◆◇▶▷※\-–·]|[①-⑳]|\(?\d{1,2}[.)]|[가-하][.)]|<|\[|【)", t)
        )
        if s.parts and re.fullmatch(r"\s*[·•◦▪○●■□※\-–]\s*", s.parts[-1]):
            s.parts[-1] = s.parts[-1].strip() + " " + t  # 글머리 기호만 따로 떨어진 줄
        elif new_para or not s.parts:
            s.parts.append(t)
        else:
            last = s.parts[-1]
            # 영어 낱말이 줄 끝에서 하이픈으로 끊겼으면 붙임
            if last.endswith("-") and re.match(r"[a-z]", t):
                s.parts[-1] = last[:-1] + t
            else:
                s.parts[-1] = last + " " + t

    def _save_figure(self, page: pymupdf.Page, f: Figure):
        dpi = self.prof["figure_dpi"] if f.kind != "page" else 110
        clip = (f.bbox + (-4, -4, 4, 4)) & page.rect
        pix = page.get_pixmap(dpi=dpi, clip=clip)
        # 사진이 많은 그림은 JPEG, 선 그림·표는 PNG
        photo = f.kind == "page" or any((pymupdf.Rect(i["bbox"]) & clip).get_area() > clip.get_area() * 0.5
                                         for i in page.get_image_info())
        ext = "jpg" if photo else "png"
        f.file = f"img/{f.id}.{ext}"
        path = os.path.join(self.stage, f.file)
        if not photo:
            png = pix.tobytes("png")
            # 색이 많은 큰 그림은 PNG 가 너무 커서 JPEG 로 (앱 용량)
            if len(png) > 250_000:
                photo = True
                f.file = f"img/{f.id}.jpg"
                path = os.path.join(self.stage, f.file)
            else:
                with open(path, "wb") as fh:
                    fh.write(png)
        if photo:
            pix.save(path, jpg_quality=80)
        f.w, f.h = pix.width, pix.height

    def _write(self) -> str:
        prof = self.prof
        secs = []
        fig_section: dict[str, int] = {}
        for s in self.sections:
            text = "\n".join(p.strip("\n") if not p.startswith("\n") else p.strip() for p in s.parts).strip()
            if s.level == 0 and not text and not s.figs:
                continue
            idx = len(secs)
            for fid in s.figs:
                fig_section[fid] = idx
            secs.append({
                "i": idx,
                "level": s.level,
                "no": s.no,
                "title": s.title,
                "path": s.path,
                "page": self.label(s.page0),
                "pdfPage": s.page0 + 1,
                "pageEnd": self.label(max(s.page0, s.page1)),
                "text": text,
                "figs": s.figs,
            })
        figs = [{
            "id": f.id,
            "kind": f.kind,
            "file": f.file,
            "page": self.label(f.page),
            "pdfPage": f.page + 1,
            "caption": f.caption,
            "text": f.text,
            "table": f.table_text,
            "w": f.w,
            "h": f.h,
            "section": fig_section.get(f.id),
        } for f in self.figures]
        with open(self.pdf_path, "rb") as fh:
            sha = hashlib.sha1(fh.read()).hexdigest()
        manifest = {
            "format": FORMAT_VERSION,
            "id": prof["id"],
            "name": prof["name"],
            "edition": str(prof["edition"]),
            "publisher": prof.get("publisher", ""),
            "note": prof.get("note", ""),
            "source": os.path.basename(self.pdf_path),
            "sourceSha1": sha,
            "pages": self.doc.page_count,
            "pageOffset": int(prof.get("page_offset", 0)),
            "hasPdf": self.include_pdf,
            "sections": len(secs),
            "figures": len(figs),
            "converter": CONVERTER_VERSION,
            "createdAt": _dt.datetime.now().astimezone().isoformat(timespec="seconds"),
        }
        report = self._report(secs, figs)
        for name, data in (("manifest.json", manifest), ("sections.json", secs), ("figures.json", figs)):
            with open(os.path.join(self.stage, name), "w", encoding="utf-8") as fh:
                json.dump(data, fh, ensure_ascii=False, indent=0 if name != "manifest.json" else 2)
        with open(os.path.join(self.stage, "report.md"), "w", encoding="utf-8") as fh:
            fh.write(report)
        out = os.path.join(self.out_dir, f"{prof['id']}_{prof['edition']}.fdvman")
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
            for root, _, files in os.walk(self.stage):
                for fn in sorted(files):
                    full = os.path.join(root, fn)
                    arc = os.path.relpath(full, self.stage)
                    z.write(full, arc, compress_type=zipfile.ZIP_STORED if fn.endswith((".jpg", ".png")) else zipfile.ZIP_DEFLATED)
            if self.include_pdf:
                z.write(self.pdf_path, "source.pdf", compress_type=zipfile.ZIP_STORED)
        with open(os.path.join(self.out_dir, f"{prof['id']}_{prof['edition']}_report.md"), "w", encoding="utf-8") as fh:
            fh.write(report)
        return out

    def _report(self, secs, figs) -> str:
        p = self.prof
        lv = collections.Counter(s["level"] for s in secs)
        lines = [
            f"# 변환 점검표: {p['name']} ({p['edition']})",
            "",
            f"- 원본: {os.path.basename(self.pdf_path)} ({self.doc.page_count}쪽)",
            f"- 장·절 나누기: {'PDF 책갈피' if self._outline_entries() else '설정 파일 제목 규칙'}",
            f"- 절(조항) {len(secs)}개 — 단계별 " + ", ".join(f"{k}단계 {v}개" for k, v in sorted(lv.items())),
            f"- 그림 {sum(1 for f in figs if f['kind'] == 'figure')}개, 표 {sum(1 for f in figs if f['kind'] == 'table')}개, "
            f"스캔 쪽 {sum(1 for f in figs if f['kind'] == 'page')}개",
            f"- 설명(캡션) 붙은 그림·표: {sum(1 for f in figs if f['caption'])}개",
            f"- 건너뛴 쪽: {', '.join(f'{n}({w})' for n, w in self.skipped) or '없음'}",
            f"- 글자 읽기(OCR)한 쪽: {', '.join(map(str, self.ocr_pages)) or '없음'}",
            "",
            "## 확인할 것",
        ]
        warn = list(self.warnings)
        for k, s in enumerate(secs):
            n = len(s["text"])
            label = f"{s['no']} {s['title']}".strip()
            has_child = k + 1 < len(secs) and secs[k + 1]["level"] > s["level"]
            if n == 0 and not s["figs"] and not has_child:
                warn.append(f"빈 절: {label} ({s['page']}쪽) — 제목 규칙이 본문 줄을 제목으로 잡았을 수 있음")
            elif n > 15000:
                warn.append(f"아주 긴 절: {label} ({n}자, {s['page']}~{s['pageEnd']}쪽) — 아래 단계 제목 규칙이 빠졌을 수 있음")
        if not any(s["level"] > 0 for s in secs):
            warn.append("제목을 하나도 못 찾음 — 설정 파일 headings 규칙을 이 해설서 모양에 맞게 고쳐야 함")
        lines += [f"- {w}" for w in warn] or ["- 없음"]
        lines += ["", "## 목차 (앞 200개)", ""]
        for s in secs[:200]:
            ind = "  " * max(0, s["level"] - 1)
            lines.append(f"{ind}- {s['no']} {s['title']}  · {s['page']}쪽 · {len(s['text'])}자"
                         + (f" · 그림 {len(s['figs'])}" if s["figs"] else ""))
        lines += ["", "## 본문 맛보기", ""]
        for s in [x for x in secs if x["text"]][:5]:
            lines += [f"### {s['no']} {s['title']}", "", s["text"][:600], ""]
        return "\n".join(lines) + "\n"


def _split_no(title: str) -> tuple[str, str]:
    m = re.match(r"^\s*((?:제\s*\d+\s*[편장절조관항](?:의\s*\d+)?)|(?:\d+(?:\.\d+)*\.?)|(?:[A-Z]{1,3}\s*\d+(?:[.\-]\d+)*))\s*(.*)$", title)
    if m:
        return _norm_space(m.group(1)), _norm_space(m.group(2))
    return "", _norm_space(title)


def _same_title(a: str, b: str) -> bool:
    k = lambda s: re.sub(r"[\s·.\-–()（）]", "", s)
    ka, kb = k(a), k(b)
    return bool(ka) and (kb == ka or (len(ka) >= 4 and kb.startswith(ka)))


def main(argv=None):
    ap = argparse.ArgumentParser(description="해설서 PDF → 검색·메모용 묶음(.fdvman)")
    ap.add_argument("pdf")
    ap.add_argument("--profile", help="profiles/<이름>.toml")
    ap.add_argument("--edition", help="판(버전) 이름. 예: 2024, 2023-개정")
    ap.add_argument("--out", default="out")
    ap.add_argument("--no-pdf", action="store_true", help="원본 PDF를 묶음에 넣지 않음")
    a = ap.parse_args(argv)
    prof = load_profile(a.profile, a.edition)
    os.makedirs(a.out, exist_ok=True)
    c = Converter(a.pdf, prof, a.out, include_pdf=not a.no_pdf)
    c.stage = os.path.join(a.out, f".stage_{prof['id']}_{prof['edition']}")
    shutil.rmtree(c.stage, ignore_errors=True)
    os.makedirs(os.path.join(c.stage, "img"))
    out = c.run()
    shutil.rmtree(c.stage, ignore_errors=True)
    print(out)
    print(f"절 {len([s for s in c.sections])}개, 그림·표 {len(c.figures)}개. 점검표: {out[:-7]}_report.md")


if __name__ == "__main__":
    main()
