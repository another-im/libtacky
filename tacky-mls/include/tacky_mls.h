/*
 * tacky_mls.h - the C ABI of tacky-mls: Messaging Layer Security (RFC 9420)
 * over OpenMLS. One call, by name; the operations and what each takes and
 * answers are listed in ext/mls/mls.c and src/ffi.rs.
 */
#ifndef TACKY_MLS_H
#define TACKY_MLS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    const uint8_t *ptr;
    size_t len;
} TackyMlsBytes;

/* Do `op` with argc byte-string arguments. 0: *out holds the result's items,
 * each a 4-byte big-endian length and that many bytes. 1: *out holds one
 * item, why it failed. 2: the call could not be read, *out is untouched.
 * Free *out with tacky_mls_free. */
int tacky_mls_call(const char *op, const TackyMlsBytes *argv, size_t argc, uint8_t **out, size_t *out_len);

void tacky_mls_free(uint8_t *ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif
