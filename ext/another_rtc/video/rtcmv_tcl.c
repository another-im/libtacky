/*
 * rtcmv_tcl.c - ::another_rtc::video::* commands wrapping include/rtcmv.h.
 *
 * Mirrors ../audio/rtcma_tcl.c: synthetic int handles in a
 * process-global hash table with a kind tag, a Tcl_ThreadQueueEvent
 * logger trampoline, and nothing on the media data path (that is all
 * C-side: the capture thread, the rtc worker thread, the decode
 * thread). Config + lifecycle only.
 */

#include "rtcmv_tcl.h"
#include "rtcmv.h"

#include <stdint.h>
#include <string.h>

#ifndef RTCMV_TCL_PACKAGE_NAME
#define RTCMV_TCL_PACKAGE_NAME "another_rtc::video"
#endif
#ifndef RTCMV_TCL_PACKAGE_VERSION
#define RTCMV_TCL_PACKAGE_VERSION "0.1.0"
#endif

/* -- handle registry ---------------------------------------------------- */

typedef enum { H_SENDER = 1, H_RECEIVER = 2, H_STREAM = 3 } HandleKind;

typedef struct { HandleKind kind; void *ptr; } HandleEntry;

static Tcl_Mutex     g_mutex = NULL;
static Tcl_HashTable g_handles;
static int           g_next_id = 1;
static int           g_inited  = 0;

static void EnsureRegistry(void) {
    Tcl_MutexLock(&g_mutex);
    if (!g_inited) { Tcl_InitHashTable(&g_handles, TCL_ONE_WORD_KEYS); g_inited = 1; }
    Tcl_MutexUnlock(&g_mutex);
}

static int InsertHandle(HandleKind kind, void *ptr) {
    Tcl_MutexLock(&g_mutex);
    int id = g_next_id++;
    int isNew;
    Tcl_HashEntry *he = Tcl_CreateHashEntry(&g_handles, (void *)(intptr_t)id, &isNew);
    HandleEntry *e = (HandleEntry *)ckalloc(sizeof(*e));
    e->kind = kind; e->ptr = ptr;
    Tcl_SetHashValue(he, e);
    Tcl_MutexUnlock(&g_mutex);
    return id;
}

static void *LookupHandle(Tcl_Interp *interp, Tcl_Obj *o, HandleKind kind,
                          const char *kind_name) {
    int id;
    if (Tcl_GetIntFromObj(interp, o, &id) != TCL_OK) return NULL;
    Tcl_MutexLock(&g_mutex);
    Tcl_HashEntry *he = Tcl_FindHashEntry(&g_handles, (void *)(intptr_t)id);
    HandleEntry *e = he ? (HandleEntry *)Tcl_GetHashValue(he) : NULL;
    void *ptr = (e && e->kind == kind) ? e->ptr : NULL;
    Tcl_MutexUnlock(&g_mutex);
    if (!ptr) {
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("invalid %s handle: %d", kind_name, id));
        Tcl_SetErrorCode(interp, "RTCMV", "invalid-handle", (char *)NULL);
    }
    return ptr;
}

static int LookupAndRemove(Tcl_Interp *interp, Tcl_Obj *o, HandleKind kind,
                           const char *kind_name, void **out_ptr) {
    int id;
    if (Tcl_GetIntFromObj(interp, o, &id) != TCL_OK) return TCL_ERROR;
    Tcl_MutexLock(&g_mutex);
    Tcl_HashEntry *he = Tcl_FindHashEntry(&g_handles, (void *)(intptr_t)id);
    HandleEntry *e = he ? (HandleEntry *)Tcl_GetHashValue(he) : NULL;
    if (!e || e->kind != kind) {
        Tcl_MutexUnlock(&g_mutex);
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("invalid %s handle: %d", kind_name, id));
        Tcl_SetErrorCode(interp, "RTCMV", "invalid-handle", (char *)NULL);
        return TCL_ERROR;
    }
    *out_ptr = e->ptr;
    ckfree((char *)e);
    Tcl_DeleteHashEntry(he);
    Tcl_MutexUnlock(&g_mutex);
    return TCL_OK;
}

static int ReturnRc(Tcl_Interp *interp, int rc) {
    if (rc < 0) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj("rtcmv error", -1));
        Tcl_SetErrorCode(interp, "RTCMV", "failure", (char *)NULL);
        return TCL_ERROR;
    }
    Tcl_SetObjResult(interp, Tcl_NewIntObj(rc));
    return TCL_OK;
}

/* option parsing helper: -key value pairs from objv[first..objc-1] */
static const char *opt_str(int objc, Tcl_Obj *const objv[], int first,
                           const char *key, const char *dflt) {
    for (int i = first; i + 1 < objc; i += 2)
        if (strcmp(Tcl_GetString(objv[i]), key) == 0)
            return Tcl_GetString(objv[i + 1]);
    return dflt;
}
static int opt_int(int objc, Tcl_Obj *const objv[], int first,
                   const char *key, int dflt) {
    for (int i = first; i + 1 < objc; i += 2)
        if (strcmp(Tcl_GetString(objv[i]), key) == 0) {
            int v; if (Tcl_GetIntFromObj(NULL, objv[i + 1], &v) == TCL_OK) return v;
        }
    return dflt;
}

static Tcl_Obj *StreamDict(const char *name) {
    Tcl_Obj *d = Tcl_NewDictObj();
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj("name", -1),
                   Tcl_NewStringObj(name ? name : "", -1));
    return d;
}

/* -- ::another_rtc::video::enumerate-cameras --------------------------------------- */

static int Cmd_enumerate(void *cd, Tcl_Interp *interp, int objc,
                         Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc != 1) { Tcl_WrongNumArgs(interp, 1, objv, ""); return TCL_ERROR; }
    RtcmvCameraList l;
    rtcmv_enumerate_cameras(&l);
    Tcl_Obj *list = Tcl_NewListObj(0, NULL);
    for (int i = 0; i < l.count; i++) {
        Tcl_Obj *e = Tcl_NewDictObj();
        Tcl_DictObjPut(NULL, e, Tcl_NewStringObj("name", -1),
                       Tcl_NewStringObj(l.items[i].name, -1));
        Tcl_DictObjPut(NULL, e, Tcl_NewStringObj("id", -1),
                       Tcl_NewStringObj(l.items[i].id ? l.items[i].id : "", -1));
        Tcl_DictObjPut(NULL, e, Tcl_NewStringObj("facing", -1),
                       Tcl_NewIntObj(l.items[i].facing));
        Tcl_ListObjAppendElement(interp, list, e);
    }
    rtcmv_camera_list_free(&l);
    Tcl_SetObjResult(interp, list);
    return TCL_OK;
}

/* -- ::another_rtc::video::sender::* --------------------------------------------------- */

static int Cmd_sender_new(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    RtcmvSenderConfig c;
    memset(&c, 0, sizeof(c));
    const char *dev = opt_str(objc, objv, 1, "-device-id", NULL);
    c.device_id     = (dev && *dev) ? dev : NULL;
    c.width         = opt_int(objc, objv, 1, "-width", 0);
    c.height        = opt_int(objc, objv, 1, "-height", 0);
    c.fps           = opt_int(objc, objv, 1, "-fps", 0);
    c.start_bitrate = opt_int(objc, objv, 1, "-bitrate", 0);
    c.want_preview  = opt_int(objc, objv, 1, "-preview", 0);
    c.stream_dir    = opt_str(objc, objv, 1, "-stream-dir", NULL);
    RtcmvSender *s = rtcmv_sender_new(&c);
    if (!s) { Tcl_SetObjResult(interp, Tcl_NewStringObj("rtcmv_sender_new failed", -1));
              Tcl_SetErrorCode(interp, "RTCMV", "failure", (char *)NULL); return TCL_ERROR; }
    Tcl_SetObjResult(interp, Tcl_NewIntObj(InsertHandle(H_SENDER, s)));
    return TCL_OK;
}

#define SENDER_ARG(n_expected, usage) \
    if (objc != (n_expected)) { Tcl_WrongNumArgs(interp, 1, objv, (usage)); return TCL_ERROR; } \
    RtcmvSender *s = LookupHandle(interp, objv[1], H_SENDER, "sender"); \
    if (!s) return TCL_ERROR;

static int Cmd_sender_attach(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; SENDER_ARG(3, "handle track");
    int tr; if (Tcl_GetIntFromObj(interp, objv[2], &tr) != TCL_OK) return TCL_ERROR;
    return ReturnRc(interp, rtcmv_sender_attach(s, tr));
}
static int Cmd_sender_start(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; SENDER_ARG(2, "handle");
    return ReturnRc(interp, rtcmv_sender_start(s));
}
static int Cmd_sender_reopen(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc != 2 && objc != 4) { Tcl_WrongNumArgs(interp, 1, objv, "handle ?-device-id id?"); return TCL_ERROR; }
    RtcmvSender *s = LookupHandle(interp, objv[1], H_SENDER, "sender");
    if (!s) return TCL_ERROR;
    const char *dev = opt_str(objc, objv, 2, "-device-id", "");
    return ReturnRc(interp, rtcmv_sender_reopen(s, dev));
}
static int Cmd_sender_set_enabled(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; SENDER_ARG(3, "handle bool");
    int on; if (Tcl_GetBooleanFromObj(interp, objv[2], &on) != TCL_OK) return TCL_ERROR;
    return ReturnRc(interp, rtcmv_sender_set_enabled(s, on));
}
static int Cmd_sender_set_bitrate(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; SENDER_ARG(3, "handle bps");
    int bps; if (Tcl_GetIntFromObj(interp, objv[2], &bps) != TCL_OK) return TCL_ERROR;
    return ReturnRc(interp, rtcmv_sender_set_bitrate(s, bps));
}
static int Cmd_sender_request_keyframe(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; SENDER_ARG(2, "handle");
    return ReturnRc(interp, rtcmv_sender_request_keyframe(s));
}
static int Cmd_sender_preview_stream(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; SENDER_ARG(2, "handle");
    const char *name = rtcmv_sender_preview_stream(s);
    if (!name) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj("no preview stream", -1));
        Tcl_SetErrorCode(interp, "RTCMV", "failure", (char *)NULL);
        return TCL_ERROR;
    }
    Tcl_SetObjResult(interp, StreamDict(name));
    return TCL_OK;
}
static int Cmd_sender_detach(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; SENDER_ARG(2, "handle");
    rtcmv_sender_detach(s);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(0));
    return TCL_OK;
}
static int Cmd_sender_destroy(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc != 2) { Tcl_WrongNumArgs(interp, 1, objv, "handle"); return TCL_ERROR; }
    void *p;
    if (LookupAndRemove(interp, objv[1], H_SENDER, "sender", &p) != TCL_OK) return TCL_ERROR;
    rtcmv_sender_destroy((RtcmvSender *)p);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(0));
    return TCL_OK;
}

/* -- ::another_rtc::video::receiver::* --------------------------------------------- */

static int Cmd_receiver_new(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    RtcmvReceiverConfig c;
    memset(&c, 0, sizeof(c));
    c.stream_dir = opt_str(objc, objv, 1, "-stream-dir", NULL);
    RtcmvReceiver *r = rtcmv_receiver_new(&c);
    if (!r) { Tcl_SetObjResult(interp, Tcl_NewStringObj("rtcmv_receiver_new failed", -1));
              Tcl_SetErrorCode(interp, "RTCMV", "failure", (char *)NULL); return TCL_ERROR; }
    Tcl_SetObjResult(interp, Tcl_NewIntObj(InsertHandle(H_RECEIVER, r)));
    return TCL_OK;
}

#define RECV_ARG(n_expected, usage) \
    if (objc != (n_expected)) { Tcl_WrongNumArgs(interp, 1, objv, (usage)); return TCL_ERROR; } \
    RtcmvReceiver *r = LookupHandle(interp, objv[1], H_RECEIVER, "receiver"); \
    if (!r) return TCL_ERROR;

static int Cmd_receiver_attach(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; RECV_ARG(3, "handle track");
    int tr; if (Tcl_GetIntFromObj(interp, objv[2], &tr) != TCL_OK) return TCL_ERROR;
    return ReturnRc(interp, rtcmv_receiver_attach(r, tr));
}
static int Cmd_receiver_start(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; RECV_ARG(2, "handle");
    return ReturnRc(interp, rtcmv_receiver_start(r));
}
static int Cmd_receiver_stream(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; RECV_ARG(2, "handle");
    const char *name = rtcmv_receiver_stream(r);
    if (!name) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj("no stream", -1));
        Tcl_SetErrorCode(interp, "RTCMV", "failure", (char *)NULL);
        return TCL_ERROR;
    }
    Tcl_SetObjResult(interp, StreamDict(name));
    return TCL_OK;
}
static int Cmd_receiver_detach(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd; RECV_ARG(2, "handle");
    rtcmv_receiver_detach(r);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(0));
    return TCL_OK;
}
static int Cmd_receiver_destroy(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc != 2) { Tcl_WrongNumArgs(interp, 1, objv, "handle"); return TCL_ERROR; }
    void *p;
    if (LookupAndRemove(interp, objv[1], H_RECEIVER, "receiver", &p) != TCL_OK) return TCL_ERROR;
    rtcmv_receiver_destroy((RtcmvReceiver *)p);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(0));
    return TCL_OK;
}

/* -- ::another_rtc::video::stream::* -----------------------------------------------
 * A frame stream on its own, not tied to a sender/receiver: tests drive a
 * consumer (e.g. the Tk view) with one, and sweep clears a dead process's
 * leftovers. */

static int Cmd_stream_create(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    RtcmvStream *st = rtcmv_stream_create(opt_str(objc, objv, 1, "-dir", NULL));
    if (!st) { Tcl_SetObjResult(interp, Tcl_NewStringObj("rtcmv_stream_create failed", -1));
               Tcl_SetErrorCode(interp, "RTCMV", "failure", (char *)NULL); return TCL_ERROR; }
    Tcl_Obj *res = StreamDict(rtcmv_stream_name(st));
    Tcl_DictObjPut(NULL, res, Tcl_NewStringObj("handle", -1),
                   Tcl_NewIntObj(InsertHandle(H_STREAM, st)));
    Tcl_SetObjResult(interp, res);
    return TCL_OK;
}

/* stream::publish handle w h ?-y byte-array? ?-u byte-array? ?-v byte-array?
 * ?-keyframe bool?. Missing planes default to mid-grey/neutral chroma so
 * a test can publish a plain solid frame with just w/h. */
static int Cmd_stream_publish(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc < 4) { Tcl_WrongNumArgs(interp, 1, objv, "handle w h ?-y ba? ?-u ba? ?-v ba? ?-keyframe bool?"); return TCL_ERROR; }
    RtcmvStream *st = LookupHandle(interp, objv[1], H_STREAM, "stream");
    if (!st) return TCL_ERROR;
    int w, h;
    if (Tcl_GetIntFromObj(interp, objv[2], &w) != TCL_OK) return TCL_ERROR;
    if (Tcl_GetIntFromObj(interp, objv[3], &h) != TCL_OK) return TCL_ERROR;
    if (w <= 0 || h <= 0) return ReturnRc(interp, -1);
    const size_t cw = (size_t)(w + 1) / 2, ch = (size_t)(h + 1) / 2;
    const size_t ysz = (size_t)w * h, csz = cw * ch;

    Tcl_Size n;
    const int kf = opt_int(objc, objv, 4, "-keyframe", 0);

    uint8_t *yb = NULL, *ub = NULL, *vb = NULL, *yalloc = NULL, *ualloc = NULL, *valloc = NULL;
    for (int i = 4; i + 1 < objc; i += 2) {
        const char *k = Tcl_GetString(objv[i]);
        uint8_t **dst = strcmp(k, "-y") == 0 ? &yb : strcmp(k, "-u") == 0 ? &ub
                      : strcmp(k, "-v") == 0 ? &vb : NULL;
        if (!dst) continue;
        *dst = Tcl_GetByteArrayFromObj(objv[i + 1], &n);
        if ((size_t)n < (dst == &yb ? ysz : csz)) {
            Tcl_SetObjResult(interp, Tcl_ObjPrintf("%s plane too short for %dx%d", k, w, h));
            Tcl_SetErrorCode(interp, "RTCMV", "failure", (char *)NULL);
            return TCL_ERROR;
        }
    }
    if (!yb) { yalloc = (uint8_t *)ckalloc(ysz); memset(yalloc, 128, ysz); yb = yalloc; }
    if (!ub) { ualloc = (uint8_t *)ckalloc(csz); memset(ualloc, 128, csz); ub = ualloc; }
    if (!vb) { valloc = (uint8_t *)ckalloc(csz); memset(valloc, 128, csz); vb = valloc; }

    int rc = rtcmv_stream_publish(st, yb, w, ub, (int)cw, vb, (int)cw, w, h, 0, kf);

    if (yalloc) ckfree((char *)yalloc);
    if (ualloc) ckfree((char *)ualloc);
    if (valloc) ckfree((char *)valloc);
    return ReturnRc(interp, rc);
}

static int Cmd_stream_close(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc != 2) { Tcl_WrongNumArgs(interp, 1, objv, "handle"); return TCL_ERROR; }
    void *p;
    if (LookupAndRemove(interp, objv[1], H_STREAM, "stream", &p) != TCL_OK) return TCL_ERROR;
    rtcmv_stream_destroy((RtcmvStream *)p);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(0));
    return TCL_OK;
}

static int Cmd_stream_sweep(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc != 2) { Tcl_WrongNumArgs(interp, 1, objv, "dir"); return TCL_ERROR; }
    Tcl_SetObjResult(interp, Tcl_NewIntObj(rtcmv_stream_sweep(Tcl_GetString(objv[1]))));
    return TCL_OK;
}

/* -- ::another_rtc::video::set-log-level ----------------------------------------- */

static const char *const kLogLevelNames[] = {
    "none", "fatal", "error", "warning", "info", "debug", "verbose", NULL
};
static Tcl_ThreadId g_log_thread = NULL;
static Tcl_Interp  *g_log_interp = NULL;
static Tcl_Obj     *g_log_script = NULL;
static rtcmvLogLevel g_log_level = RTCMV_LOG_NONE;   /* the level last set */
typedef struct { Tcl_Event ev; char *level; char *message; } LogEvent;

static char *xstrdup(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s); char *p = (char *)ckalloc(n + 1);
    memcpy(p, s, n + 1); return p;
}
static int LogDispatch(Tcl_Event *evPtr, int flags) {
    (void)flags;
    LogEvent *e = (LogEvent *)evPtr;
    Tcl_Interp *interp = NULL; Tcl_Obj *script = NULL;
    Tcl_MutexLock(&g_mutex);
    if (g_log_script) { script = g_log_script; Tcl_IncrRefCount(script); interp = g_log_interp; }
    Tcl_MutexUnlock(&g_mutex);
    if (script && interp) {
        Tcl_Obj **prefix; Tcl_Size prefix_n;
        if (Tcl_ListObjGetElements(NULL, script, &prefix_n, &prefix) != TCL_OK) {
            prefix_n = 1; prefix = &script;
        }
        int total = (int)prefix_n + 3;
        Tcl_Obj **argv = (Tcl_Obj **)ckalloc(sizeof(Tcl_Obj *) * (size_t)total);
        int n = 0;
        for (; n < prefix_n; n++) { argv[n] = prefix[n]; Tcl_IncrRefCount(argv[n]); }
        argv[n] = Tcl_NewIntObj(0);                                   Tcl_IncrRefCount(argv[n]); n++;
        argv[n] = Tcl_NewStringObj(e->level ? e->level : "", -1);     Tcl_IncrRefCount(argv[n]); n++;
        argv[n] = Tcl_NewStringObj(e->message ? e->message : "", -1); Tcl_IncrRefCount(argv[n]); n++;
        int rc = Tcl_EvalObjv(interp, total, argv, TCL_EVAL_GLOBAL);
        if (rc == TCL_ERROR) Tcl_BackgroundError(interp);
        for (int i = 0; i < total; i++) Tcl_DecrRefCount(argv[i]);
        ckfree((char *)argv);
        Tcl_DecrRefCount(script);
    }
    if (e->level) ckfree(e->level);
    if (e->message) ckfree(e->message);
    return 1;
}
static int LogEventMatch(Tcl_Event *ev, void *cd) {
    (void)cd;
    if (ev->proc == LogDispatch) {
        LogEvent *e = (LogEvent *)ev;
        if (e->level) ckfree(e->level);
        if (e->message) ckfree(e->message);
        return 1;
    }
    return 0;
}
static void LogCb(rtcmvLogLevel level, const char *message) {
    Tcl_MutexLock(&g_mutex);
    Tcl_ThreadId t = g_log_thread;
    Tcl_MutexUnlock(&g_mutex);
    if (!t) return;
    const char *lname = ((int)level >= 0 && (int)level <= 6) ? kLogLevelNames[level] : "info";
    LogEvent *e = (LogEvent *)ckalloc(sizeof(*e));
    e->ev.proc = LogDispatch; e->ev.nextPtr = NULL;
    e->level = xstrdup(lname); e->message = xstrdup(message);
    Tcl_ThreadQueueEvent(t, &e->ev, TCL_QUEUE_TAIL);
    Tcl_ThreadAlert(t);
}
static int Cmd_set_log_level(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc != 2 && objc != 3) { Tcl_WrongNumArgs(interp, 1, objv, "level ?callback?"); return TCL_ERROR; }
    int idx;
    if (Tcl_GetIndexFromObj(interp, objv[1], kLogLevelNames, "log-level", 0, &idx) != TCL_OK)
        return TCL_ERROR;
    Tcl_Obj *newScript = NULL;
    if (objc == 3) {
        Tcl_Size slen = 0; (void)Tcl_GetStringFromObj(objv[2], &slen);
        if (slen > 0) newScript = objv[2];
    }
    Tcl_Obj *prev;
    Tcl_MutexLock(&g_mutex);
    prev = g_log_script;
    g_log_level = (rtcmvLogLevel)idx;
    if (newScript) {
        Tcl_IncrRefCount(newScript);
        g_log_script = newScript; g_log_interp = interp; g_log_thread = Tcl_GetCurrentThread();
    } else {
        g_log_script = NULL; g_log_interp = NULL; g_log_thread = NULL;
    }
    rtcmvInitLogger(g_log_level, newScript ? LogCb : NULL);
    Tcl_MutexUnlock(&g_mutex);
    if (prev) Tcl_DecrRefCount(prev);
    if (!newScript) Tcl_DeleteEvents(LogEventMatch, NULL);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(0));
    return TCL_OK;
}

/* The interpreter that set the sink is going away. The sink's interp and
 * thread are process globals that a log line from any of rtc-mv's threads
 * (capture, decode, libdatachannel's workers, several of them on what the
 * peer sends) would otherwise still dispatch to, through
 * Tcl_ThreadQueueEvent to a thread id that may by then belong to another
 * thread and Tcl_EvalObjv on freed memory; the video handles are process
 * handles and outlive the interp. Drop them, hand the logger back to its
 * stderr sink at the level that was set, and throw away the lines already
 * queued for this thread. Runs on the interp's own thread, before the
 * interp is freed. As rtcma_tcl.c's RtcmaInterpDeleted. */
static void RtcmvInterpDeleted(void *cd, Tcl_Interp *interp) {
    (void)cd;
    Tcl_Obj *prev = NULL;
    int mine = 0;
    Tcl_MutexLock(&g_mutex);
    if (g_log_interp == interp) {
        mine = 1;
        prev = g_log_script;
        g_log_script = NULL; g_log_interp = NULL; g_log_thread = NULL;
        rtcmvInitLogger(g_log_level, NULL);
    }
    Tcl_MutexUnlock(&g_mutex);
    if (!mine) return;
    if (prev) Tcl_DecrRefCount(prev);
    Tcl_DeleteEvents(LogEventMatch, NULL);
}

/* -- module init ---------------------------------------------------- */

typedef struct { const char *name; Tcl_ObjCmdProc *proc; } Command;

static const Command kCommands[] = {
    { "::another_rtc::video::set-log-level",             Cmd_set_log_level },
    { "::another_rtc::video::enumerate-cameras",         Cmd_enumerate },
    { "::another_rtc::video::sender::new",               Cmd_sender_new },
    { "::another_rtc::video::sender::attach",            Cmd_sender_attach },
    { "::another_rtc::video::sender::start",             Cmd_sender_start },
    { "::another_rtc::video::sender::reopen",            Cmd_sender_reopen },
    { "::another_rtc::video::sender::set-enabled",       Cmd_sender_set_enabled },
    { "::another_rtc::video::sender::set-bitrate",       Cmd_sender_set_bitrate },
    { "::another_rtc::video::sender::request-keyframe",  Cmd_sender_request_keyframe },
    { "::another_rtc::video::sender::preview-stream",    Cmd_sender_preview_stream },
    { "::another_rtc::video::sender::detach",            Cmd_sender_detach },
    { "::another_rtc::video::sender::destroy",           Cmd_sender_destroy },
    { "::another_rtc::video::receiver::new",             Cmd_receiver_new },
    { "::another_rtc::video::receiver::attach",          Cmd_receiver_attach },
    { "::another_rtc::video::receiver::start",           Cmd_receiver_start },
    { "::another_rtc::video::receiver::stream",          Cmd_receiver_stream },
    { "::another_rtc::video::receiver::detach",          Cmd_receiver_detach },
    { "::another_rtc::video::receiver::destroy",         Cmd_receiver_destroy },
    { "::another_rtc::video::stream::create",            Cmd_stream_create },
    { "::another_rtc::video::stream::publish",           Cmd_stream_publish },
    { "::another_rtc::video::stream::close",             Cmd_stream_close },
    { "::another_rtc::video::stream::sweep",             Cmd_stream_sweep },
    { NULL, NULL }
};

int Anotherrtcvideo_Init(Tcl_Interp *interp) {
#ifdef USE_TCL_STUBS
    if (Tcl_InitStubs(interp, "9.0", 0) == NULL) return TCL_ERROR;
#endif
    EnsureRegistry();
    Tcl_CallWhenDeleted(interp, RtcmvInterpDeleted, NULL);
    static const char *namespaces[] = {
        "::another_rtc::video", "::another_rtc::video::sender", "::another_rtc::video::receiver", "::another_rtc::video::stream", NULL
    };
    for (const char **ns = namespaces; *ns; ns++)
        Tcl_CreateNamespace(interp, *ns, NULL, NULL);
    Tcl_ResetResult(interp);
    for (const Command *c = kCommands; c->name; c++)
        Tcl_CreateObjCommand(interp, c->name, c->proc, NULL, NULL);
    if (Tcl_PkgProvide(interp, RTCMV_TCL_PACKAGE_NAME, RTCMV_TCL_PACKAGE_VERSION) != TCL_OK)
        return TCL_ERROR;
    return TCL_OK;
}
