# 웹(아이폰·아이패드)용 도면 읽기 부품: dwgview.c + LibreDWG 를 WebAssembly로.
# 안드로이드용(../CMakeLists.txt)과 같은 소스, 같은 dv_export / dv_free 함수.
# 빌드: ./build.sh  (emscripten 필요) → ../../web/dwg/dwgview.js, dwgview.wasm
cmake_minimum_required(VERSION 3.18)
project(dwgview_wasm C)

if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
set(CMAKE_C_FLAGS_RELEASE "-O2 -DNDEBUG" CACHE STRING "" FORCE)

set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(LIBREDWG_LIBONLY ON CACHE BOOL "" FORCE)
# DXF 읽기(in_dxf)가 쓰기 부품에 들어 있어서 켠다
set(LIBREDWG_DISABLE_WRITE OFF CACHE BOOL "" FORCE)
set(LIBREDWG_DISABLE_JSON ON CACHE BOOL "" FORCE)
set(LIBREDWG_DISABLE_PLUGINS ON CACHE BOOL "" FORCE)
set(ENABLE_LTO OFF CACHE BOOL "" FORCE)
set(DISABLE_WERROR ON CACHE BOOL "" FORCE)
set(HAVE_ICONV_H "" CACHE INTERNAL "")

add_subdirectory(../libredwg libredwg EXCLUDE_FROM_ALL)

add_executable(dwgview ../dwgview.c ../libredwg/programs/escape.c)
target_include_directories(dwgview PRIVATE
  ../libredwg/include
  ../libredwg/src
  ${CMAKE_CURRENT_BINARY_DIR}/libredwg/src
  ../libredwg/programs)
target_link_libraries(dwgview PRIVATE redwg m)
set_target_properties(dwgview PROPERTIES SUFFIX ".js")
target_link_options(dwgview PRIVATE
  "-sMODULARIZE=1"
  "-sEXPORT_NAME=createDwgView"
  "-sENVIRONMENT=worker"
  "-sALLOW_MEMORY_GROWTH=1"
  "-sINITIAL_MEMORY=64MB"
  "-sMAXIMUM_MEMORY=2GB"
  "-sSTACK_SIZE=4MB"
  "-sEXPORTED_FUNCTIONS=_dv_export,_dv_free,_malloc,_free"
  "-sEXPORTED_RUNTIME_METHODS=FS,HEAPU8,HEAPU32,stringToNewUTF8"
  "-sFILESYSTEM=1")
