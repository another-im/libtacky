/*
 * toyxform.c - a Tcl extension for test_media.tcl only: a toy frame
 * transform as another native library would hand one to Tcl, its function
 * and a context as two integers, for `tacky::media::rtc::set-frame-transform`.
 * The cipher is a toy: past the header bytes a frame cipher leaves in clear
 * (10 of a VP8 key frame, 3 of a delta, 1 of Opus) every byte XORed, and a
 * four-byte trailer appended on the way out, checked and stripped on the way
 * in (a frame without it is dropped). Not part of any build that ships.
 *
 *   load libtoyxform.so Toyxform
 *   toyxform::new            -> {fn ctx}
 *   toyxform::counts CTX     -> {send N recv N foreign N}
 *   toyxform::free CTX
 */
#include "../../common.h"
#include "tacky_media.h"

#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>

typedef struct {
    atomic_int send, recv, foreign;
} Toy;

static int
ToyTransform(void *ctx, int direction, const char *track, tacky_media_frame *f)
{
    Toy *t = ctx;
    size_t clear = f->kind == TACKY_MEDIA_AUDIO ? 1 : f->keyframe ? 10 : 3;
    size_t body = f->in_len, i;
    (void) track;
    if (direction == TACKY_MEDIA_FRAME_RECV) {
        if (f->in_len < 4 || memcmp(f->in + f->in_len - 4, "TOY!", 4) != 0) {
            atomic_fetch_add(&t->foreign, 1);
            return -1;
        }
        body -= 4;
    }
    if (clear > body) clear = body;
    memcpy(f->out, f->in, clear);
    for (i = clear; i < body; i++) f->out[i] = f->in[i] ^ 0xa5;
    f->out_len = body;
    if (direction == TACKY_MEDIA_FRAME_SEND) {
        memcpy(f->out + body, "TOY!", 4);
        f->out_len += 4;
        atomic_fetch_add(&t->send, 1);
    } else {
        atomic_fetch_add(&t->recv, 1);
    }
    return 0;
}

static int
NewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Toy *t;
    tacky_media_frame_transform_fn fn = ToyTransform;
    void *p;
    Tcl_Obj *r;
    (void) cd;
    (void) objv;
    if (objc != 1) {
        Tcl_WrongNumArgs(interp, 1, objv, "");
        return TCL_ERROR;
    }
    t = calloc(1, sizeof *t);
    memcpy(&p, &fn, sizeof p);
    r = Tcl_NewListObj(0, NULL);
    Tcl_ListObjAppendElement(NULL, r, Tcl_NewWideIntObj((Tcl_WideInt) (uintptr_t) p));
    Tcl_ListObjAppendElement(NULL, r, Tcl_NewWideIntObj((Tcl_WideInt) (uintptr_t) t));
    Tcl_SetObjResult(interp, r);
    return TCL_OK;
}

static int
GetToy(Tcl_Interp *interp, Tcl_Obj *val, Toy **out)
{
    Tcl_WideInt w;
    if (Tcl_GetWideIntFromObj(interp, val, &w) != TCL_OK) return TCL_ERROR;
    *out = (Toy *) (uintptr_t) w;
    return TCL_OK;
}

static int
CountsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Toy *t;
    (void) cd;
    if (objc != 2) {
        Tcl_WrongNumArgs(interp, 1, objv, "ctx");
        return TCL_ERROR;
    }
    if (GetToy(interp, objv[1], &t) != TCL_OK) return TCL_ERROR;
    Tcl_SetObjResult(interp, Tcl_ObjPrintf("send %d recv %d foreign %d", atomic_load(&t->send),
                                           atomic_load(&t->recv), atomic_load(&t->foreign)));
    return TCL_OK;
}

static int
FreeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Toy *t;
    (void) cd;
    if (objc != 2) {
        Tcl_WrongNumArgs(interp, 1, objv, "ctx");
        return TCL_ERROR;
    }
    if (GetToy(interp, objv[1], &t) != TCL_OK) return TCL_ERROR;
    free(t);
    return TCL_OK;
}

__attribute__((visibility("default"))) int
Toyxform_Init(Tcl_Interp *interp)
{
    TACKY_INIT_STUBS(interp, "9.0");
    Tcl_CreateObjCommand2(interp, "toyxform::new", NewCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "toyxform::counts", CountsCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "toyxform::free", FreeCmd, NULL, NULL);
    return TCL_OK;
}
