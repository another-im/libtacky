/*
 * tclcrypto.c - a Tcl 9 extension: bytes-in, bytes-out crypto calls over
 * libcrypto (LibreSSL, or OpenSSL 3).
 *
 *   tclcrypto::generate_keypair            -> {privKeyBytes pubKeyBytes}
 *       A fresh X25519 keypair, 32 raw bytes each. The private half is the
 *       raw scalar (clamped at use, not here), so a key stored by an earlier
 *       implementation of the same call loads unchanged.
 *   tclcrypto::fpush_decrypt PRIV ENVELOPE -> plaintextBytes
 *       Opens one push envelope, version 1:
 *
 *         version(1) || ephemeral X25519 public key(32) || nonce(12)
 *           || AES-256-GCM tag(16) || ciphertext
 *
 *       (the tag before the ciphertext). Key agreement X25519, refused when
 *       the shared secret is all zero; KDF HKDF-SHA256 with a salt of 32
 *       zero bytes, info = the AAD string below and 32 bytes out, written as
 *       its two HMAC calls; AEAD AES-256-GCM with that same AAD.
 *   tclcrypto::box_seal LABEL PUB PLAIN     -> envelopeBytes
 *   tclcrypto::box_open LABEL PRIV ENVELOPE -> plaintextBytes
 *       The same envelope under a caller's label (1 to 255 bytes, the HKDF
 *       info and the AEAD's AAD in place of the push string), so one
 *       purpose's envelope never opens as another's: box_seal draws a fresh
 *       ephemeral X25519 key and nonce and seals PLAIN to the X25519 public
 *       key PUB; box_open is fpush_decrypt with LABEL, and fpush_decrypt is
 *       box_open with the push label.
 *   tclcrypto::aead_seal KEY IV AAD PLAIN   -> ciphertext || tag(16)
 *   tclcrypto::aead_open KEY IV AAD SEALED  -> plaintextBytes
 *       AES-256-GCM under a 32-byte KEY and a 12-byte IV, the tag after the
 *       ciphertext; AAD may be empty.
 *   tclcrypto::random N                     -> N random bytes (1 to 65536)
 *   tclcrypto::hashcash_solve PREFIX SUFFIX ?START? ?MAX? -> counter
 *       XEP-0158's SHA-256 hashcash (mod_register_pow): the first counter
 *       from START (0) within MAX tries (1000000) whose lowercase hex
 *       SHA-256 of <PREFIX><counter> (the counter in decimal) ends with
 *       SUFFIX (1 to 64 hex digits). Out of tries is an error with the name
 *       NOTFOUND, so a caller can go on from START+MAX and keep its event
 *       loop turning between slices.
 *   tclcrypto::digest ALGO BYTES            -> digestBytes
 *       A XEP-0300 hash function by its text name: sha-256, sha-512,
 *       sha3-256, sha3-512 (the MUST and SHOULD functions libcrypto has;
 *       LibreSSL has no BLAKE2). Another name is an ARG error, so a caller
 *       can ask `digest` itself which names this build knows.
 *
 * No handle, no state, no JSON: the Tcl byte array is the whole marshalling
 * layer. Errors raise with -errorcode {ATCL tclcrypto <code> <NAME>}, NAME
 * one of ARG, CRYPTO, NOTFOUND. An AEAD failure never says which check
 * failed.
 *
 * Standalone: tcl.h and libcrypto's headers, nothing else. Built with
 * -DUSE_TCL_STUBS against the Tcl 9 stub library, so one binary loads into
 * any Tcl 9 (the Makefile beside this file); an embedder that links it
 * statically compiles it without the define.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include <tcl.h>

#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/rand.h>
#include <openssl/sha.h>

#define PKG "tclcrypto"
#define PKG_VERSION "0.1"

#define TCLCRYPTO_E_ARG      1
#define TCLCRYPTO_E_CRYPTO   2
#define TCLCRYPTO_E_NOTFOUND 3

#define ENV_VERSION   1
#define KEY_LEN       32
#define NONCE_LEN     12
#define TAG_LEN       16
#define HEADER_LEN    (1 + KEY_LEN + NONCE_LEN + TAG_LEN)
static const unsigned char AAD[] = "anotherim-fpush-encrypted-v1";
#define AAD_LEN (sizeof AAD - 1)

/* ---- the helpers every command uses --------------------------------------- */

static int
fail(Tcl_Interp *interp, int code, const char *msg)
{
    static const char *names[] = { "OK", "ARG", "CRYPTO", "NOTFOUND" };
    Tcl_Obj *ec = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("ATCL", -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj(PKG, -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewIntObj(code));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj(names[code], -1));
    Tcl_SetObjErrorCode(interp, ec);
    Tcl_SetObjResult(interp, Tcl_NewStringObj(msg, -1));
    return TCL_ERROR;
}

static int
wrong_args(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], const char *usage)
{
    Tcl_WrongNumArgs(interp, objc, objv, usage);
    return TCL_ERROR;
}

/* ---- generate_keypair ----------------------------------------------------- */

static int
GenerateKeypairCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    unsigned char priv[KEY_LEN], pub[KEY_LEN];
    size_t pubLen = sizeof pub;
    EVP_PKEY *key = NULL;
    Tcl_Obj *pair;
    (void) cd;
    if (objc != 1) return wrong_args(interp, 1, objv, "");
    if (RAND_bytes(priv, sizeof priv) != 1
        || (key = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, priv, sizeof priv)) == NULL
        || EVP_PKEY_get_raw_public_key(key, pub, &pubLen) != 1 || pubLen != sizeof pub) {
        EVP_PKEY_free(key);
        OPENSSL_cleanse(priv, sizeof priv);
        return fail(interp, TCLCRYPTO_E_CRYPTO, "key generation failed");
    }
    EVP_PKEY_free(key);
    pair = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, pair, Tcl_NewByteArrayObj(priv, sizeof priv));
    Tcl_ListObjAppendElement(NULL, pair, Tcl_NewByteArrayObj(pub, sizeof pub));
    OPENSSL_cleanse(priv, sizeof priv);
    Tcl_SetObjResult(interp, pair);
    return TCL_OK;
}

/* ---- fpush_decrypt -------------------------------------------------------- */

/* X25519(mine, theirs) into shared; 0 when the agreement fails, which
 * includes an all-zero result (a low-order public key). */
static int
x25519(const unsigned char *mine, const unsigned char *theirs, unsigned char *shared)
{
    static const unsigned char zero[KEY_LEN];
    EVP_PKEY *me = NULL, *peer = NULL;
    EVP_PKEY_CTX *ctx = NULL;
    size_t len = KEY_LEN;
    int ok = 0;
    me = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, mine, KEY_LEN);
    peer = EVP_PKEY_new_raw_public_key(EVP_PKEY_X25519, NULL, theirs, KEY_LEN);
    if (me && peer && (ctx = EVP_PKEY_CTX_new(me, NULL)) != NULL
        && EVP_PKEY_derive_init(ctx) == 1 && EVP_PKEY_derive_set_peer(ctx, peer) == 1
        && EVP_PKEY_derive(ctx, shared, &len) == 1 && len == KEY_LEN
        && CRYPTO_memcmp(shared, zero, KEY_LEN) != 0) {
        ok = 1;
    }
    EVP_PKEY_CTX_free(ctx);
    EVP_PKEY_free(peer);
    EVP_PKEY_free(me);
    return ok;
}

#define LABEL_MAX 255

/* HKDF-SHA256(salt = 32 zero bytes, ikm, info = label, L = 32): extract,
 * then the one expand block, as two HMAC calls. */
static int
hkdf_sha256_32(const unsigned char *ikm, size_t ikmLen,
               const unsigned char *label, size_t labelLen, unsigned char *out)
{
    static const unsigned char salt[32];
    unsigned char prk[32], info[LABEL_MAX + 1];
    unsigned int len = 0;
    int ok;
    if (labelLen > LABEL_MAX) return 0;
    memcpy(info, label, labelLen);
    info[labelLen] = 1;
    ok = HMAC(EVP_sha256(), salt, sizeof salt, ikm, ikmLen, prk, &len) != NULL && len == 32
        && HMAC(EVP_sha256(), prk, sizeof prk, info, labelLen + 1, out, &len) != NULL && len == 32;
    OPENSSL_cleanse(prk, sizeof prk);
    return ok;
}

/* AES-256-GCM, the tag apart. 1 on success; on failure nothing in out can be
 * trusted (the caller wipes it). */
static int
gcm(int encrypt, const unsigned char *key, const unsigned char *nonce,
    const unsigned char *aad, size_t aadLen, const unsigned char *in, size_t inLen,
    unsigned char *out, unsigned char *tag)
{
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    int n = 0, fin = 0, ok;
    if (ctx == NULL || inLen > INT32_MAX || aadLen > INT32_MAX) {
        EVP_CIPHER_CTX_free(ctx);
        return 0;
    }
    if (encrypt) {
        ok = EVP_EncryptInit_ex(ctx, EVP_aes_256_gcm(), NULL, NULL, NULL) == 1
            && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, NONCE_LEN, NULL) == 1
            && EVP_EncryptInit_ex(ctx, NULL, NULL, key, nonce) == 1
            && (aadLen == 0 || EVP_EncryptUpdate(ctx, NULL, &n, aad, (int) aadLen) == 1)
            && EVP_EncryptUpdate(ctx, out, &n, in, (int) inLen) == 1
            && EVP_EncryptFinal_ex(ctx, out + n, &fin) == 1
            && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, TAG_LEN, tag) == 1;
    } else {
        ok = EVP_DecryptInit_ex(ctx, EVP_aes_256_gcm(), NULL, NULL, NULL) == 1
            && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, NONCE_LEN, NULL) == 1
            && EVP_DecryptInit_ex(ctx, NULL, NULL, key, nonce) == 1
            && (aadLen == 0 || EVP_DecryptUpdate(ctx, NULL, &n, aad, (int) aadLen) == 1)
            && EVP_DecryptUpdate(ctx, out, &n, in, (int) inLen) == 1
            && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, TAG_LEN, tag) == 1
            && EVP_DecryptFinal_ex(ctx, out + n, &fin) == 1;
    }
    EVP_CIPHER_CTX_free(ctx);
    return ok && (size_t) (n + fin) == inLen;
}

/* Opens one envelope under LABEL; the result is the plaintext, or an error
 * in the interpreter. */
static int
box_open(Tcl_Interp *interp, const unsigned char *label, size_t labelLen,
         Tcl_Obj *privObj, Tcl_Obj *envObj)
{
    const unsigned char *priv, *env, *nonce, *tag, *ct;
    Tcl_Size privLen, envLen;
    unsigned char shared[KEY_LEN], key[32];
    unsigned char *pt = NULL;
    size_t ctLen;
    int ok = 0;
    char msg[64];

    if ((priv = Tcl_GetBytesFromObj(interp, privObj, &privLen)) == NULL) return TCL_ERROR;
    if ((env = Tcl_GetBytesFromObj(interp, envObj, &envLen)) == NULL) return TCL_ERROR;
    if (envLen < HEADER_LEN) {
        return fail(interp, TCLCRYPTO_E_ARG, "envelope shorter than its fixed header");
    }
    if (env[0] != ENV_VERSION) {
        snprintf(msg, sizeof msg, "unsupported envelope version %u", (unsigned) env[0]);
        return fail(interp, TCLCRYPTO_E_ARG, msg);
    }
    if (privLen != KEY_LEN) return fail(interp, TCLCRYPTO_E_ARG, "invalid private key");
    nonce = env + 1 + KEY_LEN;
    tag = nonce + NONCE_LEN;
    ct = env + HEADER_LEN;
    ctLen = (size_t) envLen - HEADER_LEN;

    if (!x25519(priv, env + 1, shared)) {
        OPENSSL_cleanse(shared, sizeof shared);
        return fail(interp, TCLCRYPTO_E_CRYPTO, "key agreement failed");
    }
    ok = hkdf_sha256_32(shared, sizeof shared, label, labelLen, key);
    OPENSSL_cleanse(shared, sizeof shared);
    if (!ok) return fail(interp, TCLCRYPTO_E_CRYPTO, "key derivation failed");

    /* One byte more than the ciphertext, so an empty plaintext still has a
     * buffer to point at. */
    pt = (unsigned char *) Tcl_Alloc(ctLen + 1);
    ok = gcm(0, key, nonce, label, labelLen, ct, ctLen, pt, (unsigned char *) tag);
    OPENSSL_cleanse(key, sizeof key);
    if (!ok) {
        OPENSSL_cleanse(pt, ctLen + 1);
        Tcl_Free((char *) pt);
        return fail(interp, TCLCRYPTO_E_CRYPTO, "envelope authentication failed");
    }
    Tcl_SetObjResult(interp, Tcl_NewByteArrayObj(pt, (Tcl_Size) ctLen));
    OPENSSL_cleanse(pt, ctLen + 1);
    Tcl_Free((char *) pt);
    return TCL_OK;
}

static int
FpushDecryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    if (objc != 3) return wrong_args(interp, 1, objv, "privKey envelope");
    return box_open(interp, AAD, AAD_LEN, objv[1], objv[2]);
}

/* A label from a Tcl value: 1 to LABEL_MAX bytes. */
static const unsigned char *
get_label(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_Size *len)
{
    const unsigned char *label = Tcl_GetBytesFromObj(interp, obj, len);
    if (label == NULL) return NULL;
    if (*len < 1 || *len > LABEL_MAX) {
        fail(interp, TCLCRYPTO_E_ARG, "the label is 1 to 255 bytes");
        return NULL;
    }
    return label;
}

/* ---- box_open, box_seal ---------------------------------------------------- */

static int
BoxOpenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *label;
    Tcl_Size labelLen;
    (void) cd;
    if (objc != 4) return wrong_args(interp, 1, objv, "label privKey envelope");
    if ((label = get_label(interp, objv[1], &labelLen)) == NULL) return TCL_ERROR;
    return box_open(interp, label, (size_t) labelLen, objv[2], objv[3]);
}

static int
BoxSealCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *label, *pub, *pt;
    Tcl_Size labelLen, pubLen, ptLen;
    unsigned char ephPriv[KEY_LEN], shared[KEY_LEN], key[32];
    unsigned char *env;
    size_t ephLen = KEY_LEN;
    EVP_PKEY *eph = NULL;
    int ok;
    Tcl_Obj *result;
    (void) cd;

    if (objc != 4) return wrong_args(interp, 1, objv, "label pubKey plaintext");
    if ((label = get_label(interp, objv[1], &labelLen)) == NULL) return TCL_ERROR;
    if ((pub = Tcl_GetBytesFromObj(interp, objv[2], &pubLen)) == NULL) return TCL_ERROR;
    if ((pt = Tcl_GetBytesFromObj(interp, objv[3], &ptLen)) == NULL) return TCL_ERROR;
    if (pubLen != KEY_LEN) return fail(interp, TCLCRYPTO_E_ARG, "invalid public key");
    if (ptLen > INT32_MAX - HEADER_LEN) return fail(interp, TCLCRYPTO_E_ARG, "plaintext too long");

    env = (unsigned char *) Tcl_Alloc((size_t) ptLen + HEADER_LEN);
    env[0] = ENV_VERSION;
    ok = RAND_bytes(ephPriv, sizeof ephPriv) == 1
        && (eph = EVP_PKEY_new_raw_private_key(EVP_PKEY_X25519, NULL, ephPriv, sizeof ephPriv)) != NULL
        && EVP_PKEY_get_raw_public_key(eph, env + 1, &ephLen) == 1 && ephLen == KEY_LEN
        && RAND_bytes(env + 1 + KEY_LEN, NONCE_LEN) == 1;
    EVP_PKEY_free(eph);
    if (!ok) {
        OPENSSL_cleanse(ephPriv, sizeof ephPriv);
        Tcl_Free((char *) env);
        return fail(interp, TCLCRYPTO_E_CRYPTO, "key generation failed");
    }
    ok = x25519(ephPriv, pub, shared);
    OPENSSL_cleanse(ephPriv, sizeof ephPriv);
    if (!ok) {
        OPENSSL_cleanse(shared, sizeof shared);
        Tcl_Free((char *) env);
        return fail(interp, TCLCRYPTO_E_CRYPTO, "key agreement failed");
    }
    ok = hkdf_sha256_32(shared, sizeof shared, label, (size_t) labelLen, key)
        && gcm(1, key, env + 1 + KEY_LEN, label, (size_t) labelLen, pt, (size_t) ptLen,
               env + HEADER_LEN, env + 1 + KEY_LEN + NONCE_LEN);
    OPENSSL_cleanse(shared, sizeof shared);
    OPENSSL_cleanse(key, sizeof key);
    if (!ok) {
        OPENSSL_cleanse(env, (size_t) ptLen + HEADER_LEN);
        Tcl_Free((char *) env);
        return fail(interp, TCLCRYPTO_E_CRYPTO, "sealing failed");
    }
    result = Tcl_NewByteArrayObj(env, (Tcl_Size) ptLen + HEADER_LEN);
    Tcl_Free((char *) env);
    Tcl_SetObjResult(interp, result);
    return TCL_OK;
}

/* ---- aead_seal, aead_open ------------------------------------------------- */

static int
AeadCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    int encrypt = cd != NULL;
    const unsigned char *key, *iv, *aad, *in;
    Tcl_Size keyLen, ivLen, aadLen, inLen;
    size_t outLen;
    unsigned char *out;
    int ok;

    if (objc != 5) {
        return wrong_args(interp, 1, objv, encrypt ? "key iv aad plaintext" : "key iv aad sealed");
    }
    if ((key = Tcl_GetBytesFromObj(interp, objv[1], &keyLen)) == NULL) return TCL_ERROR;
    if ((iv = Tcl_GetBytesFromObj(interp, objv[2], &ivLen)) == NULL) return TCL_ERROR;
    if ((aad = Tcl_GetBytesFromObj(interp, objv[3], &aadLen)) == NULL) return TCL_ERROR;
    if ((in = Tcl_GetBytesFromObj(interp, objv[4], &inLen)) == NULL) return TCL_ERROR;
    if (keyLen != 32) return fail(interp, TCLCRYPTO_E_ARG, "the key is 32 bytes");
    if (ivLen != NONCE_LEN) return fail(interp, TCLCRYPTO_E_ARG, "the iv is 12 bytes");
    if (inLen > INT32_MAX - TAG_LEN) return fail(interp, TCLCRYPTO_E_ARG, "input too long");
    if (!encrypt && inLen < TAG_LEN) {
        return fail(interp, TCLCRYPTO_E_ARG, "sealed data shorter than its tag");
    }
    outLen = encrypt ? (size_t) inLen + TAG_LEN : (size_t) inLen - TAG_LEN;
    out = (unsigned char *) Tcl_Alloc(outLen + 1);
    if (encrypt) {
        ok = gcm(1, key, iv, aad, (size_t) aadLen, in, (size_t) inLen, out, out + inLen);
    } else {
        ok = gcm(0, key, iv, aad, (size_t) aadLen, in, outLen, out,
                 (unsigned char *) in + outLen);
    }
    if (!ok) {
        OPENSSL_cleanse(out, outLen + 1);
        Tcl_Free((char *) out);
        return fail(interp, TCLCRYPTO_E_CRYPTO,
                    encrypt ? "sealing failed" : "authentication failed");
    }
    Tcl_SetObjResult(interp, Tcl_NewByteArrayObj(out, (Tcl_Size) outLen));
    OPENSSL_cleanse(out, outLen + 1);
    Tcl_Free((char *) out);
    return TCL_OK;
}

/* ---- random --------------------------------------------------------------- */

static int
RandomCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_WideInt n;
    unsigned char *buf;
    (void) cd;
    if (objc != 2) return wrong_args(interp, 1, objv, "count");
    if (Tcl_GetWideIntFromObj(interp, objv[1], &n) != TCL_OK) return TCL_ERROR;
    if (n < 1 || n > 65536) return fail(interp, TCLCRYPTO_E_ARG, "random: 1 to 65536 bytes");
    buf = (unsigned char *) Tcl_Alloc((size_t) n);
    if (RAND_bytes(buf, (int) n) != 1) {
        Tcl_Free((char *) buf);
        return fail(interp, TCLCRYPTO_E_CRYPTO, "random: no randomness");
    }
    Tcl_SetObjResult(interp, Tcl_NewByteArrayObj(buf, (Tcl_Size) n));
    OPENSSL_cleanse(buf, (size_t) n);
    Tcl_Free((char *) buf);
    return TCL_OK;
}

/* ---- hashcash_solve ------------------------------------------------------- */

static int
HashcashSolveCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *usage = "prefix suffixHex ?start? ?maxIterations?";
    const char *prefix, *suffix;
    Tcl_Size prefixLen, suffixLen, i;
    Tcl_WideInt start = 0, max = 1000000;
    unsigned char want[64], digest[SHA256_DIGEST_LENGTH];
    unsigned char *buf;
    uint64_t counter, tries;
    (void) cd;

    if (objc < 3 || objc > 5) return wrong_args(interp, 1, objv, usage);
    /* The prefix is what the server hashes: its own JID, as UTF-8. */
    prefix = Tcl_GetStringFromObj(objv[1], &prefixLen);
    suffix = Tcl_GetStringFromObj(objv[2], &suffixLen);
    if (objc > 3 && (Tcl_GetWideIntFromObj(interp, objv[3], &start) != TCL_OK || start < 0)) {
        return wrong_args(interp, 1, objv, usage);
    }
    if (objc > 4 && (Tcl_GetWideIntFromObj(interp, objv[4], &max) != TCL_OK || max < 1)) {
        return wrong_args(interp, 1, objv, usage);
    }
    if (suffixLen < 1 || suffixLen > 64) {
        return fail(interp, TCLCRYPTO_E_ARG, "hashcash_solve: the suffix is 1 to 64 hex digits");
    }
    for (i = 0; i < suffixLen; i++) {
        char c = suffix[i];
        if (c >= '0' && c <= '9') want[i] = (unsigned char) (c - '0');
        else if (c >= 'a' && c <= 'f') want[i] = (unsigned char) (c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') want[i] = (unsigned char) (c - 'A' + 10);
        else return fail(interp, TCLCRYPTO_E_ARG, "hashcash_solve: the suffix is not hex");
    }
    buf = (unsigned char *) Tcl_Alloc((size_t) prefixLen + 21);
    memcpy(buf, prefix, (size_t) prefixLen);
    counter = (uint64_t) start;
    for (tries = 0; tries < (uint64_t) max; tries++) {
        int n = snprintf((char *) buf + prefixLen, 21, "%llu", (unsigned long long) counter);
        int hit = 1;
        SHA256(buf, (size_t) prefixLen + (size_t) n, digest);
        /* Hex digit 63 - j of the digest against suffix digit len - 1 - j. */
        for (i = 0; i < suffixLen; i++) {
            int pos = 63 - (int) i;
            unsigned char b = digest[pos / 2];
            unsigned char have = (pos % 2 == 0) ? (unsigned char) (b >> 4) : (unsigned char) (b & 0x0f);
            if (have != want[suffixLen - 1 - i]) { hit = 0; break; }
        }
        if (hit) {
            Tcl_Free((char *) buf);
            Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) counter));
            return TCL_OK;
        }
        if (counter == UINT64_MAX) break;
        counter++;
    }
    Tcl_Free((char *) buf);
    return fail(interp, TCLCRYPTO_E_NOTFOUND, "hashcash_solve: no match within max_iterations");
}

/* ---- digest --------------------------------------------------------------- */

static const EVP_MD *
digest_md(const char *name)
{
    if (strcmp(name, "sha-256") == 0)  return EVP_sha256();
    if (strcmp(name, "sha-512") == 0)  return EVP_sha512();
    if (strcmp(name, "sha3-256") == 0) return EVP_sha3_256();
    if (strcmp(name, "sha3-512") == 0) return EVP_sha3_512();
    return NULL;
}

static int
DigestCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const EVP_MD *md;
    const unsigned char *bytes;
    Tcl_Size len;
    unsigned char out[EVP_MAX_MD_SIZE];
    unsigned int outLen = 0;
    (void) cd;
    if (objc != 3) return wrong_args(interp, 1, objv, "algo bytes");
    md = digest_md(Tcl_GetString(objv[1]));
    if (md == NULL) return fail(interp, TCLCRYPTO_E_ARG, "unknown hash function");
    bytes = Tcl_GetBytesFromObj(interp, objv[2], &len);
    if (bytes == NULL) return TCL_ERROR;
    if (EVP_Digest(bytes, (size_t) len, out, &outLen, md, NULL) != 1) {
        return fail(interp, TCLCRYPTO_E_CRYPTO, "digest failed");
    }
    Tcl_SetObjResult(interp, Tcl_NewByteArrayObj(out, (Tcl_Size) outLen));
    return TCL_OK;
}

/* ---- init ----------------------------------------------------------------- */

#ifdef _WIN32
#define TCLCRYPTO_EXPORT __declspec(dllexport)
#else
#define TCLCRYPTO_EXPORT __attribute__((visibility("default")))
#endif

TCLCRYPTO_EXPORT int
Tclcrypto_Init(Tcl_Interp *interp)
{
    if (Tcl_InitStubs(interp, "9.0", 0) == NULL) return TCL_ERROR;
    Tcl_CreateObjCommand2(interp, "::tclcrypto::generate_keypair", GenerateKeypairCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tclcrypto::fpush_decrypt", FpushDecryptCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tclcrypto::box_seal", BoxSealCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tclcrypto::box_open", BoxOpenCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tclcrypto::aead_seal", AeadCmd, (void *) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tclcrypto::aead_open", AeadCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tclcrypto::random", RandomCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tclcrypto::hashcash_solve", HashcashSolveCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tclcrypto::digest", DigestCmd, NULL, NULL);
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
