/*
 * crypto.c - the Tcl 9 binding of tacky-crypto (tacky-crypto,
 * include/tacky_crypto.h): bytes-in, bytes-out crypto calls as the package
 * `tacky::crypto`, the calls tackycrypto.c had over LibreSSL's libcrypto,
 * word for word; until 2026-10-07 the package `tackycrypto`, its commands
 * ::tackycrypto::* and its errorcode {ATCL tackycrypto ...}.
 *
 *   tacky::crypto::generate_keypair            -> {privKeyBytes pubKeyBytes}
 *       A fresh X25519 keypair, 32 raw bytes each. The private half is the
 *       raw scalar (clamped at use, not here), so a key stored by an earlier
 *       implementation of the same call loads unchanged.
 *   tacky::crypto::box_seal LABEL PUB PLAIN     -> envelopeBytes
 *   tacky::crypto::box_open LABEL PRIV ENVELOPE -> plaintextBytes
 *       An envelope sealed to an X25519 public key:
 *
 *         version(1) || ephemeral X25519 public key(32) || nonce(12)
 *           || AES-256-GCM tag(16) || ciphertext
 *
 *       (the tag before the ciphertext). Key agreement X25519, refused when
 *       the shared secret is all zero; KDF HKDF-SHA256 with a salt of 32
 *       zero bytes and 32 bytes out; AEAD AES-256-GCM with LABEL (1 to 255
 *       bytes) as the AAD, so one purpose's envelope never opens as
 *       another's (a push summary's is "apush-v2"). The HKDF info is what
 *       the version byte says:
 *
 *         version 2  LABEL || ephemeral public key || recipient public key
 *         version 1  LABEL alone
 *
 *       box_seal writes version 2 since 2026-10-07 (review of tacky-crypto,
 *       S1): with both public keys in the key derivation, an envelope is
 *       the one encoding of its contents, as HPKE's key schedule makes it.
 *       Version 1 bound neither, and X25519 maps several encodings of the
 *       ephemeral key to one shared secret (bit 255 is ignored, u and u + p
 *       are the same point, and P + T for a point T of low order agrees as
 *       P does), so one version 1 envelope had a handful of twins that
 *       opened to the same plaintext. box_open still reads version 1:
 *       the push server seals it, and drafts' wrapped keys sealed before
 *       the change sit in the account's PEP nodes. It refuses an ephemeral
 *       key that is not the canonical encoding of a u below p, in either
 *       version, which removes the first two kinds of twin from version 1;
 *       only version 2 removes the third. box_seal draws a fresh ephemeral
 *       key and nonce.
 *   tacky::crypto::aead_seal KEY IV AAD PLAIN   -> ciphertext || tag(16)
 *   tacky::crypto::aead_open KEY IV AAD SEALED  -> plaintextBytes
 *       AES-GCM, AES-128 or AES-256 by KEY's length (16 or 32 bytes), under
 *       a 12-byte IV or the 16-byte one older OMEMO clients and XEP-0454
 *       files carry; the tag after the ciphertext; AAD may be empty.
 *       aead_seal takes the IV it is given: never using one twice under a
 *       key is the caller's duty (GCM under a repeated IV gives the key's
 *       authentication away), so a caller draws a fresh one with `random`
 *       for each seal, or a fresh key.
 *   tacky::crypto::aead_seal_file KEY IV IN OUT  -> ""
 *   tacky::crypto::aead_open_file KEY IV IN ?OUT? ?ALGOS? -> "" or {ALGO digestBytes ...}
 *       The same AES-GCM over files, a piece at a time and never the file
 *       in memory (an attachment of hundreds of megabytes): seal writes
 *       IN's ciphertext and the tag after it to OUT; open reads IN as
 *       ciphertext || tag, writes the plaintext to OUT (none with no OUT or
 *       "": the tag only checked) and, with ALGOS a list of `digest`'s hash
 *       functions, answers the plaintext's digest under each, taken in the
 *       same pass; it fails with "authentication failed" when
 *       the tag does not verify -- OUT then holds plaintext that is not to
 *       be trusted, which the caller removes (it writes to a .part). No AAD.
 *       The IV is the caller's to keep fresh, as for aead_seal.
 *   tacky::crypto::aes_ctr KEY IV BYTES        -> BYTES
 *       AES-CTR, AES-128 or AES-256 by KEY's length (16 or 32 bytes), the
 *       16-byte IV the initial counter block (a big-endian 128-bit counter,
 *       as Matrix's EncryptedFile and SP 800-38A have it), any length in and
 *       the same length out: the one call encrypts and decrypts. No
 *       integrity: the caller checks a hash or a MAC over the ciphertext,
 *       and never counts twice through one key and IV.
 *   tacky::crypto::aes_cbc_encrypt KEY IV PLAIN  -> ciphertext
 *   tacky::crypto::aes_cbc_decrypt KEY IV CIPHER -> plaintext
 *       AES-CBC with PKCS #7 padding (XEP-0448's aes-256-cbc-pkcs7),
 *       AES-128 or AES-256 by KEY's length, a 16-byte IV. A ciphertext that
 *       is no whole number of blocks or whose padding fails is a CRYPTO
 *       error. No integrity: the caller checks a hash of the plaintext.
 *   tacky::crypto::random N                     -> N random bytes (1 to 65536)
 *   tacky::crypto::hashcash_solve PREFIX SUFFIX ?START? ?MAX? -> counter
 *       XEP-0158's SHA-256 hashcash (mod_register_pow): the first counter
 *       from START (0) within MAX tries (1000000) whose lowercase hex
 *       SHA-256 of <PREFIX><counter> (the counter in decimal) ends with
 *       SUFFIX (1 to 64 hex digits). Out of tries is an error with the name
 *       NOTFOUND, so a caller can go on from START+MAX and keep its event
 *       loop turning between slices.
 *   tacky::crypto::digest ALGO BYTES            -> digestBytes
 *   tacky::crypto::digest_file ALGO PATH        -> digestBytes
 *       The same over a file's bytes, read in 64 KiB pieces, so a large
 *       file is never held in memory whole.
 *       A hash function by its text name: XEP-0300's sha-256, sha-512,
 *       sha3-256, sha3-512, blake2b-256 and blake2b-512 (its MUST and
 *       SHOULD functions; BLAKE2b since 1.3.0), and sha-1, which
 *       SCRAM-SHA-1's StoredKey and the XEP-0114 handshake need.
 *       Another name is an ARG error, so a caller can ask `digest` itself
 *       which names this build knows.
 *   tacky::crypto::hmac ALGO KEY BYTES          -> tagBytes
 *       HMAC (RFC 2104) under a KEY of any length, ALGO one of digest's
 *       names (sha-1 among them).
 *   tacky::crypto::pbkdf2 ALGO PASSWORD SALT ROUNDS LENGTH -> keyBytes
 *       PBKDF2-HMAC (RFC 8018), ALGO as for hmac, ROUNDS 1 to 4294967295,
 *       LENGTH 1 to 65536 bytes out. PASSWORD and SALT are bytes: a caller
 *       encodes a password (to UTF-8, after SASLprep for SCRAM) first.
 *   tacky::crypto::x25519 SECRET PUBLIC         -> sharedBytes
 *       The X25519 shared secret (RFC 7748) of a 32-byte secret (a
 *       generate_keypair private half) and another side's 32-byte public
 *       key, 32 bytes; an all-zero result (a low-order public key) is the
 *       CRYPTO error "key agreement failed", never a key. For a key
 *       agreement of the caller's own (the history transfer's code, since
 *       1.3.0); box_seal and box_open do theirs inside.
 *   tacky::crypto::hkdf SALT IKM INFO LENGTH    -> keyBytes
 *       HKDF-SHA256 (RFC 5869) of IKM under SALT (empty: the RFC's 32 zero
 *       bytes) and INFO, LENGTH 1 to 8160 bytes out (255 * 32). Since 1.3.0.
 *   tacky::crypto::equal A B                    -> 1 or 0
 *       Whether two byte strings are equal, in time that depends on their
 *       lengths alone: for comparing a MAC or a server signature.
 *
 * No state and no JSON: the Tcl byte array is the whole marshalling layer.
 *
 * Errors raise with -errorcode {TACKY tacky::crypto <code> <NAME>}, NAME one
 * of ARG (1), CRYPTO (2) and NOTFOUND (3). An AEAD failure never says which
 * check failed. INTERNAL (4) was the OTR and MTProto commands' until 1.3,
 * when they left for the packages tacky::otr (ext/otr) and tacky::mtproto
 * (ext/mtproto) with their crates, tacky-otr and tacky-mtproto.
 *
 * Its errorcode is part of what push.tcl reports. Built with -DUSE_TCL_STUBS against the
 * Tcl 9 stub library and libtacky_crypto.a (deps.mk); an embedder that links
 * it statically compiles it without the define and registers
 * Tackycrypto_Init.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "../common.h"
#include "tacky_crypto.h"

#define PKG "tacky::crypto"
#define PKG_VERSION "0.2"

#define TACKYCRYPTO_E_ARG      1
#define TACKYCRYPTO_E_CRYPTO   2
#define TACKYCRYPTO_E_NOTFOUND 3

/* The envelope's versions (the header comment): box_seal writes the
 * newest, box_open reads both. */
#define ENV_VERSION_1 1
#define ENV_VERSION   2
#define KEY_LEN       32
#define NONCE_LEN     12
#define TAG_LEN       16
#define HEADER_LEN    (1 + KEY_LEN + NONCE_LEN + TAG_LEN)
#define LABEL_MAX     255
#define BYTES_MAX     65536

/* ---- the helpers every command uses --------------------------------------- */

static int
fail(Tcl_Interp *interp, int code, const char *msg)
{
    static const char *names[] = { "OK", "ARG", "CRYPTO", "NOTFOUND", "INTERNAL" };
    return atcl_error(interp, PKG, code, names[code], msg);
}

/* A buffer of n bytes for a result, wiped before it is freed: everything
 * that passes through one here is a key or a plaintext. One byte more, so
 * an empty result still has a buffer to point at. */
static unsigned char *
scratch(size_t n)
{
    return (unsigned char *) Tcl_Alloc(n + 1);
}

static void
scratch_free(unsigned char *p, size_t n)
{
    tacky_crypto_memzero(p, n + 1);
    Tcl_Free((char *) p);
}

/* ---- generate_keypair ----------------------------------------------------- */

static int
GenerateKeypairCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    unsigned char priv[KEY_LEN], pub[KEY_LEN];
    Tcl_Obj *pair;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if (tacky_crypto_random(priv, sizeof priv) != 0 || tacky_crypto_x25519_public(priv, pub) != 0) {
        tacky_crypto_memzero(priv, sizeof priv);
        return fail(interp, TACKYCRYPTO_E_CRYPTO, "key generation failed");
    }
    pair = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, pair, atcl_new_bytes(priv, sizeof priv));
    Tcl_ListObjAppendElement(NULL, pair, atcl_new_bytes(pub, sizeof pub));
    tacky_crypto_memzero(priv, sizeof priv);
    Tcl_SetObjResult(interp, pair);
    return TCL_OK;
}

/* ---- the envelope --------------------------------------------------------- */

/* 1 when the 32 bytes are an X25519 u in its canonical encoding: below
 * p = 2^255 - 19, so bit 255 clear as well. RFC 7748 has a receiver mask
 * bit 255 and reduce u, which is what lets several encodings name one
 * point; an envelope's ephemeral key is made by X25519 itself, which only
 * ever writes the canonical one, so another is a re-encoding and refused.
 * Not secret: the key is on the wire. */
static int
canonical_u(const unsigned char *u)
{
    int i;
    if (u[31] & 0x80) return 0;
    if (u[31] != 0x7f) return 1;
    for (i = 30; i >= 1; i--) {
        if (u[i] != 0xff) return 1;
    }
    return u[0] < 0xed;
}

/* The envelope's AES key: X25519(mine, theirs), refused when all zero (a
 * low-order public key), then HKDF-SHA256 under 32 zero bytes of salt with
 * the info the version names (the header comment): the label, then for
 * version 2 the ephemeral and the recipient's public keys. 1 on success. */
static int
envelope_key(int version, const unsigned char *mine, const unsigned char *theirs,
             const unsigned char *label, size_t labelLen,
             const unsigned char *ephPub, const unsigned char *recipientPub,
             unsigned char *key)
{
    static const unsigned char salt[32];
    unsigned char shared[KEY_LEN];
    unsigned char info[LABEL_MAX + 2 * KEY_LEN];
    size_t infoLen = labelLen;
    int ok;
    memcpy(info, label, labelLen);
    if (version == ENV_VERSION) {
        memcpy(info + infoLen, ephPub, KEY_LEN);
        memcpy(info + infoLen + KEY_LEN, recipientPub, KEY_LEN);
        infoLen += 2 * KEY_LEN;
    }
    ok = tacky_crypto_x25519(mine, theirs, shared) == 0
        && tacky_crypto_hkdf_sha256(salt, sizeof salt, shared, sizeof shared,
                                    info, infoLen, key, KEY_LEN) == 0;
    tacky_crypto_memzero(shared, sizeof shared);
    return ok;
}

/* Opens one envelope under LABEL; the result is the plaintext, or an error
 * in the interpreter. */
static int
box_open(Tcl_Interp *interp, const unsigned char *label, size_t labelLen,
         Tcl_Obj *privObj, Tcl_Obj *envObj)
{
    const unsigned char *priv, *env;
    Tcl_Size privLen, envLen;
    unsigned char key[KEY_LEN], myPub[KEY_LEN];
    unsigned char *sealed, *pt;
    size_t ctLen, ptLen = 0;
    int ok;
    char msg[64];

    if ((priv = atcl_bytes(interp, privObj, &privLen)) == NULL) return TCL_ERROR;
    if ((env = atcl_bytes(interp, envObj, &envLen)) == NULL) return TCL_ERROR;
    if (envLen < HEADER_LEN) {
        return fail(interp, TACKYCRYPTO_E_ARG, "envelope shorter than its fixed header");
    }
    if (env[0] != ENV_VERSION && env[0] != ENV_VERSION_1) {
        snprintf(msg, sizeof msg, "unsupported envelope version %u", (unsigned) env[0]);
        return fail(interp, TACKYCRYPTO_E_ARG, msg);
    }
    if (privLen != KEY_LEN) return fail(interp, TACKYCRYPTO_E_ARG, "invalid private key");
    if (!canonical_u(env + 1)) {
        return fail(interp, TACKYCRYPTO_E_CRYPTO, "the ephemeral key is not canonical");
    }
    /* Version 2's info names the recipient's public key: ours. */
    if (tacky_crypto_x25519_public(priv, myPub) != 0
        || !envelope_key(env[0], priv, env + 1, label, labelLen, env + 1, myPub, key)) {
        return fail(interp, TACKYCRYPTO_E_CRYPTO, "key agreement failed");
    }
    /* tacky-crypto takes the tag after the ciphertext; the envelope carries
     * it before. */
    ctLen = (size_t) envLen - HEADER_LEN;
    sealed = scratch(ctLen + TAG_LEN);
    memcpy(sealed, env + HEADER_LEN, ctLen);
    memcpy(sealed + ctLen, env + 1 + KEY_LEN + NONCE_LEN, TAG_LEN);
    pt = scratch(ctLen);
    ok = tacky_crypto_aes_gcm_open(key, KEY_LEN, env + 1 + KEY_LEN, NONCE_LEN, label, labelLen,
                                   sealed, ctLen + TAG_LEN, pt, ctLen, &ptLen) == 0;
    tacky_crypto_memzero(key, sizeof key);
    Tcl_Free((char *) sealed);
    if (ok) Tcl_SetObjResult(interp, atcl_new_bytes(pt, ptLen));
    scratch_free(pt, ctLen);
    return ok ? TCL_OK : fail(interp, TACKYCRYPTO_E_CRYPTO, "envelope authentication failed");
}

/* A label from a Tcl value: 1 to LABEL_MAX bytes. */
static const unsigned char *
get_label(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_Size *len)
{
    const unsigned char *label = atcl_bytes(interp, obj, len);
    if (label == NULL) return NULL;
    if (*len < 1 || *len > LABEL_MAX) {
        fail(interp, TACKYCRYPTO_E_ARG, "the label is 1 to 255 bytes");
        return NULL;
    }
    return label;
}

static int
BoxOpenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *label;
    Tcl_Size labelLen;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "label privKey envelope");
    if ((label = get_label(interp, objv[1], &labelLen)) == NULL) return TCL_ERROR;
    return box_open(interp, label, (size_t) labelLen, objv[2], objv[3]);
}

static int
BoxSealCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *label, *pub, *pt;
    Tcl_Size labelLen, pubLen, ptLen;
    unsigned char ephPriv[KEY_LEN], key[KEY_LEN];
    unsigned char *env, *sealed;
    size_t envLen, sealedLen = 0;
    int ok;
    (void) cd;

    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "label pubKey plaintext");
    if ((label = get_label(interp, objv[1], &labelLen)) == NULL) return TCL_ERROR;
    if ((pub = atcl_bytes(interp, objv[2], &pubLen)) == NULL) return TCL_ERROR;
    if ((pt = atcl_bytes(interp, objv[3], &ptLen)) == NULL) return TCL_ERROR;
    if (pubLen != KEY_LEN) return fail(interp, TACKYCRYPTO_E_ARG, "invalid public key");
    if (ptLen > INT32_MAX - HEADER_LEN) return fail(interp, TACKYCRYPTO_E_ARG, "plaintext too long");

    envLen = (size_t) ptLen + HEADER_LEN;
    env = (unsigned char *) Tcl_Alloc(envLen);
    env[0] = ENV_VERSION;
    if (tacky_crypto_random(ephPriv, sizeof ephPriv) != 0
        || tacky_crypto_random(env + 1 + KEY_LEN, NONCE_LEN) != 0) {
        tacky_crypto_memzero(ephPriv, sizeof ephPriv);
        Tcl_Free((char *) env);
        return fail(interp, TACKYCRYPTO_E_CRYPTO, "key generation failed");
    }
    ok = tacky_crypto_x25519_public(ephPriv, env + 1) == 0
         && envelope_key(ENV_VERSION, ephPriv, pub, label, (size_t) labelLen, env + 1, pub, key);
    tacky_crypto_memzero(ephPriv, sizeof ephPriv);
    if (!ok) {
        Tcl_Free((char *) env);
        return fail(interp, TACKYCRYPTO_E_CRYPTO, "key agreement failed");
    }
    sealed = (unsigned char *) Tcl_Alloc((size_t) ptLen + TAG_LEN);
    ok = tacky_crypto_aes_gcm_seal(key, KEY_LEN, env + 1 + KEY_LEN, NONCE_LEN, label, (size_t) labelLen,
                                   pt, (size_t) ptLen, sealed, (size_t) ptLen + TAG_LEN, &sealedLen) == 0;
    tacky_crypto_memzero(key, sizeof key);
    if (ok) {
        /* The tag goes before the ciphertext in the envelope. */
        memcpy(env + 1 + KEY_LEN + NONCE_LEN, sealed + ptLen, TAG_LEN);
        memcpy(env + HEADER_LEN, sealed, (size_t) ptLen);
        Tcl_SetObjResult(interp, atcl_new_bytes(env, envLen));
    }
    Tcl_Free((char *) sealed);
    Tcl_Free((char *) env);
    return ok ? TCL_OK : fail(interp, TACKYCRYPTO_E_CRYPTO, "sealing failed");
}

/* ---- aead_seal, aead_open ------------------------------------------------- */

/* The IV is the caller's: nothing here checks it was not used before under
 * the same key (see the header comment). */

static int
AeadCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    int encrypt = cd != NULL;
    const unsigned char *key, *iv, *aad, *in;
    Tcl_Size keyLen, ivLen, aadLen, inLen;
    size_t cap, outLen = 0;
    unsigned char *out;
    int ok;

    if (objc != 5) {
        return atcl_wrong_args(interp, 1, objv, encrypt ? "key iv aad plaintext" : "key iv aad sealed");
    }
    if ((key = atcl_bytes(interp, objv[1], &keyLen)) == NULL) return TCL_ERROR;
    if ((iv = atcl_bytes(interp, objv[2], &ivLen)) == NULL) return TCL_ERROR;
    if ((aad = atcl_bytes(interp, objv[3], &aadLen)) == NULL) return TCL_ERROR;
    if ((in = atcl_bytes(interp, objv[4], &inLen)) == NULL) return TCL_ERROR;
    if (keyLen != 16 && keyLen != 32) return fail(interp, TACKYCRYPTO_E_ARG, "the key is 16 or 32 bytes");
    if (ivLen != 12 && ivLen != 16) return fail(interp, TACKYCRYPTO_E_ARG, "the iv is 12 or 16 bytes");
    if (inLen > INT32_MAX - TAG_LEN) return fail(interp, TACKYCRYPTO_E_ARG, "input too long");
    if (!encrypt && inLen < TAG_LEN) {
        return fail(interp, TACKYCRYPTO_E_ARG, "sealed data shorter than its tag");
    }
    cap = encrypt ? (size_t) inLen + TAG_LEN : (size_t) inLen - TAG_LEN;
    out = scratch(cap);
    ok = (encrypt ? tacky_crypto_aes_gcm_seal : tacky_crypto_aes_gcm_open)(
             key, (size_t) keyLen, iv, (size_t) ivLen, aad, (size_t) aadLen, in, (size_t) inLen,
             out, cap, &outLen) == 0;
    if (ok) Tcl_SetObjResult(interp, atcl_new_bytes(out, outLen));
    scratch_free(out, cap);
    return ok ? TCL_OK
              : fail(interp, TACKYCRYPTO_E_CRYPTO, encrypt ? "sealing failed" : "authentication failed");
}

/* ---- aead_seal_file, aead_open_file ------------------------------------------ */

#define AEAD_FILE_CHUNK (1024 * 1024)
#define DIGESTS_MAX 8

static int hash_named(Tcl_Obj *obj);

/* Write `len` bytes of `buf` to `out` (when there is one); 0, or -1 with the
 * error in the interpreter. */
static int
aead_file_write(Tcl_Interp *interp, Tcl_Channel out, const unsigned char *buf, Tcl_Size len)
{
    if (out == NULL || len == 0) return 0;
    if (Tcl_Write(out, (const char *) buf, len) != len) {
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("writing: %s", Tcl_PosixError(interp)));
        return -1;
    }
    return 0;
}

static int
AeadFileCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    int seal = cd != NULL;
    const unsigned char *key, *iv;
    Tcl_Size keyLen, ivLen, n, held = 0;
    Tcl_Channel in = NULL, out = NULL;
    tacky_crypto_gcm_stream_t *gcm = NULL;
    unsigned char *buf = NULL, tag[TAG_LEN];
    int rc = TCL_ERROR, i;
    tacky_crypto_digest_t *digest[DIGESTS_MAX] = {NULL};
    int hash[DIGESTS_MAX];
    Tcl_Obj **algos = NULL, *result = NULL;
    Tcl_Size nAlgos = 0, d;

    if (seal ? objc != 5 : (objc < 4 || objc > 6)) {
        return atcl_wrong_args(interp, 1, objv, seal ? "key iv in out" : "key iv in ?out? ?algos?");
    }
    if (objc == 6 && Tcl_ListObjGetElements(interp, objv[5], &nAlgos, &algos) != TCL_OK) return TCL_ERROR;
    if (nAlgos > DIGESTS_MAX) return fail(interp, TACKYCRYPTO_E_ARG, "too many hash functions");
    for (d = 0; d < nAlgos; d++) {
        if ((hash[d] = hash_named(algos[d])) == 0) {
            return fail(interp, TACKYCRYPTO_E_ARG, "unknown hash function");
        }
    }
    if ((key = atcl_bytes(interp, objv[1], &keyLen)) == NULL) return TCL_ERROR;
    if ((iv = atcl_bytes(interp, objv[2], &ivLen)) == NULL) return TCL_ERROR;
    if (keyLen != 16 && keyLen != 32) return fail(interp, TACKYCRYPTO_E_ARG, "the key is 16 or 32 bytes");
    if (ivLen != 12 && ivLen != 16) return fail(interp, TACKYCRYPTO_E_ARG, "the iv is 12 or 16 bytes");
    if ((in = Tcl_FSOpenFileChannel(interp, objv[3], "rb", 0)) == NULL) return TCL_ERROR;
    if (objc >= 5 && (seal || Tcl_GetString(objv[4])[0] != '\0')
        && (out = Tcl_FSOpenFileChannel(interp, objv[4], "wb", 0666)) == NULL) goto done;
    for (d = 0; d < nAlgos; d++) {
        if ((digest[d] = tacky_crypto_digest_new(hash[d])) == NULL) {
            fail(interp, TACKYCRYPTO_E_CRYPTO, "digest failed");
            goto done;
        }
    }
    if ((gcm = tacky_crypto_gcm_stream_new(key, (size_t) keyLen, iv, (size_t) ivLen, seal)) == NULL) {
        fail(interp, TACKYCRYPTO_E_CRYPTO, "cipher setup failed");
        goto done;
    }
    /* Opening keeps the last TAG_LEN bytes read back: they are the tag
     * once the input ends, ciphertext if more comes. */
    buf = (unsigned char *) Tcl_Alloc(AEAD_FILE_CHUNK + TAG_LEN);
    for (;;) {
        Tcl_Size total, work;
        n = Tcl_Read(in, (char *) buf + held, AEAD_FILE_CHUNK);
        if (n < 0) {
            Tcl_SetObjResult(interp, Tcl_ObjPrintf("reading \"%s\": %s", Tcl_GetString(objv[3]), Tcl_PosixError(interp)));
            goto done;
        }
        if (n == 0) break;
        total = held + n;
        work = seal ? total : (total > TAG_LEN ? total - TAG_LEN : 0);
        if (work > 0) {
            if (tacky_crypto_gcm_stream_update(gcm, buf, (size_t) work) != 0) {
                fail(interp, TACKYCRYPTO_E_CRYPTO, "cipher failed");
                goto done;
            }
            if (aead_file_write(interp, out, buf, work) != 0) goto done;
            for (d = 0; d < nAlgos; d++) tacky_crypto_digest_update(digest[d], buf, (size_t) work);
            memmove(buf, buf + work, (size_t) (total - work));
        }
        held = total - work;
    }
    if (!seal && held < TAG_LEN) {
        fail(interp, TACKYCRYPTO_E_ARG, "sealed data shorter than its tag");
        goto done;
    }
    i = tacky_crypto_gcm_stream_tag(gcm, tag);
    gcm = NULL;
    if (i != 0) {
        fail(interp, TACKYCRYPTO_E_CRYPTO, "cipher failed");
        goto done;
    }
    if (seal) {
        if (aead_file_write(interp, out, tag, TAG_LEN) != 0) goto done;
    } else {
        if (!tacky_crypto_ct_eq(tag, TAG_LEN, buf, TAG_LEN)) {
            fail(interp, TACKYCRYPTO_E_CRYPTO, "authentication failed");
            goto done;
        }
    }
    /* Only now, the tag verified, are the digests anyone's to have. */
    if (nAlgos > 0) {
        result = Tcl_NewListObj(0, NULL);
        for (d = 0; d < nAlgos; d++) {
            unsigned char sum[64];
            tacky_crypto_digest_t *ctx = digest[d];
            digest[d] = NULL;
            if (tacky_crypto_digest_finish(ctx, sum, tacky_crypto_hash_len(hash[d])) != 0) {
                fail(interp, TACKYCRYPTO_E_CRYPTO, "digest failed");
                goto done;
            }
            Tcl_ListObjAppendElement(NULL, result, algos[d]);
            Tcl_ListObjAppendElement(NULL, result, atcl_new_bytes(sum, tacky_crypto_hash_len(hash[d])));
        }
    }
    if (out != NULL) {
        Tcl_Channel c = out;
        out = NULL;
        if (Tcl_Close(interp, c) != TCL_OK) goto done;
    }
    Tcl_ResetResult(interp);
    if (result != NULL) {
        Tcl_SetObjResult(interp, result);
        result = NULL;
    }
    rc = TCL_OK;
done:
    if (result != NULL) Tcl_BounceRefCount(result);
    for (d = 0; d < nAlgos; d++) {
        if (digest[d] != NULL) tacky_crypto_digest_free(digest[d]);
    }
    if (gcm != NULL) tacky_crypto_gcm_stream_free(gcm);
    if (buf != NULL) {
        tacky_crypto_memzero(buf, AEAD_FILE_CHUNK + TAG_LEN);
        Tcl_Free((char *) buf);
    }
    if (out != NULL) Tcl_Close(NULL, out);
    Tcl_Close(NULL, in);
    return rc;
}

/* ---- aes_ctr ---------------------------------------------------------------- */

static int
AesCtrCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *iv, *in;
    Tcl_Size keyLen, ivLen, inLen;
    size_t outLen = 0;
    unsigned char *out;
    int ok;
    (void) cd;

    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "key iv bytes");
    if ((key = atcl_bytes(interp, objv[1], &keyLen)) == NULL) return TCL_ERROR;
    if ((iv = atcl_bytes(interp, objv[2], &ivLen)) == NULL) return TCL_ERROR;
    if ((in = atcl_bytes(interp, objv[3], &inLen)) == NULL) return TCL_ERROR;
    if (keyLen != 16 && keyLen != 32) return fail(interp, TACKYCRYPTO_E_ARG, "the key is 16 or 32 bytes");
    if (ivLen != 16) return fail(interp, TACKYCRYPTO_E_ARG, "the iv is 16 bytes");
    out = scratch((size_t) inLen);
    ok = tacky_crypto_aes_encrypt(TACKY_CRYPTO_AES_CTR, key, (size_t) keyLen, iv, in, (size_t) inLen,
                                  out, (size_t) inLen, &outLen) == 0
         && outLen == (size_t) inLen;
    if (ok) Tcl_SetObjResult(interp, atcl_new_bytes(out, outLen));
    scratch_free(out, (size_t) inLen);
    return ok ? TCL_OK : fail(interp, TACKYCRYPTO_E_CRYPTO, "aes-ctr failed");
}

/* ---- aes_cbc_encrypt / aes_cbc_decrypt --------------------------------------- */

/* AES-CBC with PKCS #7 padding, AES-128 or AES-256 by the key's length, a
 * 16-byte IV. cd is 1 for encrypt. A decrypt whose input is no whole number
 * of blocks, or whose padding does not check, is a CRYPTO error: CBC has no
 * integrity of its own, so the caller checks a hash of what comes out. */
static int
AesCbcCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *iv, *in;
    Tcl_Size keyLen, ivLen, inLen;
    size_t outLen = 0, cap;
    unsigned char *out;
    int encrypt = cd != NULL, ok;

    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "key iv bytes");
    if ((key = atcl_bytes(interp, objv[1], &keyLen)) == NULL) return TCL_ERROR;
    if ((iv = atcl_bytes(interp, objv[2], &ivLen)) == NULL) return TCL_ERROR;
    if ((in = atcl_bytes(interp, objv[3], &inLen)) == NULL) return TCL_ERROR;
    if (keyLen != 16 && keyLen != 32) return fail(interp, TACKYCRYPTO_E_ARG, "the key is 16 or 32 bytes");
    if (ivLen != 16) return fail(interp, TACKYCRYPTO_E_ARG, "the iv is 16 bytes");
    /* Encrypt pads to the next whole block, one more when already whole. */
    cap = encrypt ? (size_t) inLen + 16 : (size_t) inLen;
    if (cap == 0) cap = 1;
    out = scratch(cap);
    ok = (encrypt ? tacky_crypto_aes_encrypt : tacky_crypto_aes_decrypt)(
             TACKY_CRYPTO_AES_CBC_PKCS7, key, (size_t) keyLen, iv, in, (size_t) inLen,
             out, cap, &outLen) == 0;
    if (ok) Tcl_SetObjResult(interp, atcl_new_bytes(out, outLen));
    scratch_free(out, cap);
    return ok ? TCL_OK : fail(interp, TACKYCRYPTO_E_CRYPTO, encrypt ? "aes-cbc failed" : "aes-cbc: bad padding");
}

/* ---- random --------------------------------------------------------------- */

/* A length argument from 1 to max; an ARG error naming WHAT otherwise. */
static int
get_length(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_WideInt max, const char *what, size_t *n)
{
    Tcl_WideInt v;
    if (Tcl_GetWideIntFromObj(interp, obj, &v) != TCL_OK) return TCL_ERROR;
    if (v < 1 || v > max) return fail(interp, TACKYCRYPTO_E_ARG, what);
    *n = (size_t) v;
    return TCL_OK;
}

static int
RandomCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    size_t n;
    unsigned char *buf;
    int ok;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "count");
    if (get_length(interp, objv[1], BYTES_MAX, "random: 1 to 65536 bytes", &n) != TCL_OK) return TCL_ERROR;
    buf = scratch(n);
    ok = tacky_crypto_random(buf, n) == 0;
    if (ok) Tcl_SetObjResult(interp, atcl_new_bytes(buf, n));
    scratch_free(buf, n);
    return ok ? TCL_OK : fail(interp, TACKYCRYPTO_E_CRYPTO, "random: no randomness");
}

/* ---- hashcash_solve ------------------------------------------------------- */

static int
HashcashSolveCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *usage = "prefix suffixHex ?start? ?maxIterations?";
    const char *prefix, *suffix;
    Tcl_Size prefixLen, suffixLen, i;
    Tcl_WideInt start = 0, max = 1000000;
    unsigned char want[64], digest[32];
    tacky_crypto_digest_t *base;
    uint64_t counter, tries;
    (void) cd;

    if (objc < 3 || objc > 5) return atcl_wrong_args(interp, 1, objv, usage);
    /* The prefix is what the server hashes: its own JID, as UTF-8. */
    prefix = Tcl_GetStringFromObj(objv[1], &prefixLen);
    suffix = Tcl_GetStringFromObj(objv[2], &suffixLen);
    if (objc > 3 && (Tcl_GetWideIntFromObj(interp, objv[3], &start) != TCL_OK || start < 0)) {
        return atcl_wrong_args(interp, 1, objv, usage);
    }
    if (objc > 4 && (Tcl_GetWideIntFromObj(interp, objv[4], &max) != TCL_OK || max < 1)) {
        return atcl_wrong_args(interp, 1, objv, usage);
    }
    if (suffixLen < 1 || suffixLen > 64) {
        return fail(interp, TACKYCRYPTO_E_ARG, "hashcash_solve: the suffix is 1 to 64 hex digits");
    }
    for (i = 0; i < suffixLen; i++) {
        char c = suffix[i];
        if (c >= '0' && c <= '9') want[i] = (unsigned char) (c - '0');
        else if (c >= 'a' && c <= 'f') want[i] = (unsigned char) (c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') want[i] = (unsigned char) (c - 'A' + 10);
        else return fail(interp, TACKYCRYPTO_E_ARG, "hashcash_solve: the suffix is not hex");
    }
    /* The prefix is hashed once (a prefix may be 3071 bytes, 48 SHA-256
     * blocks) and each try finishes a copy of that state with the
     * counter's decimal digits alone: the same digest as hashing the two
     * together, without rehashing the prefix or formatting the counter
     * through snprintf every try. */
    if ((base = tacky_crypto_digest_new(TACKY_CRYPTO_SHA256)) == NULL) {
        return fail(interp, TACKYCRYPTO_E_CRYPTO, "digest failed");
    }
    tacky_crypto_digest_update(base, (const uint8_t *) prefix, (size_t) prefixLen);
    counter = (uint64_t) start;
    for (tries = 0; tries < (uint64_t) max; tries++) {
        /* The counter in decimal, as "%llu", written from the right. */
        char digits[20];
        int n = 0, hit = 1;
        uint64_t v = counter;
        tacky_crypto_digest_t *each;
        do {
            digits[sizeof digits - 1 - n++] = (char) ('0' + (int) (v % 10));
            v /= 10;
        } while (v != 0);
        if ((each = tacky_crypto_digest_copy(base)) == NULL) {
            tacky_crypto_digest_free(base);
            return fail(interp, TACKYCRYPTO_E_CRYPTO, "digest failed");
        }
        tacky_crypto_digest_update(each, (const uint8_t *) digits + sizeof digits - n, (size_t) n);
        if (tacky_crypto_digest_finish(each, digest, sizeof digest) != 0) {
            tacky_crypto_digest_free(base);
            return fail(interp, TACKYCRYPTO_E_CRYPTO, "digest failed");
        }
        /* Hex digit 63 - j of the digest against suffix digit len - 1 - j. */
        for (i = 0; i < suffixLen; i++) {
            int pos = 63 - (int) i;
            unsigned char b = digest[pos / 2];
            unsigned char have = (pos % 2 == 0) ? (unsigned char) (b >> 4) : (unsigned char) (b & 0x0f);
            if (have != want[suffixLen - 1 - i]) { hit = 0; break; }
        }
        if (hit) {
            tacky_crypto_digest_free(base);
            Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) counter));
            return TCL_OK;
        }
        if (counter == UINT64_MAX) break;
        counter++;
    }
    tacky_crypto_digest_free(base);
    return fail(interp, TACKYCRYPTO_E_NOTFOUND, "hashcash_solve: no match within max_iterations");
}

/* ---- digest, hmac, pbkdf2 ------------------------------------------------- */

/* A hash function by its IANA text name (the names XEP-0300 uses, and
 * sha-1, which SCRAM-SHA-1's HMAC, PBKDF2 and StoredKey and the XEP-0114
 * handshake need), as a TACKY_CRYPTO_* number; 0 for a name this build does
 * not know. Every command takes all of them. */
static int
hash_named(Tcl_Obj *obj)
{
    const char *name = Tcl_GetString(obj);
    if (strcmp(name, "sha-256") == 0)  return TACKY_CRYPTO_SHA256;
    if (strcmp(name, "sha-512") == 0)  return TACKY_CRYPTO_SHA512;
    if (strcmp(name, "sha3-256") == 0) return TACKY_CRYPTO_SHA3_256;
    if (strcmp(name, "sha3-512") == 0) return TACKY_CRYPTO_SHA3_512;
    if (strcmp(name, "blake2b-256") == 0) return TACKY_CRYPTO_BLAKE2B_256;
    if (strcmp(name, "blake2b-512") == 0) return TACKY_CRYPTO_BLAKE2B_512;
    if (strcmp(name, "sha-1") == 0)    return TACKY_CRYPTO_SHA1;
    return 0;
}

static int
DigestCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *bytes;
    Tcl_Size len;
    unsigned char out[64];
    int hash;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "algo bytes");
    if ((hash = hash_named(objv[1])) == 0) return fail(interp, TACKYCRYPTO_E_ARG, "unknown hash function");
    if ((bytes = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if (tacky_crypto_digest(hash, bytes, (size_t) len, out, tacky_crypto_hash_len(hash)) != 0) {
        return fail(interp, TACKYCRYPTO_E_CRYPTO, "digest failed");
    }
    Tcl_SetObjResult(interp, atcl_new_bytes(out, tacky_crypto_hash_len(hash)));
    return TCL_OK;
}

#define DIGEST_FILE_CHUNK 65536

static int
DigestFileCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    unsigned char out[64];
    char *buf;          /* 64 KiB: on the heap, not a host thread's stack */
    Tcl_Channel ch;
    Tcl_Size n;
    tacky_crypto_digest_t *ctx;
    int hash;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "algo path");
    if ((hash = hash_named(objv[1])) == 0) return fail(interp, TACKYCRYPTO_E_ARG, "unknown hash function");
    if ((ch = Tcl_FSOpenFileChannel(interp, objv[2], "rb", 0)) == NULL) return TCL_ERROR;
    if ((ctx = tacky_crypto_digest_new(hash)) == NULL) {
        Tcl_Close(NULL, ch);
        return fail(interp, TACKYCRYPTO_E_CRYPTO, "digest failed");
    }
    buf = (char *) Tcl_Alloc(DIGEST_FILE_CHUNK);
    while ((n = Tcl_Read(ch, buf, DIGEST_FILE_CHUNK)) > 0) {
        tacky_crypto_digest_update(ctx, (const uint8_t *) buf, (size_t) n);
    }
    Tcl_Free(buf);
    if (n < 0) {
        tacky_crypto_digest_free(ctx);
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("reading \"%s\": %s",
                         Tcl_GetString(objv[2]), Tcl_PosixError(interp)));
        Tcl_Close(NULL, ch);
        return TCL_ERROR;
    }
    Tcl_Close(NULL, ch);
    if (tacky_crypto_digest_finish(ctx, out, tacky_crypto_hash_len(hash)) != 0) {
        return fail(interp, TACKYCRYPTO_E_CRYPTO, "digest failed");
    }
    Tcl_SetObjResult(interp, atcl_new_bytes(out, tacky_crypto_hash_len(hash)));
    return TCL_OK;
}

static int
HmacCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *bytes;
    Tcl_Size keyLen, len;
    unsigned char out[64];
    int hash;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "algo key bytes");
    if ((hash = hash_named(objv[1])) == 0) return fail(interp, TACKYCRYPTO_E_ARG, "unknown hash function");
    if ((key = atcl_bytes(interp, objv[2], &keyLen)) == NULL) return TCL_ERROR;
    if ((bytes = atcl_bytes(interp, objv[3], &len)) == NULL) return TCL_ERROR;
    if (tacky_crypto_hmac(hash, key, (size_t) keyLen, bytes, (size_t) len,
                          out, tacky_crypto_hash_len(hash)) != 0) {
        return fail(interp, TACKYCRYPTO_E_CRYPTO, "hmac failed");
    }
    Tcl_SetObjResult(interp, atcl_new_bytes(out, tacky_crypto_hash_len(hash)));
    tacky_crypto_memzero(out, sizeof out);
    return TCL_OK;
}

static int
Pbkdf2Cmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *password, *salt;
    Tcl_Size passwordLen, saltLen;
    size_t rounds, len;
    unsigned char *out;
    int hash, ok;
    (void) cd;
    if (objc != 6) return atcl_wrong_args(interp, 1, objv, "algo password salt rounds length");
    if ((hash = hash_named(objv[1])) == 0) return fail(interp, TACKYCRYPTO_E_ARG, "unknown hash function");
    if ((password = atcl_bytes(interp, objv[2], &passwordLen)) == NULL) return TCL_ERROR;
    if ((salt = atcl_bytes(interp, objv[3], &saltLen)) == NULL) return TCL_ERROR;
    if (get_length(interp, objv[4], UINT32_MAX, "pbkdf2: 1 to 4294967295 rounds", &rounds) != TCL_OK
        || get_length(interp, objv[5], BYTES_MAX, "pbkdf2: 1 to 65536 bytes", &len) != TCL_OK) {
        return TCL_ERROR;
    }
    out = scratch(len);
    ok = tacky_crypto_pbkdf2(hash, password, (size_t) passwordLen, salt, (size_t) saltLen,
                             (uint32_t) rounds, out, len) == 0;
    if (ok) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    scratch_free(out, len);
    return ok ? TCL_OK : fail(interp, TACKYCRYPTO_E_CRYPTO, "pbkdf2 failed");
}

/* ---- x25519 and hkdf ------------------------------------------------------ */

static int
X25519Cmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *secret, *pub;
    Tcl_Size secretLen, pubLen;
    unsigned char out[KEY_LEN];
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "secret public");
    if ((secret = atcl_bytes(interp, objv[1], &secretLen)) == NULL) return TCL_ERROR;
    if ((pub = atcl_bytes(interp, objv[2], &pubLen)) == NULL) return TCL_ERROR;
    if (secretLen != KEY_LEN) return fail(interp, TACKYCRYPTO_E_ARG, "invalid private key");
    if (pubLen != KEY_LEN) return fail(interp, TACKYCRYPTO_E_ARG, "invalid public key");
    rc = tacky_crypto_x25519(secret, pub, out);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, sizeof out));
    tacky_crypto_memzero(out, sizeof out);
    return rc == 0 ? TCL_OK : fail(interp, TACKYCRYPTO_E_CRYPTO, "key agreement failed");
}

#define HKDF_MAX (255 * 32)

static int
HkdfCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *salt, *ikm, *info;
    Tcl_Size saltLen, ikmLen, infoLen;
    size_t len;
    unsigned char *out;
    int ok;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "salt ikm info length");
    if ((salt = atcl_bytes(interp, objv[1], &saltLen)) == NULL) return TCL_ERROR;
    if ((ikm = atcl_bytes(interp, objv[2], &ikmLen)) == NULL) return TCL_ERROR;
    if ((info = atcl_bytes(interp, objv[3], &infoLen)) == NULL) return TCL_ERROR;
    if (get_length(interp, objv[4], HKDF_MAX, "hkdf: 1 to 8160 bytes", &len) != TCL_OK) return TCL_ERROR;
    out = scratch(len);
    ok = tacky_crypto_hkdf_sha256(salt, (size_t) saltLen, ikm, (size_t) ikmLen,
                                  info, (size_t) infoLen, out, len) == 0;
    if (ok) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    scratch_free(out, len);
    return ok ? TCL_OK : fail(interp, TACKYCRYPTO_E_CRYPTO, "hkdf failed");
}

/* ---- equal ---------------------------------------------------------------- */

static int
EqualCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *a, *b;
    Tcl_Size aLen, bLen;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "a b");
    if ((a = atcl_bytes(interp, objv[1], &aLen)) == NULL) return TCL_ERROR;
    if ((b = atcl_bytes(interp, objv[2], &bLen)) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(tacky_crypto_ct_eq(a, (size_t) aLen, b, (size_t) bLen)));
    return TCL_OK;
}

/* ---- init ----------------------------------------------------------------- */

#ifdef _WIN32
#define TACKYCRYPTO_EXPORT __declspec(dllexport)
#else
#define TACKYCRYPTO_EXPORT __attribute__((visibility("default")))
#endif

TACKYCRYPTO_EXPORT int
Tackycrypto_Init(Tcl_Interp *interp)
{
    TACKY_INIT_STUBS(interp, "9.0");
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::generate_keypair", GenerateKeypairCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::box_seal", BoxSealCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::box_open", BoxOpenCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::aead_seal", AeadCmd, (void *) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::aead_open", AeadCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::aead_seal_file", AeadFileCmd, (void *) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::aead_open_file", AeadFileCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::aes_ctr", AesCtrCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::aes_cbc_encrypt", AesCbcCmd, (void *) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::aes_cbc_decrypt", AesCbcCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::random", RandomCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::hashcash_solve", HashcashSolveCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::digest", DigestCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::digest_file", DigestFileCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::hmac", HmacCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::pbkdf2", Pbkdf2Cmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::equal", EqualCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::x25519", X25519Cmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::hkdf", HkdfCmd, NULL, NULL);
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
