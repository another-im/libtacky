/* libFuzzer's entry point over one Rust fuzz target (fuzz.mk): the crates'
 * fuzz/ staticlibs export `tacky_fuzz_<target>(data, len)`, and this file,
 * compiled with -DFUZZ_TARGET=tacky_fuzz_<target>, names that one as
 * LLVMFuzzerTestOneInput. One staticlib per binary: two would carry two
 * Rust standard libraries. */
#include <stddef.h>
#include <stdint.h>

#ifndef FUZZ_TARGET
#error "FUZZ_TARGET names the tacky_fuzz_* function"
#endif

int FUZZ_TARGET(const uint8_t *data, size_t len);

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t len);
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t len)
{
    return FUZZ_TARGET(data, len);
}
