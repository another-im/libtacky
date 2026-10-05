# Each test transitively links libdatachannel (a C++ static archive in
# bundled mode). LINKER_LANGUAGE CXX makes g++ the link driver so the
# -static-libstdc++ option from Rtcma::libdatachannel actually folds
# libstdc++ into the binary in bundled builds.

function(_rtcma_add_test name)
  set(_options AUDIBLE NULL_BACKEND)
  set(_one TIMEOUT)
  cmake_parse_arguments(T "${_options}" "${_one}" "" ${ARGN})

  add_executable(${name} ${name}.c)
  if(T_NULL_BACKEND)
    target_link_libraries(${name} PRIVATE rtcma_testnull m)
  else()
    target_link_libraries(${name} PRIVATE rtcma m)
  endif()
  # Tests reach into src/ for the internal API (jitter, sdp parser,
  # internal track adapter), whose header includes the vendored speexdsp
  # jitter buffer's. The library installs include/ publicly.
  target_include_directories(${name} PRIVATE
    ${CMAKE_SOURCE_DIR}/src ${CMAKE_SOURCE_DIR}/src/speexdsp)
  # Keep assert() live in Release: tests are built with the project,
  # which defaults to -DNDEBUG in Release. -UNDEBUG re-enables assert()
  # after Release adds it, regardless of build type. Without this the
  # tests' state-changing calls embedded in assert() would compile out.
  target_compile_options(${name} PRIVATE -UNDEBUG)
  set_target_properties(${name} PROPERTIES LINKER_LANGUAGE CXX)

  add_test(NAME ${name} COMMAND ${name})
  if(T_AUDIBLE)
    set_tests_properties(${name} PROPERTIES LABELS "audible")
  endif()
  if(T_TIMEOUT)
    set_tests_properties(${name} PROPERTIES TIMEOUT ${T_TIMEOUT})
  endif()
endfunction()

_rtcma_add_test(test_jitter      TIMEOUT 10)
_rtcma_add_test(test_sdp_parse   TIMEOUT 10)
_rtcma_add_test(test_rtp_demux   TIMEOUT 10)
_rtcma_add_test(test_recv_decode TIMEOUT 10)
_rtcma_add_test(test_device_id_serialize TIMEOUT 10)
_rtcma_add_test(test_enumerate_dump      AUDIBLE TIMEOUT 10)

# Lifecycle / leak test: hits libdatachannel but not miniaudio, so it's
# safe to run in headless CI.
_rtcma_add_test(test_attach_detach TIMEOUT 30)

# Track-adapter edges on an unconnected libdatachannel track: fmtp ->
# encoder settings, attach refusals, odd packets in pull_pcm, the logger.
_rtcma_add_test(test_track_params TIMEOUT 10)

# With no backend able to open a device, Player and Capturer creation
# fail: the shipped rtcma has no null backend to fall back on.
_rtcma_add_test(test_no_backend TIMEOUT 10)

# The public Player/Capturer on miniaudio's null backend, through a
# loopback pair, so linked against the test-only rtcma_testnull.
# Headless by construction: it skips (77) wherever a real backend is
# active, which is the audible tests' ground.
if(RTCMA_TEST_NULL_BACKEND)
  _rtcma_add_test(test_headless_audio NULL_BACKEND TIMEOUT 30)
  set_tests_properties(test_headless_audio PROPERTIES SKIP_RETURN_CODE 77)
  # The failures a working machine never produces, through rtcma_testnull's
  # seams (src/rtcma_internal.h): what each returns and what it leaves.
  _rtcma_add_test(test_faults NULL_BACKEND TIMEOUT 30)
  set_tests_properties(test_faults PROPERTIES SKIP_RETURN_CODE 77)
endif()

_rtcma_add_test(test_audible_loopback     AUDIBLE TIMEOUT 30)
_rtcma_add_test(test_audible_mic_loopback AUDIBLE TIMEOUT 30)
_rtcma_add_test(test_device_reopen        AUDIBLE TIMEOUT 15)
_rtcma_add_test(test_destroy_device_race  AUDIBLE TIMEOUT 30)

# Tcl-side device-id round-trip - only when the bindings are built.
# tclsh runs the .tcl script directly and loads the freshly-built
# rtcma.so by absolute path (bypasses package require / auto_path so a
# stale system install can't shadow the build artifact).
if(RTCMA_BUILD_TCL)
  find_program(RTCMA_TCLSH NAMES tclsh9.0 tclsh)
  if(RTCMA_TCLSH)
    add_test(NAME test_tcl_device_id
      COMMAND ${RTCMA_TCLSH}
              ${CMAKE_SOURCE_DIR}/../ext/rtcma/tests/test_tcl_device_id.tcl
              $<TARGET_FILE:rtcma_tcl>)
    set_tests_properties(test_tcl_device_id PROPERTIES
      LABELS  "audible"
      TIMEOUT 15)
    # Every command of the binding on the null backend, so on a module
    # of its own linking rtcma_testnull; skips (77) where a real backend
    # is active, like test_headless_audio.
    if(RTCMA_TEST_NULL_BACKEND)
      add_library(rtcma_tcl_testnull MODULE ${CMAKE_SOURCE_DIR}/../ext/rtcma/rtcma_tcl.c)
      set_target_properties(rtcma_tcl_testnull PROPERTIES
        PREFIX "" OUTPUT_NAME "rtcma_testnull" LINKER_LANGUAGE CXX)
      target_compile_definitions(rtcma_tcl_testnull PRIVATE
        USE_TCL_STUBS
        RTCMA_TCL_PACKAGE_NAME="another_rtc::audio"
        RTCMA_TCL_PACKAGE_VERSION="${PROJECT_VERSION}")
      target_include_directories(rtcma_tcl_testnull PRIVATE
        ${CMAKE_SOURCE_DIR}/../ext/rtcma ${RTCMA_TCL_INCLUDE_DIR})
      target_link_libraries(rtcma_tcl_testnull PRIVATE
        rtcma_testnull ${RTCMA_TCL_STUB_LIBRARY})
      add_test(NAME test_tcl_binding
        COMMAND ${RTCMA_TCLSH}
                ${CMAKE_SOURCE_DIR}/../ext/rtcma/tests/test_tcl_binding.tcl
                $<TARGET_FILE:rtcma_tcl_testnull>)
      set_tests_properties(test_tcl_binding PROPERTIES
        SKIP_RETURN_CODE 77
        TIMEOUT 15)
    endif()
  else()
    message(WARNING "rtcma/tests: tclsh not found - skipping test_tcl_device_id")
  endif()
endif()
