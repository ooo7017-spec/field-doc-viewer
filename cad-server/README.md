# 도면(DWG/DXF) → PDF 변환 서버 (시험용)

사무실 PC 변환기 없이 도면을 PDF로 바꿔 주는 작은 서버입니다. 무료 서버(Render)에서 시험용으로 돌립니다.

- 앱·웹의 **뷰어, 메모, 사본 저장은 이 서버가 필요 없습니다.** (기기 안에서 처리)
- 이 서버는 "DWG → PDF 변환"만 합니다.

## 무엇을 하나

| 주소 | 하는 일 |
| --- | --- |
| `/` | 폰·PC 브라우저에서 파일을 골라 바로 시험하는 화면 |
| `POST /convert` | `file`(DWG/DXF), 선택: `color`=gray·color·black, `pages`=all·model·layouts → PDF |
| `/health` | 상태, 엔진 이름·버전, 최대 크기 |

- 파일 크기 제한: 30MB (`MAX_UPLOAD_MB`)
- 올린 파일과 만든 PDF는 **응답을 보내자마자 삭제**, 혹시 남은 것도 10분마다 삭제. 디스크에 오래 남지 않음
- 한 번에 1건씩 변환, IP당 한 시간 30번까지(`CONVERTS_PER_HOUR`), 한 건 최대 600초(`CONVERT_TIMEOUT`)
- PDF 쪽: 모델 공간은 A3 가로에 맞춤, 배치(Layout)는 배치의 용지 크기 그대로. 책갈피에 모델/배치 이름

## 변환 엔진 (교체 가능)

지금 엔진: **GNU LibreDWG**(`dwg2dxf`, GPL) + **ezdxf**(MIT)로 PDF 그리기. 앱(`native/libredwg`)과 같은 LibreDWG 버전.

엔진은 `app/engines/`에 있고, 서버는 `Engine.convert(src, out_pdf, workdir, opts)` 하나만 부릅니다.
나중에 유료 엔진(예: ODA)으로 바꿀 때는 `app/engines/oda.py`에 같은 함수를 가진 클래스를 만들고
`app/engines/__init__.py`의 `ENGINES`에 등록한 뒤, 환경변수 `CAD_ENGINE=oda`로 바꾸면 됩니다. 앱·웹 쪽은 그대로입니다.

무료 엔진의 한계: SHX 글꼴은 나눔고딕으로 대신 그림, 외부참조(XREF)는 함께 올릴 수 없어 빠짐, 일부 해치·동적 블록·3D는 다르게 보일 수 있음.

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
