# libtackymedia_webrtc.so: tacky_media.h (../include) over libwebrtc.
#
#   cmake -S . -B build -G Ninja
#   cmake --build build
#
# -DWEBRTC_ANDROID_NDK=<ndk> builds it for Android arm64-v8a instead,
# -DWEBRTC_WINDOWS_SDK=<xwin splat> builds libtackymedia_webrtc.dll for
# Windows x64, and -DWEBRTC_MACOS=ON builds libtackymedia_webrtc.dylib for
# macOS arm64 (on a Mac: it compiles Objective-C++ against the platform SDK).

cmake_minimum_required(VERSION 3.20)

set(WEBRTC_CLANG_DIR ${CMAKE_CURRENT_LIST_DIR}/third_party/clang)
set(WEBRTC_ANDROID_NDK "" CACHE PATH "Android NDK; builds for arm64-v8a")
set(WEBRTC_WINDOWS_SDK "" CACHE PATH "MSVC CRT and Windows SDK (xwin splat); builds for Windows x64")
option(WEBRTC_MACOS "Build for macOS arm64 against third_party/webrtc-macos" OFF)

if(WEBRTC_ANDROID_NDK)
    set(WEBRTC_PREBUILT_DIR ${CMAKE_CURRENT_LIST_DIR}/third_party/webrtc-android)
    set(WEBRTC_LIB ${WEBRTC_PREBUILT_DIR}/lib/arm64-v8a/libwebrtc.a)
    set(CMAKE_SYSTEM_NAME Linux)
    set(CMAKE_SYSTEM_PROCESSOR aarch64)
    set(CMAKE_SYSROOT ${WEBRTC_ANDROID_NDK}/toolchains/llvm/prebuilt/linux-x86_64/sysroot)
    set(CMAKE_C_COMPILER_TARGET aarch64-linux-android30)
    set(CMAKE_CXX_COMPILER_TARGET aarch64-linux-android30)
    # Chromium's clang has no Android libunwind; libwebrtc.a brings its own.
    set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
elseif(WEBRTC_WINDOWS_SDK)
    # webrtc.lib is clang-cl with the static MSVC runtime and STL.
    set(WEBRTC_PREBUILT_DIR ${CMAKE_CURRENT_LIST_DIR}/third_party/webrtc-windows)
    set(WEBRTC_LIB ${WEBRTC_PREBUILT_DIR}/lib/webrtc.lib)
    set(CMAKE_SYSTEM_NAME Windows)
    set(CMAKE_SYSTEM_PROCESSOR AMD64)
    set(CMAKE_C_COMPILER ${WEBRTC_CLANG_DIR}/bin/clang-cl)
    set(CMAKE_CXX_COMPILER ${WEBRTC_CLANG_DIR}/bin/clang-cl)
    set(CMAKE_LINKER ${WEBRTC_CLANG_DIR}/bin/lld-link)
    set(CMAKE_MSVC_RUNTIME_LIBRARY MultiThreaded)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "")
    foreach(d crt/include sdk/include/ucrt sdk/include/um sdk/include/shared)
        string(APPEND CMAKE_C_FLAGS_INIT " /imsvc ${WEBRTC_WINDOWS_SDK}/${d}")
    endforeach()
    set(CMAKE_CXX_FLAGS_INIT "${CMAKE_C_FLAGS_INIT}")
    set(CMAKE_SHARED_LINKER_FLAGS_INIT "/manifest:no")
    foreach(d crt/lib/x86_64 sdk/lib/um/x86_64 sdk/lib/ucrt/x86_64)
        string(APPEND CMAKE_SHARED_LINKER_FLAGS_INIT " /libpath:${WEBRTC_WINDOWS_SDK}/${d}")
    endforeach()
    set(CMAKE_EXE_LINKER_FLAGS_INIT "${CMAKE_SHARED_LINKER_FLAGS_INIT}")
elseif(WEBRTC_MACOS)
    # Native, on a Mac: there is no cross-compile here, because the camera is
    # Objective-C++ against AVFoundation and wants the platform SDK. CMake
    # finds that itself (xcrun); what is pinned here is the architecture the
    # archive is built for and the floor the Tauri .app already declares.
    set(WEBRTC_PREBUILT_DIR ${CMAKE_CURRENT_LIST_DIR}/third_party/webrtc-macos)
    set(WEBRTC_LIB ${WEBRTC_PREBUILT_DIR}/lib/libwebrtc.a)
    set(CMAKE_OSX_ARCHITECTURES arm64 CACHE STRING "")
    # No CMAKE_OSX_DEPLOYMENT_TARGET: the default is the running system's, which
    # is what the host loading this library was built with. Naming an older floor here does not
    # lower anything -- the prebuilt libwebrtc.a is itself built for macOS 14 --
    # it only fills the link with "built for newer macOS version" warnings. A
    # release that wants a floor sets it for the whole tree, not for this file.
else()
    set(WEBRTC_PREBUILT_DIR ${CMAKE_CURRENT_LIST_DIR}/third_party/webrtc)
    set(WEBRTC_LIB ${WEBRTC_PREBUILT_DIR}/lib/libwebrtc.a)
endif()

if(NOT EXISTS ${WEBRTC_CLANG_DIR}/bin/clang++)
    message(FATAL_ERROR
        "no pinned clang at ${WEBRTC_CLANG_DIR}/bin/clang++. "
        "See README.md for third_party/.")
endif()

# Before project(), so the pinned clang is used.
if(NOT DEFINED CMAKE_C_COMPILER)
    set(CMAKE_C_COMPILER ${WEBRTC_CLANG_DIR}/bin/clang)
endif()
if(NOT DEFINED CMAKE_CXX_COMPILER)
    set(CMAKE_CXX_COMPILER ${WEBRTC_CLANG_DIR}/bin/clang++)
endif()

# Objective-C++ on macOS alone: src/macos_camera.mm is the only file of it,
# and adding the language elsewhere would ask CMake for a compiler that is not
# there.
if(WEBRTC_MACOS)
    project(tacky_media_webrtc C CXX OBJCXX)
    # Everything the C++ half is compiled with -- the pinned libc++, the
    # visibility, the defines -- applies to the Objective-C++ half too, or the
    # .mm objects would carry a different std::string than the archive.
    set(WEBRTC_CXX_LANGS "CXX,OBJCXX")
else()
    project(tacky_media_webrtc C CXX)
    set(WEBRTC_CXX_LANGS "CXX")
endif()

set(WEBRTC_REQUIRED ${WEBRTC_LIB} ${WEBRTC_PREBUILT_DIR}/include)
if(NOT WIN32)
    list(APPEND WEBRTC_REQUIRED
         ${CMAKE_CURRENT_LIST_DIR}/third_party/libcxx/include
         ${CMAKE_CURRENT_LIST_DIR}/third_party/libcxxabi/include
         ${CMAKE_CURRENT_LIST_DIR}/third_party/buildtools-libcxx/__config_site)
endif()
foreach(f ${WEBRTC_REQUIRED})
    if(NOT EXISTS ${f})
        message(FATAL_ERROR "missing ${f}; third_party/ is incomplete (see README.md).")
    endif()
endforeach()

# The repository: the header, and src/common.c with what both
# implementations share (the names, the config check, the event queue
# behind tacky_media_poll).
set(TACKY_MEDIA_DIR ${CMAKE_CURRENT_LIST_DIR}/..)

# The frame stream writer (framestream/), this implementation's own: a
# decoded frame and the camera preview go to the frontend over it, in the
# format every client's reader takes (framestream/README.md).
set(TFS_DIR ${CMAKE_CURRENT_LIST_DIR}/framestream)

# libwebrtc.a's libc++ was built with this __config_site.
if(NOT WIN32)
    set(WEBRTC_CFG_DIR ${CMAKE_CURRENT_BINARY_DIR}/cfg)
    configure_file(${CMAKE_CURRENT_LIST_DIR}/third_party/buildtools-libcxx/__config_site
                   ${WEBRTC_CFG_DIR}/__config_site COPYONLY)
    configure_file(${CMAKE_CURRENT_LIST_DIR}/third_party/buildtools-libcxx/__assertion_handler
                   ${WEBRTC_CFG_DIR}/__assertion_handler COPYONLY)
endif()

file(GLOB WEBRTC_BACKEND_SOURCES CONFIGURE_DEPENDS ${CMAKE_CURRENT_LIST_DIR}/src/*.cc)
list(REMOVE_ITEM WEBRTC_BACKEND_SOURCES ${CMAKE_CURRENT_LIST_DIR}/src/android.cc
     ${CMAKE_CURRENT_LIST_DIR}/src/pulse_guard.cc)
if(WEBRTC_ANDROID_NDK)
    set(WEBRTC_PLATFORM_SOURCES ${CMAKE_CURRENT_LIST_DIR}/src/android.cc)
    set(WEBRTC_EXPORTS ${CMAKE_CURRENT_LIST_DIR}/src/exports_android.map)
elseif(WIN32)
    set(WEBRTC_PLATFORM_SOURCES)
    set(WEBRTC_EXPORTS)
elseif(WEBRTC_MACOS)
    # The camera, which libwebrtc does not have on this platform: its
    # modules/video_capture is a null factory on macOS, so the frames come from
    # AVFoundation here. No x11_stubs: the typing detection that needs them is
    # Linux-only, and ld64 takes a list of symbols rather than a version script.
    set(WEBRTC_PLATFORM_SOURCES ${CMAKE_CURRENT_LIST_DIR}/src/macos_camera.mm)
    set(WEBRTC_EXPORTS ${CMAKE_CURRENT_LIST_DIR}/src/exports_macos.txt)
else()
    set(WEBRTC_PLATFORM_SOURCES ${CMAKE_CURRENT_LIST_DIR}/src/x11_stubs.c
        ${CMAKE_CURRENT_LIST_DIR}/src/pulse_guard.cc)
    set(WEBRTC_EXPORTS ${CMAKE_CURRENT_LIST_DIR}/src/exports.map)
endif()

set(C_SOURCES ${TFS_DIR}/framestream.c ${TFS_DIR}/framestream_log.c ${TACKY_MEDIA_DIR}/src/common.c)

add_library(tacky_media_webrtc SHARED
    ${WEBRTC_BACKEND_SOURCES}
    ${WEBRTC_PLATFORM_SOURCES}
    ${C_SOURCES})

if(NOT WIN32)
    set_source_files_properties(${C_SOURCES} PROPERTIES COMPILE_OPTIONS -std=c11)
endif()

# Loaded by path, so no soname. The flags below are complete; no build type.
set_target_properties(tacky_media_webrtc PROPERTIES
    OUTPUT_NAME tackymedia_webrtc
    POSITION_INDEPENDENT_CODE ON
    NO_SONAME TRUE
    LINK_DEPENDS "${WEBRTC_EXPORTS}")

target_include_directories(tacky_media_webrtc PRIVATE
    ${TACKY_MEDIA_DIR}/include
    ${TACKY_MEDIA_DIR}/src
    ${TFS_DIR})

if(WIN32)
    # src/common.c and common.h are pthreads (the event queue), which
    # clang-cl with the MSVC runtime does not have: src/tm_thread.h maps
    # them onto SRWLOCK, CONDITION_VARIABLE and _beginthreadex here.
    # Chromium's flags that reach the ABI: no RTTI, no exceptions.
    target_compile_options(tacky_media_webrtc PRIVATE
        /O2 /w
        $<$<COMPILE_LANGUAGE:CXX>:/std:c++20>
        $<$<COMPILE_LANGUAGE:CXX>:/GR->
        $<$<COMPILE_LANGUAGE:CXX>:/EHs-c->)
    target_compile_definitions(tacky_media_webrtc PRIVATE
        TACKY_MEDIA_BUILDING
        _HAS_EXCEPTIONS=0
        NOMINMAX
        WIN32_LEAN_AND_MEAN
        UNICODE
        _UNICODE
        _WIN32_WINNT=0x0A00
        WINVER=0x0A00
        _CRT_SECURE_NO_WARNINGS
        $<$<COMPILE_LANGUAGE:CXX>:WEBRTC_WIN>
        $<$<COMPILE_LANGUAGE:CXX>:NDEBUG>)
    target_include_directories(tacky_media_webrtc SYSTEM PRIVATE
        $<$<COMPILE_LANGUAGE:CXX>:${WEBRTC_PREBUILT_DIR}/include>
        $<$<COMPILE_LANGUAGE:CXX>:${WEBRTC_PREBUILT_DIR}/include/third_party/abseil-cpp>)
    # TACKY_MEDIA_API is dllexport there: the DLL exports tacky_media_* alone.
    set_target_properties(tacky_media_webrtc PROPERTIES PREFIX lib)
    target_link_options(tacky_media_webrtc PRIVATE /OPT:REF /OPT:ICF)
    target_link_libraries(tacky_media_webrtc PRIVATE
        ${WEBRTC_LIB}
        winmm secur32 iphlpapi ws2_32 crypt32 advapi32 strmiids dmoguids msdmo wmcodecdspuuid)
    return()
endif()

# The fan-out's contract (src/fanout.h, tests/fanout_test.cc): a plain C++
# program over the compiler's own standard library -- the header needs nothing
# of libwebrtc, and an executable could not link the archive's private libc++
# anyway -- so it runs here as a ctest wherever the library is built natively
# (`ctest --test-dir <build>`; webrtc.mk test-webrtc). Not when
# cross-compiling: an arm64 Android executable has nowhere to run.
if(NOT WEBRTC_ANDROID_NDK)
    enable_testing()
    add_executable(fanout_test ${CMAKE_CURRENT_LIST_DIR}/tests/fanout_test.cc)
    target_include_directories(fanout_test PRIVATE ${CMAKE_CURRENT_LIST_DIR}/src)
    target_compile_features(fanout_test PRIVATE cxx_std_17)
    find_package(Threads REQUIRED)
    target_link_libraries(fanout_test PRIVATE Threads::Threads)
    add_test(NAME fanout COMMAND fanout_test)
    # The microphone-gain decision (src/mic_gain.h): mute and hold never
    # write the OS microphone level. Header-only too, so it runs the same way.
    add_executable(mic_gain_test ${CMAKE_CURRENT_LIST_DIR}/tests/mic_gain_test.cc)
    target_include_directories(mic_gain_test PRIVATE ${CMAKE_CURRENT_LIST_DIR}/src)
    target_compile_features(mic_gain_test PRIVATE cxx_std_17)
    add_test(NAME mic_gain COMMAND mic_gain_test)
    # The microphone's gate (src/mic_gate.h): a call that comes up muted
    # sends nothing of it, not even a first frame's fade.
    add_executable(mic_gate_test ${CMAKE_CURRENT_LIST_DIR}/tests/mic_gate_test.cc)
    target_include_directories(mic_gate_test PRIVATE ${CMAKE_CURRENT_LIST_DIR}/src)
    target_compile_features(mic_gate_test PRIVATE cxx_std_17)
    add_test(NAME mic_gate COMMAND mic_gate_test)
    # The audio device watch (src/audio_watch.h): a side whose callbacks
    # stopped is restarted, said lost once, retried while it is wanted.
    add_executable(audio_watch_test ${CMAKE_CURRENT_LIST_DIR}/tests/audio_watch_test.cc)
    target_include_directories(audio_watch_test PRIVATE ${CMAKE_CURRENT_LIST_DIR}/src)
    target_compile_features(audio_watch_test PRIVATE cxx_std_17)
    add_test(NAME audio_watch COMMAND audio_watch_test)
    # The data channel receive budget (src/recv_budget.h): bytes queued for
    # the host are counted, the cap trips once and closes the channel.
    add_executable(recv_budget_test ${CMAKE_CURRENT_LIST_DIR}/tests/recv_budget_test.cc)
    target_include_directories(recv_budget_test PRIVATE ${CMAKE_CURRENT_LIST_DIR}/src)
    target_compile_features(recv_budget_test PRIVATE cxx_std_17)
    target_link_libraries(recv_budget_test PRIVATE Threads::Threads)
    add_test(NAME recv_budget COMMAND recv_budget_test)
    # The screen producer's PipeWire and portal formats (src/screen_pod.h),
    # written out so the library needs neither's headers; header-only.
    add_executable(screen_pod_test ${CMAKE_CURRENT_LIST_DIR}/tests/screen_pod_test.cc)
    target_include_directories(screen_pod_test PRIVATE ${CMAKE_CURRENT_LIST_DIR}/src)
    target_compile_features(screen_pod_test PRIVATE cxx_std_17)
    add_test(NAME screen_pod COMMAND screen_pod_test)
endif()

# C++ (and, on macOS, Objective-C++); x11_stubs.c, the frame stream writer and
# common.c are plain C. Hidden by default: what is exported carries
# TACKY_MEDIA_API, and the export list below says the same. libwebrtc's
# headers are system headers, so the warnings are ours.
target_compile_options(tacky_media_webrtc PRIVATE
    -O2 -g0 -Wall -Wextra
    -fvisibility=hidden
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:-std=c++20>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:-fvisibility-inlines-hidden>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:-nostdinc++>
    # Chromium builds arm64 Android with relative vtables.
    $<$<AND:$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>,$<BOOL:${WEBRTC_ANDROID_NDK}>>:-fexperimental-relative-c++-abi-vtables>
    # The camera file owns its AVFoundation objects through ARC.
    $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)

target_compile_definitions(tacky_media_webrtc PRIVATE
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_EXTENSIVE>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:_LIBCPP_DISABLE_VISIBILITY_ANNOTATIONS>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:_LIBCXXABI_DISABLE_VISIBILITY_ANNOTATIONS>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:WEBRTC_POSIX>
    $<$<AND:$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>,$<NOT:$<BOOL:${WEBRTC_MACOS}>>>:WEBRTC_LINUX>
    $<$<AND:$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>,$<BOOL:${WEBRTC_MACOS}>>:WEBRTC_MAC>
    $<$<AND:$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>,$<BOOL:${WEBRTC_ANDROID_NDK}>>:WEBRTC_ANDROID>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:NDEBUG>)

target_include_directories(tacky_media_webrtc SYSTEM PRIVATE
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${WEBRTC_CFG_DIR}>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${CMAKE_CURRENT_LIST_DIR}/third_party/libcxx/include>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${CMAKE_CURRENT_LIST_DIR}/third_party/libcxxabi/include>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${WEBRTC_PREBUILT_DIR}/include>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${WEBRTC_PREBUILT_DIR}/include/third_party/abseil-cpp>
    # libyuv's own headers include each other from here (the screen's RGB to I420).
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${WEBRTC_PREBUILT_DIR}/include/third_party/libyuv/include>)

# libwebrtc.a carries its own libc++, and on Android its unwinder too.
if(WEBRTC_MACOS)
    # The linker, by absolute path from xcrun rather than whatever `ld` PATH
    # offers: a conda or Homebrew ld64 earlier on PATH is an older one that
    # does not synthesise the _objc_msgSend$<selector> stubs this clang emits,
    # and the link fails naming every selector the camera sends.
    execute_process(COMMAND xcrun -f ld
                    OUTPUT_VARIABLE WEBRTC_MACOS_LD
                    OUTPUT_STRIP_TRAILING_WHITESPACE
                    COMMAND_ERROR_IS_FATAL ANY)
    message(STATUS "macOS linker: ${WEBRTC_MACOS_LD}")
    # ld64's spellings of the same two things: export exactly the listed
    # symbols and drop what nothing reaches. (An undefined symbol is an error
    # here without asking; the flag that says so is deprecated.) The frameworks
    # below are a superset of what the archive turns out to call, so the
    # load commands are trimmed to the ones actually used.
    target_link_options(tacky_media_webrtc PRIVATE
        -nostdlib++
        -fuse-ld=${WEBRTC_MACOS_LD}
        -Wl,-exported_symbols_list,${WEBRTC_EXPORTS}
        -Wl,-dead_strip
        -Wl,-dead_strip_dylibs)
else()
    target_link_options(tacky_media_webrtc PRIVATE
        -nostdlib++
        -fuse-ld=lld
        -Wl,--version-script=${WEBRTC_EXPORTS}
        -Wl,--gc-sections
        -Wl,-z,defs)
endif()

if(WEBRTC_ANDROID_NDK)
    # webrtc.jar calls its natives by name, so they are kept and exported.
    # --exclude-libs would hide them; the version script hides the rest.
    execute_process(
        COMMAND ${WEBRTC_CLANG_DIR}/bin/llvm-nm --defined-only -j ${WEBRTC_LIB}
        OUTPUT_VARIABLE _webrtc_syms
        COMMAND_ERROR_IS_FATAL ANY)
    string(REGEX MATCHALL "Java_[A-Za-z0-9_]+" _jni_natives "${_webrtc_syms}")
    list(REMOVE_DUPLICATES _jni_natives)
    list(JOIN _jni_natives " " _jni_natives)
    file(WRITE ${CMAKE_CURRENT_BINARY_DIR}/jni_natives.ld "EXTERN(${_jni_natives})\n")

    target_link_options(tacky_media_webrtc PRIVATE --unwindlib=none -Wl,-z,max-page-size=16384)
    target_link_libraries(tacky_media_webrtc PRIVATE
        ${CMAKE_CURRENT_BINARY_DIR}/jni_natives.ld
        ${WEBRTC_LIB}
        -llog -lOpenSLES -lEGL -lGLESv2 -landroid -ldl -lm -lc)
elseif(WEBRTC_MACOS)
    # What libwebrtc reaches for on this platform: CoreAudio and AudioToolbox
    # for the audio device module, AVFoundation with CoreMedia, CoreVideo and
    # IOSurface for our camera and its pixel buffers, VideoToolbox for the
    # hardware codecs, CoreGraphics and AppKit for the screen and window
    # metrics, IOKit and SystemConfiguration for the device and network
    # queries, Security for the TLS roots. Foundation underneath all of it.
    target_link_libraries(tacky_media_webrtc PRIVATE
        ${WEBRTC_LIB}
        "-framework Foundation" "-framework CoreFoundation"
        "-framework CoreAudio" "-framework AudioToolbox"
        "-framework AVFoundation" "-framework CoreMedia" "-framework CoreVideo"
        "-framework VideoToolbox" "-framework CoreGraphics" "-framework IOSurface"
        "-framework AppKit" "-framework ApplicationServices" "-framework IOKit"
        "-framework Metal" "-framework QuartzCore"
        "-framework Security" "-framework SystemConfiguration")
else()
    # dlsym through src/pulse_guard.cc: libwebrtc's PulseAudio module waits
    # for ever for a stream the sound server failed.
    target_link_options(tacky_media_webrtc PRIVATE -Wl,--exclude-libs,ALL -Wl,--wrap=dlsym)
    # The system's shared unwinder, libgcc_s.so.1, never the static
    # libgcc_eh.a: EL9 backports _dl_find_object into its glibc 2.34 under
    # the 2.35 version name and rebuilt its GCC against it, so libgcc_eh's
    # FDE lookup calls it unconditionally and the library would not load on
    # an EL9 whose glibc predates the backport (Rocky 9.3's 2.34-83). Every
    # glibc system has libgcc_s.so.1, built against its own libc, and asks
    # nothing above GCC_4.2.0 of it.
    set(WEBRTC_LINUX_LIBS ${WEBRTC_LIB} -lgcc_s -lgcc -lpthread -ldl -lm -lc)
    target_link_libraries(tacky_media_webrtc PRIVATE ${WEBRTC_LINUX_LIBS})

    # That unwinder, exercised (tests/unwind_probe.cc, tests/unwind_test.c):
    # a probe linked as the library is, the archive's libc++abi throwing
    # within itself and through a frame of the test executable, beside the
    # library itself loaded first. A ctest, so test-webrtc runs it.
    add_library(unwind_probe SHARED ${CMAKE_CURRENT_LIST_DIR}/tests/unwind_probe.cc)
    set_target_properties(unwind_probe PROPERTIES NO_SONAME TRUE)
    target_compile_options(unwind_probe PRIVATE -O2 -fvisibility=hidden -fexceptions -frtti -nostdinc++)
    target_link_options(unwind_probe PRIVATE
        -nostdlib++ -fuse-ld=lld -Wl,--version-script=${CMAKE_CURRENT_LIST_DIR}/tests/unwind_probe.map
        -Wl,--gc-sections -Wl,-z,defs -Wl,--exclude-libs,ALL)
    target_link_libraries(unwind_probe PRIVATE ${WEBRTC_LINUX_LIBS})
    add_executable(unwind_test ${CMAKE_CURRENT_LIST_DIR}/tests/unwind_test.c)
    target_compile_options(unwind_test PRIVATE -O2 -fexceptions)
    target_link_libraries(unwind_test PRIVATE -ldl -lpthread)
    add_test(NAME unwind COMMAND unwind_test $<TARGET_FILE:tacky_media_webrtc> $<TARGET_FILE:unwind_probe>)
endif()
