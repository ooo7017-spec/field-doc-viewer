"""DXF → PDF (ezdxf + PyMuPDF). 사용: python render_dxf.py in.dxf out.pdf [gray|color|black] [all|model|layouts]

서버가 별도 프로세스로 실행한다(시간 제한·메모리 회수용).
사용자에게 보여 줄 오류는 stderr에 "ERROR: "로 시작해 적는다.
"""
from __future__ import annotations

import logging
import sys

import ezdxf
import pymupdf
from ezdxf import recover
from ezdxf.addons.drawing import Frontend, RenderContext, config, layout
from ezdxf.addons.drawing import pymupdf as mupdf_backend
from ezdxf.fonts import font_manager as fm_module

# 한글 글꼴: 도면 글꼴(굴림, whgtxt.shx 등)이 서버에 없으면 나눔고딕으로 대신 그린다.
fm_module.DEFAULT_FONTS.insert(0, "NanumGothic.ttf")

A3 = (420.0, 297.0)  # 모델 공간은 A3 가로에 맞춰 그림(벡터라 확대해도 선명)
MARGIN = 5.0

COLOR = {
    "gray": config.ColorPolicy.MONOCHROME_LIGHT_BG,
    "color": config.ColorPolicy.COLOR,
    "black": config.ColorPolicy.BLACK,
}


def fail(msg: str) -> None:
    print("ERROR: " + msg, file=sys.stderr)
    sys.exit(2)


def has_content(lay) -> bool:
    for e in lay:
        if e.dxftype() == "VIEWPORT" and getattr(e.dxf, "id", 0) == 1:
            continue  # 배치마다 있는 기본 뷰포트(종이 자체)는 내용으로 치지 않음
        return True
    return False


def render(doc, lay, page: layout.Page, cfg: config.Configuration, fit: bool) -> bytes:
    ctx = RenderContext(doc)
    backend = mupdf_backend.PyMuPdfBackend()
    Frontend(ctx, backend, config=cfg).draw_layout(lay, finalize=True)
    settings = layout.Settings(fit_page=fit, scale=1)
    return backend.get_pdf_bytes(page, settings=settings)


def main() -> None:
    src, dst = sys.argv[1], sys.argv[2]
    color = sys.argv[3] if len(sys.argv) > 3 else "gray"
    pages = sys.argv[4] if len(sys.argv) > 4 else "all"
    logging.disable(logging.WARNING)

    try:
        doc, auditor = recover.readfile(src)
    except IOError:
        fail("파일을 열 수 없어요.")
    except ezdxf.DXFStructureError:
        fail("도면 구조가 손상되어 읽을 수 없어요.")

    cfg = config.Configuration(
        background_policy=config.BackgroundPolicy.WHITE,
        color_policy=COLOR.get(color, COLOR["gray"]),
        lineweight_policy=config.LineweightPolicy.ABSOLUTE,
    )

    jobs = []  # (이름, 레이아웃, 페이지, 맞춤)
    msp = doc.modelspace()
    if pages in ("all", "model") and has_content(msp):
        w, h = A3
        jobs.append(("모델", msp, layout.Page(w, h, layout.Units.mm, layout.Margins.all(MARGIN)), True))
    if pages in ("all", "layouts"):
        for name in doc.layout_names_in_taborder():
            if name.lower() == "model":
                continue
            psp = doc.paperspace(name)
            if not has_content(psp):
                continue
            try:
                page = layout.Page.from_dxf_layout(psp)
                fit = False
                if page.width <= 1 or page.height <= 1:
                    raise ValueError
            except Exception:
                page = layout.Page(*A3, layout.Units.mm, layout.Margins.all(MARGIN))
                fit = True
            jobs.append((name, psp, page, fit))
    if not jobs:
        fail("도면에 그릴 내용이 없어요.")

    out = pymupdf.open()
    empty = 0
    for name, lay, page, fit in jobs:
        try:
            data = render(doc, lay, page, cfg, fit)
        except MemoryError:
            fail("서버 메모리가 모자라요. 도면이 너무 커요.")
        except Exception as exc:  # 한 장이 실패해도 나머지는 계속
            empty += "empty bounding box" in str(exc)
            print(f"skip layout {name}: {exc!r}", file=sys.stderr)
            continue
        with pymupdf.open("pdf", data) as part:
            out.insert_pdf(part)
        # 책갈피(목차)에 모델/배치 이름
        out.set_toc(out.get_toc() + [[1, name, out.page_count]])
    if out.page_count == 0:
        fail("도면에 그릴 내용이 없어요." if empty == len(jobs) else "PDF를 그리지 못했어요.")
    out.save(dst, garbage=3, deflate=True)


if __name__ == "__main__":
    main()
