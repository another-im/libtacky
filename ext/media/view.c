/*
 * view.c - Tcl 9 extension tacky::media::view: blit a video frame stream into
 * a Tk photo image.
 *
 *   tacky::media::view::open NAME PHOTO   -> handle
 *   tacky::media::view::close HANDLE
 *
 * NAME is a videoChannel event's `channel` name ({kind stream name NAME}):
 * the stream an implementation of tacky_media.h writes in its frame
 * directory, in rtc-mv's wire format (rtc-mv/include/rtcmv.h), which every
 * implementation writes. Reading it takes rtc-mv's reader alone
 * (rtcmv_stream_connect and the rtcmv_frame_reader_* functions out of
 * librtcmv.a), not the binding: the viewer works on any stream whoever wrote
 * it. A package apart from tacky::media::rtc so that one stays Tk-free for
 * the hosts without a GUI (tackyd-json, the embedded library); only a Tk
 * client loads this. It was another_rtc::view, ext/another_rtc/video, until
 * the bindings over the engines gave way to tacky::media::rtc.
 *
 * The stream is a Tcl channel with a readable handler: whenever bytes
 * arrive they go through the frame reader, and the newest completed
 * frame is converted I420 -> RGBA (the same BT.601 integer math as
 * quack_qml's VideoSurface) and handed straight to Tk_PhotoPutBlock.
 * No timer, no GPU surface (would need something like Togl).
 *
 * Errors raise with -errorcode {TACKY tacky::media::view <code> <NAME>},
 * the codes tacky_media.h gives the same refusals (mirrored below: this
 * file needs only rtcmv.h): INVALID (-1) for a handle that is not a view
 * of this interp, FAILURE (-8) for a stream that will not open. Until
 * 2026-10-07 they were {TACKYMEDIA invalid-handle} and {TACKYMEDIA failure}.
 */

#include "rtcmv.h"

#include <tcl.h>
#include <tk.h>

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif

#define PKG "tacky::media::view"
#define PKG_VERSION "0.1"

/* tacky_media.h's TACKY_MEDIA_E_INVALID and TACKY_MEDIA_E_FAILURE. */
#define VIEW_E_INVALID (-1)
#define VIEW_E_FAILURE (-8)

/* The largest side a frame is shown at: rtc-mv's decoder takes no
 * keyframe past 4096 on a side (RTCMV_DEC_MAX_WIDTH/HEIGHT), so neither
 * does the far end's picture here, whose size the peer picks. The reader
 * takes up to 16384 (rtcmv_stream_reader.c), which in RGBA would be a
 * gigabyte a view, plus as much again in the photo. A larger frame (a
 * preview of a camera past 4096) is skipped. Restated here so this file
 * does not rest on the reader for the bound its arithmetic needs: width *
 * 4, the photo block's pitch, stays well inside an int. */
#define VIEW_MAX_SIDE 4096

static void ViewError(Tcl_Interp *interp, int code, const char *name, Tcl_Obj *msg) {
    Tcl_SetObjResult(interp, msg);
    Tcl_SetObjErrorCode(interp, Tcl_ObjPrintf("TACKY %s %d %s", PKG, code, name));
}

/* -- handle registry --
 *
 * One per thread (Tcl thread data), never shared: a view is its interp's,
 * served by its thread's event loop, and Tk is loaded in a thread of its
 * own when there are several. A handle names a view of the interp that
 * opened it only: another interp's, on this thread or another, is not
 * found. */

#define READ_CHUNK (256 * 1024)

typedef struct {
    Tcl_Interp       *interp;
    Tcl_Channel       chan;
    int               watching;
    Tcl_Obj          *photo;     /* photo image name                         */
    RtcmvFrameReader *reader;
    uint8_t          *chunk;     /* READ_CHUNK bytes off the channel         */
    uint8_t          *rgba;      /* converted here, handed to Tk_PhotoPutBlock */
    size_t            rgbacap;
} View;

typedef struct {
    Tcl_HashTable views;
    int           next_id;
    int           inited;
} Registry;

static Tcl_ThreadDataKey g_registry_key;

static void FreeRegistry(void *cd) {
    Registry *r = (Registry *)cd;
    if (r->inited) Tcl_DeleteHashTable(&r->views);
    r->inited = 0;
}

/* This thread's registry, made on first use. */
static Registry *Views(void) {
    Registry *r = (Registry *)Tcl_GetThreadData(&g_registry_key, sizeof(Registry));
    if (!r->inited) {
        Tcl_InitHashTable(&r->views, TCL_ONE_WORD_KEYS);
        r->next_id = 1;
        r->inited = 1;
        Tcl_CreateThreadExitHandler(FreeRegistry, r);
    }
    return r;
}

static int InsertView(View *v) {
    Registry *r = Views();
    int id = r->next_id++;
    int isNew;
    Tcl_HashEntry *he = Tcl_CreateHashEntry(&r->views, (void *)(intptr_t)id, &isNew);
    Tcl_SetHashValue(he, v);
    return id;
}

static View *LookupView(Tcl_Interp *interp, Tcl_Obj *o) {
    int id;
    if (Tcl_GetIntFromObj(interp, o, &id) != TCL_OK) return NULL;
    Tcl_HashEntry *he = Tcl_FindHashEntry(&Views()->views, (void *)(intptr_t)id);
    View *v = he ? (View *)Tcl_GetHashValue(he) : NULL;
    if (v && v->interp != interp) v = NULL;
    if (!v) ViewError(interp, VIEW_E_INVALID, "INVALID", Tcl_ObjPrintf("invalid view handle: %d", id));
    return v;
}

static void RemoveView(Tcl_Interp *interp, Tcl_Obj *o) {
    int id;
    if (Tcl_GetIntFromObj(interp, o, &id) != TCL_OK) return;
    Tcl_HashEntry *he = Tcl_FindHashEntry(&Views()->views, (void *)(intptr_t)id);
    if (he) Tcl_DeleteHashEntry(he);
    (void)interp;
}

/* -- I420 -> RGBA, BT.601 limited range (same coefficients as
 *    quack_qml/backend/VideoSurface.cpp's original CPU path) -------- */

static inline uint8_t clamp255(int v) { return v < 0 ? 0 : (v > 255 ? 255 : (uint8_t)v); }

static void i420_to_rgba(const uint8_t *y, const uint8_t *u, const uint8_t *v,
                         int w, int h, uint8_t *dst /* w*h*4 */) {
    const int cw = (w + 1) / 2;
    for (int j = 0; j < h; j++) {
        const uint8_t *yr = y + (size_t)j * w;
        const uint8_t *ur = u + (size_t)(j / 2) * cw;
        const uint8_t *vr = v + (size_t)(j / 2) * cw;
        uint8_t *row = dst + (size_t)j * w * 4;
        for (int i = 0; i < w; i++) {
            const int C = yr[i] - 16;
            const int D = ur[i / 2] - 128;
            const int E = vr[i / 2] - 128;
            row[i * 4 + 0] = clamp255((298 * C + 409 * E + 128) >> 8);
            row[i * 4 + 1] = clamp255((298 * C - 100 * D - 208 * E + 128) >> 8);
            row[i * 4 + 2] = clamp255((298 * C + 516 * D + 128) >> 8);
            row[i * 4 + 3] = 255;
        }
    }
}

static void OnReadable(void *cd, int mask);

static void Blit(View *v, const uint8_t *planes, const RtcmvFrameMeta *m) {
    if (m->width <= 0 || m->height <= 0 || m->width > VIEW_MAX_SIDE || m->height > VIEW_MAX_SIDE) return;
    Tk_PhotoHandle photo = Tk_FindPhoto(v->interp, Tcl_GetString(v->photo));
    if (!photo) return;
    const size_t need = (size_t)m->width * m->height * 4;
    if (need > v->rgbacap) {
        /* ckrealloc would panic the process on failure: the frame is
         * skipped instead, the old buffer kept for the next. */
        uint8_t *grown = (uint8_t *)attemptckrealloc((char *)v->rgba, need);
        if (!grown) return;
        v->rgba = grown;
        v->rgbacap = need;
    }
    const size_t ys = (size_t)m->width * m->height;
    const size_t cs = (size_t)((m->width + 1) / 2) * ((m->height + 1) / 2);
    i420_to_rgba(planes, planes + ys, planes + ys + cs, m->width, m->height, v->rgba);

    Tk_PhotoImageBlock block;
    block.pixelPtr = v->rgba;
    block.width = m->width;
    block.height = m->height;
    block.pitch = m->width * 4;
    block.pixelSize = 4;
    block.offset[0] = 0; block.offset[1] = 1; block.offset[2] = 2; block.offset[3] = 3;

    Tk_PhotoSetSize(v->interp, photo, m->width, m->height);
    if (Tk_PhotoPutBlock(v->interp, photo, &block, 0, 0, m->width, m->height,
                         TK_PHOTO_COMPOSITE_SET) != TCL_OK)
        Tcl_BackgroundException(v->interp, TCL_ERROR);
}

static void StopWatching(View *v) {
    if (!v->watching) return;
    Tcl_DeleteChannelHandler(v->chan, OnReadable, v);
    v->watching = 0;
}

/* Drain what the channel has, then show the newest completed frame. A
 * closed or malformed stream just stops updating the photo. */
static void OnReadable(void *cd, int mask) {
    (void)mask;
    View *v = (View *)cd;
    Tcl_Size n;
    while ((n = Tcl_ReadRaw(v->chan, (char *)v->chunk, READ_CHUNK)) > 0) {
        if (rtcmv_frame_reader_feed(v->reader, v->chunk, (size_t)n) < 0) {
            StopWatching(v);
            return;
        }
    }
    if (Tcl_Eof(v->chan) || (n < 0 && !Tcl_InputBlocked(v->chan)))
        StopWatching(v);

    RtcmvFrameMeta m;
    const uint8_t *planes = rtcmv_frame_reader_take(v->reader, &m);
    if (planes) Blit(v, planes, &m);
}

/* -- tacky::media::view::open name photoName ---------------------- */

static int Cmd_view_open(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc != 3) { Tcl_WrongNumArgs(interp, 1, objv, "name photoName"); return TCL_ERROR; }

    const intptr_t h = rtcmv_stream_connect(Tcl_GetString(objv[1]));
    if (h == -1) {
        ViewError(interp, VIEW_E_FAILURE, "FAILURE",
                  Tcl_ObjPrintf("could not connect to stream: %s", Tcl_GetString(objv[1])));
        return TCL_ERROR;
    }
    Tcl_Channel chan = Tcl_MakeFileChannel((void *)h, TCL_READABLE);
    if (!chan) {
#ifdef _WIN32
        CloseHandle((HANDLE)h);
#else
        close((int)h);
#endif
        ViewError(interp, VIEW_E_FAILURE, "FAILURE",
                  Tcl_NewStringObj("could not wrap stream in a channel", -1));
        return TCL_ERROR;
    }
    Tcl_RegisterChannel(NULL, chan);
    Tcl_SetChannelOption(NULL, chan, "-blocking", "0");
    Tcl_SetChannelOption(NULL, chan, "-translation", "binary");

    RtcmvFrameReader *reader = rtcmv_frame_reader_new();
    if (!reader) {
        Tcl_UnregisterChannel(NULL, chan);
        ViewError(interp, VIEW_E_FAILURE, "FAILURE",
                  Tcl_NewStringObj("out of memory for the stream's reader", -1));
        return TCL_ERROR;
    }
    View *v = (View *)ckalloc(sizeof(*v));
    memset(v, 0, sizeof(*v));
    v->interp = interp;
    v->chan = chan;
    v->photo = objv[2];
    Tcl_IncrRefCount(v->photo);
    v->reader = reader;
    v->chunk = (uint8_t *)ckalloc(READ_CHUNK);
    Tcl_CreateChannelHandler(chan, TCL_READABLE, OnReadable, v);
    v->watching = 1;

    Tcl_SetObjResult(interp, Tcl_NewIntObj(InsertView(v)));
    return TCL_OK;
}

/* Stops the channel handler, closes the stream and frees the view; the
 * caller takes it out of the registry. */
static void FreeView(View *v) {
    StopWatching(v);
    Tcl_UnregisterChannel(NULL, v->chan);
    rtcmv_frame_reader_free(v->reader);
    Tcl_DecrRefCount(v->photo);
    ckfree((char *)v->chunk);
    if (v->rgba) ckfree((char *)v->rgba);
    ckfree((char *)v);
}

static int Cmd_view_close(void *cd, Tcl_Interp *interp, int objc, Tcl_Obj *const objv[]) {
    (void)cd;
    if (objc != 2) { Tcl_WrongNumArgs(interp, 1, objv, "handle"); return TCL_ERROR; }
    View *v = LookupView(interp, objv[1]);
    if (!v) return TCL_ERROR;
    FreeView(v);
    RemoveView(interp, objv[1]);
    Tcl_SetObjResult(interp, Tcl_NewIntObj(0));
    return TCL_OK;
}

/* The interpreter that opened views is going away. A view's channel is
 * registered with no interp (the view owns it, not the interp), so
 * nothing else stops its readable handler, which would go on running
 * OnReadable -> Tk_FindPhoto on the freed interp whenever the writer
 * publishes another frame while this thread services events. Close every
 * view that interp opened, as view::close would. Runs on the interp's own
 * thread, whose registry this is. */
static void RtcmvViewInterpDeleted(void *cd, Tcl_Interp *interp) {
    (void)cd;
    Tcl_HashSearch search;
    /* Deleting the entry the search last returned is the one change Tcl
     * allows during a search. */
    for (Tcl_HashEntry *he = Tcl_FirstHashEntry(&Views()->views, &search);
         he; he = Tcl_NextHashEntry(&search)) {
        View *v = (View *)Tcl_GetHashValue(he);
        if (v->interp != interp) continue;
        Tcl_DeleteHashEntry(he);
        FreeView(v);
    }
}

/* -- module init ---------------------------------------------------- */

typedef struct { const char *name; Tcl_ObjCmdProc *proc; } Command;

static const Command kCommands[] = {
    { "::tacky::media::view::open",    Cmd_view_open },
    { "::tacky::media::view::close",   Cmd_view_close },
    { NULL, NULL }
};

#ifdef _WIN32
#define VIEW_EXPORT __declspec(dllexport)
#else
#define VIEW_EXPORT __attribute__((visibility("default")))
#endif

VIEW_EXPORT int Tackymediaview_Init(Tcl_Interp *interp) {
#ifdef USE_TCL_STUBS
    if (Tcl_InitStubs(interp, "9.0", 0) == NULL) return TCL_ERROR;
#endif
#ifdef USE_TK_STUBS
    if (Tk_InitStubs(interp, "9.0", 0) == NULL) return TCL_ERROR;
#endif
    Views();
    Tcl_CallWhenDeleted(interp, RtcmvViewInterpDeleted, NULL);
    Tcl_CreateNamespace(interp, "::tacky::media::view", NULL, NULL);
    for (const Command *c = kCommands; c->name; c++)
        Tcl_CreateObjCommand(interp, c->name, c->proc, NULL, NULL);
    if (Tcl_PkgProvide(interp, PKG, PKG_VERSION) != TCL_OK)
        return TCL_ERROR;
    return TCL_OK;
}
