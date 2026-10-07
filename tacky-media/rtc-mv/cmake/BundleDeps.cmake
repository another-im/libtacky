# Bundled-deps mode. Currently just libvpx (VP8): build it from source
# into a private vendor prefix and expose Rtcmv::vpx folding the static
# archive in. libdatachannel is consumed either via find_package or,
# in tacky's build, via RTCMV_LIBDC_LIBDIR pointing at rtc's vendor tree
# (see the top-level CMakeLists) - so there is no libdatachannel half here.

include(ExternalProject)

set(RTCMV_VENDOR_PREFIX ${CMAKE_BINARY_DIR}/vendor)
set(_lib ${RTCMV_VENDOR_PREFIX}/lib)
set(_inc ${RTCMV_VENDOR_PREFIX}/include)
file(MAKE_DIRECTORY ${_inc})

if(RTCMV_BUNDLE_LIBVPX)
  # Set RTCMV_LIBVPX_SOURCE_DIR to build from a pre-staged tree (offline /
  # flatpak); otherwise fetch the release tarball.
  set(RTCMV_LIBVPX_SOURCE_DIR "" CACHE PATH
    "Pre-staged libvpx source tree; fetch upstream when empty")
  if(RTCMV_LIBVPX_SOURCE_DIR)
    set(_vpx_fetch SOURCE_DIR ${RTCMV_LIBVPX_SOURCE_DIR} DOWNLOAD_COMMAND "")
  else()
    # FIXME: pin a verified SHA256 before relying on the fetch path. Until
    # then, prefer RTCMV_LIBVPX_SOURCE_DIR (a pre-staged tree) or the
    # non-bundled pkg-config path.
    set(_vpx_fetch
      URL https://github.com/webmproject/libvpx/archive/refs/tags/v1.15.2.tar.gz)
  endif()

  # Cross builds: libvpx's --target, and its tools as a VAR=value list.
  set(RTCMV_LIBVPX_TARGET "" CACHE STRING "libvpx configure --target")
  set(RTCMV_LIBVPX_ENV "" CACHE STRING "VAR=value list for libvpx configure")
  set(_vpx_target)
  if(RTCMV_LIBVPX_TARGET)
    set(_vpx_target --target=${RTCMV_LIBVPX_TARGET})
  endif()

  set(_vpx_cfg
    ${CMAKE_COMMAND} -E env ${RTCMV_LIBVPX_ENV}
    <SOURCE_DIR>/configure ${_vpx_target}
      --prefix=${RTCMV_VENDOR_PREFIX}
      --disable-examples --disable-tools --disable-docs --disable-unit-tests
      --disable-vp9 --enable-vp8 --enable-static --disable-shared --enable-pic
      --disable-webm-io --disable-libyuv)

  # libvpx builds with its own make whatever generator drives this project.
  # `$(MAKE)` is only meaningful to a Makefile generator: under Ninja it lands
  # in build.ninja as a literal, which ninja rejects as a bad $-escape.
  if(CMAKE_GENERATOR MATCHES "Make")
    set(_vpx_make "$(MAKE)")
  else()
    find_program(_vpx_make NAMES gmake make REQUIRED)
  endif()
  ExternalProject_Add(vpx_external
    ${_vpx_fetch}
    PREFIX            ${CMAKE_BINARY_DIR}/_vpx
    CONFIGURE_COMMAND ${_vpx_cfg}
    BUILD_COMMAND     ${_vpx_make}
    INSTALL_COMMAND   ${_vpx_make} install
    BUILD_BYPRODUCTS  ${_lib}/libvpx.a)

  add_library(Rtcmv::_vpx STATIC IMPORTED GLOBAL)
  set_target_properties(Rtcmv::_vpx PROPERTIES
    IMPORTED_LOCATION ${_lib}/libvpx.a
    INTERFACE_INCLUDE_DIRECTORIES ${_inc})
  add_dependencies(Rtcmv::_vpx vpx_external)

  add_library(Rtcmv::vpx INTERFACE IMPORTED)
  target_link_libraries(Rtcmv::vpx INTERFACE Rtcmv::_vpx m)
endif()
