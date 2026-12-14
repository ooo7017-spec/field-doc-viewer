"""시험용 가짜 해설서 PDF 만들기 (표지·목차·머리말·꼬리말·장/조·표·그림 포함)."""
import sys

import pymupdf

FONT = "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc"


def make(path: str):
    doc = pymupdf.open()
    W, H = 595, 842

    def page(no):
        p = doc.new_page(width=W, height=H)
        p.insert_font(fontname="ko", fontfile=FONT)
        p.insert_text((60, 40), "건축물의 에너지절약설계기준 해설서", fontname="ko", fontsize=8)
        p.insert_text((W / 2 - 5, H - 30), f"- {no} -", fontname="ko", fontsize=9)
        return p

    p = doc.new_page(width=W, height=H)
    p.insert_font(fontname="ko", fontfile=FONT)
    p.insert_text((120, 300), "건축물의 에너지절약설계기준 해설서", fontname="ko", fontsize=24)
    p = doc.new_page(width=W, height=H)
    p.insert_font(fontname="ko", fontfile=FONT)
    p.insert_text((60, 80), "목 차", fontname="ko", fontsize=16)
    for i, t in enumerate(["제1장 총칙 ........ 1", "제1조(목적) ........ 1", "제2조(건축물의 열손실방지 등) ........ 2",
                           "제2장 의무사항 ........ 3", "제6조(건축부문의 의무사항) ........ 3", "제7조(기계부문) ........ 4"]):
        p.insert_text((60, 120 + i * 22), t, fontname="ko", fontsize=11)

    y = [0]

    def para(p, t, size=10.5, x=60, gap=6):
        rect = pymupdf.Rect(x, y[0], W - 60, y[0] + 200)
        rc = p.insert_textbox(rect, t, fontname="ko", fontsize=size, lineheight=1.5)
        used = 200 - rc if rc >= 0 else 200
        y[0] += used + gap

    p = page(1); y[0] = 80
    para(p, "제1장 총칙", 16)
    para(p, "제1조(목적) 이 기준은 「녹색건축물 조성 지원법」 제14조 및 제15조에 따라 건축물의 효율적인 에너지 관리를 위하여 열손실 방지 등 에너지절약 설계에 관한 기준을 정함을 목적으로 한다.")
    para(p, "【해설】", 11)
    para(p, "○ 이 기준은 건축물의 단열, 기밀, 설비 효율 등 에너지 성능에 관한 최소 기준을 정한 것으로서, 건축허가 시 에너지절약계획서 제출 대상 건축물에 적용된다. 설계자는 이 기준의 의무사항을 모두 만족하여야 하며 에너지성능지표 검토서의 평점 합계가 65점 이상이 되도록 설계하여야 한다.")
    para(p, "제2조(건축물의 열손실방지 등) ① 건축물을 건축하거나 용도변경, 대수선하는 경우에는 외벽, 지붕, 바닥, 창 및 문 등 외기에 직접 또는 간접 면하는 부위에 대하여 단열조치를 하여야 한다.")
    p = page(2); y[0] = 80
    para(p, "② 단열재의 두께는 [별표1] 지역별 건축물 부위의 열관류율표에 적합하도록 하여야 한다.")
    para(p, "<표 2-1> 지역별 외벽 열관류율 기준 (W/㎡·K)", 10)
    rows = [["부위", "중부1", "중부2", "남부", "제주"], ["외기 직접", "0.150", "0.170", "0.220", "0.290"],
            ["외기 간접", "0.210", "0.240", "0.310", "0.410"]]
    x0, ty, cw, rh = 80, y[0], 85, 22
    for r, row in enumerate(rows):
        for c, cell in enumerate(row):
            rr = pymupdf.Rect(x0 + c * cw, ty + r * rh, x0 + (c + 1) * cw, ty + (r + 1) * rh)
            p.draw_rect(rr, color=(0, 0, 0), width=0.6)
            p.insert_text((rr.x0 + 6, rr.y1 - 7), cell, fontname="ko", fontsize=9.5)
    y[0] = ty + len(rows) * rh + 20
    para(p, "제2장 의무사항", 16)
    para(p, "제6조(건축부문의 의무사항) 에너지절약계획서 제출대상 건축물의 건축주와 설계자 등은 다음 각 호에서 정하는 건축부문의 설계기준을 따라야 한다.")
    para(p, "1. 단열조치 일반사항: 외기에 직접 면하는 부위는 단열재를 연속으로 시공하여 열교가 생기지 않도록 한다.")
    p = page(3); y[0] = 80
    # 벡터 그림 (단열재 상세)
    fy = y[0]
    p.draw_rect(pymupdf.Rect(150, fy, 450, fy + 160), color=(0, 0, 0), width=1)
    for i in range(8):
        p.draw_line((170 + i * 35, fy + 10), (190 + i * 35, fy + 150), color=(0.3, 0.3, 0.3), width=0.8)
    p.draw_rect(pymupdf.Rect(240, fy + 40, 360, fy + 120), color=(0, 0, 1), fill=(0.8, 0.9, 1), width=1)
    p.insert_text((255, fy + 85), "단열재 연속 시공", fontname="ko", fontsize=9)
    y[0] = fy + 168
    para(p, "<그림 6-1> 외벽 단열재 연속 시공 상세", 10)
    para(p, "제7조(기계부문의 의무사항) 냉방 및 난방설비의 용량계산을 위한 설계용 외기조건은 [별표7]에 따른다. 펌프는 KS 인증제품 또는 동등 이상의 효율을 가진 제품을 설치하여야 한다.")
    para(p, "【해설】", 11)
    para(p, "○ 열관류율 계산 시 실내표면 열전달저항과 실외표면 열전달저항을 포함하여 계산하며, 단열재의 등급은 [별표2]에 따른다.")
    doc.save(path)


if __name__ == "__main__":
    make(sys.argv[1] if len(sys.argv) > 1 else "/tmp/sample_manual.pdf")
