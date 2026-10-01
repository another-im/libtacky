/* rtcmv_tcl.h - Tcl 9 bindings for librtcmv.
 *
 * ::tacky::media::datachannel::video::* commands over include/rtcmv.h. Like rtc-ma, rtc-mv never
 * installs Tcl-level callbacks - its sender/receiver handles take and
 * return the same int track ids that ::tacky::media::datachannel::rtc::* hands out.
 *
 *   rtcmv.so         loadable extension; `package require tackymedia::datachannel::video`.
 *   librtcmv_tcl.a   static archive; embedders call Tackymediavideo_Init
 *                    (typically via Tcl_StaticPackage).
 */

#ifndef RTCMV_TCL_H
#define RTCMV_TCL_H

#include <tcl.h>

#ifdef __cplusplus
extern "C" {
#endif

DLLEXPORT int Tackymediavideo_Init(Tcl_Interp *interp);

#ifdef __cplusplus
}
#endif

#endif /* RTCMV_TCL_H */
