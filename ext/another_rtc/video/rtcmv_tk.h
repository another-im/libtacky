/* rtcmv_tk.h - ::another_rtc::video::view::* : Tk photo-image rendering of an rtc-mv
 * frame ring. Separate package from rtcmv (see rtcmv_tk.c) - only a Tk
 * GUI consumer links this.
 */

#ifndef RTCMV_TK_H
#define RTCMV_TK_H

#include <tcl.h>

#ifdef __cplusplus
extern "C" {
#endif

DLLEXPORT int Anotherrtcview_Init(Tcl_Interp *interp);

#ifdef __cplusplus
}
#endif

#endif /* RTCMV_TK_H */
