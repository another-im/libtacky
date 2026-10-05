/* rtcmv_tcl.h - Tcl 9 bindings for librtcmv.
 *
 * ::another_rtc::video::* commands over include/rtcmv.h. Like rtc-ma, rtc-mv never
 * installs Tcl-level callbacks - its sender/receiver handles take and
 * return the same int track ids that ::another_rtc::rtc::* hands out.
 *
 *   rtcmv.so         loadable extension; `package require another_rtc::video`.
 *   librtcmv_tcl.a   static archive; embedders call Anotherrtcvideo_Init
 *                    (typically via Tcl_StaticPackage).
 */

#ifndef RTCMV_TCL_H
#define RTCMV_TCL_H

#include <tcl.h>

#ifdef __cplusplus
extern "C" {
#endif

DLLEXPORT int Anotherrtcvideo_Init(Tcl_Interp *interp);

#ifdef __cplusplus
}
#endif

#endif /* RTCMV_TCL_H */
