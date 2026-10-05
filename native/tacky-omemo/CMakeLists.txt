cmake_minimum_required(VERSION 3.20)
project(tacky-omemo C)

set(CMAKE_C_STANDARD 17)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

find_package(OpenSSL REQUIRED)

# libomemo-c (libsignal-protocol-c) supplies the ratchet. Built out-of-tree;
# see README.
set(LIBOMEMO_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/libomemo-c)
# The archive that build produced. The default is libomemo-c's own in-tree
# build/; a build that keeps every tree elsewhere (the superproject's
# LIBOMEMO_BUILD) names the one it built.
set(LIBOMEMO_C_ARCHIVE ${LIBOMEMO_C_ARCHIVE} CACHE FILEPATH
    "libomemo-c static archive to link against")

# libomemo-c ships pre-generated .pb-c.c but expects the protobuf-c *runtime*
# to come from the system. Vendoring just the runtime (two files) avoids a
# system dependency for what is a few hundred lines.
add_library(protobuf-c-runtime STATIC
    ${CMAKE_CURRENT_SOURCE_DIR}/third_party/protobuf-c-runtime/protobuf-c/protobuf-c.c)
target_include_directories(protobuf-c-runtime PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/third_party/protobuf-c-runtime)
target_compile_options(protobuf-c-runtime PRIVATE -w)

add_library(tacky-omemo
    src/profile.c
    src/wire.c
    src/crypto.c
    src/record.c
    src/store.c
    src/session.c
    src/payload.c
    src/account.c
)
target_include_directories(tacky-omemo
    PUBLIC  ${CMAKE_CURRENT_SOURCE_DIR}/include
    PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src
    PRIVATE ${LIBOMEMO_DIR}/src
)
target_link_libraries(tacky-omemo PRIVATE OpenSSL::Crypto
    ${LIBOMEMO_C_ARCHIVE} protobuf-c-runtime)
target_compile_options(tacky-omemo PRIVATE
    -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wsign-conversion
    -Wstrict-prototypes -Wmissing-prototypes -Wnull-dereference
)

# The C test programs, for a native build only: a cross build (Android, iOS,
# Windows) makes the library its host links and runs none of them, and
# test_faults needs glibc's <execinfo.h> backtrace(), which bionic before
# API 33 and MinGW do not have.
if(CMAKE_CROSSCOMPILING)
    set(TACKY_OMEMO_TESTS_DEFAULT OFF)
else()
    set(TACKY_OMEMO_TESTS_DEFAULT ON)
endif()
option(TACKY_OMEMO_TESTS "Build tacky-omemo's C test programs" ${TACKY_OMEMO_TESTS_DEFAULT})
if(TACKY_OMEMO_TESTS)
enable_testing()
add_executable(test_wire tests/test_wire.c)
# The tag-parser case unpacks a raw message through the vendored runtime and
# libomemo-c's generated descriptors, so both are reached directly.
target_link_libraries(test_wire PRIVATE tacky-omemo ${LIBOMEMO_C_ARCHIVE} protobuf-c-runtime)
target_include_directories(test_wire PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/include ${LIBOMEMO_DIR}/src)
add_test(NAME wire COMMAND test_wire)

add_executable(test_crypto tests/test_crypto.c)
target_link_libraries(test_crypto PRIVATE tacky-omemo OpenSSL::Crypto
    ${LIBOMEMO_C_ARCHIVE} protobuf-c-runtime)
target_include_directories(test_crypto PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${LIBOMEMO_DIR}/src)
add_test(NAME crypto COMMAND test_crypto)

add_executable(test_session tests/test_session.c)
target_link_libraries(test_session PRIVATE tacky-omemo OpenSSL::Crypto
    ${LIBOMEMO_C_ARCHIVE} protobuf-c-runtime)
target_include_directories(test_session PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include ${CMAKE_CURRENT_SOURCE_DIR}/src ${LIBOMEMO_DIR}/src)
add_test(NAME session COMMAND test_session)

add_executable(test_store tests/test_store.c)
target_link_libraries(test_store PRIVATE tacky-omemo OpenSSL::Crypto
    ${LIBOMEMO_C_ARCHIVE} protobuf-c-runtime)
target_include_directories(test_store PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include ${CMAKE_CURRENT_SOURCE_DIR}/src ${LIBOMEMO_DIR}/src)
add_test(NAME store COMMAND test_store)

add_executable(test_account tests/test_account.c)
target_link_libraries(test_account PRIVATE tacky-omemo OpenSSL::Crypto
    ${LIBOMEMO_C_ARCHIVE} protobuf-c-runtime)
target_include_directories(test_account PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include ${CMAKE_CURRENT_SOURCE_DIR}/src ${LIBOMEMO_DIR}/src)
add_test(NAME account COMMAND test_account)

# Every allocation failing in turn (and the RNG failing): the wrappers in the
# test stand in for malloc, calloc, realloc, free (and reallocarray, strdup
# and strndup, which LibreSSL calls and glibc would serve with its own
# malloc) and RAND_bytes at link time,
# for the library, libomemo-c and LibreSSL alike, so the library itself is
# built exactly as it ships. Linux only: it reads its own ELF (<elf.h>) and
# the wrapping is GNU ld's --wrap, which Apple's ld64 does not have; the
# other five build and pass on macOS too.
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
add_executable(test_faults tests/test_faults.c)
target_link_libraries(test_faults PRIVATE tacky-omemo OpenSSL::Crypto
    ${LIBOMEMO_C_ARCHIVE} protobuf-c-runtime)
target_include_directories(test_faults PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include ${CMAKE_CURRENT_SOURCE_DIR}/src ${LIBOMEMO_DIR}/src)
target_link_options(test_faults PRIVATE
    -Wl,--wrap=malloc -Wl,--wrap=calloc -Wl,--wrap=realloc -Wl,--wrap=free
    -Wl,--wrap=reallocarray -Wl,--wrap=strdup -Wl,--wrap=strndup
    -Wl,--wrap=RAND_bytes)
add_test(NAME faults COMMAND test_faults)
endif()
endif()
