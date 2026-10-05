/*
 * tackykeyring.h - forwarder. The C ABI header is generated from the Rust
 * sources into native/tacky-core/include/tacky_ffi.h (`make headers` at the
 * repository root); this file only keeps the include path the extensions
 * were written against.
 *
 * Until the generated header carries the keyring calls, the prototypes of
 * docs/LOCALSTORE.md §3 are declared here under a guard, so the extension
 * compiles against either.
 */
#ifndef TACKYKEYRING_H
#define TACKYKEYRING_H

#include "../../native/tacky-core/include/tacky_ffi.h"

#ifndef TACKY_KEYRING_OK
#define TACKY_KEYRING_OK 0
#define TACKY_KEYRING_E_ARG 1
#define TACKY_KEYRING_E_IO 2
#define TACKY_KEYRING_E_WRONG_SECRET 3
#define TACKY_KEYRING_E_TAMPERED 4
#define TACKY_KEYRING_E_PANIC 5
/* method and json_in are UTF-8; on TACKY_KEYRING_OK *json_out is a malloc'd
 * NUL-terminated JSON document the caller frees with tacky_keyring_free;
 * on error the return is a code and tacky_keyring_last_error() names it. */
int  tacky_keyring_call(const char *method, const char *json_in, char **json_out);
void tacky_keyring_free(char *p);
const char *tacky_keyring_last_error(void);
#endif

#endif /* TACKYKEYRING_H */
