/*
 * fault_shim.c - failures on demand below the Tcl extensions, for their
 * suites' fault halves (ext/<name>/tests/test_<name>_faults.tcl).
 *
 * The core extension calls the FFI through the one shared
 * libtacky_core.so beside it (deps.mk: tackycore.so's RUNPATH), tackyomemo calls the
 * ratchet's ABI it links in and exports, tackyolm likewise tacky-olm's,
 * tackyotr tacky-otr's, tackymtproto tacky-mtproto's and tackymatrixrtc
 * tacky-matrixrtc's, and the profile
 * lock calls libc's
 * flock: dynamic calls, so a library preloaded ahead of all of them
 * (LD_PRELOAD) answers them first. This one passes every call through to the
 * real function (dlsym RTLD_NEXT) unless the environment variable
 * TACKY_FAULT names it:
 *
 *     TACKY_FAULT="tacky_net_tls_eof=2 flock=5 tacky_net_socket_new_via=0"
 *
 * a space-separated list of NAME=CODE; a named function returns CODE without
 * calling the real one -- or, for one that returns a pointer, NULL; for
 * flock, -1 with errno CODE; for tacky_keyring_seal with CODE 0, success and
 * no buffer. Three answer what no code alone can say: tacky_stream_poll
 * with a CODE of 100 or more answers, every other call, OK and an event of
 * kind CODE, which the core never sends (the real poll between);
 * tacky_net_socket_poll with CODE 100 answers OK and not done (a wake with
 * nothing), with a CODE above 100 OK and done, failed, of kind CODE - 100;
 * tacky_stream_binding with CODE N answers TACKY_STREAM_E_LENGTH and N to a
 * buffer shorter than N bytes, and to one long enough N bytes of 0x5a.
 * A suite sets and unsets ::env(TACKY_FAULT) around the one
 * command it drives (Tcl's env array is the process environment, so the
 * change is seen at once). What it reaches is what no real input reaches: a
 * panic caught at the boundary, a code the binding does not know, an
 * allocation the library refused, a lock the kernel could not take. Not
 * part of any build that ships: deps.mk builds it as $(FAULT_SHIM) for the
 * fault suites only.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>

#include "../../tacky-core/include/tacky_core.h"
#include "../../tacky-core/include/tacky_ffi.h"
#include "../../tacky-omemo/include/tacky_omemo.h"
#include "../../tacky-olm/include/tacky_olm.h"
#include "../../tacky-otr/include/tacky_otr.h"
#include "../../tacky-mtproto/include/tacky_mtproto.h"
#include "../../tacky-matrixrtc/include/tacky_matrixrtc.h"

/* 1 with *code set when TACKY_FAULT names `name`. */
static int
fault(const char *name, int *code)
{
    const char *spec = getenv("TACKY_FAULT");
    size_t n = strlen(name);
    const char *p;
    if (spec == NULL) return 0;
    for (p = spec; (p = strstr(p, name)) != NULL; p += n) {
        if ((p == spec || p[-1] == ' ') && p[n] == '=') {
            *code = atoi(p + n + 1);
            return 1;
        }
    }
    return 0;
}

/* The real function: libc's are next in the global scope, the FFI's are in
 * libtacky_core.so, the ratchet's in tackyomemo.so, Olm's in tackyolm.so,
 * OTR's in tackyotr.so, MTProto's in tackymtproto.so and MatrixRTC's in
 * tackymatrixrtc.so, which Tcl's `load`
 * brought in with RTLD_LOCAL (out of RTLD_NEXT's sight) and which are found
 * by their sonames. */
static void *
real_fn(const char *name)
{
    static const char *const libs[] = {"libtacky_core.so", "tackyomemo.so", "tackyolm.so", "tackyotr.so", "tackymtproto.so", "tackymatrixrtc.so"};
    void *f = dlsym(RTLD_NEXT, name);
    size_t i;
    for (i = 0; f == NULL && i < sizeof libs / sizeof libs[0]; i++) {
        void *lib = dlopen(libs[i], RTLD_LAZY | RTLD_NOLOAD);
        if (lib != NULL) f = dlsym(lib, name);
    }
    if (f == NULL) abort();
    return f;
}

#define REAL(fn) static __typeof__(fn) *real; if (!real) real = (__typeof__(fn) *) real_fn(#fn)

int
tacky_xml_parse(const uint8_t *text, size_t len, tacky_xml_doc_t **out)
{
    int code;
    REAL(tacky_xml_parse);
    if (fault(__func__, &code)) { *out = NULL; return code; }
    return real(text, len, out);
}

int
tacky_json_parse(const uint8_t *text, size_t len, tacky_json_doc_t **out)
{
    int code;
    REAL(tacky_json_parse);
    if (fault(__func__, &code)) { *out = NULL; return code; }
    return real(text, len, out);
}

tacky_stream_t *
tacky_stream_new(tacky_stream_wake_fn wake, void *ud)
{
    int code;
    REAL(tacky_stream_new);
    if (fault(__func__, &code)) return NULL;
    return real(wake, ud);
}

int
tacky_stream_poll(tacky_stream_t *s, tacky_stream_event_t *ev)
{
    int code;
    static int flip;
    REAL(tacky_stream_poll);
    if (fault(__func__, &code)) {
        if (code < 100) return code;
        flip = !flip;
        if (flip) {
            memset(ev, 0, sizeof *ev);
            ev->kind = code;
            return TACKY_STREAM_OK;
        }
    }
    return real(s, ev);
}

int
tacky_stream_connect(tacky_stream_t *s, const tacky_stream_config_t *cfg)
{
    int code;
    REAL(tacky_stream_connect);
    if (fault(__func__, &code)) return code;
    return real(s, cfg);
}

tacky_net_socket_t *
tacky_net_socket_new(tacky_str_t host, uint16_t port, uint32_t timeout_ms,
                      tacky_stream_wake_fn wake, void *ud)
{
    int code;
    REAL(tacky_net_socket_new);
    if (fault(__func__, &code)) return NULL;
    return real(host, port, timeout_ms, wake, ud);
}

/* What the core extension dials with since the proxy came (ext/core/net.c):
 * every connect, a proxy named or not, but a -remote one. */
tacky_net_socket_t *
tacky_net_socket_new_via(tacky_str_t host, uint16_t port, tacky_str_t proxy_host,
                          uint16_t proxy_port, tacky_str_t proxy_username,
                          tacky_str_t proxy_password, uint32_t timeout_ms,
                          tacky_stream_wake_fn wake, void *ud)
{
    int code;
    REAL(tacky_net_socket_new_via);
    if (fault(__func__, &code)) return NULL;
    return real(host, port, proxy_host, proxy_port, proxy_username, proxy_password,
                timeout_ms, wake, ud);
}

/* ext/core/net.c's connect -remote 1. */
tacky_net_socket_t *
tacky_net_socket_new_remote(tacky_str_t host, uint16_t port, uint32_t timeout_ms,
                             tacky_stream_wake_fn wake, void *ud)
{
    int code;
    REAL(tacky_net_socket_new_remote);
    if (fault(__func__, &code)) return NULL;
    return real(host, port, timeout_ms, wake, ud);
}

int
tacky_net_socket_poll(tacky_net_socket_t *h, tacky_net_socket_event_t *ev)
{
    int code;
    REAL(tacky_net_socket_poll);
    if (fault(__func__, &code)) {
        if (code < 100) return code;
        memset(ev, 0, sizeof *ev);
        ev->fd = -1;
        ev->done = code > 100;
        ev->kind = code - 100;
        return TACKY_NET_OK;
    }
    return real(h, ev);
}

int
tacky_stream_binding(tacky_stream_t *s, int type, uint8_t *out, size_t out_cap, size_t *out_len)
{
    int code;
    REAL(tacky_stream_binding);
    if (fault(__func__, &code)) {
        *out_len = (size_t) code;
        if (out_cap < (size_t) code) return TACKY_STREAM_E_LENGTH;
        memset(out, 0x5a, (size_t) code);
        return TACKY_STREAM_OK;
    }
    return real(s, type, out, out_cap, out_len);
}

int
tacky_net_socket_cancel(tacky_net_socket_t *h)
{
    int code;
    REAL(tacky_net_socket_cancel);
    if (fault(__func__, &code)) return code;
    return real(h);
}

int
tacky_keyring_exists(tacky_str_t path, int *exists)
{
    int code;
    REAL(tacky_keyring_exists);
    if (fault(__func__, &code)) return code;
    return real(path, exists);
}

int
tacky_keyring_seal(const uint8_t *key, const uint8_t *nonce, const uint8_t *aad, size_t aad_len,
                   const uint8_t *plain, size_t plain_len, uint8_t **out, size_t *out_len)
{
    int code;
    REAL(tacky_keyring_seal);
    if (fault(__func__, &code)) return code;
    return real(key, nonce, aad, aad_len, plain, plain_len, out, out_len);
}

int
tacky_keyring_random(uint8_t *out, size_t n)
{
    int code;
    REAL(tacky_keyring_random);
    if (fault(__func__, &code)) return code;
    return real(out, n);
}

int
flock(int fd, int op)
{
    int code;
    REAL(flock);
    if (fault(__func__, &code)) { errno = code; return -1; }
    return real(fd, op);
}

int
tacky_net_tls_new_trusting(const char *server_name, const char *ca_file,
                       const tacky_trust_override_t *overrides, size_t n_overrides, tacky_net_tls_t **out)
{
    int code;
    REAL(tacky_net_tls_new_trusting);
    if (fault(__func__, &code)) return code;
    return real(server_name, ca_file, overrides, n_overrides, out);
}

int
tacky_net_tls_write(tacky_net_tls_t *t, const uint8_t *plain, size_t len)
{
    int code;
    REAL(tacky_net_tls_write);
    if (fault(__func__, &code)) return code;
    return real(t, plain, len);
}

int
tacky_net_tls_read(tacky_net_tls_t *t, uint8_t *buf, size_t cap, size_t *got)
{
    int code;
    REAL(tacky_net_tls_read);
    if (fault(__func__, &code)) return code;
    return real(t, buf, cap, got);
}

int
tacky_net_tls_eof(tacky_net_tls_t *t)
{
    int code;
    REAL(tacky_net_tls_eof);
    if (fault(__func__, &code)) return code;
    return real(t);
}

int
tacky_omemo_store_new(tacky_omemo_store_t **out)
{
    int code;
    REAL(tacky_omemo_store_new);
    if (fault(__func__, &code)) return code;
    return real(out);
}

int
tacky_omemo_session_remote_identity(const tacky_omemo_session_t *session, uint8_t out[32])
{
    int code;
    REAL(tacky_omemo_session_remote_identity);
    if (fault(__func__, &code)) return code;
    return real(session, out);
}

int
tacky_omemo_payload_seal_v2(const uint8_t *plaintext, size_t len, uint8_t key_material[48],
                              uint8_t *out, size_t out_cap, size_t *out_len)
{
    int code;
    REAL(tacky_omemo_payload_seal_v2);
    if (fault(__func__, &code)) return code;
    return real(plaintext, len, key_material, out, out_cap, out_len);
}

int
tacky_omemo_session_profile(const tacky_omemo_session_t *session, int *out)
{
    int code;
    REAL(tacky_omemo_session_profile);
    if (fault(__func__, &code)) return code;
    return real(session, out);
}

int
tacky_omemo_payload_seal(const uint8_t *plaintext, size_t len, uint8_t iv[12], uint8_t key_material[32],
                           uint8_t *out, size_t out_cap, size_t *out_len)
{
    int code;
    REAL(tacky_omemo_payload_seal);
    if (fault(__func__, &code)) return code;
    return real(plaintext, len, iv, key_material, out, out_cap, out_len);
}

int
tacky_olm_account_new(tacky_olm_account_t **out)
{
    int code;
    REAL(tacky_olm_account_new);
    if (fault(__func__, &code)) return code;
    return real(out);
}

int
tacky_olm_account_ed25519(const tacky_olm_account_t *a, char out[43])
{
    int code;
    REAL(tacky_olm_account_ed25519);
    if (fault(__func__, &code)) return code;
    return real(a, out);
}

int
tacky_olm_group_session_key(const tacky_olm_group_t *g, uint8_t *out, size_t cap, size_t *len)
{
    int code;
    REAL(tacky_olm_group_session_key);
    if (fault(__func__, &code)) return code;
    return real(g, out, cap, len);
}

int
tacky_olm_session_encrypt(tacky_olm_session_t *s, const uint8_t *plain, size_t n, int *type,
                          uint8_t *out, size_t cap, size_t *len)
{
    int code;
    REAL(tacky_olm_session_encrypt);
    if (fault(__func__, &code)) return code;
    return real(s, plain, n, type, out, cap, len);
}

int
tacky_olm_sas_bytes(const tacky_olm_sas_t *s, const uint8_t *info, size_t n, uint8_t out[6])
{
    int code;
    REAL(tacky_olm_sas_bytes);
    if (fault(__func__, &code)) return code;
    return real(s, info, n, out);
}

int
tacky_olm_keypair_new(tacky_olm_keypair_t **out)
{
    int code;
    REAL(tacky_olm_keypair_new);
    if (fault(__func__, &code)) return code;
    return real(out);
}

int
tacky_otr_dh_new(tacky_otr_dh_t **out)
{
    int code;
    REAL(tacky_otr_dh_new);
    if (fault(__func__, &code)) return code;
    return real(out);
}

int
tacky_otr_dsa_generate(tacky_otr_dsa_t **out)
{
    int code;
    REAL(tacky_otr_dsa_generate);
    if (fault(__func__, &code)) return code;
    return real(out);
}

int
tacky_mtproto_dh_check(const uint8_t p[256], int32_t g, const uint8_t *peer, size_t peer_len)
{
    int code;
    REAL(tacky_mtproto_dh_check);
    if (fault(__func__, &code)) return code;
    return real(p, g, peer, peer_len);
}

int
tacky_mtproto_open(const uint8_t key[256], int32_t x, const uint8_t msg_key[16], const uint8_t *ct,
                   size_t ct_len, uint8_t *out, size_t out_cap, size_t *out_len)
{
    int code;
    REAL(tacky_mtproto_open);
    if (fault(__func__, &code)) return code;
    return real(key, x, msg_key, ct, ct_len, out, out_cap, out_len);
}

int
tacky_matrixrtc_session_new(const char *sdk, const char *version, int auto_subscribe,
                            tacky_matrixrtc_session_t **out)
{
    int code;
    REAL(tacky_matrixrtc_session_new);
    if (fault(__func__, &code)) return code;
    return real(sdk, version, auto_subscribe, out);
}

int
tacky_matrixrtc_session_next_event(tacky_matrixrtc_session_t *s, uint8_t *out, size_t cap, size_t *len)
{
    int code;
    REAL(tacky_matrixrtc_session_next_event);
    if (fault(__func__, &code)) return code;
    return real(s, out, cap, len);
}

int
tacky_matrixrtc_cryptor_encrypt(tacky_matrixrtc_cryptor_t *c, int codec, int keyframe, uint32_t ssrc,
                                uint32_t ts, const uint8_t *data, size_t n, uint8_t *out, size_t cap,
                                size_t *len)
{
    int code;
    REAL(tacky_matrixrtc_cryptor_encrypt);
    if (fault(__func__, &code)) return code;
    return real(c, codec, keyframe, ssrc, ts, data, n, out, cap, len);
}

int
tacky_matrixrtc_policy_current_index(tacky_matrixrtc_policy_t *p)
{
    int code;
    REAL(tacky_matrixrtc_policy_current_index);
    if (fault(__func__, &code)) return code;
    return real(p);
}
