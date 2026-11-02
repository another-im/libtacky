# -UNDEBUG keeps assert() live in Release (the tests put state-changing
# calls inside assert()). LINKER_LANGUAGE stays C for the core tests;
# the codec-layer tests get CXX when RTCMV_CORE_ONLY is off.

function(_rtcmv_add_test name)
  cmake_parse_arguments(T "" "TIMEOUT" "" ${ARGN})
  add_executable(${name} ${name}.c)
  target_link_libraries(${name} PRIVATE rtcmv m)
  target_include_directories(${name} PRIVATE ${CMAKE_SOURCE_DIR}/src)
  target_compile_options(${name} PRIVATE -UNDEBUG)
  if(NOT RTCMV_CORE_ONLY)
    set_target_properties(${name} PROPERTIES LINKER_LANGUAGE CXX)
  endif()
  add_test(NAME ${name} COMMAND ${name})
  if(T_TIMEOUT)
    set_tests_properties(${name} PROPERTIES TIMEOUT ${T_TIMEOUT})
  endif()
endfunction()

# -- core: no external deps ------------------------------------------------
_rtcmv_add_test(test_rtp_hdr        TIMEOUT 20)
_rtcmv_add_test(test_rtp_reassembly TIMEOUT 20)
_rtcmv_add_test(test_stream         TIMEOUT 30)
if(NOT WIN32)
  _rtcmv_add_test(test_stream_bind  TIMEOUT 10)
  target_link_libraries(test_stream_bind PRIVATE ${CMAKE_DL_LIBS})
endif()
_rtcmv_add_test(test_convert        TIMEOUT 10)
_rtcmv_add_test(test_kf_throttle    TIMEOUT 10)
_rtcmv_add_test(test_kf_gate        TIMEOUT 10)
_rtcmv_add_test(test_pt_filter      TIMEOUT 10)
if(NOT WIN32)
  # socket, bind, chmod, link, listen, pipe, send and poll refusing, interposed.
  _rtcmv_add_test(test_stream_errors TIMEOUT 20)
  target_link_libraries(test_stream_errors PRIVATE ${CMAKE_DL_LIBS})
endif()
_rtcmv_add_test(test_fuzz           TIMEOUT 60)
target_link_libraries(test_fuzz PRIVATE pthread)

# test_rtp_fuzz.c is the libFuzzer target for the RTP parse path. Without
# clang it still builds as a plain ctest that drives the same
# LLVMFuzzerTestOneInput deterministically, so a gcc run keeps the
# coverage. RTCMV_FUZZ=ON additionally builds the real fuzzer; seed its
# corpus with `./test_rtp_fuzz --emit-corpus <dir>`.
_rtcmv_add_test(test_rtp_fuzz       TIMEOUT 60)

if(RTCMV_FUZZ)
  if(NOT CMAKE_C_COMPILER_ID MATCHES "Clang")
    message(FATAL_ERROR
      "RTCMV_FUZZ needs clang for -fsanitize=fuzzer (have "
      "${CMAKE_C_COMPILER_ID}). Configure with CC=clang.")
  endif()
  add_executable(fuzz_rtp test_rtp_fuzz.c)
  target_link_libraries(fuzz_rtp PRIVATE rtcmv m)
  target_include_directories(fuzz_rtp PRIVATE ${CMAKE_SOURCE_DIR}/src)
  target_compile_definitions(fuzz_rtp PRIVATE RTCMV_LIBFUZZER)
  target_compile_options(fuzz_rtp PRIVATE
    -UNDEBUG -g -fno-omit-frame-pointer
    -fsanitize=fuzzer,address,undefined -fno-sanitize-recover=all)
  target_link_options(fuzz_rtp PRIVATE -fsanitize=fuzzer,address,undefined)
  if(NOT RTCMV_CORE_ONLY)
    set_target_properties(fuzz_rtp PROPERTIES LINKER_LANGUAGE CXX)
  endif()
endif()

if(NOT RTCMV_CORE_ONLY)
  _rtcmv_add_test(test_vp8_roundtrip   TIMEOUT 30)
  # A bitrate retune keeps the encoder's tuning.
  _rtcmv_add_test(test_enc_retune      TIMEOUT 30)
  _rtcmv_add_test(test_recovery        TIMEOUT 30)
  _rtcmv_add_test(test_camera_enumerate TIMEOUT 10)
  # One camera shared by every sender (sharedCapture).
  _rtcmv_add_test(test_camshare        TIMEOUT 30)
  target_link_libraries(test_camshare PRIVATE pthread)
  _rtcmv_add_test(test_loopback        TIMEOUT 30)
  _rtcmv_add_test(test_bitrate_race    TIMEOUT 20)
  target_link_libraries(test_bitrate_race PRIVATE pthread)
  # PLI / REMB / loss / camera reopen over an in-process peer pair.
  _rtcmv_add_test(test_rtcp_feedback   TIMEOUT 60)
  # Camera size switch, detach/attach and a PLI across destroy.
  _rtcmv_add_test(test_sender_lifecycle TIMEOUT 60)
  _rtcmv_add_test(test_reg             TIMEOUT 10)

  # The ones that need the RTCMV_TESTING seams.
  if(RTCMV_TESTING)
    _rtcmv_add_test(test_enc_errors     TIMEOUT 20)
    _rtcmv_add_test(test_receiver_queue TIMEOUT 60)
    if(NOT APPLE AND NOT WIN32 AND NOT ANDROID)
      _rtcmv_add_test(test_camera_v4l2  TIMEOUT 30)
      target_link_libraries(test_camera_v4l2 PRIVATE pthread)
    endif()
  endif()
endif()
