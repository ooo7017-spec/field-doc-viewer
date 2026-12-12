# 도면 읽기 부품 (libdwgview.so)
#
# dwgview.c 가 DWG를 앱용 DWV 자료로 바꾼다. 실제 읽기는 LibreDWG(GPLv3, 하위 모듈 libredwg/).
# 읽기 엔진을 바꾸려면 이 폴더만 바꾸면 된다 (앱은 dv_export / dv_free 두 함수만 쓴다).
cmake_minimum_required(VERSION 3.18)
project(dwgview C)

set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
# LibreDWG의 큰 소스(자동 생성)는 컴파일에 메모리를 많이 쓴다. 깃허브 빌드 서버가
# 메모리 부족으로 끊기지 않게 -O2, 동시에 2개까지만 컴파일
set(CMAKE_C_FLAGS_RELEASE "-O2 -DNDEBUG" CACHE STRING "" FORCE)
set_property(GLOBAL PROPERTY JOB_POOLS dwg_compile=2)
set(CMAKE_JOB_POOL_COMPILE dwg_compile)

# LibreDWG: 읽기만, 정적 라이브러리로
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(LIBREDWG_LIBONLY ON CACHE BOOL "" FORCE)
set(LIBREDWG_DISABLE_WRITE ON CACHE BOOL "" FORCE)
set(LIBREDWG_DISABLE_JSON ON CACHE BOOL "" FORCE)
set(LIBREDWG_DISABLE_PLUGINS ON CACHE BOOL "" FORCE)
set(ENABLE_LTO OFF CACHE BOOL "" FORCE)
set(DISABLE_WERROR ON CACHE BOOL "" FORCE)
# 안드로이드 옛 버전에는 iconv가 없다. LibreDWG는 자체 코드페이지 표로 한글(CP949)을 바꾼다
set(HAVE_ICONV_H "" CACHE INTERNAL "")

add_subdirectory(libredwg EXCLUDE_FROM_ALL)

set(DWGVIEW_SOURCES dwgview.c libredwg/programs/escape.c
  libredwg/src/reedsolomon.c) # 읽기에도 필요 (쓰기 끄면 빠지므로 직접 넣음)
if(EMSCRIPTEN)
  # 웹용: dwgview.js + dwgview.wasm (웹 워커에서 dv_export 호출). native/build_web.sh 참고
  add_executable(dwgview ${DWGVIEW_SOURCES})
else()
  add_library(dwgview SHARED ${DWGVIEW_SOURCES})
endif()
target_include_directories(dwgview PRIVATE
  libredwg/include
  libredwg/src
  ${CMAKE_CURRENT_BINARY_DIR}/libredwg/src
  libredwg/programs)
target_link_libraries(dwgview PRIVATE redwg m)
if(EMSCRIPTEN)
  target_link_options(dwgview PRIVATE
    -sMODULARIZE=1 -sEXPORT_NAME=createDwgView -sENVIRONMENT=worker
    -sALLOW_MEMORY_GROWTH=1 -sMAXIMUM_MEMORY=2GB -sSTACK_SIZE=4MB
    -sFORCE_FILESYSTEM=1 -sEXIT_RUNTIME=0 -sINVOKE_RUN=0
    "-sEXPORTED_FUNCTIONS=['_dv_export','_dv_free','_malloc','_free']"
    "-sEXPORTED_RUNTIME_METHODS=['FS','ccall','HEAPU8','HEAPU32']")
else()
  target_link_options(dwgview PRIVATE "-Wl,--no-undefined")
endif()
if(ANDROID)
  # 16KB 페이지 기기 대응
  target_link_options(dwgview PRIVATE "-Wl,-z,max-page-size=16384")
endif()
