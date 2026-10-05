/*
 * crypto_faults.c - libcrypto failing on demand under tclcrypto, for
 * tests/test_tclcrypto_faults.tcl.
 *
 * tclcrypto.so links libcrypto statically, so nothing can stand in for it
 * at run time. The Makefile's `faults` target links the same tclcrypto.o a
 * second time, into $(OUTDIR)/faults/tclcrypto.so, with this file and
 * -Wl,--wrap for the three calls whose failure no input reaches -- RAND_bytes
 * (no entropy), EVP_CIPHER_CTX_new (an allocation refused) and EVP_Digest --
 * and each wrapper fails while the environment variable TCLCRYPTO_FAULT
 * names its function (a space-separated list; Tcl's env array is the
 * process environment), and otherwise calls the real one. Never part of the
 * tclcrypto.so that ships.
 */
#include <stdlib.h>
#include <string.h>

#include <openssl/evp.h>
#include <openssl/rand.h>

static int
failing(const char *fn)
{
    const char *spec = getenv("TCLCRYPTO_FAULT");
    size_t n = strlen(fn);
    const char *p;
    if (spec == NULL) return 0;
    for (p = spec; (p = strstr(p, fn)) != NULL; p += n) {
        if ((p == spec || p[-1] == ' ') && (p[n] == '\0' || p[n] == ' ')) return 1;
    }
    return 0;
}

int __real_RAND_bytes(unsigned char *buf, int num);
int __wrap_RAND_bytes(unsigned char *buf, int num);
int
__wrap_RAND_bytes(unsigned char *buf, int num)
{
    return failing("RAND_bytes") ? 0 : __real_RAND_bytes(buf, num);
}

EVP_CIPHER_CTX *__real_EVP_CIPHER_CTX_new(void);
EVP_CIPHER_CTX *__wrap_EVP_CIPHER_CTX_new(void);
EVP_CIPHER_CTX *
__wrap_EVP_CIPHER_CTX_new(void)
{
    return failing("EVP_CIPHER_CTX_new") ? NULL : __real_EVP_CIPHER_CTX_new();
}

int __real_EVP_Digest(const void *data, size_t count, unsigned char *md, unsigned int *size,
                      const EVP_MD *type, ENGINE *impl);
int __wrap_EVP_Digest(const void *data, size_t count, unsigned char *md, unsigned int *size,
                      const EVP_MD *type, ENGINE *impl);
int
__wrap_EVP_Digest(const void *data, size_t count, unsigned char *md, unsigned int *size,
                  const EVP_MD *type, ENGINE *impl)
{
    return failing("EVP_Digest") ? 0 : __real_EVP_Digest(data, count, md, size, type, impl);
}
