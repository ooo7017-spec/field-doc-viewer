# 웹 버전(아이폰·아이패드용) 인수인계

이 파일은 "아이폰용 웹 버전 만들기" 작업을 다른 프로젝트/세션에서 이어받기 위한 메모입니다.
작업이 진행될 때마다 갱신합니다. **새 세션은 이 파일부터 읽고 이어가세요.**

- 마지막 갱신: 2026-12-12
- 작업 브랜치: `claude/project-thread-l76mdk` (이전 `claude/project-thread-wq7v87` 이어서. PR 1 브랜치 `claude/project-thread-k821hn` 위에서 시작)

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
- [x] Flutter 웹 빌드 되게 하기 (dart:io·FFI 쓰는 곳 분리) — 2026-12-12
- [x] LibreDWG WASM 빌드 + 웹에서 DWG 보기 — 크롬(헤드리스)에서 시험 도면 열림 확인 (Dynblocks.dwg 약 0.9초)
- [x] PDF 보기·메모·사본 저장 웹에서 확인 — 크롬에서 PDF 열기, 펜 메모, 사본 PDF 내려받기 확인
- [x] PWA 설정(홈 화면 아이콘, 이름 "현장문서")
- [x] Cloudflare 배포 워크플로 (`.github/workflows/web.yml`)
- [ ] 사용자 비밀값 등록 확인 → 첫 배포 → 주소 전달
- [ ] 아이폰 사파리에서 확인 (실기기)

## 어떻게 만들었나 (구조)

- **기기 파일 보관 `lib/platform/local_fs*.dart`**: 앱 코드는 `dart:io` 대신 `LocalFs`만 씀.
  안드로이드는 진짜 파일, 웹은 IndexedDB(`fielddoc_files` DB, 키 = `/app/...` 경로). 최근 목록에서 빠진
  내려받은 파일(`/app/nas_cache/`, `/app/device_files/`)은 `LocalFs.prune`으로 지움. 메모(`/app/memos/`)는 남김.
- **DWG 읽기 `lib/cad/dwg_reader*.dart`**: 조건부 export. 웹은 `web/dwgview/bridge.js` → 웹 워커
  `worker.js` → `dwgview.wasm`(MEMFS에 `/in.dwg` 쓰고 `dv_export` 호출) → DWV 바이트를 Dart로. C 코드는 안 바꿈.
  부품이 멈추면(메모리 부족 등) 워커를 버리고 다음에 새로 만듦.
- **WASM 빌드**: `native/build_web.sh` (emscripten, `native/CMakeLists.txt`의 `if(EMSCRIPTEN)` 부분).
  결과물 `web/dwgview/dwgview.js·.wasm`(약 12MB, 압축 전송 시 더 작음)은 git에 안 넣고 워크플로가 빌드.
  로컬 확인: `source emsdk_env.sh && native/build_web.sh && flutter build web --no-web-resources-cdn`.
- **사본 저장 `lib/platform/save_file*.dart`**: 웹은 공유 시트(`navigator.share`, "파일에 저장") → 안 되면 내려받기.
- **PDF**: 웹은 `PdfDocument.openData`(pdfrx가 pdfium.wasm 사용). 사진은 `Image.memory`.
- **배포**: `web.yml` — main 푸시 = 정식 주소 `https://field-doc-viewer.pages.dev`(이름이 이미 있으면 Cloudflare가
  뒤에 글자를 붙임. 실제 주소는 Actions 실행 요약에 나옴). 다른 브랜치에 푸시하면 미리보기 주소
  (`https://<브랜치이름>.<프로젝트>.pages.dev`). 비밀값이 없으면 빌드만 하고 배포는 건너뜀(경고).
- `--no-web-resources-cdn`: 화면 엔진(CanvasKit)을 구글 CDN이 아니라 우리 주소에서 받음.

## 다음에 할 일 / 남은 문제

- 사용자 비밀값(`CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`) 등록 확인 후 첫 배포, 아이폰에서 홈 화면 추가 시험
- 아이폰 사파리: `navigator.share`는 누른 직후에만 허용 → PDF 만드는 시간이 길면 거부될 수 있음. 그때는
  내려받기로 넘어감(사파리 "다운로드" → 파일 앱). 실기기에서 확인 후 필요하면 "공유" 버튼을 한 번 더 누르게 바꾸기
- 큰 도면: 아이폰 사파리 메모리 한도(대략 1~2GB) 때문에 아주 큰 DWG는 "메모리가 모자라요"가 날 수 있음
- NAS 직접 연결(웹): 브라우저 CORS 때문에 지금은 거의 안 됨(오류 문구에 안내 넣음). 시놀로지 역방향 프록시에
  CORS 헤더(`Access-Control-Allow-Origin: <pages 주소>`, `Allow-Headers: Authorization, Depth, Content-Type`,
  `Allow-Methods: GET, PUT, PROPFIND, MKCOL, DELETE, OPTIONS`) 추가 방법 검토 필요
- 웹에서 외부참조(XREF): 기기에서 고른 파일은 한 개씩이라 외부참조는 못 찾음(NAS 연결 시에만 찾음)
- 한글·엑셀·PPT: 웹에서는 같은 이름 PDF를 직접 고르는 방식부터

## 사용자 정보

- 개발자가 아님. 한국어로 쉽게 설명. 키·비밀번호는 채팅에 붙이지 말고 GitHub 비밀값으로만.
