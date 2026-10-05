cmake_minimum_required(VERSION 3.21)
project(rtcmv
  VERSION 0.1.0
  LANGUAGES C CXX)

# ---------------------------------------------------------------------------
# rtc-mv - libdatachannel + libvpx video adapter, sibling of rtc-ma.
#
# The library splits into a dependency-free CORE (RTP framing, the SPSC
# shared-memory frame ring, colour conversion, logging) and the CODEC /
# TRANSPORT layer (libvpx VP8 encode/decode, camera backends, the
# libdatachannel send/receive wiring, the ::another_rtc::video:: Tcl binding).
#
# RTCMV_CORE_ONLY=ON builds and tests just the core - no libvpx, no
# libdatachannel - which is what CI and `ctest` exercise while the codec
# layer is still being brought up.
# ---------------------------------------------------------------------------

option(RTCMV_CORE_ONLY
  "Build only the dependency-free core (RTP + frame stream + convert + log)."
  ON)

option(RTCMV_BUNDLE_LIBVPX
  "Build libvpx from source into a private vendor prefix." OFF)
option(RTCMV_BUNDLE_LIBDATACHANNEL
  "Build libdatachannel from source into a private vendor prefix." OFF)
option(RTCMV_BUILD_TCL
  "Build the ::another_rtc::video:: Tcl 9 binding, ../ext/rtcmv (rtcmv.so + librtcmv_tcl.a)." OFF)
option(RTCMV_BUILD_TK
  "Build ::another_rtc::video::view::* (Tk photo-image rendering). Implies RTCMV_BUILD_TCL;
only a Tk GUI consumer (a wish that renders the frames itself) should turn this on." OFF)
option(RTCMV_ASAN
  "Build with AddressSanitizer + UBSan (for the fuzz / stress tests)." OFF)
option(RTCMV_TESTING
  "Compile the test seams in (the V4L2 backend's system calls, libvpx failures,
a hook on the decode thread) and build the tests that use them. The coverage
build only; a library shipped is built without." OFF)
option(RTCMV_FUZZ
  "Build the libFuzzer target for the RTP parse path (clang only)." OFF)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

add_compile_options(-Wall -Wextra)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

if(RTCMV_ASAN)
  add_compile_options(-fsanitize=address,undefined -fno-omit-frame-pointer
                      -fno-sanitize-recover=all -g)
  add_link_options(-fsanitize=address,undefined)
endif()
list(APPEND CMAKE_MODULE_PATH ${CMAKE_SOURCE_DIR}/cmake)

find_package(Threads REQUIRED)

# -- core sources -----------------------------------------------------------
set(_rtcmv_core
  src/rtcmv_log.c
  src/rtcmv_rtp.c
  src/rtcmv_stream.c
  src/rtcmv_stream_reader.c
  src/rtcmv_convert.c)

set(_rtcmv_srcs ${_rtcmv_core})
set(_rtcmv_link Threads::Threads m)
if(WIN32)
  list(APPEND _rtcmv_link advapi32)   # the frame pipe's owner-only DACL
endif()

if(NOT RTCMV_CORE_ONLY)
  # Codec + transport layer.
  list(APPEND _rtcmv_srcs
    src/rtcmv_encode.c
    src/rtcmv_decode.c
    src/rtcmv_reg.c
    src/rtcmv_sender.c
    src/rtcmv_receiver.c
    src/rtcmv_camera.c
    src/rtcmv_camera_test.c)

  if(RTCMV_BUNDLE_LIBVPX OR RTCMV_BUNDLE_LIBDATACHANNEL)
    include(BundleDeps)
  endif()

  # libdatachannel: three ways in, most specific first.
  #   1. RTCMV_LIBDC_LIBDIR + RTCMV_LIBDC_INCLUDE  -> link the raw vendored
  #      archives from an existing build tree (what a host's static build reuses).
  #   2. RTCMV_BUNDLE_LIBDATACHANNEL=ON             -> build from source.
  #   3. otherwise find_package(LibDataChannel).
  if(NOT RTCMV_BUNDLE_LIBDATACHANNEL)
    if(RTCMV_LIBDC_LIBDIR AND RTCMV_LIBDC_INCLUDE)
      set(RTCMV_MBEDTLS_LIBDIR "${RTCMV_LIBDC_LIBDIR}" CACHE PATH "dir holding libmbed*.a")
      add_library(Rtcmv::libdatachannel INTERFACE IMPORTED)
      target_include_directories(Rtcmv::libdatachannel INTERFACE ${RTCMV_LIBDC_INCLUDE})
      target_link_libraries(Rtcmv::libdatachannel INTERFACE
        ${RTCMV_LIBDC_LIBDIR}/libdatachannel.a
        ${RTCMV_LIBDC_LIBDIR}/libjuice.a
        ${RTCMV_LIBDC_LIBDIR}/libsrtp2.a
        ${RTCMV_LIBDC_LIBDIR}/libusrsctp.a
        ${RTCMV_MBEDTLS_LIBDIR}/libmbedtls.a
        ${RTCMV_MBEDTLS_LIBDIR}/libmbedx509.a
        ${RTCMV_MBEDTLS_LIBDIR}/libmbedcrypto.a
        Threads::Threads ${CMAKE_DL_LIBS})
    else()
      find_package(LibDataChannel REQUIRED)
      add_library(Rtcmv::libdatachannel INTERFACE IMPORTED)
      target_link_libraries(Rtcmv::libdatachannel INTERFACE LibDataChannel::LibDataChannel)
    endif()
  endif()

  if(NOT RTCMV_BUNDLE_LIBVPX)
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(vpx REQUIRED IMPORTED_TARGET vpx)
    add_library(Rtcmv::vpx INTERFACE IMPORTED)
    target_link_libraries(Rtcmv::vpx INTERFACE PkgConfig::vpx)
  endif()

  list(APPEND _rtcmv_link Rtcmv::libdatachannel Rtcmv::vpx)

  if(APPLE)
    # No camera backend yet: receive-only (as for WIN32 and ANDROID).
  elseif(WIN32)
    # No camera backend yet: receive-only.
  elseif(ANDROID)
    # No camera backend yet: receive-only.
  else()
    list(APPEND _rtcmv_srcs src/rtcmv_camera_v4l2.c)
  endif()
endif()

add_library(rtcmv STATIC ${_rtcmv_srcs})
target_include_directories(rtcmv
  PUBLIC  ${CMAKE_CURRENT_SOURCE_DIR}/include
  PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
target_link_libraries(rtcmv PUBLIC ${_rtcmv_link})
if(RTCMV_TESTING)
  target_compile_definitions(rtcmv PUBLIC RTCMV_TESTING)
endif()
add_library(Rtcmv::rtcmv ALIAS rtcmv)

if(RTCMV_BUILD_TK AND NOT RTCMV_BUILD_TCL)
  set(RTCMV_BUILD_TCL ON)
endif()
# The Tcl binding lives with the other extensions, ext/rtcmv, and builds
# as part of this tree (its binary directory stays tcl/, where the Makefile
# and libtacky look for rtcmv.so and pkgIndex.tcl).
if(RTCMV_BUILD_TCL AND NOT RTCMV_CORE_ONLY)
  add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/../ext/rtcmv ${CMAKE_BINARY_DIR}/tcl)
endif()

enable_testing()
add_subdirectory(tests)
