# 도면(DWG/DXF) → PDF 변환 서버 (시험용)

사무실 PC 변환기 없이 도면을 PDF로 바꿔 주는 작은 서버입니다. 무료 서버(Render)에서 시험용으로 돌립니다.

- 앱·웹의 **뷰어, 메모, 사본 저장은 이 서버가 필요 없습니다.** (기기 안에서 처리)
- 이 서버는 "DWG → PDF 변환"만 합니다.

## 무엇을 하나

| 주소 | 하는 일 |
| --- | --- |
| `/` | 폰·PC 브라우저에서 도면(①)과 외부참조 파일(②, 여러 개 또는 ZIP)을 골라 바로 시험하는 화면 |
| `POST /convert` | `file`(DWG/DXF 하나) + `xrefs`(여러 개, DWG/DXF/ZIP), 선택: `color`=gray·color·black, `pages`=auto·model·layouts·all → PDF |
| `/health` | 상태, 엔진 이름·버전, 최대 크기 |

변환 결과 정보는 응답 헤더 `X-Convert-Info`(URL 인코딩 JSON)에 담깁니다:
`{"mode": "frames", "pages": [{"label": "도곽 01", "paper": "A1 1/100"}], "xrefs": ["A1도곽.dwg"], "missing_xrefs": ["배경.dwg"]}`

### 출력 규칙 (사무실 PC 변환기와 같음, `pages=auto`)

1. 배치(레이아웃)에 그린 내용이 있으면: 배치마다 한 페이지 (배치의 용지 크기)
2. 배치가 없으면: 모델에서 도곽(반복되는 큰 블록·외부참조, A 계열 비율의 큰 사각형)을 찾아 도곽마다 한 페이지.
   도곽이 A0~A4 x 표준 축척(1/100 등)과 맞으면 그 용지에 그 축척 그대로 (예: 84,100 x 59,400 → A1 1/100)
3. 도곽을 못 찾으면: 모델 전체를 A1 한 장
- 회색조(`gray`, 기본): PC 변환기의 `fdv_gray.ctb`처럼 선은 모두 검정, 꽉 찬 채움(솔리드 해치·SOLID)만 옅은 회색
- 출력 안 하는 레이어(Defpoints, 플롯 끔)와 꺼진 레이어는 그리지 않음
- 도곽 찾기 규칙은 `pc-converter/lib.ps1`의 `FdvFrames`를 그대로 옮김 (`app/render_dxf.py`)

### 외부참조

서버는 NAS를 볼 수 없으므로, 외부참조 파일은 **도면과 함께 올려야** 합니다.
- 도면에 적힌 외부참조 경로에서 파일 이름만 보고 함께 올린 파일 중 같은 이름을 찾아 넣습니다(폴더 위치는 상관없음, 대소문자·아이폰 한글 자모 분리 상관없음). 외부참조 안의 외부참조도 찾습니다.
- 못 찾은 외부참조는 `missing_xrefs`로 알려 주고, 그 부분만 빼고 PDF를 만듭니다.
- 앱에서 쓸 때는 앱이 이미 도면 뷰어에서 NAS의 외부참조를 찾고 있으므로, 그 파일들을 함께 올리면 PC 변환기와 같은 결과가 됩니다.

### 글꼴

- 서버에는 나눔 글꼴만 있습니다(재배포 가능한 무료 글꼴). 맑은 고딕·굴림·바탕 같은 MS 글꼴과 CAD SHX 글꼴은 저작권 때문에 서버에 넣을 수 없습니다.
- 도면 글꼴이 서버에 없으면 **모두 나눔고딕**으로 바꿔 그립니다(바탕·명조 계열은 나눔명조). 한글이 빠지거나 네모로 깨지지 않습니다.
- SHX 글꼴(romans, txt, whgtxt 등) 자리는 글자 폭을 0.8배로 맞춥니다. 나눔고딕 한글이 CAD 한글 SHX보다 약 1.27배 넓어서, 줄이지 않으면 표·치수에서 칸을 넘칩니다.
- 바꾼 글꼴 이름은 `fonts_replaced`로 알려 줍니다(실제로 쓰인 글자 스타일만).

### 보안·정리

- 파일 크기 제한: 도면+외부참조+ZIP 풀린 크기 합계 60MB (`MAX_UPLOAD_MB`)
- 올린 파일과 만든 PDF는 **응답을 보내자마자 삭제**, 혹시 남은 것도 10분마다 삭제. 디스크에 오래 남지 않음
- 한 번에 1건씩 변환, IP당 한 시간 30번까지(`CONVERTS_PER_HOUR`), 한 건 최대 600초(`CONVERT_TIMEOUT`)

## 변환 엔진 (교체 가능)

지금 엔진: **GNU LibreDWG**(`dwg2dxf`, GPL) + **ezdxf**(MIT)로 PDF 그리기. 앱(`native/libredwg`)과 같은 LibreDWG 버전.

엔진은 `app/engines/`에 있고, 서버는 `Engine.convert(src, out_pdf, workdir, opts)` 하나만 부릅니다.
나중에 유료 엔진(예: ODA)으로 바꿀 때는 `app/engines/oda.py`에 같은 함수를 가진 클래스를 만들고
`app/engines/__init__.py`의 `ENGINES`에 등록한 뒤, 환경변수 `CAD_ENGINE=oda`로 바꾸면 됩니다. 앱·웹 쪽은 그대로입니다.

무료 엔진의 한계: 없는 글꼴은 나눔고딕으로 대신 그려 글자 모양이 원본과 다름, 외부참조 자르기(XCLIP)·일부 해치·동적 블록·3D는 다르게 보일 수 있음.

## Render에 올리기 (사용자가 한 번만)

1. https://render.com 에서 **GitHub 계정으로 가입** (무료, 카드 필요 없음)
2. 대시보드 → **New → Blueprint** → GitHub 저장소 `field-doc-viewer` 선택
   (처음이면 "Configure GitHub" 눌러 Render가 이 저장소를 볼 수 있게 허용)
3. 저장소의 `render.yaml`을 읽어 `field-doc-cad` 서비스가 보이면 **Apply**
4. 첫 빌드 10~15분 → 주소 `https://field-doc-cad.onrender.com` (이름이 이미 쓰이면 뒤에 글자가 붙음)
5. 그 주소를 폰 브라우저로 열고 DWG를 올려 보기

무료 서버 특징: 15분 동안 안 쓰면 잠들고, 다음 접속 때 깨어나는 데 1분쯤 걸립니다.

무료 서버 사양(메모리 512MB, CPU 0.1개)으로 시험한 결과(2026-12-20):

| 도면 | 걸린 시간 |
| --- | --- |
| 작은 도면(한글 글자 포함, 수십 KB) | 약 9초 |
| LibreDWG 예제 도면(2018 형식) | 약 18초 |
| 동적 블록이 많은 2MB 도면 | 5분 넘음(시간 초과). 메모리는 200MB 정도로 충분 |

느린 이유는 CPU라서, 실제로 쓰게 되면 Render 유료(Starter, CPU 0.5개)로 올리면 5배쯤 빨라집니다. 코드는 그대로입니다.
코드가 `main`에 합쳐지면 자동으로 다시 배포됩니다.

## 개발자용

```sh
docker build -t cadconv cad-server
docker run --rm -p 8000:8000 cadconv
curl -F file=@도면.dwg localhost:8000/convert -o 도면.pdf
```
