# 현장 문서 (field-doc-viewer)

녹색건축·제로에너지·BF 인증 현장에서 태블릿(갤럭시탭, 아이패드)으로 사무실 NAS의 문서를 열어 보고, 메모한 뒤, **원본은 그대로 두고 메모가 합쳐진 사본**을 저장하는 앱입니다.

## 1단계에서 되는 것

- 사무실 시놀로지 NAS(WebDAV) 폴더 탐색, 내 기기 파일 열기, 최근 파일
- PDF 보기 (확대·페이지 이동), 사진 보기
- 도면(DWG)·한글·엑셀·PPT: 같은 폴더에 **같은 이름의 PDF 출력본**이 있으면 그 PDF를 열어 줌
- 메모: 펜, 형광펜, 글자, 지우개, 되돌리기 (손가락 하나로 그리고, 두 손가락으로 확대)
- 사본 저장: 원본과 같은 NAS 폴더 / NAS 메모 폴더 / 내 기기
  - PDF는 원본 내용(선·글자)을 그대로 유지한 채 메모를 덧그린 새 PDF
  - 파일 이름 기본값: `원본이름_메모_2026-12-10.pdf`, 같은 이름이 있으면 `(2)`를 붙임

## 도면(DWG) 바로 보기 (시험판)

- NAS나 내 기기의 DWG를 누르면 앱 안 캐드 뷰어로 바로 열림 (사무실 PC 변환 필요 없음)
- 두 손가락으로 확대·이동, 두 번 눌러 확대, 오른쪽 위 버튼: 전체 보기 / 레이어 켜고 끄기 / 흰·검은 바탕
- 외부참조(XREF)는 도면에 적힌 경로대로 NAS에서 찾아 함께 보여 줌 (자르기 XCLIP 포함). 못 찾으면 이름을 알려 줌
- 아래 탭으로 모델 / 배치 넘겨 보기 (내용 없는 배치는 숨김)
- 카톡·메일·파일 앱에서 DWG·PDF를 "다음 앱으로 열기" 또는 "공유"로 이 앱에 보내면 바로 열림, 최근 파일에도 남음
- 메모·사본 저장은 지금처럼 PDF에서: 캐드 뷰어 오른쪽 위 PDF 버튼 (같은 이름 PDF 또는 사무실 PC 변환)

구조: `native/dwgview.c`가 DWG를 앱용 단순 자료(DWV)로 바꾸고, 앱(`lib/cad/`)은 그 자료만 그린다.
DWG 읽기는 `native/libredwg`(GNU LibreDWG, 하위 모듈)가 한다.

## 갤럭시탭에 설치하기

1. GitHub 저장소의 **Actions** 탭 → 가장 최근 "안드로이드 앱 빌드" 실행 → 아래쪽 **Artifacts**의 `field-doc-viewer-apk` 내려받기
2. 압축을 풀어 나온 `app-release.apk`를 갤럭시탭으로 옮겨 실행
3. "출처를 알 수 없는 앱 설치 허용"을 묻는 창이 나오면 허용

## 고정 서명 키 (한 번만)

GitHub 저장소 → Settings → Secrets and variables → Actions → **New repository secret**에서 아래 2개를 만듭니다. 값은 따로 전달된 파일에 있습니다.

| Name | Secret |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | 긴 문자열 전체 |
| `ANDROID_KEYSTORE_PASSWORD` | 비밀번호 |

설정 후 만든 APK부터는 같은 서명이라 앱을 지우지 않고 덮어 설치할 수 있습니다. 키 파일은 따로 안전하게 보관하세요(잃어버리면 다음 버전 설치 때 한 번 지웠다 다시 깔아야 합니다).

## 시놀로지 NAS 준비 (한 번만)

1. DSM → 패키지 센터 → **WebDAV Server** 설치
2. WebDAV Server → **HTTPS 사용(포트 5006)** 체크
3. 제어판 → 외부 액세스 → DDNS에서 `이름.synology.me` 주소 만들기
4. 제어판 → 보안 → 인증서에서 Let's Encrypt 인증서 발급
5. 공유기에서 5006 포트를 NAS로 포트포워딩
6. 앱 오른쪽 위 설정 → 주소에 `https://이름.synology.me:5006`, NAS 아이디·비밀번호 입력 → 연결 시험 → 저장

비밀번호는 기기의 보안 저장소(안드로이드 키스토어, iOS 키체인)에 암호화되어 저장됩니다.

## 개발자용

- Flutter 3.50.2 (Dart 3.14)
- 주요 패키지: `pdfrx`(PDF 표시), `syncfusion_flutter_pdf`(사본 PDF에 메모 합치기), `webdav_client`(NAS), `file_picker`, `flutter_secure_storage`
- 실행: `flutter pub get && flutter run`
- 테스트: `flutter test`

### 라이선스 참고

- **GNU LibreDWG (GPLv3)**: 도면 읽기 부품에 들어 있다. GPL은 회사 안에서 직원끼리 쓰는 것은 "배포"로 보지 않으므로 사내 APK 배포는 문제없다.
  플레이스토어 등 외부 공개 배포 때는 (1) 앱 전체 소스를 GPLv3로 공개하고 GPL과 맞지 않는 부품(Syncfusion PDF)을 바꾸거나,
  (2) `native/dwgview.c`의 읽기 엔진을 상용 엔진(ODA Drawings SDK 등)으로 바꿔야 한다. 앱은 `dv_export`/`dv_free` 두 함수와 DWV 형식만 쓰므로 (2)는 이 폴더만 바꾸면 된다.

- `syncfusion_flutter_pdf`는 Syncfusion 라이선스를 따릅니다. 연 매출 100만 달러 미만·개발자 5명 이하 등의 조건이면 무료 커뮤니티 라이선스를 받을 수 있습니다. 배포 전에 조건을 확인하세요.
- 글자 메모용 글꼴 나눔고딕은 SIL Open Font License(`assets/fonts/NanumGothic-OFL.txt`)입니다.

## 다음 단계 (2단계 예정)

- 한글·엑셀·PPT를 NAS(DS923+ Container Manager)의 변환 도우미로 PDF 변환해 보기
- 인터넷이 끊겼을 때 기기에 먼저 저장하고 나중에 NAS로 자동 업로드
- 아이패드 설치 (애플 개발자 등록 필요)

## 그다음: 인증 도우미

뷰어 옆 패널에서 인증(녹색건축·제로에너지·BF)을 고르고 키워드(예: 유효폭)를 검색하면, NAS에 둔 해설서·기준서 PDF에서 글자와 그림을 뽑아 화면 크기에 맞게 보여주고 원문 페이지로 이동. 자세한 내용은 기능 명세서 참고.

## 도면(DWG) → PDF 자동 변환 (사무실 PC)

앱에서 PDF가 없는 DWG를 누르면 [PDF로 변환]이 나온다. 앱은 NAS 공유 폴더의 `.현장문서_PDF요청` 폴더에 요청을 남기고,
사무실 PC(ZWCAD 설치)의 변환기가 그 도면만 PDF로 만들어 같은 폴더에 저장한다. 설치 방법은 `pc-converter/설치안내.txt`.
설치 묶음은 빌드 결과물 `office-pc-pdf-converter`에 들어 있다.

## 브랜드 (ecoviewer, 가칭)

- 앱 이름: `ecoviewer` (안드로이드 `AndroidManifest.xml`, iOS `Info.plist`, `lib/main.dart`)
- 로고·아이콘 원본: `assets/brand/` (SVG 원본, 홈 화면 상단 로고 `logo_horizontal.png`)
- 앱 아이콘 원본: `assets/icon/` (`icon_square.png`는 iOS·구형 안드로이드, `icon_fg.png`는 적응형 아이콘 전경, 배경색 `#0C447C`)
- 아이콘을 바꾼 뒤에는 `dart run flutter_launcher_icons`로 각 크기 파일을 다시 만듭니다.
