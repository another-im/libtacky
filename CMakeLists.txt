# libtacky_webrtc.so, the webrtc media backend.
#
#   cmake -S . -B build -DTCL_PREFIX=<tcl 9 prefix> -DRTCMV_SRC=<rtc-mv>
#   cmake --build build
#
# -DWEBRTC_ANDROID_NDK=<ndk> builds it for Android arm64-v8a instead,
# -DWEBRTC_WINDOWS_SDK=<xwin splat> -DTCL_SRC=<tcl source> builds
# libtacky_webrtc.dll for Windows x64, and -DWEBRTC_MACOS=ON builds
# libtacky_webrtc.dylib for macOS arm64 (on a Mac: it compiles Objective-C++
# against the platform SDK).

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
    # is what libtacky.a beside this was built with, and this library is only
    # ever loaded into that interpreter. Naming an older floor here does not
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
    project(tacky_webrtc C CXX OBJCXX)
    # Everything the C++ half is compiled with -- the pinned libc++, the
    # visibility, the defines -- applies to the Objective-C++ half too, or the
    # .mm objects would carry a different std::string than the archive.
    set(WEBRTC_CXX_LANGS "CXX,OBJCXX")
else()
    project(tacky_webrtc C CXX)
    set(WEBRTC_CXX_LANGS "CXX")
endif()

set(TCL_PREFIX ""
    CACHE PATH "Tcl 9 install providing include/tcl.h and lib/libtclstub.a")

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

# Windows compiles Tcl's stubs library from source: MinGW's wants MinGW's printf.
set(TCL_SRC "" CACHE PATH "Tcl 9 source tree; Windows only")
if(WIN32)
    if(NOT EXISTS ${TCL_SRC}/generic/tclStubLib.c)
        message(FATAL_ERROR "TCL_SRC=${TCL_SRC} is not a Tcl source tree.")
    endif()
    set(TCL_STUB_SOURCES ${TCL_SRC}/generic/tclStubLib.c ${TCL_SRC}/generic/tclStubLibTbl.c)
elseif(NOT EXISTS ${TCL_PREFIX}/include/tcl.h OR NOT EXISTS ${TCL_PREFIX}/lib/libtclstub.a)
    message(FATAL_ERROR
        "TCL_PREFIX=${TCL_PREFIX} has no include/tcl.h and lib/libtclstub.a. "
        "Pass -DTCL_PREFIX=<tacky>/build/linux/_build/local.")
endif()

# rtc-mv's frame stream writer, compiled with this toolchain.
set(RTCMV_SRC "${CMAKE_CURRENT_LIST_DIR}/../rtc-mv"
    CACHE PATH "rtc-mv checkout providing include/rtcmv.h and src/")

if(NOT EXISTS ${RTCMV_SRC}/include/rtcmv.h OR NOT EXISTS ${RTCMV_SRC}/src/rtcmv_stream.c)
    message(FATAL_ERROR
        "RTCMV_SRC=${RTCMV_SRC} is not an rtc-mv checkout. "
        "Pass -DRTCMV_SRC=<rtc-mv>, e.g. tacky's pinned clone in build/deps.")
endif()

# libwebrtc.a's libc++ was built with this __config_site.
if(NOT WIN32)
    set(WEBRTC_CFG_DIR ${CMAKE_CURRENT_BINARY_DIR}/cfg)
    configure_file(${CMAKE_CURRENT_LIST_DIR}/third_party/buildtools-libcxx/__config_site
                   ${WEBRTC_CFG_DIR}/__config_site COPYONLY)
    configure_file(${CMAKE_CURRENT_LIST_DIR}/third_party/buildtools-libcxx/__assertion_handler
                   ${WEBRTC_CFG_DIR}/__assertion_handler COPYONLY)
endif()

file(GLOB WEBRTC_BACKEND_SOURCES CONFIGURE_DEPENDS ${CMAKE_CURRENT_LIST_DIR}/src/*.cc)
list(REMOVE_ITEM WEBRTC_BACKEND_SOURCES ${CMAKE_CURRENT_LIST_DIR}/src/android.cc)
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
    set(WEBRTC_PLATFORM_SOURCES ${CMAKE_CURRENT_LIST_DIR}/src/x11_stubs.c)
    set(WEBRTC_EXPORTS ${CMAKE_CURRENT_LIST_DIR}/src/exports.map)
endif()

set(RTCMV_STREAM_SOURCES ${RTCMV_SRC}/src/rtcmv_stream.c ${RTCMV_SRC}/src/rtcmv_log.c)

add_library(tacky_webrtc SHARED
    ${WEBRTC_BACKEND_SOURCES}
    ${WEBRTC_PLATFORM_SOURCES}
    ${RTCMV_STREAM_SOURCES}
    ${TCL_STUB_SOURCES})

if(NOT WIN32)
    set_source_files_properties(${RTCMV_STREAM_SOURCES} PROPERTIES COMPILE_OPTIONS -std=c11)
endif()

# Loaded by path, so no soname. The flags below are complete; no build type.
set_target_properties(tacky_webrtc PROPERTIES
    OUTPUT_NAME tacky_webrtc
    POSITION_INDEPENDENT_CODE ON
    NO_SONAME TRUE
    LINK_DEPENDS "${WEBRTC_EXPORTS}")

if(WIN32)
    # Chromium's flags that reach the ABI: no RTTI, no exceptions.
    target_compile_options(tacky_webrtc PRIVATE
        /O2 /w
        $<$<COMPILE_LANGUAGE:CXX>:/std:c++20>
        $<$<COMPILE_LANGUAGE:CXX>:/GR->
        $<$<COMPILE_LANGUAGE:CXX>:/EHs-c->)
    target_compile_definitions(tacky_webrtc PRIVATE
        _HAS_EXCEPTIONS=0
        NOMINMAX
        WIN32_LEAN_AND_MEAN
        UNICODE
        _UNICODE
        _WIN32_WINNT=0x0A00
        WINVER=0x0A00
        _CRT_SECURE_NO_WARNINGS
        $<$<COMPILE_LANGUAGE:CXX>:WEBRTC_WIN>
        $<$<COMPILE_LANGUAGE:CXX>:NDEBUG>
        $<$<COMPILE_LANGUAGE:CXX>:USE_TCL_STUBS>)
    target_include_directories(tacky_webrtc SYSTEM PRIVATE
        $<$<COMPILE_LANGUAGE:CXX>:${WEBRTC_PREBUILT_DIR}/include>
        $<$<COMPILE_LANGUAGE:CXX>:${WEBRTC_PREBUILT_DIR}/include/third_party/abseil-cpp>)
    target_include_directories(tacky_webrtc PRIVATE
        ${TCL_SRC}/generic
        ${RTCMV_SRC}/include
        ${RTCMV_SRC}/src)
    set_target_properties(tacky_webrtc PROPERTIES PREFIX lib)
    target_link_options(tacky_webrtc PRIVATE /OPT:REF /OPT:ICF)
    set_source_files_properties(${TCL_STUB_SOURCES} PROPERTIES
        COMPILE_DEFINITIONS STATIC_BUILD
        INCLUDE_DIRECTORIES ${TCL_SRC}/win)
    target_link_libraries(tacky_webrtc PRIVATE
        ${WEBRTC_LIB}
        winmm secur32 iphlpapi ws2_32 crypt32 advapi32 strmiids dmoguids msdmo wmcodecdspuuid)
    return()
endif()

# The fan-out's contract (src/fanout.h, tests/fanout_test.cc): a plain C++
# program over the compiler's own standard library -- the header needs nothing
# of libwebrtc, and an executable could not link the archive's private libc++
# anyway -- so it runs here as a ctest wherever the library is built natively
# (`ctest --test-dir <build>`; platforms/webrtc.mk test-linux). Not when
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
    # The data channel receive budget (src/recv_budget.h): bytes queued to
    # the Tcl thread are counted, the cap trips once and closes the channel.
    add_executable(recv_budget_test ${CMAKE_CURRENT_LIST_DIR}/tests/recv_budget_test.cc)
    target_include_directories(recv_budget_test PRIVATE ${CMAKE_CURRENT_LIST_DIR}/src)
    target_compile_features(recv_budget_test PRIVATE cxx_std_17)
    target_link_libraries(recv_budget_test PRIVATE Threads::Threads)
    add_test(NAME recv_budget COMMAND recv_budget_test)
endif()

# C++ (and, on macOS, Objective-C++); x11_stubs.c and rtc-mv are plain C.
target_compile_options(tacky_webrtc PRIVATE
    -O2 -g0 -w
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:-std=c++20>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:-fvisibility=hidden>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:-fvisibility-inlines-hidden>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:-nostdinc++>
    # Chromium builds arm64 Android with relative vtables.
    $<$<AND:$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>,$<BOOL:${WEBRTC_ANDROID_NDK}>>:-fexperimental-relative-c++-abi-vtables>
    # The camera file owns its AVFoundation objects through ARC.
    $<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)

target_compile_definitions(tacky_webrtc PRIVATE
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_EXTENSIVE>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:_LIBCPP_DISABLE_VISIBILITY_ANNOTATIONS>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:_LIBCXXABI_DISABLE_VISIBILITY_ANNOTATIONS>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:WEBRTC_POSIX>
    $<$<AND:$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>,$<NOT:$<BOOL:${WEBRTC_MACOS}>>>:WEBRTC_LINUX>
    $<$<AND:$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>,$<BOOL:${WEBRTC_MACOS}>>:WEBRTC_MAC>
    $<$<AND:$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>,$<BOOL:${WEBRTC_ANDROID_NDK}>>:WEBRTC_ANDROID>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:NDEBUG>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:USE_TCL_STUBS>)

target_include_directories(tacky_webrtc SYSTEM PRIVATE
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${WEBRTC_CFG_DIR}>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${CMAKE_CURRENT_LIST_DIR}/third_party/libcxx/include>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${CMAKE_CURRENT_LIST_DIR}/third_party/libcxxabi/include>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${WEBRTC_PREBUILT_DIR}/include>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${WEBRTC_PREBUILT_DIR}/include/third_party/abseil-cpp>
    $<$<COMPILE_LANGUAGE:${WEBRTC_CXX_LANGS}>:${TCL_PREFIX}/include>)

target_include_directories(tacky_webrtc PRIVATE
    ${RTCMV_SRC}/include
    ${RTCMV_SRC}/src)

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
    # symbol and drop what nothing reaches. (An undefined symbol is an error
    # here without asking; the flag that says so is deprecated.) The frameworks
    # below are a superset of what the archive turns out to call, so the
    # load commands are trimmed to the ones actually used.
    target_link_options(tacky_webrtc PRIVATE
        -nostdlib++
        -fuse-ld=${WEBRTC_MACOS_LD}
        -Wl,-exported_symbols_list,${WEBRTC_EXPORTS}
        -Wl,-dead_strip
        -Wl,-dead_strip_dylibs)
else()
    target_link_options(tacky_webrtc PRIVATE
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

    target_link_options(tacky_webrtc PRIVATE --unwindlib=none -Wl,-z,max-page-size=16384)
    target_link_libraries(tacky_webrtc PRIVATE
        ${CMAKE_CURRENT_BINARY_DIR}/jni_natives.ld
        ${WEBRTC_LIB}
        ${TCL_PREFIX}/lib/libtclstub.a
        -llog -lOpenSLES -lEGL -lGLESv2 -landroid -ldl -lm -lc)
elseif(WEBRTC_MACOS)
    # What libwebrtc reaches for on this platform: CoreAudio and AudioToolbox
    # for the audio device module, AVFoundation with CoreMedia, CoreVideo and
    # IOSurface for our camera and its pixel buffers, VideoToolbox for the
    # hardware codecs, CoreGraphics and AppKit for the screen and window
    # metrics, IOKit and SystemConfiguration for the device and network
    # queries, Security for the TLS roots. Foundation underneath all of it.
    target_link_libraries(tacky_webrtc PRIVATE
        ${WEBRTC_LIB}
        ${TCL_PREFIX}/lib/libtclstub.a
        "-framework Foundation" "-framework CoreFoundation"
        "-framework CoreAudio" "-framework AudioToolbox"
        "-framework AVFoundation" "-framework CoreMedia" "-framework CoreVideo"
        "-framework VideoToolbox" "-framework CoreGraphics" "-framework IOSurface"
        "-framework AppKit" "-framework ApplicationServices" "-framework IOKit"
        "-framework Metal" "-framework QuartzCore"
        "-framework Security" "-framework SystemConfiguration")
else()
    target_link_options(tacky_webrtc PRIVATE -Wl,--exclude-libs,ALL)
    # Static unwinder.
    target_link_libraries(tacky_webrtc PRIVATE
        ${WEBRTC_LIB}
        ${TCL_PREFIX}/lib/libtclstub.a
        -l:libgcc_eh.a -lgcc -lpthread -ldl -lm -lc)
endif()
