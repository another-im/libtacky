/*
 * livekit.c - the `tackylivekit` Tcl 9 extension, the package
 * `tacky::livekit`: the LiveKit client of tacky-livekit through its C ABI
 * (tacky_livekit.h): LiveKit's signalling as a state machine, the frame
 * cryptor with every participant's keys, and the key policy. What a call
 * on a LiveKit SFU needs natively, whoever hands out its token: MatrixRTC
 * (matrixrtc.tcl) and a MUX voice channel (muxvoice.tcl).
 *
 * It also carries the package `tacky::matrixrtc` (Tackymatrixrtc_Init),
 * the same commands under ::tacky::matrixrtc for the MatrixRTC module,
 * which a build with WITH_MATRIXRTC=1 alone registers: embed/extensions.h
 * calls Tackymatrixrtc_Init, deps.mk's _build/ext/matrixrtc/pkgIndex.tcl
 * the internal ::tacky::livekit::Matrixrtc (Tcl loads one file under one
 * prefix per interpreter). MatrixRTC has no native code of its own beyond
 * this client, its Matrix side being Tcl.
 *
 *   tacky::livekit session new ?-protocol 17? ?-sdk S? ?-version V? ?-auto-subscribe B? -> SESSION
 *   tacky::livekit session connect_url SESSION BASE JWT ?-reconnect B? ?-sid S? -> URL
 *   tacky::livekit session feed SESSION BYTES ?NOW_MS?       -> {EVENT ...}
 *   tacky::livekit session events SESSION                    -> {EVENT ...}
 *   tacky::livekit session out SESSION                       -> {BYTES ...}
 *   tacky::livekit session add_track SESSION -cid CID -kind audio|video ?-name N?
 *       ?-source S? ?-width N? ?-height N? ?-muted B? ?-stereo B? ?-disable-dtx B? ?-encrypted B?
 *       ?-layers 1|2|3?   (a video track's simulcast layers, lowest first)
 *   tacky::livekit session offer SESSION SDP                           -> ID
 *   tacky::livekit session answer SESSION SDP
 *   tacky::livekit session trickle SESSION publisher|subscriber|0|1 CANDIDATE ?-final?
 *   tacky::livekit session drop_track SESSION CID
 *   tacky::livekit session mute SESSION SID B
 *   tacky::livekit session subscribe SESSION SIDS B
 *   tacky::livekit session track_settings SESSION SID ?-disabled B? ?-quality N?
 *       ?-width N? ?-height N?
 *   tacky::livekit session leave | sync_state SESSION
 *   tacky::livekit session tick SESSION NOW_MS               -> {EVENT ...}
 *   tacky::livekit session state SESSION    -> idle|connecting|joined|resuming|closed
 *   tacky::livekit session free SESSION
 *   tacky::livekit cryptor new ?-keyring-size N? ?-key-size BITS? ?-ratchet-window N?
 *       ?-failure-tolerance N? ?-salt BYTES?                             -> CRYPTOR
 *   tacky::livekit cryptor set_key CRYPTOR PARTICIPANT INDEX MATERIAL
 *   tacky::livekit cryptor use CRYPTOR INDEX
 *   tacky::livekit cryptor ratchet CRYPTOR PARTICIPANT INDEX         -> BYTES
 *   tacky::livekit cryptor drop CRYPTOR PARTICIPANT
 *   tacky::livekit cryptor bind_track CRYPTOR TRACK PARTICIPANT
 *   tacky::livekit cryptor unbind_track CRYPTOR TRACK
 *   tacky::livekit cryptor sif_trailer CRYPTOR BYTES
 *   tacky::livekit cryptor encrypt CRYPTOR CODEC KEYFRAME SSRC RTP_TS BYTES -> BYTES
 *   tacky::livekit cryptor decrypt CRYPTOR PARTICIPANT CODEC KEYFRAME BYTES -> BYTES
 *   tacky::livekit cryptor events CRYPTOR                    -> {EVENT ...}
 *   tacky::livekit cryptor transform CRYPTOR                 -> {FN CTX}
 *   tacky::livekit cryptor release CTX
 *   tacky::livekit cryptor free CRYPTOR
 *   tacky::livekit policy new ?NOW_MS? ?-grace-ms N? ?-use-delay-ms N? ?-participant-limit N? -> POLICY
 *   tacky::livekit policy membership POLICY NOW_MS MEMBERS   -> {ACTION ...}
 *   tacky::livekit policy tick POLICY NOW_MS                 -> {ACTION ...}
 *   tacky::livekit policy actions POLICY                     -> {ACTION ...}
 *   tacky::livekit policy current_index POLICY                       -> N
 *   tacky::livekit policy free POLICY
 *
 * BYTES are byte arrays; everything else is text. PARTICIPANT "" is our own
 * key ring. CODEC is opus, vp8, vp9, h264, av1, h265 or its number; a track
 * source unknown, camera, microphone, screen_share, screen_share_audio or
 * its number. feed and tick return the events they caused (and `events`
 * whatever is left), membership and tick the actions. EVENT
 * and ACTION are dicts, the library's records converted (README.md lists
 * their keys). The handles are lksessionN, lkcryptorN and lkpolicyN,
 * freed by their `free` or with the interpreter; a transform context is
 * the cryptor's own reference, released by `cryptor release`.
 *
 * Errors raise with -errorcode {TACKY tacky::livekit STATUS LIVEKIT
 * NAME}, the ABI's negative status and its TACKY_LIVEKIT_E_* name without
 * the prefix (RANDOM, ENCODING, CRYPTO, STATE, NULL, LENGTH, INTERNAL,
 * ARGUMENT, UNSUPPORTED; OTHER for a status this file does not know), and
 * {TACKY tacky::livekit 1 ARG} for an argument the glue refuses before
 * the ABI sees it.
 *
 * In the browser build (platforms/wasm.mk) it also carries
 * tacky_wasm_frame_transform, the page's way into the frame transform
 * (below; no Tcl command).
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ext/common.h, rule 1).
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "../common.h"
#include "tacky_livekit.h"

#define PKG "tacky::livekit"
#define PKG_VERSION "0.1"

static const char *
code_name(int rc)
{
    switch (rc) {
    case TACKY_LIVEKIT_E_RANDOM:      return "RANDOM";
    case TACKY_LIVEKIT_E_ENCODING:    return "ENCODING";
    case TACKY_LIVEKIT_E_CRYPTO:      return "CRYPTO";
    case TACKY_LIVEKIT_E_STATE:       return "STATE";
    case TACKY_LIVEKIT_E_NULL:        return "NULL";
    case TACKY_LIVEKIT_E_LENGTH:      return "LENGTH";
    case TACKY_LIVEKIT_E_INTERNAL:    return "INTERNAL";
    case TACKY_LIVEKIT_E_ARGUMENT:    return "ARGUMENT";
    case TACKY_LIVEKIT_E_UNSUPPORTED: return "UNSUPPORTED";
    default:                            return "OTHER";
    }
}

static const char *
code_text(int rc)
{
    switch (rc) {
    case TACKY_LIVEKIT_E_RANDOM:      return "the operating system gave no random bytes";
    case TACKY_LIVEKIT_E_ENCODING:    return "not the bytes or text it claims to be";
    case TACKY_LIVEKIT_E_CRYPTO:      return "the frame did not decrypt";
    case TACKY_LIVEKIT_E_STATE:       return "the state does not allow it";
    case TACKY_LIVEKIT_E_NULL:        return "a NULL where LiveKit wanted a pointer";
    case TACKY_LIVEKIT_E_LENGTH:      return "a result larger than its buffer";
    case TACKY_LIVEKIT_E_INTERNAL:    return "an internal failure of the LiveKit client";
    case TACKY_LIVEKIT_E_ARGUMENT:    return "a parameter out of range";
    case TACKY_LIVEKIT_E_UNSUPPORTED: return "a codec the frame encryption does not support";
    default:                            return "a status the binding does not know";
    }
}

/* Raise the ABI's status as {TACKY tacky::livekit STATUS LIVEKIT NAME}. */
static int
fail(Tcl_Interp *interp, Tcl_Obj *const objv[], int rc)
{
    Tcl_Obj *ec = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("TACKY", -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj(PKG, -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewIntObj(rc));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj("LIVEKIT", -1));
    Tcl_ListObjAppendElement(NULL, ec, Tcl_NewStringObj(code_name(rc), -1));
    Tcl_SetObjErrorCode(interp, ec);
    Tcl_SetObjResult(interp, Tcl_ObjPrintf("%s: %s", Tcl_GetString(objv[0]), code_text(rc)));
    return TCL_ERROR;
}

/* An argument refused before the ABI sees it: {TACKY tacky::livekit 1 ARG}. */
static int
bad_arg(Tcl_Interp *interp, Tcl_Obj *msg)
{
    Tcl_SetErrorCode(interp, "TACKY", PKG, "1", "ARG", (char *) NULL);
    Tcl_SetObjResult(interp, msg);
    return TCL_ERROR;
}

/* ---- handles ------------------------------------------------------------- */

static void session_close(void *p) { tacky_livekit_session_free((tacky_livekit_session_t *) p); }
static void cryptor_close(void *p) { tacky_livekit_cryptor_free((tacky_livekit_cryptor_t *) p); }
static void policy_close(void *p)  { tacky_livekit_policy_free((tacky_livekit_policy_t *) p); }

typedef struct {
    const char *assoc, *prefix, *what;
    atcl_closer *closer;
} kind_t;

static const kind_t SESSION = {PKG "_session", "lksession", "session", session_close};
static const kind_t CRYPTOR = {PKG "_cryptor", "lkcryptor", "cryptor", cryptor_close};
static const kind_t POLICY  = {PKG "_policy",  "lkpolicy",  "policy",  policy_close};

static atcl_handles *
table(Tcl_Interp *interp, const kind_t *k)
{
    return atcl_handles_get(interp, k->assoc, k->prefix, k->closer);
}

static void *
handle_arg(Tcl_Interp *interp, const kind_t *k, Tcl_Obj *name)
{
    Tcl_HashEntry *e = Tcl_FindHashEntry(&table(interp, k)->table, Tcl_GetString(name));
    if (e == NULL) {
        bad_arg(interp, Tcl_ObjPrintf("no such %s %s handle: %s", PKG, k->what, Tcl_GetString(name)));
        return NULL;
    }
    return Tcl_GetHashValue(e);
}

static int
free_handle(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], const kind_t *k)
{
    void *p;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, k->what);
    if ((p = handle_arg(interp, k, objv[1])) == NULL) return TCL_ERROR;
    atcl_handle_take(table(interp, k), objv[1]);
    k->closer(p);
    return TCL_OK;
}

/* ---- values -------------------------------------------------------------- */

static int
int_arg(Tcl_Interp *interp, Tcl_Obj *o, long long lo, long long hi, const char *what, long long *out)
{
    Tcl_WideInt v;
    if (Tcl_GetWideIntFromObj(interp, o, &v) != TCL_OK) return TCL_ERROR;
    if (v < lo || v > hi) return bad_arg(interp, Tcl_ObjPrintf("%s out of range: %s", what, Tcl_GetString(o)));
    *out = (long long) v;
    return TCL_OK;
}

static int
bool_arg(Tcl_Interp *interp, Tcl_Obj *o, int *out)
{
    return Tcl_GetBooleanFromObj(interp, o, out);
}

static int
codec_arg(Tcl_Interp *interp, Tcl_Obj *o, int *out)
{
    static const char *const names[] = {"opus", "vp8", "vp9", "h264", "av1", "h265", NULL};
    int i;
    if (Tcl_GetIntFromObj(NULL, o, out) == TCL_OK) return TCL_OK;
    if (Tcl_GetIndexFromObj(interp, o, names, "codec", 0, &i) != TCL_OK) {
        Tcl_SetErrorCode(interp, "TACKY", PKG, "1", "ARG", (char *) NULL);
        return TCL_ERROR;
    }
    *out = i + 1;
    return TCL_OK;
}

/* A value nothing holds, freed. */
static void
drop_obj(Tcl_Obj *o)
{
    Tcl_IncrRefCount(o);
    Tcl_DecrRefCount(o);
}

/* A record of the ABI (tacky_livekit.h, "Records") as a Tcl value, or NULL
 * when the bytes are no record (never from a working library). */
static Tcl_Obj *
record_value(const uint8_t **p, const uint8_t *end, int depth)
{
    uint32_t n, i;
    uint8_t tag;
    Tcl_Obj *v;
#define NEED(k) do { if ((size_t) (end - *p) < (size_t) (k)) return NULL; } while (0)
#define U32() (*p += 4, (uint32_t) (*p)[-4] | (uint32_t) (*p)[-3] << 8 | (uint32_t) (*p)[-2] << 16 | (uint32_t) (*p)[-1] << 24)
    if (depth > 64) return NULL;
    NEED(1);
    tag = *(*p)++;
    switch (tag) {
    case 's':
    case 'b':
        NEED(4);
        n = U32();
        NEED(n);
        v = tag == 's' ? atcl_new_text((const char *) *p, n) : atcl_new_bytes(*p, n);
        *p += n;
        return v;
    case 'i': {
        uint64_t u = 0;
        NEED(8);
        for (i = 0; i < 8; i++) u |= (uint64_t) (*p)[i] << (8 * i);
        *p += 8;
        return Tcl_NewWideIntObj((Tcl_WideInt) u);
    }
    case 'l':
        NEED(4);
        n = U32();
        v = Tcl_NewListObj(0, NULL);
        for (i = 0; i < n; i++) {
            Tcl_Obj *item = record_value(p, end, depth + 1);
            if (item == NULL) { drop_obj(v); return NULL; }
            Tcl_ListObjAppendElement(NULL, v, item);
        }
        return v;
    case 'd':
        NEED(4);
        n = U32();
        v = Tcl_NewDictObj();
        for (i = 0; i < n; i++) {
            uint32_t k;
            Tcl_Obj *key, *item;
            NEED(4);
            k = U32();
            NEED(k);
            key = atcl_new_text((const char *) *p, k);
            *p += k;
            item = record_value(p, end, depth + 1);
            if (item == NULL) { drop_obj(key); drop_obj(v); return NULL; }
            Tcl_DictObjPut(NULL, v, key, item);
        }
        return v;
    default:
        return NULL;
    }
#undef NEED
#undef U32
}

typedef int (next_fn)(void *h, uint8_t *out, size_t cap, size_t *len);

/* Every record a next_* function has, as a list; `bytes` keeps each one as a
 * byte array (frames) instead of converting it. A record the first room
 * does not hold is asked for again in the size the ABI said. */
static int
drain(Tcl_Interp *interp, Tcl_Obj *const objv[], void *h, next_fn *next, int bytes)
{
    Tcl_Obj *list = Tcl_NewListObj(0, NULL);
    size_t room = 4096;
    uint8_t *buf = (uint8_t *) Tcl_Alloc(room);
    for (;;) {
        size_t len = 0;
        int rc = next(h, buf, room, &len);
        if (rc == TACKY_LIVEKIT_E_LENGTH && len > room) {
            room = len;
            buf = (uint8_t *) Tcl_Realloc(buf, room);
            continue;
        }
        if (rc == 0) break;
        if (rc != 1) {
            Tcl_Free(buf);
            drop_obj(list);
            return fail(interp, objv, rc < 0 ? rc : TACKY_LIVEKIT_E_INTERNAL);
        }
        if (bytes) {
            Tcl_ListObjAppendElement(NULL, list, atcl_new_bytes(buf, len));
        } else {
            const uint8_t *p = buf;
            Tcl_Obj *v = record_value(&p, buf + len, 0);
            if (v == NULL || p != buf + len) {
                if (v) drop_obj(v);
                Tcl_Free(buf);
                drop_obj(list);
                return fail(interp, objv, TACKY_LIVEKIT_E_ENCODING);
            }
            Tcl_ListObjAppendElement(NULL, list, v);
        }
    }
    Tcl_Free(buf);
    Tcl_SetObjResult(interp, list);
    return TCL_OK;
}

/* Options -name value after `first`, each looked up in `names`; the values
 * land in `vals` by index (NULL when absent). A flag (no value) is named in
 * `flags` by its index's bit. */
static int
options(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size first, const char *const names[],
        unsigned flags, Tcl_Obj *vals[])
{
    Tcl_Size i;
    for (i = first; i < objc; i++) {
        int k;
        if (Tcl_GetIndexFromObj(interp, objv[i], names, "option", 0, &k) != TCL_OK) {
            Tcl_SetErrorCode(interp, "TACKY", PKG, "1", "ARG", (char *) NULL);
            return TCL_ERROR;
        }
        if (flags & (1u << k)) {
            vals[k] = objv[i];
            continue;
        }
        if (i + 1 >= objc) return bad_arg(interp, Tcl_ObjPrintf("%s needs a value", Tcl_GetString(objv[i])));
        vals[k] = objv[++i];
    }
    return TCL_OK;
}

/* A dynamic array of C strings over a Tcl list's elements, which outlive it. */
static int
string_list(Tcl_Interp *interp, Tcl_Obj *list, const char ***out, Tcl_Size *n)
{
    Tcl_Obj **elems;
    Tcl_Size i;
    if (Tcl_ListObjGetElements(interp, list, n, &elems) != TCL_OK) return TCL_ERROR;
    *out = (const char **) Tcl_Alloc(sizeof(char *) * (size_t) (*n + 1));
    for (i = 0; i < *n; i++) (*out)[i] = Tcl_GetString(elems[i]);
    return TCL_OK;
}

/* ---- session ------------------------------------------------------------- */

static int session_next_event(void *h, uint8_t *out, size_t cap, size_t *len);

/* The time in milliseconds when the caller names none: Tcl's clock, the
 * same `clock milliseconds` a script reads. */
static long long
clock_ms(void)
{
    Tcl_Time t;
    Tcl_GetTime(&t);
    return (long long) t.sec * 1000 + t.usec / 1000;
}

static int
SessionNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const names[] = {"-sdk", "-version", "-auto-subscribe", "-protocol", NULL};
    Tcl_Obj *v[4] = {NULL, NULL, NULL, NULL};
    tacky_livekit_session_t *s = NULL;
    long long protocol;
    int auto_sub = 1, rc;
    (void) cd;
    if (options(interp, objc, objv, 1, names, 0, v) != TCL_OK) return TCL_ERROR;
    if (v[2] && bool_arg(interp, v[2], &auto_sub) != TCL_OK) return TCL_ERROR;
    /* The protocol is the library's (17); naming another is an error. */
    if (v[3] && int_arg(interp, v[3], 17, 17, "protocol", &protocol) != TCL_OK) return TCL_ERROR;
    rc = tacky_livekit_session_new(v[0] ? Tcl_GetString(v[0]) : NULL, v[1] ? Tcl_GetString(v[1]) : NULL,
                                     auto_sub, &s);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_handle_new(table(interp, &SESSION), s));
    return TCL_OK;
}

static int
SessionFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return free_handle(interp, objc, objv, &SESSION);
}

static int
SessionConnectUrlCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    /* -sid is taken for the caller's symmetry and not used: the session
     * resumes under the sid its own JoinResponse gave it. */
    static const char *const names[] = {"-reconnect", "-sid", NULL};
    Tcl_Obj *v[2] = {NULL, NULL};
    tacky_livekit_session_t *s;
    char buf[2048];
    char *out = buf;
    size_t len = 0;
    int resume = 0, rc;
    (void) cd;
    if (objc < 4) return atcl_wrong_args(interp, 1, objv, "session base jwt ?-reconnect bool? ?-sid sid?");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if (options(interp, objc, objv, 4, names, 0, v) != TCL_OK) return TCL_ERROR;
    if (v[0] && bool_arg(interp, v[0], &resume) != TCL_OK) return TCL_ERROR;
    rc = tacky_livekit_session_connect_url(s, Tcl_GetString(objv[2]), Tcl_GetString(objv[3]), resume,
                                             out, sizeof buf, &len);
    if (rc == TACKY_LIVEKIT_E_LENGTH && len > sizeof buf) {
        out = (char *) Tcl_Alloc(len);
        rc = tacky_livekit_session_connect_url(s, Tcl_GetString(objv[2]), Tcl_GetString(objv[3]), resume,
                                                 out, len, &len);
    }
    if (rc == 0) Tcl_SetObjResult(interp, atcl_new_text(out, len));
    if (out != buf) Tcl_Free(out);
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
SessionFeedCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_session_t *s;
    const unsigned char *data;
    Tcl_Size len;
    Tcl_WideInt now;
    int rc;
    (void) cd;
    if (objc != 3 && objc != 4) return atcl_wrong_args(interp, 1, objv, "session bytes ?now_ms?");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if ((data = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    if (objc == 4) {
        if (Tcl_GetWideIntFromObj(interp, objv[3], &now) != TCL_OK) return TCL_ERROR;
    } else {
        now = (Tcl_WideInt) clock_ms();
    }
    rc = tacky_livekit_session_feed(s, data, (size_t) len, (int64_t) now);
    if (rc != 0) return fail(interp, objv, rc);
    return drain(interp, objv, s, session_next_event, 0);
}

static int
session_next_event(void *h, uint8_t *out, size_t cap, size_t *len)
{
    return tacky_livekit_session_next_event((tacky_livekit_session_t *) h, out, cap, len);
}

static int
session_next_frame(void *h, uint8_t *out, size_t cap, size_t *len)
{
    return tacky_livekit_session_next_frame((tacky_livekit_session_t *) h, out, cap, len);
}

static int
SessionEventsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    void *s;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    return drain(interp, objv, s, session_next_event, 0);
}

static int
SessionOutCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    void *s;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    return drain(interp, objv, s, session_next_frame, 1);
}

static int
SessionAddTrackCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const kinds[] = {"audio", "video", NULL};
    static const char *const sources[] = {"unknown", "camera", "microphone", "screen_share", "screen_share_audio",
                                          NULL};
    static const char *const names[] = {"-source", "-width", "-height", "-muted", "-stereo", "-disable-dtx",
                                        "-encrypted", "-cid", "-kind", "-name", "-layers", NULL};
    Tcl_Obj *v[11] = {NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL};
    tacky_livekit_session_t *s;
    long long source = 0, width = 0, height = 0, layers = 1;
    int kind, src, muted = 0, stereo = 0, dtx = 0, encrypted = 1, rc;
    (void) cd;
    if (objc < 2) return atcl_wrong_args(interp, 1, objv, "session -cid cid -kind audio|video ?option value ...?");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if (options(interp, objc, objv, 2, names, 0, v) != TCL_OK) return TCL_ERROR;
    if (v[7] == NULL || v[8] == NULL) return bad_arg(interp, Tcl_NewStringObj("add_track needs -cid and -kind", -1));
    if (Tcl_GetIndexFromObj(interp, v[8], kinds, "kind", 0, &kind) != TCL_OK) {
        Tcl_SetErrorCode(interp, "TACKY", PKG, "1", "ARG", (char *) NULL);
        return TCL_ERROR;
    }
    if (v[0] && Tcl_GetIndexFromObj(NULL, v[0], sources, "source", 0, &src) == TCL_OK) {
        source = src;
    } else if (v[0]) {
        Tcl_WideInt n;
        if (Tcl_GetWideIntFromObj(NULL, v[0], &n) != TCL_OK || n < 0 || n > 4) {
            return bad_arg(interp, Tcl_ObjPrintf("bad source \"%s\": must be unknown, camera, microphone, "
                                                 "screen_share, screen_share_audio or 0 to 4", Tcl_GetString(v[0])));
        }
        source = n;
    }
    if ((v[1] && int_arg(interp, v[1], 0, UINT32_MAX, "width", &width) != TCL_OK)
        || (v[2] && int_arg(interp, v[2], 0, UINT32_MAX, "height", &height) != TCL_OK)
        || (v[3] && bool_arg(interp, v[3], &muted) != TCL_OK)
        || (v[4] && bool_arg(interp, v[4], &stereo) != TCL_OK)
        || (v[5] && bool_arg(interp, v[5], &dtx) != TCL_OK)
        || (v[6] && bool_arg(interp, v[6], &encrypted) != TCL_OK)
        || (v[10] && int_arg(interp, v[10], 1, 3, "layers", &layers) != TCL_OK)) {
        return TCL_ERROR;
    }
    rc = tacky_livekit_session_add_track_layers(s, Tcl_GetString(v[7]), Tcl_GetString(v[9] ? v[9] : v[7]), kind,
                                                  (int) source, (uint32_t) width, (uint32_t) height, muted, stereo,
                                                  dtx, encrypted, (uint32_t) layers);
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
SessionOfferCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_session_t *s;
    uint32_t id = 0;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "session sdp");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_livekit_session_offer(s, Tcl_GetString(objv[2]), &id);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) id));
    return TCL_OK;
}

static int
SessionAnswerCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_session_t *s;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "session sdp");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_livekit_session_answer(s, Tcl_GetString(objv[2]));
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
SessionTrickleCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const targets[] = {"publisher", "subscriber", NULL};
    static const char *const names[] = {"-final", NULL};
    Tcl_Obj *v[1] = {NULL};
    tacky_livekit_session_t *s;
    int target, rc;
    (void) cd;
    if (objc < 4) return atcl_wrong_args(interp, 1, objv, "session publisher|subscriber candidate ?-final?");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetIndexFromObj(NULL, objv[2], targets, "target", 0, &target) != TCL_OK
        && Tcl_GetBooleanFromObj(NULL, objv[2], &target) != TCL_OK) {
        return bad_arg(interp, Tcl_ObjPrintf("bad target \"%s\": must be publisher, subscriber, 0 or 1",
                                             Tcl_GetString(objv[2])));
    }
    if (options(interp, objc, objv, 4, names, 1u, v) != TCL_OK) return TCL_ERROR;
    rc = tacky_livekit_session_trickle(s, target, Tcl_GetString(objv[3]), v[0] != NULL);
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
SessionDropTrackCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_session_t *s;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "session cid");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_livekit_session_drop_track(s, Tcl_GetString(objv[2]));
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
SessionMuteCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_session_t *s;
    int muted, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "session sid muted");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if (bool_arg(interp, objv[3], &muted) != TCL_OK) return TCL_ERROR;
    rc = tacky_livekit_session_mute(s, Tcl_GetString(objv[2]), muted);
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
SessionSubscribeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_session_t *s;
    const char **sids;
    Tcl_Size n;
    int sub, rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "session sids subscribe");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if (bool_arg(interp, objv[3], &sub) != TCL_OK) return TCL_ERROR;
    if (string_list(interp, objv[2], &sids, &n) != TCL_OK) return TCL_ERROR;
    rc = tacky_livekit_session_subscribe(s, sids, (size_t) n, sub);
    Tcl_Free((char *) sids);
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
SessionTrackSettingsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const names[] = {"-disabled", "-quality", "-width", "-height", NULL};
    Tcl_Obj *v[4] = {NULL, NULL, NULL, NULL};
    tacky_livekit_session_t *s;
    long long quality = 2, width = 0, height = 0;
    int disabled = 0, rc;
    (void) cd;
    if (objc < 3) return atcl_wrong_args(interp, 1, objv, "session sid ?option value ...?");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if (options(interp, objc, objv, 3, names, 0, v) != TCL_OK) return TCL_ERROR;
    if ((v[0] && bool_arg(interp, v[0], &disabled) != TCL_OK)
        || (v[1] && int_arg(interp, v[1], 0, 3, "quality", &quality) != TCL_OK)
        || (v[2] && int_arg(interp, v[2], 0, UINT32_MAX, "width", &width) != TCL_OK)
        || (v[3] && int_arg(interp, v[3], 0, UINT32_MAX, "height", &height) != TCL_OK)) {
        return TCL_ERROR;
    }
    rc = tacky_livekit_session_track_settings(s, Tcl_GetString(objv[2]), disabled, (int) quality,
                                                (uint32_t) width, (uint32_t) height);
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
session_simple(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], int (*fn)(tacky_livekit_session_t *))
{
    tacky_livekit_session_t *s;
    int rc;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    rc = fn(s);
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
SessionLeaveCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return session_simple(interp, objc, objv, tacky_livekit_session_leave);
}

static int
SessionSyncStateCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return session_simple(interp, objc, objv, tacky_livekit_session_sync_state);
}

static int
SessionTickCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_session_t *s;
    Tcl_WideInt now;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "session now_ms");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetWideIntFromObj(interp, objv[2], &now) != TCL_OK) return TCL_ERROR;
    rc = tacky_livekit_session_tick(s, (int64_t) now);
    if (rc != 0) return fail(interp, objv, rc);
    return drain(interp, objv, s, session_next_event, 0);
}

static int
SessionStateCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const states[] = {"idle", "connecting", "joined", "resuming", "closed"};
    tacky_livekit_session_t *s;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "session");
    if ((s = handle_arg(interp, &SESSION, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_livekit_session_state(s);
    if (rc < 0 || rc > 4) return fail(interp, objv, rc < 0 ? rc : TACKY_LIVEKIT_E_INTERNAL);
    Tcl_SetObjResult(interp, Tcl_NewStringObj(states[rc], -1));
    return TCL_OK;
}

/* ---- cryptor ------------------------------------------------------------- */

static int
CryptorNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const names[] = {"-keyring-size", "-key-size", "-ratchet-window", "-failure-tolerance",
                                        "-salt", NULL};
    Tcl_Obj *v[5] = {NULL, NULL, NULL, NULL, NULL};
    tacky_livekit_cryptor_t *c = NULL;
    long long ring = 256, key = 128, window = 8, tolerance = 10;
    const unsigned char *salt = NULL;
    Tcl_Size salt_len = 0;
    int rc;
    (void) cd;
    if (options(interp, objc, objv, 1, names, 0, v) != TCL_OK) return TCL_ERROR;
    if ((v[0] && int_arg(interp, v[0], 0, 1 << 20, "keyring_size", &ring) != TCL_OK)
        || (v[1] && int_arg(interp, v[1], 0, 1 << 20, "key_size", &key) != TCL_OK)
        || (v[2] && int_arg(interp, v[2], 0, 1 << 20, "ratchet_window", &window) != TCL_OK)
        || (v[3] && int_arg(interp, v[3], -1, 1 << 20, "failure_tolerance", &tolerance) != TCL_OK)
        || (v[4] && (salt = atcl_bytes(interp, v[4], &salt_len)) == NULL)) {
        return TCL_ERROR;
    }
    rc = tacky_livekit_cryptor_new((size_t) ring, (size_t) key, (uint32_t) window, (int) tolerance, salt,
                                     (size_t) salt_len, &c);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_handle_new(table(interp, &CRYPTOR), c));
    return TCL_OK;
}

static int
CryptorFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return free_handle(interp, objc, objv, &CRYPTOR);
}

/* PARTICIPANT, "" for our own ring (NULL to the ABI). */
static const char *
participant(Tcl_Obj *o)
{
    const char *p = Tcl_GetString(o);
    return *p ? p : NULL;
}

static int
CryptorSetKeyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_cryptor_t *c;
    long long index;
    const unsigned char *m;
    Tcl_Size len;
    int rc;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "cryptor participant index material");
    if ((c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    if (int_arg(interp, objv[3], 0, 255, "index", &index) != TCL_OK) return TCL_ERROR;
    if ((m = atcl_bytes(interp, objv[4], &len)) == NULL) return TCL_ERROR;
    rc = tacky_livekit_cryptor_set_key(c, participant(objv[2]), (uint8_t) index, m, (size_t) len);
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
CryptorUseKeyCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_cryptor_t *c;
    long long index;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "cryptor index");
    if ((c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    if (int_arg(interp, objv[2], 0, 255, "index", &index) != TCL_OK) return TCL_ERROR;
    rc = tacky_livekit_cryptor_use_key(c, (uint8_t) index);
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
CryptorRatchetCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_cryptor_t *c;
    long long index;
    uint8_t out[32];
    size_t len = 0;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "cryptor participant index");
    if ((c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    if (int_arg(interp, objv[3], 0, 255, "index", &index) != TCL_OK) return TCL_ERROR;
    rc = tacky_livekit_cryptor_ratchet(c, participant(objv[2]), (uint8_t) index, out, sizeof out, &len);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    memset(out, 0, sizeof out);
    return TCL_OK;
}

static int
CryptorRemoveCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_cryptor_t *c;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "cryptor participant");
    if ((c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_livekit_cryptor_remove_participant(c, Tcl_GetString(objv[2]));
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
CryptorBindTrackCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_cryptor_t *c;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "cryptor track participant");
    if ((c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_livekit_cryptor_bind_track(c, Tcl_GetString(objv[2]), Tcl_GetString(objv[3]));
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
CryptorUnbindTrackCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_cryptor_t *c;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "cryptor track");
    if ((c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_livekit_cryptor_unbind_track(c, Tcl_GetString(objv[2]));
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

static int
CryptorSifTrailerCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_cryptor_t *c;
    const unsigned char *t;
    Tcl_Size len;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "cryptor bytes");
    if ((c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    if ((t = atcl_bytes(interp, objv[2], &len)) == NULL) return TCL_ERROR;
    rc = tacky_livekit_cryptor_set_sif_trailer(c, t, (size_t) len);
    return rc == 0 ? TCL_OK : fail(interp, objv, rc);
}

/* A frame through encrypt or decrypt, into a buffer of the input's size
 * plus room, asked again in the size the ABI said when that is short. */
static int
frame_result(Tcl_Interp *interp, Tcl_Obj *const objv[], size_t in_len,
             int (*call)(void *ctx, uint8_t *out, size_t cap, size_t *len), void *ctx)
{
    size_t room = in_len + 64, len = 0;
    uint8_t *out = (uint8_t *) Tcl_Alloc(room);
    int rc = call(ctx, out, room, &len);
    if (rc == TACKY_LIVEKIT_E_LENGTH && len > room) {
        room = len;
        out = (uint8_t *) Tcl_Realloc(out, room);
        rc = call(ctx, out, room, &len);
    }
    if (rc == 0 || rc == TACKY_LIVEKIT_PASS) Tcl_SetObjResult(interp, atcl_new_bytes(out, len));
    Tcl_Free(out);
    return rc == 0 || rc == TACKY_LIVEKIT_PASS ? TCL_OK : fail(interp, objv, rc);
}

typedef struct {
    tacky_livekit_cryptor_t *c;
    const char *participant;
    int codec, keyframe;
    uint32_t ssrc, ts;
    const unsigned char *data;
    size_t len;
} frame_args;

static int
encrypt_call(void *ctx, uint8_t *out, size_t cap, size_t *len)
{
    frame_args *a = (frame_args *) ctx;
    return tacky_livekit_cryptor_encrypt(a->c, a->codec, a->keyframe, a->ssrc, a->ts, a->data, a->len, out, cap,
                                           len);
}

static int
decrypt_call(void *ctx, uint8_t *out, size_t cap, size_t *len)
{
    frame_args *a = (frame_args *) ctx;
    return tacky_livekit_cryptor_decrypt(a->c, a->participant, a->codec, a->keyframe, a->data, a->len, out, cap,
                                           len);
}

static int
CryptorEncryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    frame_args a;
    long long ssrc, ts;
    Tcl_Size len;
    (void) cd;
    if (objc != 7) return atcl_wrong_args(interp, 1, objv, "cryptor codec keyframe ssrc rtp_timestamp bytes");
    if ((a.c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    if (codec_arg(interp, objv[2], &a.codec) != TCL_OK || bool_arg(interp, objv[3], &a.keyframe) != TCL_OK
        || int_arg(interp, objv[4], 0, UINT32_MAX, "ssrc", &ssrc) != TCL_OK
        || int_arg(interp, objv[5], 0, UINT32_MAX, "rtp_timestamp", &ts) != TCL_OK
        || (a.data = atcl_bytes(interp, objv[6], &len)) == NULL) {
        return TCL_ERROR;
    }
    a.ssrc = (uint32_t) ssrc;
    a.ts = (uint32_t) ts;
    a.len = (size_t) len;
    a.participant = NULL;
    return frame_result(interp, objv, a.len, encrypt_call, &a);
}

static int
CryptorDecryptCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    frame_args a;
    Tcl_Size len;
    (void) cd;
    if (objc != 6) return atcl_wrong_args(interp, 1, objv, "cryptor participant codec keyframe bytes");
    if ((a.c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    if (codec_arg(interp, objv[3], &a.codec) != TCL_OK || bool_arg(interp, objv[4], &a.keyframe) != TCL_OK
        || (a.data = atcl_bytes(interp, objv[5], &len)) == NULL) {
        return TCL_ERROR;
    }
    a.participant = Tcl_GetString(objv[2]);
    a.len = (size_t) len;
    a.ssrc = a.ts = 0;
    return frame_result(interp, objv, a.len, decrypt_call, &a);
}

static int
cryptor_next_event(void *h, uint8_t *out, size_t cap, size_t *len)
{
    return tacky_livekit_cryptor_next_event((tacky_livekit_cryptor_t *) h, out, cap, len);
}

static int
CryptorEventsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    void *c;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "cryptor");
    if ((c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    return drain(interp, objv, c, cryptor_next_event, 0);
}

#ifdef __EMSCRIPTEN__
/* The browser's transform contexts still held (`cryptor transform` gave
 * them, `cryptor release` not yet for each): tacky_wasm_frame_transform
 * runs a frame only under one of these. The page hands a frame over
 * asynchronously, through the worker's message queue, so one may still
 * come after its call has left and the context was released: without
 * this check the cryptor's freed memory would be read (and the frame
 * transformed by whatever now lives there). Counted, as each `transform`
 * is a reference of its own. One thread, as the whole wasm module. */
typedef struct { uintptr_t ctx; int refs; } live_ctx;
static live_ctx *live_ctxs;
static int live_ctx_count, live_ctx_cap;

static int
live_ctx_find(uintptr_t ctx)
{
    int i;
    for (i = 0; i < live_ctx_count; i++) {
        if (live_ctxs[i].ctx == ctx) return i;
    }
    return -1;
}

static int
live_ctx_add(uintptr_t ctx)
{
    int i = live_ctx_find(ctx);
    if (i >= 0) {
        live_ctxs[i].refs++;
        return 1;
    }
    if (live_ctx_count == live_ctx_cap) {
        int cap = live_ctx_cap ? live_ctx_cap * 2 : 8;
        live_ctx *n = (live_ctx *) Tcl_AttemptRealloc((char *) live_ctxs, (Tcl_Size) cap * (Tcl_Size) sizeof *n);
        if (n == NULL) return 0;
        live_ctxs = n;
        live_ctx_cap = cap;
    }
    live_ctxs[live_ctx_count].ctx = ctx;
    live_ctxs[live_ctx_count].refs = 1;
    live_ctx_count++;
    return 1;
}

static void
live_ctx_drop(uintptr_t ctx)
{
    int i = live_ctx_find(ctx);
    if (i < 0) return;
    if (--live_ctxs[i].refs > 0) return;
    live_ctxs[i] = live_ctxs[--live_ctx_count];
}
#endif

/* {FN CTX}: the frame transform and a context of its own, as
 * integers, for tacky::media's frame transform hook (native to native). */
static int
CryptorTransformCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_cryptor_t *c;
    tacky_media_frame_transform_fn fn = tacky_livekit_frame_transform;
    void *ctx;
    Tcl_Obj *r;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "cryptor");
    if ((c = handle_arg(interp, &CRYPTOR, objv[1])) == NULL) return TCL_ERROR;
    if ((ctx = tacky_livekit_cryptor_transform_ctx(c)) == NULL) return fail(interp, objv, TACKY_LIVEKIT_E_INTERNAL);
#ifdef __EMSCRIPTEN__
    if (!live_ctx_add((uintptr_t) ctx)) {
        tacky_livekit_transform_ctx_release(ctx);
        return fail(interp, objv, TACKY_LIVEKIT_E_INTERNAL);
    }
#endif
    r = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, r, Tcl_NewWideIntObj((Tcl_WideInt) (uintptr_t) fn));
    Tcl_ListObjAppendElement(NULL, r, Tcl_NewWideIntObj((Tcl_WideInt) (uintptr_t) ctx));
    Tcl_SetObjResult(interp, r);
    return TCL_OK;
}

#ifdef __EMSCRIPTEN__
#include <emscripten.h>
/* The browser's frame transform (`transform` mode on the remote backend):
 * the page's RTCRtpScriptTransform runs in the worker that holds this
 * module, and its glue hands each encoded frame here with the FN and CTX
 * of `calls <MediaFrameTransform> -fn F -ctx C` (the integers `cryptor
 * transform` gave, a function-table index and an address in this module's
 * memory). The frame struct is filled here so the page needs to know none
 * of its layout: IN holds IN_LEN bytes and OUT has OUT_CAP (at least
 * IN_LEN + 64), both in this module's memory (the page's _malloc). Returns
 * the length of the frame now in OUT, -2 to pass the frame on unchanged,
 * -1 to drop it (no key, a frame that does not decrypt, an unbound TRACK,
 * a codec it cannot encrypt, no room; a FN that is not the cryptor's
 * transform, a CTX not held: never issued, or released since). TRACK is the received track's id as
 * bound (`cryptor bind_track`), NULL for a frame we send (DIRECTION 0).
 * Synchronous: it never yields to the event loop, so the page may call it
 * between two of the interpreter's turns, Asyncify's sleep included. Kept
 * by EMSCRIPTEN_KEEPALIVE once linked; the worker names it in
 * EXPORTED_FUNCTIONS so the archive member is linked at all. */
EMSCRIPTEN_KEEPALIVE int
tacky_wasm_frame_transform(uintptr_t fn, uintptr_t ctx, int direction, const char *track,
                           int kind, int codec, int keyframe, uint32_t ssrc, uint32_t rtp_timestamp,
                           const uint8_t *in, size_t in_len, uint8_t *out, size_t out_cap)
{
    tacky_media_frame f;
    int rc;
    if (fn == 0 || ctx == 0 || (in == NULL && in_len > 0)) return -1;
    if (fn != (uintptr_t) tacky_livekit_frame_transform || live_ctx_find(ctx) < 0) return -1;
    memset(&f, 0, sizeof f);
    f.abi = TACKY_MEDIA_FRAME_TRANSFORM_ABI;
    f.kind = kind;
    f.codec = codec;
    f.keyframe = keyframe;
    f.ssrc = ssrc;
    f.rtp_timestamp = rtp_timestamp;
    f.in = in;
    f.in_len = in_len;
    f.out = out;
    f.out_cap = out_cap;
    rc = ((tacky_media_frame_transform_fn) fn)((void *) ctx, direction, track, &f);
    if (rc == 0) return f.out_len <= out_cap && f.out_len <= (size_t) INT32_MAX ? (int) f.out_len : -1;
    return rc == 1 ? -2 : -1;
}
#endif

static int
CryptorReleaseCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_WideInt ctx;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "ctx");
    if (Tcl_GetWideIntFromObj(interp, objv[1], &ctx) != TCL_OK) return TCL_ERROR;
    if (ctx == 0) return bad_arg(interp, Tcl_NewStringObj("no transform context: 0", -1));
#ifdef __EMSCRIPTEN__
    live_ctx_drop((uintptr_t) ctx);
#endif
    tacky_livekit_transform_ctx_release((void *) (uintptr_t) ctx);
    return TCL_OK;
}

/* ---- policy -------------------------------------------------------------- */

static int policy_next_action(void *h, uint8_t *out, size_t cap, size_t *len);

static int
PolicyNewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const names[] = {"-grace-ms", "-use-delay-ms", "-participant-limit", NULL};
    Tcl_Obj *v[3] = {NULL, NULL, NULL};
    tacky_livekit_policy_t *p = NULL;
    long long grace = 10000, delay = 5000, limit = 0;
    Tcl_WideInt now;
    Tcl_Size first = 1;
    int rc;
    (void) cd;
    /* A leading NOW_MS is taken and not used: the policy is told the time
     * with each membership and tick. */
    if (objc > 1 && Tcl_GetWideIntFromObj(NULL, objv[1], &now) == TCL_OK) first = 2;
    if (options(interp, objc, objv, first, names, 0, v) != TCL_OK) return TCL_ERROR;
    if ((v[0] && int_arg(interp, v[0], 0, INT64_MAX, "grace-ms", &grace) != TCL_OK)
        || (v[1] && int_arg(interp, v[1], 0, INT64_MAX, "use-delay-ms", &delay) != TCL_OK)
        || (v[2] && int_arg(interp, v[2], 0, 1 << 20, "participant-limit", &limit) != TCL_OK)) {
        return TCL_ERROR;
    }
    rc = tacky_livekit_policy_new((int64_t) grace, (int64_t) delay, (size_t) limit, &p);
    if (rc != 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, atcl_handle_new(table(interp, &POLICY), p));
    return TCL_OK;
}

static int
PolicyFreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return free_handle(interp, objc, objv, &POLICY);
}

static int
PolicyMembershipCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_policy_t *p;
    Tcl_WideInt now;
    const char **members;
    Tcl_Size n;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "policy now_ms members");
    if ((p = handle_arg(interp, &POLICY, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetWideIntFromObj(interp, objv[2], &now) != TCL_OK) return TCL_ERROR;
    if (string_list(interp, objv[3], &members, &n) != TCL_OK) return TCL_ERROR;
    rc = tacky_livekit_policy_membership(p, (int64_t) now, members, (size_t) n);
    Tcl_Free((char *) members);
    if (rc != 0) return fail(interp, objv, rc);
    return drain(interp, objv, p, policy_next_action, 0);
}

static int
PolicyTickCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_policy_t *p;
    Tcl_WideInt now;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "policy now_ms");
    if ((p = handle_arg(interp, &POLICY, objv[1])) == NULL) return TCL_ERROR;
    if (Tcl_GetWideIntFromObj(interp, objv[2], &now) != TCL_OK) return TCL_ERROR;
    rc = tacky_livekit_policy_tick(p, (int64_t) now);
    if (rc != 0) return fail(interp, objv, rc);
    return drain(interp, objv, p, policy_next_action, 0);
}

static int
policy_next_action(void *h, uint8_t *out, size_t cap, size_t *len)
{
    return tacky_livekit_policy_next_action((tacky_livekit_policy_t *) h, out, cap, len);
}

static int
PolicyActionsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    void *p;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "policy");
    if ((p = handle_arg(interp, &POLICY, objv[1])) == NULL) return TCL_ERROR;
    return drain(interp, objv, p, policy_next_action, 0);
}

static int
PolicyCurrentIndexCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_livekit_policy_t *p;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "policy");
    if ((p = handle_arg(interp, &POLICY, objv[1])) == NULL) return TCL_ERROR;
    rc = tacky_livekit_policy_current_index(p);
    if (rc < 0) return fail(interp, objv, rc);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(rc));
    return TCL_OK;
}

/* ---- init ---------------------------------------------------------------- */

/* The package tacky::matrixrtc: tacky::livekit's ensembles again as
 * ::tacky::matrixrtc::session, cryptor and policy, and its own ensemble. */
static int
provide_matrixrtc(Tcl_Interp *interp)
{
    if (Tcl_EvalEx(interp,
            "namespace eval ::tacky::matrixrtc {"
            " foreach e {session cryptor policy} {"
            "  interp alias {} ::tacky::matrixrtc::$e {} ::tacky::livekit::$e };"
            " unset e;"
            " namespace export session cryptor policy;"
            " namespace ensemble create }", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return TCL_ERROR;
    }
    return Tcl_PkgProvide(interp, "tacky::matrixrtc", PKG_VERSION);
}

static int
MatrixrtcCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    if (objc != 1) return atcl_wrong_args(interp, 1, objv, "");
    return provide_matrixrtc(interp);
}


#ifndef TACKYLIVEKIT_EXPORT
#if defined(_WIN32)
#define TACKYLIVEKIT_EXPORT __declspec(dllexport)
#else
#define TACKYLIVEKIT_EXPORT __attribute__((visibility("default")))
#endif
#endif

TACKYLIVEKIT_EXPORT int
Tackylivekit_Init(Tcl_Interp *interp)
{
    static const struct { const char *name; Tcl_ObjCmdProc2 *proc; } commands[] = {
        {"::tacky::livekit::session::new",            SessionNewCmd},
        {"::tacky::livekit::session::free",           SessionFreeCmd},
        {"::tacky::livekit::session::connect_url",    SessionConnectUrlCmd},
        {"::tacky::livekit::session::feed",           SessionFeedCmd},
        {"::tacky::livekit::session::events",         SessionEventsCmd},
        {"::tacky::livekit::session::out",            SessionOutCmd},
        {"::tacky::livekit::session::add_track",      SessionAddTrackCmd},
        {"::tacky::livekit::session::offer",          SessionOfferCmd},
        {"::tacky::livekit::session::answer",         SessionAnswerCmd},
        {"::tacky::livekit::session::trickle",        SessionTrickleCmd},
        {"::tacky::livekit::session::drop_track",     SessionDropTrackCmd},
        {"::tacky::livekit::session::mute",           SessionMuteCmd},
        {"::tacky::livekit::session::subscribe",      SessionSubscribeCmd},
        {"::tacky::livekit::session::track_settings", SessionTrackSettingsCmd},
        {"::tacky::livekit::session::leave",          SessionLeaveCmd},
        {"::tacky::livekit::session::sync_state",     SessionSyncStateCmd},
        {"::tacky::livekit::session::tick",           SessionTickCmd},
        {"::tacky::livekit::session::state",          SessionStateCmd},
        {"::tacky::livekit::cryptor::new",            CryptorNewCmd},
        {"::tacky::livekit::cryptor::free",           CryptorFreeCmd},
        {"::tacky::livekit::cryptor::set_key",        CryptorSetKeyCmd},
        {"::tacky::livekit::cryptor::use",            CryptorUseKeyCmd},
        {"::tacky::livekit::cryptor::ratchet",        CryptorRatchetCmd},
        {"::tacky::livekit::cryptor::drop",           CryptorRemoveCmd},
        {"::tacky::livekit::cryptor::bind_track",     CryptorBindTrackCmd},
        {"::tacky::livekit::cryptor::unbind_track",   CryptorUnbindTrackCmd},
        {"::tacky::livekit::cryptor::sif_trailer",    CryptorSifTrailerCmd},
        {"::tacky::livekit::cryptor::encrypt",        CryptorEncryptCmd},
        {"::tacky::livekit::cryptor::decrypt",        CryptorDecryptCmd},
        {"::tacky::livekit::cryptor::events",         CryptorEventsCmd},
        {"::tacky::livekit::cryptor::transform",      CryptorTransformCmd},
        {"::tacky::livekit::cryptor::release",        CryptorReleaseCmd},
        {"::tacky::livekit::policy::new",             PolicyNewCmd},
        {"::tacky::livekit::policy::free",            PolicyFreeCmd},
        {"::tacky::livekit::policy::membership",      PolicyMembershipCmd},
        {"::tacky::livekit::policy::tick",            PolicyTickCmd},
        {"::tacky::livekit::policy::actions",         PolicyActionsCmd},
        {"::tacky::livekit::policy::current_index",   PolicyCurrentIndexCmd},
    };
    size_t i;
    TACKY_INIT_STUBS(interp, "9.0");
    for (i = 0; i < sizeof commands / sizeof commands[0]; i++) {
        Tcl_CreateObjCommand2(interp, commands[i].name, commands[i].proc, NULL, NULL);
    }
    if (Tcl_EvalEx(interp,
            "namespace eval ::tacky::livekit {"
            " foreach e {session cryptor policy} {"
            "  namespace eval $e {namespace export *; namespace ensemble create} };"
            " unset e;"
            " namespace export session cryptor policy;"
            " namespace ensemble create }", -1, TCL_EVAL_GLOBAL) != TCL_OK) {
        return TCL_ERROR;
    }
    /* Internal: what _build/ext/matrixrtc/pkgIndex.tcl calls, Tcl's `load`
     * refusing one file under a second prefix in one interpreter. */
    Tcl_CreateObjCommand2(interp, "::tacky::livekit::Matrixrtc", MatrixrtcCmd, NULL, NULL);
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}

/* The package tacky::matrixrtc: tacky::livekit's commands again as
 * ::tacky::matrixrtc::session, cryptor and policy and its ensemble, for
 * the MatrixRTC module (and tacky::livekit itself if not yet here). */
TACKYLIVEKIT_EXPORT int
Tackymatrixrtc_Init(Tcl_Interp *interp)
{
    TACKY_INIT_STUBS(interp, "9.0");
    if (Tcl_PkgPresentEx(interp, PKG, PKG_VERSION, 0, NULL) == NULL) {
        Tcl_ResetResult(interp);
        if (Tackylivekit_Init(interp) != TCL_OK) return TCL_ERROR;
    }
    return provide_matrixrtc(interp);
}
