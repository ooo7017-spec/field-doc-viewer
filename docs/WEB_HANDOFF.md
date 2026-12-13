# 웹 버전(아이폰·아이패드용) 인수인계

이 파일은 "아이폰용 웹 버전 만들기" 작업을 다른 프로젝트/세션에서 이어받기 위한 메모입니다.
작업이 진행될 때마다 갱신합니다. **새 세션은 이 파일부터 읽고 이어가세요.**

- 마지막 갱신: 2026-12-12 (웹 앱 1차 완성, 배포 대기)
- 작업 브랜치: `claude/project-thread-wq7v87` (PR 1 브랜치 `claude/project-thread-k821hn` 위에서 시작)

## 목표

- 안드로이드 앱 "현장문서"의 지금 기능을 아이폰·아이패드에서 **웹(PWA, 홈 화면에 추가)** 으로 쓰기.
  iOS 앱스토어 등록이 복잡해서 우선 웹으로.
- 우선순위 1: **CAD(DWG) 보기**. 그다음 PDF 보기·메모·사본 저장, 엑셀/HWP/PPT.
- 무료 주소. 다른 작업(안드로이드 앱, PC 변환기)은 건드리지 않음.

## 정해진 것

| 항목 | 결정 | 이유 |
| --- | --- | --- |
| 호스팅 | **Cloudflare Pages** (`*.pages.dev`), 사용자가 선택(2026-12-12) | 저장소가 비공개라 GitHub Pages는 유료. Cloudflare는 비공개 유지 + 무료 |
| 배포 방법 | GitHub Actions에서 `flutter build web` → `wrangler pages deploy` | 사용자가 할 일은 비밀값 2개 등록뿐 |
| GitHub 비밀값 | `CLOUDFLARE_API_TOKEN`(권한: Account / Cloudflare Pages / Edit), `CLOUDFLARE_ACCOUNT_ID` | 사용자에게 등록 방법 안내함. 등록 여부는 아직 확인 전 |
| 앱 만드는 방식 | 기존 Flutter 앱을 **그대로 웹으로 빌드**(새로 짜지 않음) | 화면·메모·사본 저장 코드를 같이 씀 |
| DWG 읽기 | `native/dwgview.c` + LibreDWG를 **emscripten으로 WASM** 컴파일, 웹에서는 JS로 `dv_export` 호출 → 기존 DWV 형식 그대로 Dart(`lib/cad/`)가 그림 | 안드로이드와 같은 그리기 코드. 읽기 엔진은 `dv_export`/DWV 형식만 맞추면 교체 가능(LibreDWG는 GPL, 나중에 스토어 공개 시 교체 대비) |
| 파일 열기 | 1차: 기기 파일 고르기(아이폰 "파일" 앱 → 시놀로지 Drive/DS file/SMB로 NAS 접근 가능) | 브라우저에서 NAS WebDAV 직접 접속은 CORS 때문에 막힘 |
| 사본 저장 | 1차: 공유 시트(`navigator.share`)로 "파일에 저장" / 내려받기 | 웹은 기기 폴더에 직접 쓰기 불가 |

## 앱 코드에서 웹과 관련된 곳

- `lib/cad/dwg_reader.dart` — DWG→DWV 변환 호출(안드로이드는 FFI). 웹용은 조건부 import로 따로
- `lib/cad/dwv.dart`, `lib/cad/cad_render.dart` — DWV 읽기·그리기(순수 Dart, 웹에서도 동작 예정)
- `lib/screens/cad_viewer_screen.dart`, `lib/screens/viewer_screen.dart` — 뷰어 화면
- `lib/services/nas_service.dart`, `lib/services/webdav.dart` — NAS(웹에서는 CORS 문제)
- `lib/services/copy_exporter.dart`, `lib/widgets/save_copy_sheet.dart` — 사본 저장
- `native/` — C 코드와 LibreDWG 하위 모듈

## 진행 상황

- [x] 저장소·PR 1(앱 안 캐드 뷰어) 구조 확인
- [x] 호스팅 결정: Cloudflare Pages
- [x] Flutter 웹 빌드 되게 하기: 파일 읽기/쓰기를 `lib/services/local_fs*.dart`(LocalFs)로 묶음. 안드로이드는 실제 파일, 웹은 IndexedDB(`web/fdv.js`의 `fdvStore`)
- [x] LibreDWG WASM 빌드(`native/wasm/`, emscripten 7.0.5) + 웹 워커(`web/dwg/worker.js`)에서 `dv_export` → `lib/cad/dwg_reader_web.dart`. 시험 도면(LibreDWG example_2018.dwg) 0.5초에 열림
- [x] PDF 보기·메모·사본 저장 웹에서 확인 (헤드리스 크롬, 아이폰 화면 크기). 사본은 아이폰 공유 시트(`fdvShare.share`, 두 단계: 만들기 → 버튼 눌러 공유), 공유 시트 없으면 내려받기
- [x] PWA 설정(홈 화면 아이콘, 이름 "현장문서"), CanvasKit 등 웹 리소스 자체 포함(`--no-web-resources-cdn`)
- [x] 배포 워크플로 `.github/workflows/web.yml` (main, 작업 브랜치 push 때). WASM은 캐시
- [ ] 사용자 비밀값 등록 → 첫 배포 → 주소 확인 (프로젝트 이름 `field-doc-viewer` → 보통 https://field-doc-viewer.pages.dev)
- [ ] 아이폰 사파리에서 실제 도면(외부참조·한글)으로 확인

## 다음에 할 일 / 남은 문제

- 웹에서 NAS 화면·설정 버튼은 숨김(`home_screen.dart`의 `LocalFs.isWeb`). NAS 파일은 아이폰 '파일' 앱(DS file/Synology Drive) → 파일 고르기
- 외부참조: 웹은 도면+외부참조 파일을 한 번에 여러 개 골라 같은 가상 폴더(`/app/device_files/`)에 두면 이름으로 찾음
- IndexedDB에 연 파일이 계속 쌓임 → 오래된 파일 정리 기능 필요
- 큰 도면은 아이폰 브라우저 메모리 한계(WASM 최대 2GB 설정, 실제 iOS는 더 작을 수 있음) 확인 필요
- 헤드리스 크롬에서 한글 파일 이름 내려받기가 'download'로 바뀌는 현상(아이폰은 공유 시트 사용이라 영향 적음)

- NAS 직접 연결(웹): 시놀로지 역방향 프록시에 CORS 헤더 추가하는 방법 검토 필요
- 한글·엑셀·PPT: 웹에서는 같은 이름 PDF를 직접 고르는 방식부터

## 오픈소스 전환 (2026-12-13, 브랜치 `claude/project-thread-l76mdk`, PR 3 위)

- 사용자가 저장소를 공개(오픈소스)로 바꾸려 함 → 비밀값 점검: 키·비밀번호 없음. `pc-converter`에 회사 NAS 이름(`ecodaoom_nas`)·내부 IP 예시, 테스트에 현장 이름 예시 있음 (사용자에게 알림)
- **Syncfusion 제거**: GPL(LibreDWG)과 함께 배포 불가라서. 사본 PDF는 `lib/services/pdf_edit/`(직접 만든 PDF 읽기·증분 저장) +
  `pdf` 패키지(Apache-2.0)로 메모를 그린 "덧그림 PDF"를 원본 페이지에 Form XObject로 얹음. 핀은 Circle 주석(모양 포함)
- 암호(권한 잠금) PDF는 pdfrx `encodePdf(removeSecurity: true)`로 잠금 푼 뒤 합침
- 시험: PDFium·poppler·pypdf로 11가지 PDF(pypdf·LaTeX·cairo 상호참조 스트림·LibreOffice·크롬·깨진 xref·암호) 확인, 웹에서도 사본 저장 확인
- 라이선스: GPL-3.0 (`LICENSE`), README에 부품 라이선스 표
- 다음: 공개 전환 후 NAS 중계(Cloudflare Pages Functions, 사용자별 NAS 주소) — 내부 IP 차단, WebDAV 메서드만 통과, 비밀번호 저장 안 함

## 웹에서 NAS 연결 (중계) — 2026-12-13

- `functions/dav/[[path]].js` (Cloudflare Pages Functions): 앱이 같은 사이트의 `/dav/<경로>`로 보내면 `X-Fdv-Target`
  머리글의 NAS 주소로 전달. NAS 주소는 사용자마다 설정 화면에서 넣음(코드에 고정 없음)
  - 막는 것: 사설·내부 IP, localhost·.local, 아이디 없는 요청, 다른 사이트에서 온 요청, WebDAV 외 요청
  - 비밀번호(Authorization)는 전달만, 저장·기록 안 함. `WWW-Authenticate`는 안 넘겨 브라우저 로그인 창이 안 뜨게
- `wrangler.toml`의 `compatibility_date`가 2024-09-02 이후라야 5006 같은 포트로 접속됨 (`allow_custom_ports`)
- 앱: `WebDavClient(relay: true)` (웹 + 설정의 "중계 없이 직접 연결" 꺼짐). 웹에서도 홈에 "사무실 NAS" 탭 보임
- 로컬 시험: `wsgidav`(포트 5006) + `/etc/hosts`에 가짜 도메인 + `npx wrangler pages dev build/web` → 연결·목록·DWG 열기·
  PDF 메모 사본 NAS 저장까지 확인

## 사용자 정보

- 개발자가 아님. 한국어로 쉽게 설명. 키·비밀번호는 채팅에 붙이지 말고 GitHub 비밀값으로만.

## 주소 옮기기 (2026-12-13)

- 웹 주소는 **ecoviewer.pages.dev** (Cloudflare Pages 프로젝트 `ecoviewer`). `web.yml`이 배포할 때 실제 주소를 Cloudflare API로 확인해 로그에 `웹 주소:`로 남긴다.
- 예전 `field-doc-viewer.pages.dev`에도 같은 앱을 올리되 `site.js`의 `moveTo`를 새 주소로 넣는다. 열면 저장된 데이터가 없으면 바로 새 주소로 이동하고, 있으면 "설정·메모 옮기고 새 주소로 가기" 화면이 뜬다 (새 창을 열어 postMessage로 넘김, `trusted` 주소에서 온 것만 받음).
- 브라우저 저장소는 주소마다 따로라서, 앱의 홈 화면 ⚙ 옆 **백업 · 이사**에서 `.fdvbak` 파일로 저장·불러오기 할 수 있다 (NAS 비밀번호는 파일에 넣지 않음. 창 넘기기 방식은 비밀번호까지 넘김).
- 아이폰 홈 화면 앱은 사파리와 저장소가 따로라서, 창 넘기기 대신 백업 파일 방식을 쓰라고 안내한다.
- **나중에 도메인을 사면:** Cloudflare에서 `ecoviewer` 프로젝트에 도메인 연결 → GitHub 저장소 Settings → Secrets and variables → Actions → Variables에 `FDV_MOVE_TO = https://새도메인` → 다시 배포. 그러면 ecoviewer.pages.dev와 예전 주소가 둘 다 새 도메인으로 안내한다.

## 엑셀·한글 보기 (2026-12-13)

- 엑셀 `.xlsx`: `lib/services/xlsx_reader.dart` + `lib/screens/excel_viewer_screen.dart` (보이는 칸만 그림). 옛날 `.xls`는 아직 안 됨.
- 한글 `.hwp`(5.0)·`.hwpx`: `lib/services/hwp/` (복합 문서 읽기, 레코드 해석, 배포용 문서 AES-128 풀기) + `lib/screens/hwp_viewer_screen.dart`. 쪽 나눔 없이 이어서 보여주고, 표 높이는 내용에 맞춰 늘린다. 머리말·꼬리말·각주·도형·수식은 아직 안 보임. WMF 그림은 회색 칸.
- 워드 `.docx`: `lib/services/docx_reader.dart` (한글 보기 화면 재사용). 파워포인트 `.pptx`: `lib/services/pptx_reader.dart` + `lib/screens/pptx_viewer_screen.dart` (자리표시자 위치·글자 크기는 레이아웃·마스터에서 물려받음, 도형 모양·차트는 안 보임). 옛날 .doc·.ppt는 아직 안 됨.
- 시험 파일 `test/fixtures/work_report.hwp`는 hwp 크레이트(Apache-2.0)의 시험 파일.
