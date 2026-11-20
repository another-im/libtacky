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
 *   tacky::crypto::aead_open_file KEY IV IN ?OUT? -> ""
 *       The same AES-GCM over files, a piece at a time and never the file
 *       in memory (an attachment of hundreds of megabytes): seal writes
 *       IN's ciphertext and the tag after it to OUT; open reads IN as
 *       ciphertext || tag, writes the plaintext to OUT (none with no OUT:
 *       the tag only checked) and fails with "authentication failed" when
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
 *       SHOULD functions, XEP-0414's; BLAKE2b since 1.2.26), and
 *       sha-1, which SCRAM-SHA-1's StoredKey and the XEP-0114 handshake
 *       need.
 *       Another name is an ARG error, so a caller can ask `digest` itself
 *       which names this build knows.
 *   tacky::crypto::hmac ALGO KEY BYTES          -> tagBytes
 *       HMAC (RFC 2104) under a KEY of any length, ALGO one of digest's
 *       names (sha-1 among them).
 *   tacky::crypto::pbkdf2 ALGO PASSWORD SALT ROUNDS LENGTH -> keyBytes
 *       PBKDF2-HMAC (RFC 8018), ALGO as for hmac, ROUNDS 1 to 4294967295,
 *       LENGTH 1 to 65536 bytes out. PASSWORD and SALT are bytes: a caller
 *       encodes a password (to UTF-8, after SASLprep for SCRAM) first.
 *   tacky::crypto::equal A B                    -> 1 or 0
 *       Whether two byte strings are equal, in time that depends on their
 *       lengths alone: for comparing a MAC or a server signature.
 *
 *
 * OTR version 3 (tacky_crypto.h's last section), the protocol's every key
 * and secret behind a handle, public bytes in and out (the protocol itself
 * is the Tcl package tacky::otr):
 *   tacky::crypto::otr::dsa_generate | dsa_import PRIV   -> otrdsaN
 *   tacky::crypto::otr::dsa_export H                     -> the private format
 *       (BYTE 1, MPIs p q g y x: to store, sealed in the account's store)
 *   tacky::crypto::otr::dsa_public H                     -> PUBKEY
 *   tacky::crypto::otr::dsa_fingerprint H                -> 20 bytes
 *   tacky::crypto::otr::dsa_sign H MAC32                 -> r || s (40 bytes)
 *   tacky::crypto::otr::dsa_verify PUBKEY MAC32 SIG      -> 1 or 0 (0 too for
 *       a key no OTR client makes)
 *   tacky::crypto::otr::fingerprint PUBKEY               -> 20 bytes
 *   tacky::crypto::otr::dh_new                           -> otrdhN
 *   tacky::crypto::otr::dh_public H                      -> MPI(g^x)
 *   tacky::crypto::otr::dh_commit H                      -> {AES_r(MPI(g^x)) SHA256(MPI(g^x))}
 *   tacky::crypto::otr::dh_reveal H                      -> r
 *   tacky::crypto::otr::dh_agree H MPI                   -> ssid (8 bytes)
 *   tacky::crypto::otr::dh_mac H m1|m2|m1p|m2p DATA      -> HMAC-SHA256 (32)
 *   tacky::crypto::otr::dh_verify H m1|m2|m1p|m2p DATA MAC -> 1 or 0
 *   tacky::crypto::otr::dh_crypt H c|cp DATA             -> AES128-CTR, zero IV
 *   tacky::crypto::otr::open_commit R ENC HASH           -> their MPI(g^x), or CRYPTO
 *       when ENC under R does not hash to HASH
 *   tacky::crypto::otr::dh_forget H                      (r and the AKE keys go)
 *   tacky::crypto::otr::dh_check MPI                     -> 1 for a legal D-H key
 *   tacky::crypto::otr::keys_new DH MPI                  -> otrkeysN
 *   tacky::crypto::otr::keys_encrypt|keys_decrypt K CTR8 DATA -> bytes
 *   tacky::crypto::otr::keys_mac K DATA                  -> HMAC-SHA1 (20)
 *   tacky::crypto::otr::keys_verify K DATA MAC           -> 1 or 0
 *   tacky::crypto::otr::keys_reveal K                    -> the receiving MAC key
 *   tacky::crypto::otr::smp_new                          -> otrsmpN
 *   tacky::crypto::otr::smp_step1|smp_step2b S OURFP THEIRFP SSID SECRET -> payload
 *   tacky::crypto::otr::smp_step2a S PAYLOAD
 *   tacky::crypto::otr::smp_step3 S PAYLOAD              -> payload
 *   tacky::crypto::otr::smp_step4 S PAYLOAD              -> {payload match}
 *   tacky::crypto::otr::smp_step5 S PAYLOAD              -> match
 *   tacky::crypto::otr::dsa_free|dh_free|keys_free|smp_free H
 * A handle is this interpreter's; a key, proof or step the object refuses
 * is a CRYPTO error, a wrong length an ARG one, an unknown handle BAD_HANDLE.
 *
 * MTProto 2.0 end-to-end encryption (Telegram's secret chats; tacky_crypto.h's
 * MTProto section): p, a, every D-H value and the key are 256 bytes
 * big-endian; X is 0 for what the chat's creator sends, 8 for the other
 * side's (the SENDER's for open); fingerprints are decimal integers.
 *   tacky::crypto::mtproto::dh_check P G ?PEER?      -> 1, or CRYPTO "p is not a
 *       safe prime" | "g N is not one of 2 to 7" | "g 5 needs p mod 5 in {1,4}"
 *       (each g's condition so) | "peer value out of range"
 *   tacky::crypto::mtproto::dh_keypair P G RANDOM    -> {A GA}, A = 256 OS bytes
 *       XOR RANDOM (messages.dhConfig's), GA = g^A mod p; P and G as dh_check
 *   tacky::crypto::mtproto::dh_agree P A PEER        -> KEY, PEER^A mod p
 *   tacky::crypto::mtproto::key_fingerprint KEY      -> int64, the last 8 bytes
 *       of SHA-1(KEY) little-endian
 *   tacky::crypto::mtproto::seal KEY X TL            -> MSGKEY(16) || CT
 *   tacky::crypto::mtproto::open KEY X MSGKEY CT     -> TL, or CRYPTO "message
 *       key mismatch", one text for every failure
 *   tacky::crypto::mtproto::ige_new KEY IV encrypt|decrypt -> igeN (AES-256-IGE,
 *       IV 32 bytes c_0 || p_0)
 *   tacky::crypto::mtproto::ige_update H BYTES       -> BYTES (whole blocks, the
 *       chain continuing across calls)
 *   tacky::crypto::mtproto::ige_free H
 *   tacky::crypto::mtproto::file_fingerprint KEY IV  -> int32, md5(KEY || IV)
 *       bytes 0..4 XOR 4..8 little-endian
 *
 * Apart from OTR's handles, no state and no JSON: the Tcl byte array is
 * the whole marshalling layer. Errors raise with -errorcode {TACKY tacky::crypto <code> <NAME>}, NAME
 * one of ARG, CRYPTO, NOTFOUND, INTERNAL. An AEAD failure never says which
 * check failed. INTERNAL is no verdict on the input: tacky-crypto caught a
 * panic of its own or was handed a NULL (a bug on this side, never the
 * peer's forgery), from the OTR and MTProto commands.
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
#define TACKYCRYPTO_E_INTERNAL 4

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

    if (seal ? objc != 5 : (objc != 4 && objc != 5)) {
        return atcl_wrong_args(interp, 1, objv, seal ? "key iv in out" : "key iv in ?out?");
    }
    if ((key = atcl_bytes(interp, objv[1], &keyLen)) == NULL) return TCL_ERROR;
    if ((iv = atcl_bytes(interp, objv[2], &ivLen)) == NULL) return TCL_ERROR;
    if (keyLen != 16 && keyLen != 32) return fail(interp, TACKYCRYPTO_E_ARG, "the key is 16 or 32 bytes");
    if (ivLen != 12 && ivLen != 16) return fail(interp, TACKYCRYPTO_E_ARG, "the iv is 12 or 16 bytes");
    if ((in = Tcl_FSOpenFileChannel(interp, objv[3], "rb", 0)) == NULL) return TCL_ERROR;
    if (objc == 5 && (out = Tcl_FSOpenFileChannel(interp, objv[4], "wb", 0666)) == NULL) goto done;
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
    if (out != NULL) {
        Tcl_Channel c = out;
        out = NULL;
        if (Tcl_Close(interp, c) != TCL_OK) goto done;
    }
    Tcl_ResetResult(interp);
    rc = TCL_OK;
done:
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
    unsigned char *buf;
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
    buf = (unsigned char *) Tcl_Alloc((size_t) prefixLen + 21);
    memcpy(buf, prefix, (size_t) prefixLen);
    counter = (uint64_t) start;
    for (tries = 0; tries < (uint64_t) max; tries++) {
        int n = snprintf((char *) buf + prefixLen, 21, "%llu", (unsigned long long) counter);
        int hit = 1;
        if (tacky_crypto_digest(TACKY_CRYPTO_SHA256, buf, (size_t) prefixLen + (size_t) n,
                                digest, sizeof digest) != 0) {
            Tcl_Free((char *) buf);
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
            Tcl_Free((char *) buf);
            Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) counter));
            return TCL_OK;
        }
        if (counter == UINT64_MAX) break;
        counter++;
    }
    Tcl_Free((char *) buf);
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

/* ---- OTR version 3 -----------------------------------------------------------
 *
 * The objects of tacky_crypto.h's OTR section, one handle table each in the
 * interpreter (otrdsaN, otrdhN, otrkeysN, otrsmpN), freed and wiped by the
 * matching *_free or when the interpreter goes. Every command takes and
 * gives public bytes only; the private exponents, the session keys, r and
 * SMP's secrets stay behind the handle. The header comment lists them.
 */

/* The tables' closers take void *, as atcl_closer is called: a typed
 * *_free called through a cast pointer is undefined (and what
 * -fsanitize=function and CFI refuse). */
static void otr_dsa_close(void *p)  { tacky_otr_dsa_free((tacky_otr_dsa_t *) p); }
static void otr_dh_close(void *p)   { tacky_otr_dh_free((tacky_otr_dh_t *) p); }
static void otr_keys_close(void *p) { tacky_otr_keys_free((tacky_otr_keys_t *) p); }
static void otr_smp_close(void *p)  { tacky_otr_smp_free((tacky_otr_smp_t *) p); }

static atcl_handles *
otr_table(Tcl_Interp *interp, int kind)
{
    switch (kind) {
    case 0: return atcl_handles_get(interp, PKG "_otrdsa", "otrdsa", otr_dsa_close);
    case 1: return atcl_handles_get(interp, PKG "_otrdh", "otrdh", otr_dh_close);
    case 2: return atcl_handles_get(interp, PKG "_otrkeys", "otrkeys", otr_keys_close);
    default: return atcl_handles_get(interp, PKG "_otrsmp", "otrsmp", otr_smp_close);
    }
}

#define OTR_DSA  0
#define OTR_DH   1
#define OTR_KEYS 2
#define OTR_SMP  3

static void *
otr_get(Tcl_Interp *interp, int kind, Tcl_Obj *name)
{
    return atcl_handle_get(interp, otr_table(interp, kind), name, PKG);
}

/* A call's status as the command's: 0 is TCL_OK, a code an error naming
 * what failed: ARG for a length or argument, INTERNAL for a panic tacky-crypto
 * caught or a NULL it was handed (tacky-crypto's E_INTERNAL exists so a bug
 * does not read as a forgery; this keeps it apart), CRYPTO for the rest (a
 * proof, key or state the object refused, or no randomness, said so). */
static int
otr_status(Tcl_Interp *interp, int rc, const char *what)
{
    char msg[160];
    int code = TACKYCRYPTO_E_CRYPTO;
    if (rc == 0) return TCL_OK;
    if (rc == TACKY_CRYPTO_E_ARG || rc == TACKY_CRYPTO_E_LENGTH) {
        code = TACKYCRYPTO_E_ARG;
    } else if (rc == TACKY_CRYPTO_E_INTERNAL || rc == TACKY_CRYPTO_E_NULL) {
        code = TACKYCRYPTO_E_INTERNAL;
    }
    if (rc == TACKY_CRYPTO_E_RANDOM) {
        snprintf(msg, sizeof msg, "%s failed: the operating system gave no random bytes", what);
    } else if (code == TACKYCRYPTO_E_INTERNAL) {
        snprintf(msg, sizeof msg, "%s failed: internal error (tacky-crypto code %d)", what, rc);
    } else {
        snprintf(msg, sizeof msg, "%s failed (tacky-crypto code %d)", what, rc);
    }
    return fail(interp, code, msg);
}

/* Bytes of an exact length, or an ARG error. */
static const unsigned char *
otr_fixed(Tcl_Interp *interp, Tcl_Obj *obj, Tcl_Size want, const char *what)
{
    Tcl_Size len;
    char msg[96];
    const unsigned char *p = atcl_bytes(interp, obj, &len);
    if (p == NULL) return NULL;
    if (len != want) {
        snprintf(msg, sizeof msg, "%s must be %ld bytes", what, (long) want);
        fail(interp, TACKYCRYPTO_E_ARG, msg);
        return NULL;
    }
    return p;
}

static int
otr_free_cmd(Tcl_Interp *interp, int kind, Tcl_Size objc, Tcl_Obj *const objv[])
{
    void *p;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if (otr_get(interp, kind, objv[1]) == NULL) return TCL_ERROR;
    p = atcl_handle_take(otr_table(interp, kind), objv[1]);
    otr_table(interp, kind)->closer(p);
    return TCL_OK;
}

static int
OtrFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    return otr_free_cmd(interp, (int) (intptr_t) cd, objc, objv);
}

/* -- the long-term key -- */

static int
OtrDsaGenerateCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dsa_t *key = NULL;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if (otr_status(interp, tacky_otr_dsa_generate(&key), "key generation") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_handle_new(otr_table(interp, OTR_DSA), key));
    return TCL_OK;
}

static int
OtrDsaImportCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dsa_t *key = NULL;
    const unsigned char *bytes;
    Tcl_Size len;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "privateKey");
    if ((bytes = atcl_bytes(interp, objv[1], &len)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dsa_import(bytes, (size_t) len, &key), "key import") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_handle_new(otr_table(interp, OTR_DSA), key));
    return TCL_OK;
}

/* dsa_export and dsa_public: cd 1 for the private format. */
static int
OtrDsaBytesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dsa_t *key;
    unsigned char *out;
    size_t cap = TACKY_OTR_DSA_EXPORT_MAX, len = 0;
    int rc;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "key");
    if ((key = (tacky_otr_dsa_t *) otr_get(interp, OTR_DSA, objv[1])) == NULL) return TCL_ERROR;
    out = scratch(cap);
    rc = cd ? tacky_otr_dsa_export(key, out, cap, &len) : tacky_otr_dsa_public(key, out, cap, &len);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    scratch_free(out, cap);
    return otr_status(interp, rc, "key export");
}

static int
OtrDsaFingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dsa_t *key;
    unsigned char fp[20];
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "key");
    if ((key = (tacky_otr_dsa_t *) otr_get(interp, OTR_DSA, objv[1])) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dsa_fingerprint(key, fp), "fingerprint") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(fp, sizeof fp));
    return TCL_OK;
}

static int
OtrDsaSignCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dsa_t *key;
    const unsigned char *m;
    unsigned char sig[40];
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "key mac32");
    if ((key = (tacky_otr_dsa_t *) otr_get(interp, OTR_DSA, objv[1])) == NULL) return TCL_ERROR;
    if ((m = otr_fixed(interp, objv[2], 32, "the signed MAC")) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dsa_sign(key, m, sig), "signing") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(sig, sizeof sig));
    return TCL_OK;
}

/* 1 for a valid signature, 0 for a wrong one or a key no OTR client has. */
static int
OtrDsaVerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *pub, *m, *sig;
    Tcl_Size pubLen, sigLen;
    int valid = 0, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "pubkey mac32 signature");
    if ((pub = atcl_bytes(interp, objv[1], &pubLen)) == NULL) return TCL_ERROR;
    if ((m = otr_fixed(interp, objv[2], 32, "the signed MAC")) == NULL) return TCL_ERROR;
    if ((sig = atcl_bytes(interp, objv[3], &sigLen)) == NULL) return TCL_ERROR;
    rc = tacky_otr_dsa_verify(pub, (size_t) pubLen, m, sig, (size_t) sigLen, &valid);
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(rc == 0 && valid == 1));
    return TCL_OK;
}

static int
OtrFingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *pub;
    Tcl_Size pubLen;
    unsigned char fp[20];
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "pubkey");
    if ((pub = atcl_bytes(interp, objv[1], &pubLen)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_fingerprint(pub, (size_t) pubLen, fp), "fingerprint") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(fp, sizeof fp));
    return TCL_OK;
}

/* -- D-H key pairs and the AKE -- */

static int
otr_mac_of(Tcl_Interp *interp, Tcl_Obj *obj, int *which)
{
    static const char *names[] = { "m1", "m2", "m1p", "m2p", NULL };
    int i;
    if (Tcl_GetIndexFromObj(interp, obj, names, "MAC key", 0, &i) != TCL_OK) return TCL_ERROR;
    *which = TACKY_OTR_M1 + i;
    return TCL_OK;
}

static int
OtrDhNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh = NULL;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if (otr_status(interp, tacky_otr_dh_new(&dh), "key generation") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_handle_new(otr_table(interp, OTR_DH), dh));
    return TCL_OK;
}

static int
OtrDhPublicCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    unsigned char out[TACKY_OTR_MPI_MAX];
    size_t len = 0;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "dh");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_public(dh, out, sizeof out, &len), "public key") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    return TCL_OK;
}

static int
OtrDhCommitCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    unsigned char out[TACKY_OTR_MPI_MAX], hash[32];
    size_t len = 0;
    Tcl_Obj *pair;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "dh");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_commit(dh, out, sizeof out, &len, hash), "commitment") != TCL_OK) return TCL_ERROR;
    pair = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, pair, atcl_new_bytes(out, len));
    Tcl_ListObjAppendElement(NULL, pair, atcl_new_bytes(hash, sizeof hash));
    Tcl_SetObjResult(interp, pair);
    return TCL_OK;
}

static int
OtrDhRevealCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    unsigned char r[16];
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "dh");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_reveal(dh, r), "reveal") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(r, sizeof r));
    return TCL_OK;
}

static int
OtrDhAgreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    const unsigned char *mpi;
    Tcl_Size len;
    unsigned char ssid[8];
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "dh theirMpi");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if ((mpi = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_agree(dh, mpi, (size_t) len, ssid), "key agreement") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(ssid, sizeof ssid));
    return TCL_OK;
}

static int
OtrDhMacCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    const unsigned char *data;
    Tcl_Size len;
    unsigned char out[32];
    int which;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "dh m1|m2|m1p|m2p data");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (otr_mac_of(interp, objv[2], &which) != TCL_OK) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[3], &len)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_mac(dh, which, data, (size_t) len, out), "MAC") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(out, sizeof out));
    return TCL_OK;
}

static int
OtrDhVerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    const unsigned char *data, *mac;
    Tcl_Size len, macLen;
    int which, valid = 0;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "dh m1|m2|m1p|m2p data mac");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (otr_mac_of(interp, objv[2], &which) != TCL_OK) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[3], &len)) == NULL) return TCL_ERROR;
    if ((mac = atcl_bytes(interp, objv[4], &macLen)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_dh_verify(dh, which, data, (size_t) len, mac, (size_t) macLen, &valid),
                   "MAC check") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(valid == 1));
    return TCL_OK;
}

static int
OtrDhCryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *names[] = { "c", "cp", NULL };
    tacky_otr_dh_t *dh;
    const unsigned char *data;
    Tcl_Size len;
    unsigned char *out;
    size_t outLen = 0;
    int i, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "dh c|cp data");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetIndexFromObj(interp, objv[2], names, "AES key", 0, &i) != TCL_OK) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[3], &len)) == NULL) return TCL_ERROR;
    out = scratch((size_t) len);
    rc = tacky_otr_dh_crypt(dh, TACKY_OTR_C + i, data, (size_t) len, out, (size_t) len, &outLen);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, outLen));
    scratch_free(out, (size_t) len);
    return otr_status(interp, rc, "AES");
}

static int
OtrOpenCommitCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *r, *enc, *hash;
    Tcl_Size len;
    unsigned char *out;
    size_t outLen = 0;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "r encrypted hash");
    if ((r = otr_fixed(interp, objv[1], 16, "r")) == NULL) return TCL_ERROR;
    if ((enc = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if ((hash = otr_fixed(interp, objv[3], 32, "the hash")) == NULL) return TCL_ERROR;
    out = scratch((size_t) len);
    rc = tacky_otr_open_commit(r, enc, (size_t) len, hash, out, (size_t) len, &outLen);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, outLen));
    scratch_free(out, (size_t) len);
    return otr_status(interp, rc, "opening the commitment");
}

static int
OtrDhForgetCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "dh");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    return otr_status(interp, tacky_otr_dh_forget(dh), "forget");
}

static int
OtrDhCheckCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *mpi;
    Tcl_Size len;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "mpi");
    if ((mpi = atcl_bytes(interp, objv[1], &len)) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(tacky_otr_dh_check(mpi, (size_t) len) == 0));
    return TCL_OK;
}

/* -- a pairing's keys -- */

static int
OtrKeysNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_dh_t *dh;
    tacky_otr_keys_t *keys = NULL;
    const unsigned char *mpi;
    Tcl_Size len;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "dh theirMpi");
    if ((dh = (tacky_otr_dh_t *) otr_get(interp, OTR_DH, objv[1])) == NULL) return TCL_ERROR;
    if ((mpi = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_keys_new(dh, mpi, (size_t) len, &keys), "key derivation") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_handle_new(otr_table(interp, OTR_KEYS), keys));
    return TCL_OK;
}

/* keys_encrypt (cd 1) and keys_decrypt. */
static int
OtrKeysCryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_keys_t *keys;
    const unsigned char *ctr, *data;
    Tcl_Size len;
    unsigned char *out;
    size_t outLen = 0;
    int rc;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "keys ctr8 data");
    if ((keys = (tacky_otr_keys_t *) otr_get(interp, OTR_KEYS, objv[1])) == NULL) return TCL_ERROR;
    if ((ctr = otr_fixed(interp, objv[2], 8, "the counter")) == NULL) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[3], &len)) == NULL) return TCL_ERROR;
    out = scratch((size_t) len);
    rc = cd ? tacky_otr_keys_encrypt(keys, ctr, data, (size_t) len, out, (size_t) len, &outLen)
            : tacky_otr_keys_decrypt(keys, ctr, data, (size_t) len, out, (size_t) len, &outLen);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, outLen));
    scratch_free(out, (size_t) len);
    return otr_status(interp, rc, "AES");
}

static int
OtrKeysMacCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_keys_t *keys;
    const unsigned char *data;
    Tcl_Size len;
    unsigned char out[20];
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "keys data");
    if ((keys = (tacky_otr_keys_t *) otr_get(interp, OTR_KEYS, objv[1])) == NULL) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_keys_mac(keys, data, (size_t) len, out), "MAC") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(out, sizeof out));
    return TCL_OK;
}

static int
OtrKeysVerifyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_keys_t *keys;
    const unsigned char *data, *mac;
    Tcl_Size len, macLen;
    int valid = 0;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "keys data mac");
    if ((keys = (tacky_otr_keys_t *) otr_get(interp, OTR_KEYS, objv[1])) == NULL) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if ((mac = atcl_bytes(interp, objv[3], &macLen)) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_keys_verify(keys, data, (size_t) len, mac, (size_t) macLen, &valid),
                   "MAC check") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(valid == 1));
    return TCL_OK;
}

static int
OtrKeysRevealCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_keys_t *keys;
    unsigned char out[20];
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "keys");
    if ((keys = (tacky_otr_keys_t *) otr_get(interp, OTR_KEYS, objv[1])) == NULL) return TCL_ERROR;
    if (otr_status(interp, tacky_otr_keys_reveal(keys, out), "reveal") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_new_bytes(out, sizeof out));
    return TCL_OK;
}

/* -- SMP -- */

static int
OtrSmpNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_smp_t *smp = NULL;
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    if (otr_status(interp, tacky_otr_smp_new(&smp), "SMP") != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, atcl_handle_new(otr_table(interp, OTR_SMP), smp));
    return TCL_OK;
}

/* smp_step1 (cd 1) and smp_step2b: SMP OURS THEIRS SSID SECRET. */
static int
OtrSmpSecretCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_smp_t *smp;
    const unsigned char *ours, *theirs, *ssid, *secret;
    Tcl_Size secretLen;
    unsigned char *out;
    size_t len = 0;
    int rc;
    if (objc != 6) return atcl_wrong_args(interp, 1, objv, "smp ourFingerprint theirFingerprint ssid secret");
    if ((smp = (tacky_otr_smp_t *) otr_get(interp, OTR_SMP, objv[1])) == NULL) return TCL_ERROR;
    if ((ours = otr_fixed(interp, objv[2], 20, "a fingerprint")) == NULL) return TCL_ERROR;
    if ((theirs = otr_fixed(interp, objv[3], 20, "a fingerprint")) == NULL) return TCL_ERROR;
    if ((ssid = otr_fixed(interp, objv[4], 8, "the ssid")) == NULL) return TCL_ERROR;
    if ((secret = atcl_bytes(interp, objv[5], &secretLen)) == NULL) return TCL_ERROR;
    out = scratch(TACKY_OTR_SMP_MAX);
    rc = cd ? tacky_otr_smp_step1(smp, ours, theirs, ssid, secret, (size_t) secretLen, out, TACKY_OTR_SMP_MAX, &len)
            : tacky_otr_smp_step2b(smp, ours, theirs, ssid, secret, (size_t) secretLen, out, TACKY_OTR_SMP_MAX, &len);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    scratch_free(out, TACKY_OTR_SMP_MAX);
    return otr_status(interp, rc, "SMP");
}

/* smp_step2a (cd 2), smp_step3 (3), smp_step4 (4), smp_step5 (5): SMP PAYLOAD. */
static int
OtrSmpStepCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_otr_smp_t *smp;
    const unsigned char *payload;
    Tcl_Size plen;
    unsigned char *out;
    size_t len = 0;
    int rc, match = 0, step = (int) (intptr_t) cd;
    Tcl_Obj *pair;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "smp payload");
    if ((smp = (tacky_otr_smp_t *) otr_get(interp, OTR_SMP, objv[1])) == NULL) return TCL_ERROR;
    if ((payload = atcl_bytes(interp, objv[2], &plen)) == NULL) return TCL_ERROR;
    out = scratch(TACKY_OTR_SMP_MAX);
    switch (step) {
    case 2: rc = tacky_otr_smp_step2a(smp, payload, (size_t) plen); break;
    case 3: rc = tacky_otr_smp_step3(smp, payload, (size_t) plen, out, TACKY_OTR_SMP_MAX, &len); break;
    case 4: rc = tacky_otr_smp_step4(smp, payload, (size_t) plen, out, TACKY_OTR_SMP_MAX, &len, &match); break;
    default: rc = tacky_otr_smp_step5(smp, payload, (size_t) plen, &match); break;
    }
    if (rc == 0) {
        if (step == 3) {
            Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
        } else if (step == 4) {
            pair = Tcl_NewListObj(0, NULL);
            Tcl_ListObjAppendElement(NULL, pair, atcl_new_bytes(out, len));
            Tcl_ListObjAppendElement(NULL, pair, Tcl_NewBooleanObj(match));
            Tcl_SetObjResult(interp, pair);
        } else if (step == 5) {
            Tcl_SetObjResult(interp, Tcl_NewBooleanObj(match));
        }
    }
    scratch_free(out, TACKY_OTR_SMP_MAX);
    return otr_status(interp, rc, "SMP");
}

static void
otr_init(Tcl_Interp *interp)
{
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dsa_generate", OtrDsaGenerateCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dsa_import", OtrDsaImportCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dsa_export", OtrDsaBytesCmd, (void *) (intptr_t) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dsa_public", OtrDsaBytesCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dsa_fingerprint", OtrDsaFingerprintCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dsa_sign", OtrDsaSignCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dsa_verify", OtrDsaVerifyCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dsa_free", OtrFreeCmd, (void *) (intptr_t) OTR_DSA, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::fingerprint", OtrFingerprintCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_new", OtrDhNewCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_public", OtrDhPublicCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_commit", OtrDhCommitCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_reveal", OtrDhRevealCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_agree", OtrDhAgreeCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_mac", OtrDhMacCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_verify", OtrDhVerifyCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_crypt", OtrDhCryptCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::open_commit", OtrOpenCommitCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_forget", OtrDhForgetCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_check", OtrDhCheckCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::dh_free", OtrFreeCmd, (void *) (intptr_t) OTR_DH, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::keys_new", OtrKeysNewCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::keys_encrypt", OtrKeysCryptCmd, (void *) (intptr_t) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::keys_decrypt", OtrKeysCryptCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::keys_mac", OtrKeysMacCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::keys_verify", OtrKeysVerifyCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::keys_reveal", OtrKeysRevealCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::keys_free", OtrFreeCmd, (void *) (intptr_t) OTR_KEYS, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::smp_new", OtrSmpNewCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::smp_step1", OtrSmpSecretCmd, (void *) (intptr_t) 1, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::smp_step2a", OtrSmpStepCmd, (void *) (intptr_t) 2, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::smp_step2b", OtrSmpSecretCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::smp_step3", OtrSmpStepCmd, (void *) (intptr_t) 3, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::smp_step4", OtrSmpStepCmd, (void *) (intptr_t) 4, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::smp_step5", OtrSmpStepCmd, (void *) (intptr_t) 5, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::otr::smp_free", OtrFreeCmd, (void *) (intptr_t) OTR_SMP, NULL);
}

/* ---- MTProto 2.0 end-to-end encryption ---------------------------------------
 *
 * tacky_crypto.h's MTProto section, for Telegram's secret chats: stateless
 * bytes-in, bytes-out calls (the shared key is the caller's to store), and
 * one handle table (igeN) for the streaming AES-256-IGE cipher a file goes
 * through. The header comment lists the commands.
 */

static void ige_close(void *p) { tacky_mtproto_ige_free((tacky_mtproto_ige_t *) p); }

static atcl_handles *
ige_table(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, PKG "_mtproto_ige", "ige", ige_close);
}

/* g's condition on p as the message says it, or NULL when g is one of 2 to
 * 7 and p meets it (security_guidelines; the same table as
 * tacky-crypto's, here only to word the error). */
static const char *
mtproto_generator_text(const unsigned char *p, int g, char *buf, size_t n)
{
    static const struct { int m; const char *ok; } cond[8] = {
        { 0, NULL }, { 0, NULL }, { 8, "7" }, { 3, "2" }, { 1, "0" }, { 5, "1,4" }, { 24, "19,23" }, { 7, "3,5,6" },
    };
    unsigned r = 0;
    int i;
    char want[12];
    if (g < 2 || g > 7) {
        snprintf(buf, n, "g %d is not one of 2 to 7", g);
        return buf;
    }
    for (i = 0; i < TACKY_MTPROTO_KEY_LEN; i++) r = (r * 256 + p[i]) % (unsigned) cond[g].m;
    snprintf(want, sizeof want, "%u", r);
    for (const char *s = cond[g].ok; *s; ) {
        size_t len = strcspn(s, ",");
        if (len == strlen(want) && strncmp(s, want, len) == 0) return NULL;
        s += len + (s[len] == ',');
    }
    snprintf(buf, n, "g %d needs p mod %d in {%s}", g, cond[g].m, cond[g].ok);
    return buf;
}

/* The error of a D-H call over p and g that failed with `rc`. */
static int
mtproto_group_error(Tcl_Interp *interp, const unsigned char *p, int g, int rc)
{
    char buf[96];
    const char *text;
    if (rc == TACKY_CRYPTO_E_RANDOM) return fail(interp, TACKYCRYPTO_E_CRYPTO, "the operating system gave no random bytes");
    if (rc == TACKY_CRYPTO_E_INTERNAL || rc == TACKY_CRYPTO_E_NULL) return otr_status(interp, rc, "the group check");
    text = mtproto_generator_text(p, g, buf, sizeof buf);
    return fail(interp, TACKYCRYPTO_E_CRYPTO, text ? text : "p is not a safe prime");
}

/* x: 0 or 8, else an ARG error. */
static int
mtproto_side(Tcl_Interp *interp, Tcl_Obj *obj, int *x)
{
    if (Tcl_GetIntFromObj(interp, obj, x) != TCL_OK) return TCL_ERROR;
    if (*x != 0 && *x != 8) return fail(interp, TACKYCRYPTO_E_ARG, "x must be 0 or 8");
    return TCL_OK;
}

static int
MtprotoDhCheckCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *p, *peer;
    Tcl_Size peerLen;
    int g, rc;
    (void) cd;
    if (objc != 3 && objc != 4) return atcl_wrong_args(interp, 1, objv, "p g ?peer?");
    /* G first: one value passed as both P and G would have its byte array
     * freed by the integer conversion under `p` (as omemo.c's decrypt). */
    if (Tcl_GetIntFromObj(interp, objv[2], &g) != TCL_OK) return TCL_ERROR;
    if ((p = otr_fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "p")) == NULL) return TCL_ERROR;
    if ((rc = tacky_mtproto_dh_check(p, g, NULL, 0)) != 0) return mtproto_group_error(interp, p, g, rc);
    if (objc == 4) {
        if ((peer = atcl_bytes(interp, objv[3], &peerLen)) == NULL) return TCL_ERROR;
        if ((rc = tacky_mtproto_dh_check(p, g, peer, (size_t) peerLen)) != 0) {
            if (rc == TACKY_CRYPTO_E_INTERNAL || rc == TACKY_CRYPTO_E_NULL) return otr_status(interp, rc, "the peer check");
            return fail(interp, TACKYCRYPTO_E_CRYPTO, "peer value out of range");
        }
    }
    Tcl_SetObjResult(interp, Tcl_NewBooleanObj(1));
    return TCL_OK;
}

static int
MtprotoDhKeypairCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *p, *random;
    unsigned char a[TACKY_MTPROTO_KEY_LEN], ga[TACKY_MTPROTO_KEY_LEN];
    Tcl_Obj *pair[2];
    int g, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "p g random");
    if (Tcl_GetIntFromObj(interp, objv[2], &g) != TCL_OK) return TCL_ERROR;   /* G first, as dh_check */
    if ((p = otr_fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "p")) == NULL) return TCL_ERROR;
    if ((random = otr_fixed(interp, objv[3], TACKY_MTPROTO_KEY_LEN, "the server's random")) == NULL) return TCL_ERROR;
    if ((rc = tacky_mtproto_dh_keypair(p, g, random, a, ga)) != 0) return mtproto_group_error(interp, p, g, rc);
    pair[0] = atcl_new_bytes(a, sizeof a);
    pair[1] = atcl_new_bytes(ga, sizeof ga);
    tacky_crypto_memzero(a, sizeof a);
    Tcl_SetObjResult(interp, Tcl_NewListObj(2, pair));
    return TCL_OK;
}

static int
MtprotoDhAgreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *p, *a, *peer;
    unsigned char key[TACKY_MTPROTO_KEY_LEN];
    Tcl_Size peerLen;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "p a peer");
    if ((p = otr_fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "p")) == NULL) return TCL_ERROR;
    if ((a = otr_fixed(interp, objv[2], TACKY_MTPROTO_KEY_LEN, "a")) == NULL) return TCL_ERROR;
    if ((peer = atcl_bytes(interp, objv[3], &peerLen)) == NULL) return TCL_ERROR;
    if ((rc = tacky_mtproto_dh_agree(p, a, peer, (size_t) peerLen, key)) != 0) {
        if (rc == TACKY_CRYPTO_E_INTERNAL || rc == TACKY_CRYPTO_E_NULL) return otr_status(interp, rc, "key agreement");
        /* g 4 has no condition on p: this asks about p alone. */
        return fail(interp, TACKYCRYPTO_E_CRYPTO, tacky_mtproto_dh_check(p, 4, NULL, 0) != 0
                                                      ? "p is not a safe prime" : "peer value out of range");
    }
    Tcl_SetObjResult(interp, atcl_new_bytes(key, sizeof key));
    tacky_crypto_memzero(key, sizeof key);
    return TCL_OK;
}

static int
MtprotoKeyFingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "key");
    if ((key = otr_fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "the key")) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) tacky_mtproto_key_fingerprint(key)));
    return TCL_OK;
}

static int
MtprotoSealCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *tl;
    unsigned char *out;
    Tcl_Size tlLen;
    size_t cap, len = 0;
    int x, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "key x tl");
    if (mtproto_side(interp, objv[2], &x) != TCL_OK) return TCL_ERROR;   /* X first, as dh_check's G */
    if ((key = otr_fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "the key")) == NULL) return TCL_ERROR;
    if ((tl = atcl_bytes(interp, objv[3], &tlLen)) == NULL) return TCL_ERROR;
    cap = (size_t) tlLen + TACKY_MTPROTO_SEAL_OVERHEAD;
    out = scratch(cap);
    rc = tacky_mtproto_seal(key, x, tl, (size_t) tlLen, out, cap, &len);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    scratch_free(out, cap);
    return otr_status(interp, rc, "sealing");
}

static int
MtprotoOpenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *mk, *ct;
    unsigned char *out;
    Tcl_Size ctLen;
    size_t len = 0;
    int x, rc;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "key x msgKey ciphertext");
    if (mtproto_side(interp, objv[2], &x) != TCL_OK) return TCL_ERROR;   /* X first, as seal */
    if ((key = otr_fixed(interp, objv[1], TACKY_MTPROTO_KEY_LEN, "the key")) == NULL) return TCL_ERROR;
    if ((mk = otr_fixed(interp, objv[3], 16, "the message key")) == NULL) return TCL_ERROR;
    if ((ct = atcl_bytes(interp, objv[4], &ctLen)) == NULL) return TCL_ERROR;
    /* The TL object is shorter than the ciphertext. */
    out = scratch((size_t) ctLen);
    rc = tacky_mtproto_open(key, x, mk, ct, (size_t) ctLen, out, (size_t) ctLen, &len);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    scratch_free(out, (size_t) ctLen);
    /* One text for every way a message fails to open; what is no verdict on
     * the message (a caught panic: INTERNAL) keeps its own code. */
    if (rc == 0 || rc == TACKY_CRYPTO_E_INVALID) {
        return rc == 0 ? TCL_OK : fail(interp, TACKYCRYPTO_E_CRYPTO, "message key mismatch");
    }
    return otr_status(interp, rc, "opening");
}

static int
MtprotoIgeNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *dirs[] = { "decrypt", "encrypt", NULL };
    const unsigned char *key, *iv;
    tacky_mtproto_ige_t *c;
    int encrypt;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "key iv encrypt|decrypt");
    if ((key = otr_fixed(interp, objv[1], 32, "the key")) == NULL) return TCL_ERROR;
    if ((iv = otr_fixed(interp, objv[2], 32, "the iv")) == NULL) return TCL_ERROR;
    if (Tcl_GetIndexFromObj(interp, objv[3], dirs, "direction", 0, &encrypt) != TCL_OK) return TCL_ERROR;
    if ((c = tacky_mtproto_ige_new(key, iv, encrypt)) == NULL) return fail(interp, TACKYCRYPTO_E_CRYPTO, "no cipher");
    Tcl_SetObjResult(interp, atcl_handle_new(ige_table(interp), c));
    return TCL_OK;
}

static int
MtprotoIgeUpdateCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_mtproto_ige_t *c;
    const unsigned char *in;
    unsigned char *out;
    Tcl_Size len;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "ige bytes");
    if ((c = (tacky_mtproto_ige_t *) atcl_handle_get(interp, ige_table(interp), objv[1], PKG)) == NULL) return TCL_ERROR;
    if ((in = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if (len % 16 != 0) return fail(interp, TACKYCRYPTO_E_ARG, "the input must be whole 16-byte blocks");
    out = scratch((size_t) len);
    rc = tacky_mtproto_ige_update(c, in, (size_t) len, out);
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_bytes(out, (size_t) len));
    scratch_free(out, (size_t) len);
    return otr_status(interp, rc, "IGE");
}

static int
MtprotoIgeFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "ige");
    if (atcl_handle_get(interp, ige_table(interp), objv[1], PKG) == NULL) return TCL_ERROR;
    tacky_mtproto_ige_free((tacky_mtproto_ige_t *) atcl_handle_take(ige_table(interp), objv[1]));
    return TCL_OK;
}

static int
MtprotoFileFingerprintCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const unsigned char *key, *iv;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "key iv");
    if ((key = otr_fixed(interp, objv[1], 32, "the key")) == NULL) return TCL_ERROR;
    if ((iv = otr_fixed(interp, objv[2], 32, "the iv")) == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_NewIntObj(tacky_mtproto_file_fingerprint(key, iv)));
    return TCL_OK;
}

static void
mtproto_init(Tcl_Interp *interp)
{
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::mtproto::dh_check", MtprotoDhCheckCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::mtproto::dh_keypair", MtprotoDhKeypairCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::mtproto::dh_agree", MtprotoDhAgreeCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::mtproto::key_fingerprint", MtprotoKeyFingerprintCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::mtproto::seal", MtprotoSealCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::mtproto::open", MtprotoOpenCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::mtproto::ige_new", MtprotoIgeNewCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::mtproto::ige_update", MtprotoIgeUpdateCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::mtproto::ige_free", MtprotoIgeFreeCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::crypto::mtproto::file_fingerprint", MtprotoFileFingerprintCmd, NULL, NULL);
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
    otr_init(interp);
    mtproto_init(interp);
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
