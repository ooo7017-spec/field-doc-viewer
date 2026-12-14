# 해설서 변환기

해설서 PDF를 앱에서 **낱말로 찾고, 글·그림을 메모에 넣을 수 있는** 묶음 파일(`.fdvman`)로 바꿉니다.

## 왜 변환기가 하나인가

해설서마다 다른 것은 "장·절·조 번호 모양, 머리말·옆 여백 위치, 건너뛸 쪽" 정도입니다.
그래서 변환기(`convert.py`)는 하나만 두고, 해설서마다 **설정 파일 하나**(`profiles/*.toml`)만 둡니다.

| 하고 싶은 일 | 할 일 |
| --- | --- |
| 같은 해설서의 새 판(버전) | 같은 설정으로 `--edition` 만 바꿔 변환. 모양이 바뀌었으면 설정을 복사해서 고침 |
| 새 인증·새 해설서 추가 | `profiles/` 에 설정 파일 하나 추가 (기존 것 복사해서 id·이름·제목 규칙만 바꿈) |
| 옛 판도 계속 보기 | 앱에 두 판을 모두 넣어 두고, 앱에서 볼 판을 고름 |
| 변환 방식 개선(그림 뽑기 등) | `convert.py` 한 곳만 고치면 모든 해설서에 적용 |

## 파일 이름 앞머리 → 설정

| 앞머리 | 설정 | 해설서 |
| --- | --- | --- |
| `EPI,ZEB_` | `profiles/energy.toml` | 건축물의 에너지절약설계기준 해설서 |
| `BF_` | `profiles/bf.toml` | BF 인증 상세표준도·해설서 |
| `GSEED_` | `profiles/gseed.toml` | 녹색건축인증(G-SEED) 해설서 |

## 쓰는 법

```
pip install pymupdf
python convert.py 해설서.pdf --profile profiles/energy.toml --edition 2025 --out out
```

- 결과: `out/energy_2025.fdvman` 와 점검표 `out/energy_2025_report.md`
- 점검표에서 "빈 절", "아주 긴 절", "제목을 못 찾음"이 보이면 설정 파일의 `headings` 규칙을 고쳐 다시 변환
- `--no-pdf`: 원본 PDF를 묶음에 넣지 않음 (파일이 작아지지만 앱에서 "원문 쪽 보기"가 안 됨)
- 스캔된 쪽(글자 없는 쪽)은 쪽 전체를 그림으로 넣습니다. `tesseract`(무료, 한국어 `kor`)가 설치돼 있으면 글자도 읽습니다.

## 앱에 넣기

앱 첫 화면 위 📖(해설서 찾기) → 오른쪽 위 책 아이콘(해설서 넣기·판 관리) → **해설서 파일 넣기** 에서 `.fdvman` 을 고릅니다.
메모를 쓸 때(핀·글자 메모) **해설서에서 찾아 넣기** 를 누르면 찾은 글이나 그림이 출처와 함께 들어갑니다.
그림은 핀 메모에 붙고, 글자 메모에는 그림 설명 글만 들어갑니다.

## 묶음(.fdvman) 안

zip 파일입니다.

- `manifest.json` 해설서 id·이름·판·원본 정보
- `sections.json` 절 목록: `no`(번호) `title` `path`(상위 장·절) `page`(원문 쪽) `pdfPage` `text`(본문, 그림 자리는 `⟦fig:ID⟧` 줄) `figs`
- `figures.json` 그림·표: `file` `kind`(figure/table/page) `caption` `text`(그림 안 글자) `table`(표 칸 글) `section`
- `img/` 그림·표 이미지, `source.pdf` 원본, `report.md` 점검표

## 나중에 바꿀 수 있는 곳

- 글자 읽기: `extract_lines()` / `ocr_page()` 만 바꾸면 유료 OCR·문서 인식 서비스로 교체 가능
- 앱 검색: 지금은 띄어쓰기 무시 낱말 찾기(무료, 기기 안). `ManualLibrary.searchIn()` 한 곳에서 뜻 검색(임베딩) 등으로 교체 가능
