cmake_minimum_required(VERSION 3.24)

project(beamng_drive_libfpv_host C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)

if(NOT LIBFPV_PREFIX)
  set(LIBFPV_PREFIX "$ENV{LIBFPV_PREFIX}")
endif()

find_path(LIBFPV_INCLUDE_DIR libfpv.h HINTS "${LIBFPV_PREFIX}/include")
find_library(LIBFPV_LIBRARY NAMES fpv HINTS "${LIBFPV_PREFIX}/lib")
if(NOT LIBFPV_INCLUDE_DIR OR NOT LIBFPV_LIBRARY)
  message(FATAL_ERROR
    "libfpv not found; set LIBFPV_PREFIX or -DLIBFPV_PREFIX=<prefix>")
endif()

find_package(ZLIB REQUIRED)
find_package(ALSA REQUIRED)
find_package(Threads REQUIRED)

add_executable(beamng-drive-libfpv-host
  src/main.c
  src/host.c
  src/audio.c
  src/draw.c
  src/png.c
  src/log.c
  src/util.c)

target_compile_definitions(beamng-drive-libfpv-host PRIVATE _GNU_SOURCE LIBFPV_KAMIKAZE=1)
target_include_directories(beamng-drive-libfpv-host PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/src"
  "${LIBFPV_INCLUDE_DIR}")
target_compile_options(beamng-drive-libfpv-host PRIVATE -Wall -Wextra -Wno-unused-parameter)
target_link_libraries(beamng-drive-libfpv-host PRIVATE
  "${LIBFPV_LIBRARY}" ZLIB::ZLIB ALSA::ALSA Threads::Threads m dl)

set_target_properties(beamng-drive-libfpv-host PROPERTIES
  BUILD_RPATH "${LIBFPV_PREFIX}/lib"
  INSTALL_RPATH "${LIBFPV_PREFIX}/lib")

add_executable(fake-mod tests/fake_mod.c src/util.c)
target_compile_definitions(fake-mod PRIVATE _GNU_SOURCE LIBFPV_KAMIKAZE=1)
target_include_directories(fake-mod PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/src"
  "${LIBFPV_INCLUDE_DIR}")
target_compile_options(fake-mod PRIVATE -Wall -Wextra -Wno-unused-parameter)
