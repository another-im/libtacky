# libtackymedia: include/tacky_media.h, a WebRTC media backend's C ABI, over
# libdatachannel's C API, rtc-ma and rtc-mv (src/tacky_media.c, with
# src/common.c, the part of the ABI the libwebrtc implementation in webrtc/
# shares).
#
# The engines are not built here: the Makefile builds rtc-ma and rtc-mv in
# their own trees (`make lib`) and names their archives below;
# libdatachannel is the shared library of the Makefile's prefix
# (CMAKE_PREFIX_PATH). Out of them come
#
#   libtackymedia.so.<major>   tacky_media.c and common.c with rtc-ma, rtc-mv, Opus and
#                         libvpx inside (their symbols hidden), linking libdatachannel.so
#   libtackymedia.a            the same objects in one archive, for a static link
#                         (with libdatachannel.so: pkg-config --static)
#   test_tacky_media            the loopback suite: tacky_media.c again, with the test
#                         seams (TACKY_MEDIA_TESTING) and rtc-ma's null backend
#   test_contract               the header's contract (tests/test_contract.c), held
#                         against the library's own objects on rtc-ma's null backend
#   test_tacky_media_shared     what links the shared library and tacky_media.h alone
#   test_contract_webrtc, test_tacky_media_shared_webrtc
#                         the same two against libtackymedia_webrtc.so, when
#                         TACKY_MEDIA_WEBRTC_LIBRARY names it (`make webrtc`)
#
# and `cmake --install` puts the libraries, tacky_media.h, tacky_media.pc and the
# libdatachannel they link into the prefix (`make install PREFIX=...`).
cmake_minimum_required(VERSION 3.21)
# The version is the ABI's: TACKY_MEDIA_ABI_MAJOR.TACKY_MEDIA_ABI_MINOR.<patch>.
project(tacky_media VERSION 1.3.0 LANGUAGES C)

set(TACKY_MEDIA_RTCMA_LIBRARY "" CACHE FILEPATH "rtc-ma's librtcma.a")
set(TACKY_MEDIA_RTCMA_TESTNULL_LIBRARY "" CACHE FILEPATH
  "rtc-ma's librtcma_testnull.a (miniaudio's null backend), for test_tacky_media")
set(TACKY_MEDIA_RTCMV_LIBRARY "" CACHE FILEPATH "rtc-mv's librtcmv.a")
set(TACKY_MEDIA_OPUS_LIBRARY "" CACHE FILEPATH "the static libopus.a rtc-ma was built with")
set(TACKY_MEDIA_VPX_LIBRARY "" CACHE FILEPATH "the static libvpx.a rtc-mv was built with")
option(TACKY_MEDIA_BUILD_TESTS "Build test_tacky_media and test_tacky_media_shared" ON)

foreach(_v TACKY_MEDIA_RTCMA_LIBRARY TACKY_MEDIA_RTCMV_LIBRARY TACKY_MEDIA_OPUS_LIBRARY TACKY_MEDIA_VPX_LIBRARY)
  if(NOT ${_v})
    message(FATAL_ERROR "${_v} is not set: build libtackymedia through the Makefile (make lib)")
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

set(_tacky_media_includes
  ${PROJECT_SOURCE_DIR}/include
  ${PROJECT_SOURCE_DIR}/rtc-ma/include
  ${PROJECT_SOURCE_DIR}/rtc-mv/include)
set(_tacky_media_sys Threads::Threads ${CMAKE_DL_LIBS} m)

# tacky_media.c once, position-independent, for both libraries, with
# common.c: the part of tacky_media.h the libwebrtc implementation (webrtc/)
# links too (src/common.h).
add_library(tacky_media_obj OBJECT src/tacky_media.c src/common.c)
target_include_directories(tacky_media_obj PRIVATE ${_tacky_media_includes})
target_link_libraries(tacky_media_obj PRIVATE LibDataChannel::LibDataChannel)
target_compile_definitions(tacky_media_obj PRIVATE TACKY_MEDIA_BUILDING)
set_target_properties(tacky_media_obj PROPERTIES
  POSITION_INDEPENDENT_CODE ON C_VISIBILITY_PRESET hidden)

add_library(tacky_media SHARED $<TARGET_OBJECTS:tacky_media_obj>)
target_link_libraries(tacky_media PRIVATE
  ${TACKY_MEDIA_RTCMA_LIBRARY} ${TACKY_MEDIA_RTCMV_LIBRARY} ${TACKY_MEDIA_OPUS_LIBRARY} ${TACKY_MEDIA_VPX_LIBRARY}
  LibDataChannel::LibDataChannel ${_tacky_media_sys})
set_target_properties(tacky_media PROPERTIES
  OUTPUT_NAME tackymedia VERSION ${PROJECT_VERSION} SOVERSION ${PROJECT_VERSION_MAJOR})
if(APPLE)
  set_target_properties(tacky_media PROPERTIES INSTALL_RPATH "@loader_path")
elseif(UNIX)
  # Only tacky_media.h's functions leave the library: rtc-ma's, rtc-mv's, Opus's
  # and libvpx's symbols stay inside, so a host with its own Opus or libvpx
  # does not meet ours. libdatachannel.so is installed beside it.
  target_link_options(tacky_media PRIVATE -Wl,--exclude-libs,ALL -Wl,--no-undefined)
  set_target_properties(tacky_media PROPERTIES INSTALL_RPATH "\$ORIGIN")
endif()

# libtackymedia.a: tacky_media.o and the engines' archives' members, merged.
set(_tacky_media_static ${CMAKE_CURRENT_BINARY_DIR}/libtackymedia.a)
file(GENERATE OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/tacky_media-static.list
  CONTENT "$<JOIN:$<TARGET_OBJECTS:tacky_media_obj>,\n>\n${TACKY_MEDIA_RTCMA_LIBRARY}\n${TACKY_MEDIA_RTCMV_LIBRARY}\n${TACKY_MEDIA_OPUS_LIBRARY}\n${TACKY_MEDIA_VPX_LIBRARY}\n")
add_custom_command(OUTPUT ${_tacky_media_static}
  COMMAND ${CMAKE_COMMAND} -DOUT=${_tacky_media_static}
          -DLIST=${CMAKE_CURRENT_BINARY_DIR}/tacky_media-static.list
          -DAR=${CMAKE_AR} -DAPPLE=${APPLE}
          -P ${PROJECT_SOURCE_DIR}/cmake/merge-archive.cmake
  DEPENDS tacky_media_obj $<TARGET_OBJECTS:tacky_media_obj>
          ${TACKY_MEDIA_RTCMA_LIBRARY} ${TACKY_MEDIA_RTCMV_LIBRARY} ${TACKY_MEDIA_OPUS_LIBRARY} ${TACKY_MEDIA_VPX_LIBRARY}
          ${PROJECT_SOURCE_DIR}/cmake/merge-archive.cmake
  COMMENT "Merging libtackymedia.a"
  VERBATIM)
add_custom_target(tacky_media_static ALL DEPENDS ${_tacky_media_static})

configure_file(cmake/tacky_media.pc.in ${CMAKE_CURRENT_BINARY_DIR}/tacky_media.pc @ONLY)

# The libdatachannel the library links, from wherever the package was found.
foreach(_cfg RELEASE RELWITHDEBINFO MINSIZEREL DEBUG NOCONFIG)
  get_target_property(_ldc_loc LibDataChannel::LibDataChannel IMPORTED_LOCATION_${_cfg})
  if(_ldc_loc)
    break()
  endif()
endforeach()
get_filename_component(_ldc_dir "${_ldc_loc}" DIRECTORY)

install(TARGETS tacky_media LIBRARY DESTINATION lib RUNTIME DESTINATION bin ARCHIVE DESTINATION lib)
install(FILES ${_tacky_media_static} DESTINATION lib)
install(FILES include/tacky_media.h DESTINATION include)
install(FILES ${CMAKE_CURRENT_BINARY_DIR}/tacky_media.pc DESTINATION lib/pkgconfig)
install(DIRECTORY ${_ldc_dir}/ DESTINATION lib
  FILES_MATCHING PATTERN "libdatachannel.so*" PATTERN "libdatachannel*.dylib"
  PATTERN "cmake" EXCLUDE PATTERN "pkgconfig" EXCLUDE)

if(TACKY_MEDIA_BUILD_TESTS)
  enable_testing()
  # The libwebrtc implementation of the same header is built by its own
  # project (webrtc/, `make webrtc`); given by path, the tests that hold both
  # implementations to the header run against it too, under the same names
  # with _webrtc appended. It has no soname: it is linked by its file name.
  set(TACKY_MEDIA_WEBRTC_LIBRARY "" CACHE FILEPATH
    "libtackymedia_webrtc.so, to run the contract tests against it as well")
  if(TACKY_MEDIA_WEBRTC_LIBRARY)
    add_library(tacky_media_webrtc SHARED IMPORTED)
    set_target_properties(tacky_media_webrtc PROPERTIES
      IMPORTED_LOCATION ${TACKY_MEDIA_WEBRTC_LIBRARY} IMPORTED_NO_SONAME TRUE)
  endif()

  if(TACKY_MEDIA_RTCMA_TESTNULL_LIBRARY)
    # tacky_media.c compiled again with its test seams, on rtc-ma's null backend.
    add_executable(test_tacky_media tests/test_tacky_media.c src/tacky_media.c src/common.c)
    target_include_directories(test_tacky_media PRIVATE ${_tacky_media_includes})
    target_compile_definitions(test_tacky_media PRIVATE TACKY_MEDIA_TESTING)
    target_compile_options(test_tacky_media PRIVATE -UNDEBUG)
    target_link_libraries(test_tacky_media PRIVATE
      ${TACKY_MEDIA_RTCMA_TESTNULL_LIBRARY} ${TACKY_MEDIA_RTCMV_LIBRARY} ${TACKY_MEDIA_OPUS_LIBRARY} ${TACKY_MEDIA_VPX_LIBRARY}
      LibDataChannel::LibDataChannel ${_tacky_media_sys})
    add_test(NAME test_tacky_media COMMAND test_tacky_media)
    set_tests_properties(test_tacky_media PROPERTIES TIMEOUT 300)

    # The contract over libdatachannel: the library's own objects, on
    # rtc-ma's null backend so the audio runs where there is no sound card.
    add_executable(test_contract tests/test_contract.c $<TARGET_OBJECTS:tacky_media_obj>)
    target_include_directories(test_contract PRIVATE ${_tacky_media_includes})
    target_link_libraries(test_contract PRIVATE
      ${TACKY_MEDIA_RTCMA_TESTNULL_LIBRARY} ${TACKY_MEDIA_RTCMV_LIBRARY} ${TACKY_MEDIA_OPUS_LIBRARY} ${TACKY_MEDIA_VPX_LIBRARY}
      LibDataChannel::LibDataChannel ${_tacky_media_sys})
    add_test(NAME test_contract COMMAND test_contract)
    set_tests_properties(test_contract PROPERTIES TIMEOUT 300)
  endif()
  if(TARGET tacky_media_webrtc)
    # The contract over libwebrtc, with its hooks (webrtc/src/test_hooks.h);
    # rtc-mv only for its frame stream reader. Its devices are libwebrtc's
    # dummy audio module and the synthetic camera ("test").
    add_executable(test_contract_webrtc tests/test_contract.c)
    target_include_directories(test_contract_webrtc PRIVATE ${_tacky_media_includes} ${PROJECT_SOURCE_DIR}/webrtc/src)
    target_compile_definitions(test_contract_webrtc PRIVATE TEST_WEBRTC_HOOKS)
    target_link_libraries(test_contract_webrtc PRIVATE
      tacky_media_webrtc ${TACKY_MEDIA_RTCMV_LIBRARY} ${TACKY_MEDIA_VPX_LIBRARY} ${_tacky_media_sys})
    add_test(NAME test_contract_webrtc COMMAND test_contract_webrtc)
    set_tests_properties(test_contract_webrtc PROPERTIES TIMEOUT 300
      ENVIRONMENT TACKY_MEDIA_WEBRTC_DUMMY_AUDIO=1)
    # Its `muted_join` and `listener` tests over a microphone that records a tone.
    add_test(NAME test_contract_webrtc_muted COMMAND test_contract_webrtc muted_join listener)
    set_tests_properties(test_contract_webrtc_muted PROPERTIES TIMEOUT 60
      ENVIRONMENT TACKY_MEDIA_WEBRTC_TONE_AUDIO=440)
    # Its `pulse` test, over libwebrtc's own PulseAudio module and a libpulse
    # whose streams fail (webrtc/tests/fakepulse.c).
    if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
      add_library(fakepulse SHARED ${PROJECT_SOURCE_DIR}/webrtc/tests/fakepulse.c)
      set_target_properties(fakepulse PROPERTIES OUTPUT_NAME pulse SOVERSION 0
        LIBRARY_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/fakepulse)
      target_link_libraries(fakepulse PRIVATE Threads::Threads)
      add_test(NAME test_contract_webrtc_pulse COMMAND test_contract_webrtc pulse)
      set_tests_properties(test_contract_webrtc_pulse PROPERTIES TIMEOUT 180
        ENVIRONMENT_MODIFICATION "LD_LIBRARY_PATH=path_list_prepend:${CMAKE_CURRENT_BINARY_DIR}/fakepulse")
    endif()
  endif()

  # The shared library through the header alone, once per implementation.
  foreach(_impl tacky_media tacky_media_webrtc)
    if(NOT TARGET ${_impl})
      continue()
    endif()
    string(REPLACE tacky_media "" _suffix ${_impl})   # "" or "_webrtc"
    set(_t test_tacky_media_shared${_suffix})
    add_executable(${_t} tests/test_tacky_media_shared.c)
    target_include_directories(${_t} PRIVATE ${PROJECT_SOURCE_DIR}/include)
    target_compile_options(${_t} PRIVATE -UNDEBUG)
    target_link_libraries(${_t} PRIVATE ${_impl})
    # Beside libtackymedia.so in the build tree, also when a tree is built with its
    # install RPATH (the coverage build).
    set_target_properties(${_t} PROPERTIES INSTALL_RPATH "\$ORIGIN")
    add_test(NAME ${_t} COMMAND ${_t})
    set_tests_properties(${_t} PROPERTIES TIMEOUT 60 ENVIRONMENT TACKY_MEDIA_WEBRTC_DUMMY_AUDIO=1)
    # Calls over a real sound server that restarts: built here, run by
    # tests/sound_server.sh in an image that has one (docker/sound.Dockerfile).
    if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
      set(_t test_sound_server${_suffix})
      add_executable(${_t} tests/test_sound_server.c)
      target_include_directories(${_t} PRIVATE ${PROJECT_SOURCE_DIR}/include)
      target_link_libraries(${_t} PRIVATE ${_impl} m)
      set_target_properties(${_t} PROPERTIES INSTALL_RPATH "\$ORIGIN")
    endif()
  endforeach()
endif()
