# libanother_rtc: another_rtc.h, libtacky's media backend API in C (include/another_rtc.h,
# src/another_rtc.c), over libdatachannel's C API, rtc-ma and rtc-mv.
#
# The engines are not built here: the Makefile builds rtc-ma and rtc-mv in
# their own trees, exactly as for the Tcl extensions (`make lib`), and names
# their archives below; libdatachannel is the shared library of the
# Makefile's prefix (CMAKE_PREFIX_PATH). Out of them come
#
#   libanother_rtc.so.<major>   another_rtc.c with rtc-ma, rtc-mv, Opus and libvpx inside
#                         (their symbols hidden), linking libdatachannel.so
#   libanother_rtc.a            the same objects in one archive, for a static link
#                         (with libdatachannel.so: pkg-config --static)
#   test_another_rtc            the loopback suite: another_rtc.c again, with the test
#                         seams (ANOTHER_RTC_TESTING) and rtc-ma's null backend
#   test_another_rtc_shared     what links the shared library and another_rtc.h alone
#
# and `cmake --install` puts the libraries, another_rtc.h, another_rtc.pc and the
# libdatachannel they link into the prefix (`make install PREFIX=...`).
cmake_minimum_required(VERSION 3.21)
# The version is the ABI's: ANOTHER_RTC_ABI_MAJOR.ANOTHER_RTC_ABI_MINOR.<patch>.
project(another_rtc VERSION 1.1.0 LANGUAGES C)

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

# another_rtc.c once, position-independent, for both libraries.
add_library(another_rtc_obj OBJECT src/another_rtc.c)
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
  if(ANOTHER_RTC_RTCMA_TESTNULL_LIBRARY)
    # another_rtc.c compiled again with its test seams, on rtc-ma's null backend.
    add_executable(test_another_rtc tests/test_another_rtc.c src/another_rtc.c)
    target_include_directories(test_another_rtc PRIVATE ${_another_rtc_includes})
    target_compile_definitions(test_another_rtc PRIVATE ANOTHER_RTC_TESTING)
    target_compile_options(test_another_rtc PRIVATE -UNDEBUG)
    target_link_libraries(test_another_rtc PRIVATE
      ${ANOTHER_RTC_RTCMA_TESTNULL_LIBRARY} ${ANOTHER_RTC_RTCMV_LIBRARY} ${ANOTHER_RTC_OPUS_LIBRARY} ${ANOTHER_RTC_VPX_LIBRARY}
      LibDataChannel::LibDataChannel ${_another_rtc_sys})
    add_test(NAME test_another_rtc COMMAND test_another_rtc)
    set_tests_properties(test_another_rtc PROPERTIES TIMEOUT 300)
  endif()
  add_executable(test_another_rtc_shared tests/test_another_rtc_shared.c)
  target_include_directories(test_another_rtc_shared PRIVATE ${PROJECT_SOURCE_DIR}/include)
  target_compile_options(test_another_rtc_shared PRIVATE -UNDEBUG)
  target_link_libraries(test_another_rtc_shared PRIVATE another_rtc)
  # Beside libanother_rtc.so in the build tree, also when a tree is built with its
  # install RPATH (the coverage build).
  set_target_properties(test_another_rtc_shared PROPERTIES INSTALL_RPATH "\$ORIGIN")
  add_test(NAME test_another_rtc_shared COMMAND test_another_rtc_shared)
  set_tests_properties(test_another_rtc_shared PROPERTIES TIMEOUT 60)
endif()
