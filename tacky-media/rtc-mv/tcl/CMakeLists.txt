# Tcl 9 binding for librtcmv. Mirrors rtc-ma/tcl/CMakeLists.txt.
#
#   rtcmv_tcl        (MODULE)  -> rtcmv.so, links tclstub (USE_TCL_STUBS)
#   rtcmv_tcl_static (STATIC)  -> librtcmv_tcl.a for embedding in a
#                                custom tclsh via Tcl_StaticPackage + Tackymediavideo_Init
#
# LINKER_LANGUAGE CXX: librtcmv's transitive deps include libdatachannel
# (a C++ static archive), so the linker driver must be the C++ one.

find_path(RTCMV_TCL_INCLUDE_DIR tcl.h
  PATH_SUFFIXES tcl9.0 tcl9 tcl
  REQUIRED)
find_library(RTCMV_TCL_STUB_LIBRARY NAMES tclstub tclstub9.0 tclstub90
  REQUIRED)

message(STATUS "rtcmv/tcl: tcl.h       = ${RTCMV_TCL_INCLUDE_DIR}")
message(STATUS "rtcmv/tcl: tclstub lib = ${RTCMV_TCL_STUB_LIBRARY}")

set(_src rtcmv_tcl.c)

add_library(rtcmv_tcl MODULE ${_src})
set_target_properties(rtcmv_tcl PROPERTIES
  PREFIX "" OUTPUT_NAME "rtcmv" LINKER_LANGUAGE CXX)
target_compile_definitions(rtcmv_tcl PRIVATE
  USE_TCL_STUBS
  RTCMV_TCL_PACKAGE_NAME="tackymedia::datachannel::video"
  RTCMV_TCL_PACKAGE_VERSION="${PROJECT_VERSION}")
target_include_directories(rtcmv_tcl PRIVATE ${RTCMV_TCL_INCLUDE_DIR})
target_link_libraries(rtcmv_tcl PRIVATE rtcmv ${RTCMV_TCL_STUB_LIBRARY})

configure_file(pkgIndex.tcl.in ${CMAKE_CURRENT_BINARY_DIR}/pkgIndex.tcl @ONLY)

add_library(rtcmv_tcl_static STATIC ${_src})
set_target_properties(rtcmv_tcl_static PROPERTIES
  OUTPUT_NAME "rtcmv_tcl" LINKER_LANGUAGE CXX)
target_compile_definitions(rtcmv_tcl_static PRIVATE
  RTCMV_TCL_PACKAGE_NAME="tackymedia::datachannel::video"
  RTCMV_TCL_PACKAGE_VERSION="${PROJECT_VERSION}")
target_include_directories(rtcmv_tcl_static PUBLIC
  ${CMAKE_CURRENT_SOURCE_DIR} ${RTCMV_TCL_INCLUDE_DIR})
target_link_libraries(rtcmv_tcl_static PUBLIC rtcmv)
add_library(Rtcmv::tcl ALIAS rtcmv_tcl_static)

# -- ::tacky::media::datachannel::video::view::* - Tk photo-image rendering, opt-in -----------------
#
# A separate package (rtcmv_tk) so the base rtcmv package - and every
# non-Tk consumer (tackyd, tackyd-json, quack_qml, Android) - never links
# Tk. Only tacky's own wish-based GUI turns this on.
if(RTCMV_BUILD_TK)
  find_path(RTCMV_TK_INCLUDE_DIR tk.h
    PATH_SUFFIXES tk9.0 tk9 tk
    REQUIRED)
  find_library(RTCMV_TK_STUB_LIBRARY NAMES tkstub tkstub9.0 tkstub90
    REQUIRED)
  message(STATUS "rtcmv/tcl: tk.h        = ${RTCMV_TK_INCLUDE_DIR}")
  message(STATUS "rtcmv/tcl: tkstub lib  = ${RTCMV_TK_STUB_LIBRARY}")

  set(_tk_src rtcmv_tk.c)

  add_library(rtcmv_tk_tcl MODULE ${_tk_src})
  set_target_properties(rtcmv_tk_tcl PROPERTIES
    PREFIX "" OUTPUT_NAME "rtcmv_tk" LINKER_LANGUAGE CXX)
  target_compile_definitions(rtcmv_tk_tcl PRIVATE
    USE_TCL_STUBS USE_TK_STUBS
    RTCMV_TK_PACKAGE_NAME="tackymedia::datachannel::view"
    RTCMV_TK_PACKAGE_VERSION="${PROJECT_VERSION}")
  target_include_directories(rtcmv_tk_tcl PRIVATE
    ${RTCMV_TCL_INCLUDE_DIR} ${RTCMV_TK_INCLUDE_DIR})
  target_link_libraries(rtcmv_tk_tcl PRIVATE
    rtcmv ${RTCMV_TK_STUB_LIBRARY} ${RTCMV_TCL_STUB_LIBRARY})

  add_library(rtcmv_tk_tcl_static STATIC ${_tk_src})
  set_target_properties(rtcmv_tk_tcl_static PROPERTIES
    OUTPUT_NAME "rtcmv_tk_tcl" LINKER_LANGUAGE CXX)
  target_compile_definitions(rtcmv_tk_tcl_static PRIVATE
    RTCMV_TK_PACKAGE_NAME="tackymedia::datachannel::view"
    RTCMV_TK_PACKAGE_VERSION="${PROJECT_VERSION}")
  target_include_directories(rtcmv_tk_tcl_static PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR} ${RTCMV_TCL_INCLUDE_DIR} ${RTCMV_TK_INCLUDE_DIR})
  target_link_libraries(rtcmv_tk_tcl_static PUBLIC rtcmv)
  add_library(Rtcmv::tk ALIAS rtcmv_tk_tcl_static)
endif()
