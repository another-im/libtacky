# libanother_rtc: include/another_rtc.h, a WebRTC media backend's C ABI, over
# libdatachannel's C API, rtc-ma and rtc-mv (src/another_rtc.c, with
# src/common.c, the part of the ABI the libwebrtc implementation in webrtc/
# shares).
#
# The engines are not built here: the Makefile builds rtc-ma and rtc-mv in
# their own trees (`make lib`) and names their archives below;
# libdatachannel is the shared library of the Makefile's prefix
# (CMAKE_PREFIX_PATH). Out of them come
#
#   libanother_rtc.so.<major>   another_rtc.c and common.c with rtc-ma, rtc-mv, Opus and
#                         libvpx inside (their symbols hidden), linking libdatachannel.so
#   libanother_rtc.a            the same objects in one archive, for a static link
#                         (with libdatachannel.so: pkg-config --static)
#   test_another_rtc            the loopback suite: another_rtc.c again, with the test
#                         seams (ANOTHER_RTC_TESTING) and rtc-ma's null backend
#   test_contract               the header's contract (tests/test_contract.c), held
#                         against the library's own objects on rtc-ma's null backend
#   test_another_rtc_shared     what links the shared library and another_rtc.h alone
#   test_contract_webrtc, test_another_rtc_shared_webrtc
#                         the same two against libanother_rtc_webrtc.so, when
#                         ANOTHER_RTC_WEBRTC_LIBRARY names it (`make webrtc`)
#
# and `cmake --install` puts the libraries, another_rtc.h, another_rtc.pc and the
# libdatachannel they link into the prefix (`make install PREFIX=...`).
cmake_minimum_required(VERSION 3.21)
# The version is the ABI's: ANOTHER_RTC_ABI_MAJOR.ANOTHER_RTC_ABI_MINOR.<patch>.
project(another_rtc VERSION 1.2.0 LANGUAGES C)

set(ANOTHER_RTC_RTCMA_LIBRARY "" CACHE FILEPATH "rtc-ma's librtcma.a")
set(ANOTHER_RTC_RTCMA_TESTNULL_LIBRARY "" CACHE FILEPATH
  "rtc-ma's librtcma_testnull.a (miniaudio's null backend), for test_another_rtc")
set(ANOTHER_RTC_RTCMV_LIBRARY "" CACHE FILEPATH "rtc-mv's librtcmv.a")
set(ANOTHER_RTC_OPUS_LIBRARY "" CACHE FILEPATH "the static libopus.a rtc-ma was built with")
set(ANOTHER_RTC_VPX_LIBRARY "" CACHE FILEPATH "the static libvpx.a rtc-mv was built with")
option(ANOTHER_RTC_BUILD_TESTS "Build test_another_rtc and test_another_rtc_shared" ON)

foreach(_v ANOTHER_RTC_RTCMA_LIBRARY ANOTHER_RTC_RTCMV_LIBRARY ANOTHER_RTC_OPUS_LIBRARY ANOTHER_RTC_VPX_LIBRARY)
  if(NOT ${_v})
    message(FATAL_ERROR "${_v} is not set: build libanother_rtc through the Makefile (make lib)")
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

set(_another_rtc_includes
  ${PROJECT_SOURCE_DIR}/include
  ${PROJECT_SOURCE_DIR}/rtc-ma/include
  ${PROJECT_SOURCE_DIR}/rtc-mv/include)
set(_another_rtc_sys Threads::Threads ${CMAKE_DL_LIBS} m)

# another_rtc.c once, position-independent, for both libraries, with
# common.c: the part of another_rtc.h the libwebrtc implementation (webrtc/)
# links too (src/common.h).
add_library(another_rtc_obj OBJECT src/another_rtc.c src/common.c)
target_include_directories(another_rtc_obj PRIVATE ${_another_rtc_includes})
target_link_libraries(another_rtc_obj PRIVATE LibDataChannel::LibDataChannel)
target_compile_definitions(another_rtc_obj PRIVATE ANOTHER_RTC_BUILDING)
set_target_properties(another_rtc_obj PROPERTIES
  POSITION_INDEPENDENT_CODE ON C_VISIBILITY_PRESET hidden)

add_library(another_rtc SHARED $<TARGET_OBJECTS:another_rtc_obj>)
target_link_libraries(another_rtc PRIVATE
  ${ANOTHER_RTC_RTCMA_LIBRARY} ${ANOTHER_RTC_RTCMV_LIBRARY} ${ANOTHER_RTC_OPUS_LIBRARY} ${ANOTHER_RTC_VPX_LIBRARY}
  LibDataChannel::LibDataChannel ${_another_rtc_sys})
set_target_properties(another_rtc PROPERTIES
  VERSION ${PROJECT_VERSION} SOVERSION ${PROJECT_VERSION_MAJOR})
if(APPLE)
  set_target_properties(another_rtc PROPERTIES INSTALL_RPATH "@loader_path")
elseif(UNIX)
  # Only another_rtc.h's functions leave the library: rtc-ma's, rtc-mv's, Opus's
  # and libvpx's symbols stay inside, so a host with its own Opus or libvpx
  # does not meet ours. libdatachannel.so is installed beside it.
  target_link_options(another_rtc PRIVATE -Wl,--exclude-libs,ALL -Wl,--no-undefined)
  set_target_properties(another_rtc PROPERTIES INSTALL_RPATH "\$ORIGIN")
endif()

# libanother_rtc.a: another_rtc.o and the engines' archives' members, merged.
set(_another_rtc_static ${CMAKE_CURRENT_BINARY_DIR}/libanother_rtc.a)
file(GENERATE OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/another_rtc-static.list
  CONTENT "$<JOIN:$<TARGET_OBJECTS:another_rtc_obj>,\n>\n${ANOTHER_RTC_RTCMA_LIBRARY}\n${ANOTHER_RTC_RTCMV_LIBRARY}\n${ANOTHER_RTC_OPUS_LIBRARY}\n${ANOTHER_RTC_VPX_LIBRARY}\n")
add_custom_command(OUTPUT ${_another_rtc_static}
  COMMAND ${CMAKE_COMMAND} -DOUT=${_another_rtc_static}
          -DLIST=${CMAKE_CURRENT_BINARY_DIR}/another_rtc-static.list
          -DAR=${CMAKE_AR} -DAPPLE=${APPLE}
          -P ${PROJECT_SOURCE_DIR}/cmake/merge-archive.cmake
  DEPENDS another_rtc_obj $<TARGET_OBJECTS:another_rtc_obj>
          ${ANOTHER_RTC_RTCMA_LIBRARY} ${ANOTHER_RTC_RTCMV_LIBRARY} ${ANOTHER_RTC_OPUS_LIBRARY} ${ANOTHER_RTC_VPX_LIBRARY}
          ${PROJECT_SOURCE_DIR}/cmake/merge-archive.cmake
  COMMENT "Merging libanother_rtc.a"
  VERBATIM)
add_custom_target(another_rtc_static ALL DEPENDS ${_another_rtc_static})

configure_file(cmake/another_rtc.pc.in ${CMAKE_CURRENT_BINARY_DIR}/another_rtc.pc @ONLY)

# The libdatachannel the library links, from wherever the package was found.
foreach(_cfg RELEASE RELWITHDEBINFO MINSIZEREL DEBUG NOCONFIG)
  get_target_property(_ldc_loc LibDataChannel::LibDataChannel IMPORTED_LOCATION_${_cfg})
  if(_ldc_loc)
    break()
  endif()
endforeach()
get_filename_component(_ldc_dir "${_ldc_loc}" DIRECTORY)

install(TARGETS another_rtc LIBRARY DESTINATION lib RUNTIME DESTINATION bin ARCHIVE DESTINATION lib)
install(FILES ${_another_rtc_static} DESTINATION lib)
install(FILES include/another_rtc.h DESTINATION include)
install(FILES ${CMAKE_CURRENT_BINARY_DIR}/another_rtc.pc DESTINATION lib/pkgconfig)
install(DIRECTORY ${_ldc_dir}/ DESTINATION lib
  FILES_MATCHING PATTERN "libdatachannel.so*" PATTERN "libdatachannel*.dylib"
  PATTERN "cmake" EXCLUDE PATTERN "pkgconfig" EXCLUDE)

if(ANOTHER_RTC_BUILD_TESTS)
  enable_testing()
  # The libwebrtc implementation of the same header is built by its own
  # project (webrtc/, `make webrtc`); given by path, the tests that hold both
  # implementations to the header run against it too, under the same names
  # with _webrtc appended. It has no soname: it is linked by its file name.
  set(ANOTHER_RTC_WEBRTC_LIBRARY "" CACHE FILEPATH
    "libanother_rtc_webrtc.so, to run the contract tests against it as well")
  if(ANOTHER_RTC_WEBRTC_LIBRARY)
    add_library(another_rtc_webrtc SHARED IMPORTED)
    set_target_properties(another_rtc_webrtc PROPERTIES
      IMPORTED_LOCATION ${ANOTHER_RTC_WEBRTC_LIBRARY} IMPORTED_NO_SONAME TRUE)
  endif()

  if(ANOTHER_RTC_RTCMA_TESTNULL_LIBRARY)
    # another_rtc.c compiled again with its test seams, on rtc-ma's null backend.
    add_executable(test_another_rtc tests/test_another_rtc.c src/another_rtc.c src/common.c)
    target_include_directories(test_another_rtc PRIVATE ${_another_rtc_includes})
    target_compile_definitions(test_another_rtc PRIVATE ANOTHER_RTC_TESTING)
    target_compile_options(test_another_rtc PRIVATE -UNDEBUG)
    target_link_libraries(test_another_rtc PRIVATE
      ${ANOTHER_RTC_RTCMA_TESTNULL_LIBRARY} ${ANOTHER_RTC_RTCMV_LIBRARY} ${ANOTHER_RTC_OPUS_LIBRARY} ${ANOTHER_RTC_VPX_LIBRARY}
      LibDataChannel::LibDataChannel ${_another_rtc_sys})
    add_test(NAME test_another_rtc COMMAND test_another_rtc)
    set_tests_properties(test_another_rtc PROPERTIES TIMEOUT 300)

    # The contract over libdatachannel: the library's own objects, on
    # rtc-ma's null backend so the audio runs where there is no sound card.
    add_executable(test_contract tests/test_contract.c $<TARGET_OBJECTS:another_rtc_obj>)
    target_include_directories(test_contract PRIVATE ${_another_rtc_includes})
    target_link_libraries(test_contract PRIVATE
      ${ANOTHER_RTC_RTCMA_TESTNULL_LIBRARY} ${ANOTHER_RTC_RTCMV_LIBRARY} ${ANOTHER_RTC_OPUS_LIBRARY} ${ANOTHER_RTC_VPX_LIBRARY}
      LibDataChannel::LibDataChannel ${_another_rtc_sys})
    add_test(NAME test_contract COMMAND test_contract)
    set_tests_properties(test_contract PROPERTIES TIMEOUT 300)
  endif()
  if(TARGET another_rtc_webrtc)
    # The contract over libwebrtc, with its hooks (webrtc/src/test_hooks.h);
    # rtc-mv only for its frame stream reader. Its devices are libwebrtc's
    # dummy audio module and the synthetic camera ("test").
    add_executable(test_contract_webrtc tests/test_contract.c)
    target_include_directories(test_contract_webrtc PRIVATE ${_another_rtc_includes} ${PROJECT_SOURCE_DIR}/webrtc/src)
    target_compile_definitions(test_contract_webrtc PRIVATE TEST_WEBRTC_HOOKS)
    target_link_libraries(test_contract_webrtc PRIVATE
      another_rtc_webrtc ${ANOTHER_RTC_RTCMV_LIBRARY} ${ANOTHER_RTC_VPX_LIBRARY} ${_another_rtc_sys})
    add_test(NAME test_contract_webrtc COMMAND test_contract_webrtc)
    set_tests_properties(test_contract_webrtc PROPERTIES TIMEOUT 300
      ENVIRONMENT ANOTHER_RTC_WEBRTC_DUMMY_AUDIO=1)
  endif()

  # The shared library through the header alone, once per implementation.
  foreach(_impl another_rtc another_rtc_webrtc)
    if(NOT TARGET ${_impl})
      continue()
    endif()
    string(REPLACE another_rtc "" _suffix ${_impl})   # "" or "_webrtc"
    set(_t test_another_rtc_shared${_suffix})
    add_executable(${_t} tests/test_another_rtc_shared.c)
    target_include_directories(${_t} PRIVATE ${PROJECT_SOURCE_DIR}/include)
    target_compile_options(${_t} PRIVATE -UNDEBUG)
    target_link_libraries(${_t} PRIVATE ${_impl})
    # Beside libanother_rtc.so in the build tree, also when a tree is built with its
    # install RPATH (the coverage build).
    set_target_properties(${_t} PROPERTIES INSTALL_RPATH "\$ORIGIN")
    add_test(NAME ${_t} COMMAND ${_t})
    set_tests_properties(${_t} PROPERTIES TIMEOUT 60 ENVIRONMENT ANOTHER_RTC_WEBRTC_DUMMY_AUDIO=1)
  endforeach()
endif()
