# libfartc: fartc.h, libtacky's media backend API in C (include/fartc.h,
# src/fartc.c), over libdatachannel's C API, rtc-ma and rtc-mv.
#
# The engines are not built here: the Makefile builds rtc-ma and rtc-mv in
# their own trees, exactly as for the Tcl extensions (`make lib`), and names
# their archives below; libdatachannel is the shared library of the
# Makefile's prefix (CMAKE_PREFIX_PATH). Out of them come
#
#   libfartc.so.<major>   fartc.c with rtc-ma, rtc-mv, Opus and libvpx inside
#                         (their symbols hidden), linking libdatachannel.so
#   libfartc.a            the same objects in one archive, for a static link
#                         (with libdatachannel.so: pkg-config --static)
#   test_fartc            the loopback suite: fartc.c again, with the test
#                         seams (FARTC_TESTING) and rtc-ma's null backend
#   test_fartc_shared     what links the shared library and fartc.h alone
#
# and `cmake --install` puts the libraries, fartc.h, fartc.pc and the
# libdatachannel they link into the prefix (`make install PREFIX=...`).
cmake_minimum_required(VERSION 3.21)
# The version is the ABI's: FARTC_ABI_MAJOR.FARTC_ABI_MINOR.<patch>.
project(fartc VERSION 1.0.0 LANGUAGES C)

set(FARTC_RTCMA_LIBRARY "" CACHE FILEPATH "rtc-ma's librtcma.a")
set(FARTC_RTCMA_TESTNULL_LIBRARY "" CACHE FILEPATH
  "rtc-ma's librtcma_testnull.a (miniaudio's null backend), for test_fartc")
set(FARTC_RTCMV_LIBRARY "" CACHE FILEPATH "rtc-mv's librtcmv.a")
set(FARTC_OPUS_LIBRARY "" CACHE FILEPATH "the static libopus.a rtc-ma was built with")
set(FARTC_VPX_LIBRARY "" CACHE FILEPATH "the static libvpx.a rtc-mv was built with")
option(FARTC_BUILD_TESTS "Build test_fartc and test_fartc_shared" ON)

foreach(_v FARTC_RTCMA_LIBRARY FARTC_RTCMV_LIBRARY FARTC_OPUS_LIBRARY FARTC_VPX_LIBRARY)
  if(NOT ${_v})
    message(FATAL_ERROR "${_v} is not set: build libfartc through the Makefile (make lib)")
  endif()
endforeach()

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()
add_compile_options(-Wall -Wextra)

find_package(Threads REQUIRED)
find_package(LibDataChannel REQUIRED)

set(_fartc_includes
  ${PROJECT_SOURCE_DIR}/include
  ${PROJECT_SOURCE_DIR}/rtc-ma/include
  ${PROJECT_SOURCE_DIR}/rtc-mv/include)
set(_fartc_sys Threads::Threads ${CMAKE_DL_LIBS} m)

# fartc.c once, position-independent, for both libraries.
add_library(fartc_obj OBJECT src/fartc.c)
target_include_directories(fartc_obj PRIVATE ${_fartc_includes})
target_link_libraries(fartc_obj PRIVATE LibDataChannel::LibDataChannel)
target_compile_definitions(fartc_obj PRIVATE FARTC_BUILDING)
set_target_properties(fartc_obj PROPERTIES
  POSITION_INDEPENDENT_CODE ON C_VISIBILITY_PRESET hidden)

add_library(fartc SHARED $<TARGET_OBJECTS:fartc_obj>)
target_link_libraries(fartc PRIVATE
  ${FARTC_RTCMA_LIBRARY} ${FARTC_RTCMV_LIBRARY} ${FARTC_OPUS_LIBRARY} ${FARTC_VPX_LIBRARY}
  LibDataChannel::LibDataChannel ${_fartc_sys})
set_target_properties(fartc PROPERTIES
  VERSION ${PROJECT_VERSION} SOVERSION ${PROJECT_VERSION_MAJOR})
if(APPLE)
  set_target_properties(fartc PROPERTIES INSTALL_RPATH "@loader_path")
elseif(UNIX)
  # Only fartc.h's functions leave the library: rtc-ma's, rtc-mv's, Opus's
  # and libvpx's symbols stay inside, so a host with its own Opus or libvpx
  # does not meet ours. libdatachannel.so is installed beside it.
  target_link_options(fartc PRIVATE -Wl,--exclude-libs,ALL -Wl,--no-undefined)
  set_target_properties(fartc PROPERTIES INSTALL_RPATH "\$ORIGIN")
endif()

# libfartc.a: fartc.o and the engines' archives' members, merged.
set(_fartc_static ${CMAKE_CURRENT_BINARY_DIR}/libfartc.a)
file(GENERATE OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/fartc-static.list
  CONTENT "$<JOIN:$<TARGET_OBJECTS:fartc_obj>,\n>\n${FARTC_RTCMA_LIBRARY}\n${FARTC_RTCMV_LIBRARY}\n${FARTC_OPUS_LIBRARY}\n${FARTC_VPX_LIBRARY}\n")
add_custom_command(OUTPUT ${_fartc_static}
  COMMAND ${CMAKE_COMMAND} -DOUT=${_fartc_static}
          -DLIST=${CMAKE_CURRENT_BINARY_DIR}/fartc-static.list
          -DAR=${CMAKE_AR} -DAPPLE=${APPLE}
          -P ${PROJECT_SOURCE_DIR}/cmake/merge-archive.cmake
  DEPENDS fartc_obj $<TARGET_OBJECTS:fartc_obj>
          ${FARTC_RTCMA_LIBRARY} ${FARTC_RTCMV_LIBRARY} ${FARTC_OPUS_LIBRARY} ${FARTC_VPX_LIBRARY}
          ${PROJECT_SOURCE_DIR}/cmake/merge-archive.cmake
  COMMENT "Merging libfartc.a"
  VERBATIM)
add_custom_target(fartc_static ALL DEPENDS ${_fartc_static})

configure_file(cmake/fartc.pc.in ${CMAKE_CURRENT_BINARY_DIR}/fartc.pc @ONLY)

# The libdatachannel the library links, from wherever the package was found.
foreach(_cfg RELEASE RELWITHDEBINFO MINSIZEREL DEBUG NOCONFIG)
  get_target_property(_ldc_loc LibDataChannel::LibDataChannel IMPORTED_LOCATION_${_cfg})
  if(_ldc_loc)
    break()
  endif()
endforeach()
get_filename_component(_ldc_dir "${_ldc_loc}" DIRECTORY)

install(TARGETS fartc LIBRARY DESTINATION lib RUNTIME DESTINATION bin ARCHIVE DESTINATION lib)
install(FILES ${_fartc_static} DESTINATION lib)
install(FILES include/fartc.h DESTINATION include)
install(FILES ${CMAKE_CURRENT_BINARY_DIR}/fartc.pc DESTINATION lib/pkgconfig)
install(DIRECTORY ${_ldc_dir}/ DESTINATION lib
  FILES_MATCHING PATTERN "libdatachannel.so*" PATTERN "libdatachannel*.dylib"
  PATTERN "cmake" EXCLUDE PATTERN "pkgconfig" EXCLUDE)

if(FARTC_BUILD_TESTS)
  enable_testing()
  if(FARTC_RTCMA_TESTNULL_LIBRARY)
    # fartc.c compiled again with its test seams, on rtc-ma's null backend.
    add_executable(test_fartc tests/test_fartc.c src/fartc.c)
    target_include_directories(test_fartc PRIVATE ${_fartc_includes})
    target_compile_definitions(test_fartc PRIVATE FARTC_TESTING)
    target_compile_options(test_fartc PRIVATE -UNDEBUG)
    target_link_libraries(test_fartc PRIVATE
      ${FARTC_RTCMA_TESTNULL_LIBRARY} ${FARTC_RTCMV_LIBRARY} ${FARTC_OPUS_LIBRARY} ${FARTC_VPX_LIBRARY}
      LibDataChannel::LibDataChannel ${_fartc_sys})
    add_test(NAME test_fartc COMMAND test_fartc)
    set_tests_properties(test_fartc PROPERTIES TIMEOUT 300)
  endif()
  add_executable(test_fartc_shared tests/test_fartc_shared.c)
  target_include_directories(test_fartc_shared PRIVATE ${PROJECT_SOURCE_DIR}/include)
  target_compile_options(test_fartc_shared PRIVATE -UNDEBUG)
  target_link_libraries(test_fartc_shared PRIVATE fartc)
  # Beside libfartc.so in the build tree, also when a tree is built with its
  # install RPATH (the coverage build).
  set_target_properties(test_fartc_shared PROPERTIES INSTALL_RPATH "\$ORIGIN")
  add_test(NAME test_fartc_shared COMMAND test_fartc_shared)
  set_tests_properties(test_fartc_shared PROPERTIES TIMEOUT 60)
endif()
