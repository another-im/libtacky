# ext/another_rtc -- the Tcl 9 bindings of the another-rtc media backend, as
# libtacky builds them (MEDIA_BACKEND=another-rtc, deps.mk's `another-rtc`):
#
#   rtc/     another_rtc::rtc    rtc.so       over libdatachannel's C API
#   audio/   another_rtc::audio  rtcma.so     over rtc-ma (librtcma.a, Opus in it)
#   video/   another_rtc::video  rtcmv.so     over rtc-mv (librtcmv.a, libvpx in it)
#            another_rtc::view   rtcmv_tk.so  the Tk photo sink, when Tk's
#                                             headers are there (ANOTHER_RTC_TCL_VIEW)
#
# Until another-rtc's v0.2 these were its ext/{rtc,rtcma,rtcmv}, built by its
# own trees (the user, 2026-10-05: "make another-rtc pure C, while move tcl
# part to libtacky repo"). The engines and libdatachannel still come from
# another-rtc's Makefile (`engines`, `libdatachannel`): this project only
# compiles the bindings against what those left in its build tree, so the C
# the bindings bind (rtcma.h, rtcmv.h, rtc/rtc.h) is the pinned submodule's.
#
# What the caller (deps.mk) hands in:
#   ANOTHER_RTC_DIR          the checkout (rtc-ma/include, rtc-mv/include)
#   ANOTHER_RTC_RTCMA_TREE   its rtc-ma cmake tree: librtcma.a, librtcma_testnull.a,
#                            vendor/lib/libopus.a
#   ANOTHER_RTC_RTCMV_TREE   its rtc-mv cmake tree: librtcmv.a, vendor/lib/libvpx.a
#   CMAKE_PREFIX_PATH        its libdatachannel prefix (lib/cmake/LibDataChannel)
#   TCL_INCLUDE_DIR, TCL_STUB_LIBRARY, TCLSH   Tcl 9: headers, the stub archive, an
#                            interpreter for the suites
#   TK_INCLUDE_DIR, TK_STUB_LIBRARY   Tk 9, for the viewer (optional)
#   CMAKE_INSTALL_PREFIX     where `install` puts another_rtc/{rtc,audio,video}
#                            (deps.mk: _build/ext)
#
# Every module is a stubs build (USE_TCL_STUBS), so one binary loads into any
# Tcl 9.x. rtc.so's RUNPATH is $ORIGIN (libdatachannel.so* is installed beside
# it) and rtcma.so's and rtcmv.so's $ORIGIN/../rtc, so the three directories
# load from wherever _build/ext/another_rtc is moved, as long as they stay
# siblings. The engines' archives need the C++ linker: libdatachannel is C++,
# and the archives' own objects reference nothing of it directly, but the
# link of a module that carries them does.
cmake_minimum_required(VERSION 3.21)
project(another_rtc_tcl VERSION 0.1.0 LANGUAGES C CXX)

set(ANOTHER_RTC_DIR "" CACHE PATH "the another-rtc checkout")
set(ANOTHER_RTC_RTCMA_TREE "" CACHE PATH "another-rtc's rtc-ma cmake tree")
set(ANOTHER_RTC_RTCMV_TREE "" CACHE PATH "another-rtc's rtc-mv cmake tree")
set(TCL_INCLUDE_DIR "" CACHE PATH "Tcl 9 headers")
set(TCL_STUB_LIBRARY "" CACHE FILEPATH "libtclstub9.0.a")
set(TCLSH "" CACHE FILEPATH "a tclsh9.0 for the suites")
set(TK_INCLUDE_DIR "" CACHE PATH "Tk 9 headers (the viewer)")
set(TK_STUB_LIBRARY "" CACHE FILEPATH "libtkstub9.0.a (the viewer)")
option(ANOTHER_RTC_TCL_VIEW "Build another_rtc::view, the Tk photo sink" ON)
option(ANOTHER_RTC_TCL_TESTS "Register the bindings' suites with ctest" ON)

foreach(_v ANOTHER_RTC_DIR ANOTHER_RTC_RTCMA_TREE ANOTHER_RTC_RTCMV_TREE TCL_INCLUDE_DIR TCL_STUB_LIBRARY)
  if(NOT ${_v})
    message(FATAL_ERROR "${_v} is not set: build these through libtacky's deps.mk (make another-rtc)")
  endif()
endforeach()

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()
add_compile_options(-Wall -Wextra)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_BUILD_WITH_INSTALL_RPATH ON)

find_package(Threads REQUIRED)
find_package(LibDataChannel REQUIRED)

# The engines, as another-rtc's trees left them: static archives, and the
# codecs they bundled beside them.
add_library(rtcma STATIC IMPORTED)
set_target_properties(rtcma PROPERTIES
  IMPORTED_LOCATION ${ANOTHER_RTC_RTCMA_TREE}/librtcma.a
  INTERFACE_INCLUDE_DIRECTORIES ${ANOTHER_RTC_DIR}/rtc-ma/include)
add_library(rtcma_testnull STATIC IMPORTED)
set_target_properties(rtcma_testnull PROPERTIES
  IMPORTED_LOCATION ${ANOTHER_RTC_RTCMA_TREE}/librtcma_testnull.a
  INTERFACE_INCLUDE_DIRECTORIES ${ANOTHER_RTC_DIR}/rtc-ma/include)
add_library(opus STATIC IMPORTED)
set_target_properties(opus PROPERTIES IMPORTED_LOCATION ${ANOTHER_RTC_RTCMA_TREE}/vendor/lib/libopus.a)
add_library(rtcmv STATIC IMPORTED)
set_target_properties(rtcmv PROPERTIES
  IMPORTED_LOCATION ${ANOTHER_RTC_RTCMV_TREE}/librtcmv.a
  INTERFACE_INCLUDE_DIRECTORIES ${ANOTHER_RTC_DIR}/rtc-mv/include)
add_library(vpx STATIC IMPORTED)
set_target_properties(vpx PROPERTIES IMPORTED_LOCATION ${ANOTHER_RTC_RTCMV_TREE}/vendor/lib/libvpx.a)
set(_sys Threads::Threads ${CMAKE_DL_LIBS} m)

# $(_module name output dir rpath sources...): one loadable extension.
function(_module name output dir rpath)
  add_library(${name} MODULE ${ARGN})
  set_target_properties(${name} PROPERTIES
    PREFIX "" OUTPUT_NAME ${output} LINKER_LANGUAGE CXX
    INSTALL_RPATH "${rpath}"
    LIBRARY_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/${dir})
  target_compile_definitions(${name} PRIVATE USE_TCL_STUBS)
  target_include_directories(${name} PRIVATE ${TCL_INCLUDE_DIR})
  target_link_libraries(${name} PRIVATE ${TCL_STUB_LIBRARY})
endfunction()

# -- another_rtc::rtc -------------------------------------------------------
_module(rtc_tcl rtc rtc "\$ORIGIN"
  rtc/rtc_runtime.c rtc/rtc_generated.c rtc/rtc_special.c)
target_compile_definitions(rtc_tcl PRIVATE RTC_PACKAGE_VERSION="${PROJECT_VERSION}")
target_link_libraries(rtc_tcl PRIVATE LibDataChannel::LibDataChannel)

# -- another_rtc::audio -----------------------------------------------------
_module(rtcma_tcl rtcma audio "\$ORIGIN/../rtc" audio/rtcma_tcl.c)
target_compile_definitions(rtcma_tcl PRIVATE
  RTCMA_TCL_PACKAGE_NAME="another_rtc::audio" RTCMA_TCL_PACKAGE_VERSION="${PROJECT_VERSION}")
target_link_libraries(rtcma_tcl PRIVATE rtcma opus LibDataChannel::LibDataChannel ${_sys})

# -- another_rtc::video (and ::view) ----------------------------------------
_module(rtcmv_tcl rtcmv video "\$ORIGIN/../rtc" video/rtcmv_tcl.c)
target_compile_definitions(rtcmv_tcl PRIVATE
  RTCMV_TCL_PACKAGE_NAME="another_rtc::video" RTCMV_TCL_PACKAGE_VERSION="${PROJECT_VERSION}")
target_link_libraries(rtcmv_tcl PRIVATE rtcmv vpx LibDataChannel::LibDataChannel ${_sys})

# The viewer links Tk's stubs too. A separate module, so a host without Tk
# (a daemon, a phone) never loads it; the video pkgIndex offers it only when
# the object is there.
set(_view OFF)
if(ANOTHER_RTC_TCL_VIEW)
  if(TK_INCLUDE_DIR AND TK_STUB_LIBRARY AND EXISTS ${TK_INCLUDE_DIR}/tk.h)
    set(_view ON)
    _module(rtcmv_tk_tcl rtcmv_tk video "\$ORIGIN/../rtc" video/rtcmv_tk.c)
    target_compile_definitions(rtcmv_tk_tcl PRIVATE USE_TK_STUBS
      RTCMV_TK_PACKAGE_NAME="another_rtc::view" RTCMV_TK_PACKAGE_VERSION="${PROJECT_VERSION}")
    target_include_directories(rtcmv_tk_tcl PRIVATE ${TK_INCLUDE_DIR})
    target_link_libraries(rtcmv_tk_tcl PRIVATE rtcmv vpx LibDataChannel::LibDataChannel ${TK_STUB_LIBRARY} ${_sys})
  else()
    message(STATUS "another_rtc/tcl: no tk.h under TK_INCLUDE_DIR='${TK_INCLUDE_DIR}': another_rtc::view is not built")
  endif()
endif()

# -- install: another_rtc/{rtc,audio,video} under the prefix ----------------
# libdatachannel's shared object goes beside rtc.so, every version-suffixed
# name of it (the soname link included), as another-rtc's own install does.
foreach(_cfg RELEASE RELWITHDEBINFO MINSIZEREL DEBUG NOCONFIG)
  get_target_property(_ldc LibDataChannel::LibDataChannel IMPORTED_LOCATION_${_cfg})
  if(_ldc)
    break()
  endif()
endforeach()
get_filename_component(_ldc_dir "${_ldc}" DIRECTORY)
install(TARGETS rtc_tcl LIBRARY DESTINATION another_rtc/rtc)
install(FILES rtc/pkgIndex.tcl DESTINATION another_rtc/rtc)
install(DIRECTORY ${_ldc_dir}/ DESTINATION another_rtc/rtc
  FILES_MATCHING PATTERN "libdatachannel.so*" PATTERN "libdatachannel*.dylib"
  PATTERN "cmake" EXCLUDE PATTERN "pkgconfig" EXCLUDE)
install(TARGETS rtcma_tcl LIBRARY DESTINATION another_rtc/audio)
install(FILES audio/pkgIndex.tcl DESTINATION another_rtc/audio)
install(TARGETS rtcmv_tcl LIBRARY DESTINATION another_rtc/video)
install(FILES video/pkgIndex.tcl DESTINATION another_rtc/video)
if(_view)
  install(TARGETS rtcmv_tk_tcl LIBRARY DESTINATION another_rtc/video)
endif()

# -- the suites -------------------------------------------------------------
# The rtc binding's tcltest suites load the package by name from the build
# tree (its pkgIndex.tcl is copied beside rtc.so; libdatachannel.so is in the
# prefix, named through LD_LIBRARY_PATH since the RUNPATH is the install's).
# The audio suites load the module by path; test_tcl_binding runs every
# command on miniaudio's null backend, so it links rtcma_testnull into a
# module of its own that is never installed, and skips (77) where a real
# backend is active, like rtc-ma's own test_headless_audio. The device-id
# round trip opens a real device, so it carries the `audible` label the way
# rtc-ma's tests do; deps.mk's test-media leaves that label out.
if(ANOTHER_RTC_TCL_TESTS)
  if(NOT TCLSH)
    find_program(TCLSH NAMES tclsh9.0 tclsh REQUIRED)
  endif()
  enable_testing()
  configure_file(rtc/pkgIndex.tcl ${CMAKE_CURRENT_BINARY_DIR}/rtc/pkgIndex.tcl COPYONLY)
  set(_env "TCLLIBPATH=${CMAKE_CURRENT_BINARY_DIR}/rtc" "LD_LIBRARY_PATH=${_ldc_dir}")
  foreach(_t test test_binding)
    add_test(NAME rtc_${_t} COMMAND ${TCLSH} ${CMAKE_CURRENT_SOURCE_DIR}/rtc/tests/${_t}.tcl -verbose "body error")
    set_tests_properties(rtc_${_t} PROPERTIES ENVIRONMENT "${_env}" TIMEOUT 60)
  endforeach()

  _module(rtcma_tcl_testnull rtcma_testnull audio "\$ORIGIN/../rtc" audio/rtcma_tcl.c)
  target_compile_definitions(rtcma_tcl_testnull PRIVATE
    RTCMA_TCL_PACKAGE_NAME="another_rtc::audio" RTCMA_TCL_PACKAGE_VERSION="${PROJECT_VERSION}")
  target_link_libraries(rtcma_tcl_testnull PRIVATE rtcma_testnull opus LibDataChannel::LibDataChannel ${_sys})
  add_test(NAME audio_test_tcl_binding
    COMMAND ${TCLSH} ${CMAKE_CURRENT_SOURCE_DIR}/audio/tests/test_tcl_binding.tcl $<TARGET_FILE:rtcma_tcl_testnull>)
  set_tests_properties(audio_test_tcl_binding PROPERTIES ENVIRONMENT "LD_LIBRARY_PATH=${_ldc_dir}" SKIP_RETURN_CODE 77 TIMEOUT 15)
  add_test(NAME audio_test_tcl_device_id
    COMMAND ${TCLSH} ${CMAKE_CURRENT_SOURCE_DIR}/audio/tests/test_tcl_device_id.tcl $<TARGET_FILE:rtcma_tcl>)
  set_tests_properties(audio_test_tcl_device_id PROPERTIES ENVIRONMENT "LD_LIBRARY_PATH=${_ldc_dir}" LABELS audible TIMEOUT 15)

  add_test(NAME video_test_tcl_rtcmv
    COMMAND ${TCLSH} ${CMAKE_CURRENT_SOURCE_DIR}/video/tests/test_tcl_rtcmv.tcl $<TARGET_FILE:rtcmv_tcl>)
  # On the synthetic camera, as rtc-mv's own suite runs (it asserts that one
  # camera enumerates; a container has no real one).
  set_tests_properties(video_test_tcl_rtcmv PROPERTIES ENVIRONMENT "LD_LIBRARY_PATH=${_ldc_dir};RTCMV_CAMERA=test" TIMEOUT 15)
  # The viewer's test wants a display: deps.mk runs ctest under xvfb-run
  # where there is one, and the test is registered only with the viewer.
  if(_view)
    find_program(WISH NAMES wish9.0 wish)
    if(WISH)
      add_test(NAME video_test_tk_view
        COMMAND ${WISH} ${CMAKE_CURRENT_SOURCE_DIR}/video/tests/test_tk_view.tcl
                $<TARGET_FILE:rtcmv_tcl> $<TARGET_FILE:rtcmv_tk_tcl>)
      set_tests_properties(video_test_tk_view PROPERTIES ENVIRONMENT "LD_LIBRARY_PATH=${_ldc_dir};RTCMV_CAMERA=test" TIMEOUT 20)
    endif()
  endif()
endif()
