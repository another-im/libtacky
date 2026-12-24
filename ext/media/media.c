/*
 * media.c - Tcl 9 extension: libtacky's one native media binding, over
 * the media library's C ABI (tacky-media/include/tacky_media.h), as the
 * package `tacky::media::rtc` (view.c is `tacky::media::view`); until
 * 2026-10-07 the packages were `tackymedia::rtc` and `tackymedia::view` and
 * the errorcodes {ATCL tackymedia::rtc ...}.
 *
 * The header is the C form of the tacky::media contract
 * (tacky/media/media.tcl), so this file only converts: Tcl values to C
 * strings, enums and byte buffers on the way in, and every tacky_media_event
 * to one Tcl callback in the contract's event shape on the way out. What the
 * peers, tracks, devices and data channels do is the implementation's;
 * tacky/media/media_native.tcl registers the backend over these commands.
 *
 * Any implementation of the header can sit behind it: the libtackymedia
 * this extension is linked against (libdatachannel + rtc-ma + rtc-mv), or a
 * library named with `open -lib PATH`, loaded with dlopen and reached
 * through the same table of function pointers (Api below) --
 * libtackymedia_webrtc.so, the implementation over libwebrtc. Built with
 * -DTACKYMEDIA_NO_LINKED (a MEDIA_BACKEND=webrtc build, which has no
 * libtackymedia) it links none, and every open names its library;
 * ::tacky::media::rtc::linked says which build this is (1 or 0).
 *
 *   tacky::media::rtc::open -command CMD ?-lib PATH? ?-frame-dir DIR?
 *                           ?-sanitize-sdp BOOL?                    -> handle
 *   tacky::media::rtc::close H
 *   tacky::media::rtc::status H          -> {abi name peers frameDir}
 *   tacky::media::rtc::capabilities H    -> {flag 0|1 ...}, every flag of
 *                                           the ABI minor spoken
 *   tacky::media::rtc::codecs H          -> {audio {opus} video {vp8}}
 *   tacky::media::rtc::payload-types H   -> {audio {{id name clockrate channels}}
 *                                            video {{id name clockrate}}}
 *   tacky::media::rtc::enumerate-audio-devices H
 *                                        -> {capture {{name id default}} playback {...}}
 *   tacky::media::rtc::enumerate-cameras H -> {{name id facing} ...}
 *   tacky::media::rtc::log-level LEVEL ?CMD?
 *
 *   tacky::media::rtc::create-peer H PC ?-ice-servers L? ?-data B? ?-role R?
 *                                  ?-disable-video B? ?-bind-address A?
 *   tacky::media::rtc::close-peer H PC
 *   tacky::media::rtc::add-track H PC TRACK ?-kind K? ?-direction D?
 *   tacky::media::rtc::set-local-description H PC ?-sdp S? ?-type T?
 *   tacky::media::rtc::set-remote-description H PC -sdp S -type T
 *   tacky::media::rtc::add-remote-candidate H PC -candidate C ?-mid M?
 *   tacky::media::rtc::open-data-channel H PC ?-label L?
 *   tacky::media::rtc::send-data H PC BYTES
 *   tacky::media::rtc::buffered-amount H PC -> bytes
 *   tacky::media::rtc::close-data H PC
 *   tacky::media::rtc::attach-audio H PC TRACK ?-input ID? ?-output ID?
 *                                   ?-input-volume V? ?-output-volume V?
 *   tacky::media::rtc::set-audio-device H PC -kind capture|playback -id ID
 *   tacky::media::rtc::set-audio-volume H PC -kind capture|playback -volume V
 *   tacky::media::rtc::attach-video-sender H PC TRACK ?-device-id ID?
 *   tacky::media::rtc::attach-video-receiver H PC TRACK
 *   tacky::media::rtc::set-video-enabled H PC -on B
 *   tacky::media::rtc::set-video-device H PC -id ID
 *   tacky::media::rtc::open-preview H NAME ?-device-id ID?
 *   tacky::media::rtc::close-preview H NAME
 *   tacky::media::rtc::set-frame-transform H PC FN CTX
 *                                   (ABI 1.6) FN and CTX two addresses as
 *                                   integers, a frame transform's function
 *                                   and context, handed over by another
 *                                   native library's binding; FN 0 clears
 *   tacky::media::rtc::set-codec-preference H PC -kind K -codecs L  (ABI 1.6)
 *   tacky::media::rtc::set-screen-parent H PC WINDOW
 *                                   the window the screen picker comes up
 *                                   over (`wayland:<handle>`, `x11:<XID>`,
 *                                   "" for none); nothing where the library
 *                                   has no tacky_media_set_screen_parent
 *   tacky::media::rtc::set-screen-enabled H PC BOOL   (ABI 1.11) the
 *                                   screen track's picture on, or black
 *   tacky::media::rtc::remove-track H PC TRACK   (ABI 1.10) the screen track
 *                                   add-track -source screen made, off the
 *                                   pc; UNSUPPORTED where the library has no
 *                                   tacky_media_remove_track
 *   tacky::media::rtc::republish-track H PC TRACK
 *                                   a track of ours on a new line under new
 *                                   SSRCs in the pc's next offer; UNSUPPORTED
 *                                   where the library has no
 *                                   tacky_media_republish_track
 *   tacky::media::rtc::generate-certificate H  (ABI 1.9) -> dict pem
 *                                   fingerprint: a DTLS certificate made
 *                                   before its pc (create-peer
 *                                   -certificate); UNSUPPORTED where the
 *                                   library has no
 *                                   tacky_media_generate_certificate
 *   tacky::media::rtc::restart-ice H PC  the next offer under new ICE
 *                                   credentials; UNSUPPORTED where the
 *                                   library has no tacky_media_restart_ice
 *   tacky::media::rtc::stats H PC        -> dict of tacky_media_stats
 *   tacky::media::rtc::test-camera H     -> dict open opens users preview
 *   tacky::media::rtc::test-screen H     -> dict open users
 *   tacky::media::rtc::test-streams H PC -> dict preview incoming
 *
 * The last three are the test hooks libtackymedia_webrtc exports beside the
 * header (its src/test_hooks.h: the shared camera's and screen's state, a pc's frame
 * counts), looked up by name when a library is opened by path and refused
 * as UNSUPPORTED when it has none; the linked implementation has none.
 *
 * The options are the contract's own, so the adapter passes what it is given.
 *
 * Events go to `{*}CMD PC TYPE ?KEY VALUE ...?`, the keys media.tcl documents
 * (sdp sdpType, candidate mid, state, track kind mid, track direction mid
 * channel, kind id reason, op reason fatal ?kind? ?sdpType?, state label,
 * bytes, nothing, kind id reason), so the adapter hands them to
 * ::tacky::media::emit as they are. They are delivered on the thread that
 * opened the backend, from its event loop: tacky_media_poll_fd is watched
 * with Tcl_CreateFileHandler and each readable drains the queue with
 * tacky_media_poll(b, 0), which never blocks -- so tacky_media_wakeup, for a
 * poll that waits, has nothing to wake. An implementation without a
 * descriptor is polled from a timer instead, and so is every one on
 * Windows, where Tcl has no file handlers (tacky-media's poll_fd is -1
 * there anyway); a library by path is opened with LoadLibraryW there (the
 * dlfcn shim below).
 *
 * A refusal (a negative TACKY_MEDIA_E_*) is a Tcl error with -errorcode
 * {TACKY tacky::media::rtc <code> <NAME>}, NAME the code without its prefix
 * (INVALID, CLOSED, UNSUPPORTED, NOMEM, EXISTS, STATE, VERSION, FAILURE), or
 * LOAD for a library that would not load. What goes wrong after a call was
 * accepted is an `error` event, as the header says.
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ext/common.h, rule 1).
 */
#if !defined(_WIN32) && !defined(__APPLE__)
#  define _DEFAULT_SOURCE 1
#endif

#include "../common.h"
#include "tacky_media.h"

#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
/* MinGW has no <dlfcn.h>: the four calls this file makes, over Win32. The
 * path is UTF-8 (a Tcl string) and goes to LoadLibraryW as UTF-16, so an
 * install path outside the ANSI code page still loads, its slashes made
 * backslashes as LoadLibrary asks. RTLD_NODELETE has
 * no flag here: a library is simply never freed, as the dlopen'd one never
 * is on the other platforms (see FinishClose). The flags are accepted and
 * ignored. */
#  define WIN32_LEAN_AND_MEAN 1
#  include <windows.h>
#  define RTLD_NOW 0
#  define RTLD_LOCAL 0
#  define RTLD_NODELETE 0

static char dlMessage[400];

static void
DlSetError(const char *what)
{
    DWORD code = GetLastError();
    char text[300];
    DWORD n = FormatMessageA(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, NULL, code,
                             0, text, (DWORD) sizeof text, NULL);
    while (n > 0 && (text[n - 1] == '\r' || text[n - 1] == '\n' || text[n - 1] == ' ')) n--;
    text[n] = '\0';
    snprintf(dlMessage, sizeof dlMessage, "%.80s: %s (error %lu)", what,
             n > 0 ? text : "unknown error", (unsigned long) code);
}

static void *
dlopen(const char *path, int flags)
{
    int n;
    wchar_t *wide;
    HMODULE h;
    (void) flags;
    n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
    if (n <= 0) {
        DlSetError("the library path is not UTF-8");
        return NULL;
    }
    wide = (wchar_t *) Tcl_Alloc((size_t) n * sizeof *wide);
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, wide, n);
    /* A Tcl path has forward slashes (file join, file normalize), and
     * LoadLibrary asks for backslashes. */
    for (int i = 0; i < n; i++) {
        if (wide[i] == L'/') wide[i] = L'\\';
    }
    /* An absolute path only (a drive's X:\ or a UNC \\server\), loaded
     * with the DLL's own directory and the system's for what it needs
     * itself: never the current directory or PATH, which LoadLibraryW
     * searches for a bare name or a relative one (AUDIT 2026-10-25 #29). */
    if (!((n > 3 && ((wide[0] >= L'A' && wide[0] <= L'Z') || (wide[0] >= L'a' && wide[0] <= L'z'))
           && wide[1] == L':' && wide[2] == L'\\')
          || (n > 2 && wide[0] == L'\\' && wide[1] == L'\\'))) {
        Tcl_Free((char *) wide);
        DlSetError("the library path is not absolute");
        return NULL;
    }
    h = LoadLibraryExW(wide, NULL,
                       LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if (h == NULL) DlSetError(path);
    Tcl_Free((char *) wide);
    return (void *) h;
}

static void *
dlsym(void *lib, const char *name)
{
    FARPROC f = GetProcAddress((HMODULE) lib, name);
    void *p;
    memcpy(&p, &f, sizeof p);
    return p;
}

/* Never FreeLibrary: what RTLD_NODELETE gives the other platforms. */
static int
dlclose(void *lib)
{
    (void) lib;
    return 0;
}

static const char *
dlerror(void)
{
    return dlMessage;
}
#else
#  include <dlfcn.h>
#endif

#define PKG "tacky::media::rtc"
#define PKG_VERSION "0.1"
#define NS "::tacky::media::rtc::"

/* Not an TACKY_MEDIA_E_*: the library named by -lib would not load. */
#define TACKYMEDIA_E_LOAD (-100)

/* How often an implementation with no poll descriptor is polled. */
#define POLL_MS 10

/* -- the implementation ------------------------------------------------- */

/* Every function of the header this file calls, once: the table below is
 * filled with the linked library's addresses, or with dlsym's for a library
 * named by path, and nothing calls tacky_media_* but through it. */
#define ABI_FUNCTIONS(X)                                                                  \
    X(uint32_t, tacky_media_abi_version, (void))                                          \
    X(const char *, tacky_media_strerror, (int))                                          \
    X(const char *, tacky_media_media_kind_name, (tacky_media_media_kind))                \
    X(const char *, tacky_media_device_kind_name, (tacky_media_device_kind))              \
    X(const char *, tacky_media_connection_state_name, (tacky_media_connection_state))    \
    X(const char *, tacky_media_gathering_state_name, (tacky_media_gathering_state))      \
    X(const char *, tacky_media_signaling_state_name, (tacky_media_signaling_state))      \
    X(const char *, tacky_media_video_direction_name, (tacky_media_video_direction))      \
    X(const char *, tacky_media_channel_kind_name, (tacky_media_channel_kind))            \
    X(const char *, tacky_media_data_state_name, (tacky_media_data_state))                \
    X(const char *, tacky_media_capability_name, (tacky_media_cap))                       \
    X(int, tacky_media_open, (const tacky_media_config *, tacky_media_backend **))        \
    X(int, tacky_media_close, (tacky_media_backend *))                                    \
    X(int, tacky_media_poll, (tacky_media_backend *, int))                                \
    X(int, tacky_media_poll_fd, (tacky_media_backend *))                                  \
    X(int, tacky_media_set_log_level, (tacky_media_backend *, tacky_media_log_level))     \
    X(int, tacky_media_capabilities, (tacky_media_backend *, uint32_t *))                 \
    X(int, tacky_media_codecs, (tacky_media_backend *, tacky_media_media_kind,            \
                                const char *const **, size_t *))                          \
    X(int, tacky_media_payload_types, (tacky_media_backend *, tacky_media_media_kind,     \
                                       tacky_media_payload_type **, size_t *))            \
    X(int, tacky_media_status_get, (tacky_media_backend *, tacky_media_status *, size_t)) \
    X(void, tacky_media_free, (void *))                                                   \
    X(int, tacky_media_create_peer, (tacky_media_backend *, const char *,                 \
                                     const tacky_media_peer_config *, tacky_media_pc **)) \
    X(tacky_media_pc *, tacky_media_peer, (tacky_media_backend *, const char *))          \
    X(int, tacky_media_close_peer, (tacky_media_pc *))                                    \
    X(int, tacky_media_add_track, (tacky_media_pc *, const char *, tacky_media_media_kind, \
                                   tacky_media_direction))                                \
    X(int, tacky_media_set_local_description, (tacky_media_pc *, const char *, const char *)) \
    X(int, tacky_media_set_remote_description, (tacky_media_pc *, const char *, const char *)) \
    X(int, tacky_media_add_remote_candidate, (tacky_media_pc *, const char *, const char *)) \
    X(int, tacky_media_open_data_channel, (tacky_media_pc *, const char *))               \
    X(int, tacky_media_send_data, (tacky_media_pc *, const void *, size_t))               \
    X(int, tacky_media_buffered_amount, (tacky_media_pc *, size_t *))                     \
    X(int, tacky_media_close_data, (tacky_media_pc *))                                    \
    X(int, tacky_media_attach_audio, (tacky_media_pc *, const char *,                     \
                                      const tacky_media_audio_options *))                 \
    X(int, tacky_media_set_audio_device, (tacky_media_pc *, tacky_media_device_kind, const char *)) \
    X(int, tacky_media_set_audio_volume, (tacky_media_pc *, tacky_media_device_kind, float)) \
    X(int, tacky_media_attach_video_sender, (tacky_media_pc *, const char *, const char *)) \
    X(int, tacky_media_attach_video_receiver, (tacky_media_pc *, const char *))           \
    X(int, tacky_media_set_video_enabled, (tacky_media_pc *, int))                        \
    X(int, tacky_media_set_video_device, (tacky_media_pc *, const char *))                \
    X(int, tacky_media_open_preview, (tacky_media_backend *, const char *, const char *, void *)) \
    X(int, tacky_media_close_preview, (tacky_media_backend *, const char *))              \
    X(int, tacky_media_enumerate_audio_devices, (tacky_media_backend *, tacky_media_device **, size_t *)) \
    X(int, tacky_media_enumerate_cameras, (tacky_media_backend *, tacky_media_device **, size_t *)) \
    X(int, tacky_media_pc_stats, (tacky_media_pc *, tacky_media_stats *, size_t))

typedef struct {
#define X(ret, name, params) ret (*name) params;
    ABI_FUNCTIONS(X)
#undef X
} Api;

#ifndef TACKYMEDIA_NO_LINKED
static const Api linkedApi = {
#define X(ret, name, params) name,
    ABI_FUNCTIONS(X)
#undef X
};
#endif

/* The test hooks of an implementation that has them (libtackymedia_webrtc's
 * src/test_hooks.h, mirrored here so the binding needs only the ABI header):
 * the shared camera's state and a pc's frame counts. Optional symbols,
 * resolved by name beside the table; NULL when the library has none. */
typedef struct {
    int      open;
    int      opens;
    int      users;
    uint64_t preview_frames;
} TestCameraState;
typedef void (*TestCameraFn)(TestCameraState *);
typedef void (*TestScreenFn)(int *, int *);
typedef int (*TestStreamsFn)(tacky_media_pc *, uint64_t *, uint64_t *);

/* What ABI 1.6 added: resolved by name beside the table, so a library of
 * an older minor still loads (NULL there, and the commands refuse with
 * UNSUPPORTED). */
typedef int (*SetFrameTransformFn)(tacky_media_pc *, tacky_media_frame_transform_fn, void *);
typedef int (*SetCodecPreferenceFn)(tacky_media_pc *, tacky_media_media_kind, const char *const *, size_t);
/* The screen picker's parent window (libtacky 1.3.0): an optional symbol of
 * libtackymedia_webrtc, resolved by name; NULL elsewhere (taken as nothing
 * to do, the picker unparented). */
typedef int (*SetScreenParentFn)(tacky_media_pc *, const char *);
/* The screen track's picture on or black, and a video track on a line of its
 * own (ABI 1.11): likewise. */
typedef int (*SetScreenEnabledFn)(tacky_media_pc *, int);
typedef int (*SetVideoLayersFn)(tacky_media_pc *, int);
/* An ICE restart's next offer (libtacky 1.3.0): likewise optional, NULL
 * where the library has none (capabilities then say restartIce 0). */
typedef int (*RestartIceFn)(tacky_media_pc *);
/* A track published anew (libtacky 1.5.0): likewise. */
typedef int (*RepublishTrackFn)(tacky_media_pc *, const char *);
typedef int (*GenerateCertificateFn)(tacky_media_backend *, char **, char **);
/* The screen's own track (ABI 1.10): likewise optional. */
typedef int (*TrackFn)(tacky_media_pc *, const char *);

/* One open backend. */
typedef struct Backend {
    Tcl_Interp *interp;
    const Api *api;           /* &linkedApi, or &loaded */
    Api loaded;
    void *dl;                 /* the -lib library, NULL for the linked one */
    uint32_t abi;             /* the ABI spoken with it (config.abi) */
    TestCameraFn test_camera; /* the hooks, or NULL */
    TestStreamsFn test_streams;
    TestScreenFn test_screen;
    SetFrameTransformFn set_frame_transform;    /* ABI 1.6, or NULL */
    SetCodecPreferenceFn set_codec_preference;
    SetScreenParentFn set_screen_parent;        /* or NULL */
    RestartIceFn restart_ice;                   /* or NULL */
    RepublishTrackFn republish_track;           /* or NULL */
    SetVideoLayersFn set_video_layers;          /* ABI 1.8, or NULL */
    GenerateCertificateFn generate_certificate; /* ABI 1.9, or NULL */
    TrackFn add_screen_track;                   /* ABI 1.10, or NULL */
    TrackFn remove_track;                       /* ABI 1.10, or NULL */
    SetScreenEnabledFn set_screen_enabled;      /* ABI 1.11, or NULL */
    SetScreenEnabledFn set_own_line;            /* ABI 1.11, or NULL */
    tacky_media_backend *b;
    Tcl_Obj *command;         /* the event callback prefix */
    int fd;                   /* tacky_media_poll_fd, -1: polled from `timer` */
    Tcl_TimerToken timer;
    int depth;                /* delivery rounds on the stack: 0 or 1 */
    int muted;                /* fd's handler removed for a nested event loop */
    int closing;              /* closed during a round: finished after it */
    struct Backend *prev, *next;  /* every open backend of the process (beMutex) */
} Backend;

/* Every open backend, of every interp and thread, for log-level: the
 * level is process-wide, so every library behind a backend is told. A
 * backend is in the list from its open until its close begins, and the
 * mutex is held across each telling, so none is closed while it is told
 * (tacky_media_set_log_level may be called from any thread, the header
 * says; only tacky_media_close may not). */
static Tcl_Mutex beMutex;
static struct Backend *beAll;

static void
Register(Backend *be)
{
    Tcl_MutexLock(&beMutex);
    be->prev = NULL;
    be->next = beAll;
    if (beAll) beAll->prev = be;
    beAll = be;
    Tcl_MutexUnlock(&beMutex);
}

static void
Unregister(Backend *be)
{
    Tcl_MutexLock(&beMutex);
    if (be->prev) be->prev->next = be->next;
    else if (beAll == be) beAll = be->next;
    if (be->next) be->next->prev = be->prev;
    be->prev = be->next = NULL;
    Tcl_MutexUnlock(&beMutex);
}

/* -- the log sink -------------------------------------------------------- */

/* The header's log sink is process-wide and called at once from any thread,
 * so a line is copied into a Tcl event for the thread that set the sink
 * (log-level) and runs its command there. One sink for the process, as the
 * library has, but each thread's interp and command are that thread's own
 * (LogTarget, thread data) and never touched from another: a line carries
 * the generation of the setting it was queued under, and runs only if its
 * thread's target is still that one. So a line queued before another
 * thread took the sink over runs in the interp it was queued for, or not
 * at all, never in the other thread's; and one queued before log-level
 * none, or before the interp went, is dropped.
 *
 * The library's threads keep calling OnLog for as long as a backend is
 * open, which can be after Tcl_Finalize (a host that exits with a backend
 * open): from then on OnLog returns at once (logDead), without the Tcl
 * mutex Tcl has finalized. logUsers counts the calls inside it, so the exit
 * handler waits for those before Tcl goes. */
typedef struct {
    Tcl_Event header;
    tacky_media_log_level level;
    unsigned gen;
    char line[];
} LogEvent;

typedef struct {
    Tcl_Interp *interp;   /* NULL: none on this thread */
    Tcl_Obj *command;
    unsigned gen;         /* the setting this thread's lines run for */
    int exitHandler;      /* LogThreadExit registered */
} LogTarget;

static Tcl_ThreadDataKey logKey;
static Tcl_Mutex logMutex;        /* the four below */
static int logOn;                 /* a thread wants lines */
static Tcl_ThreadId logThread;
static unsigned logGen;
static tacky_media_log_level logLevel = TACKY_MEDIA_LOG_NONE;
static atomic_int logDead, logUsers;
static int logExitHandler;        /* LogExit registered (under logMutex) */

/* The levels, in the header's order (tacky_media_log_level). */
static const char *const LOG_LEVELS[] = {
    "none", "fatal", "error", "warning", "info", "debug", "verbose", NULL
};

static LogTarget *
Target(void)
{
    return (LogTarget *) Tcl_GetThreadData(&logKey, sizeof(LogTarget));
}

/* This thread's target set to {interp command}, or to none. */
static void
SetTarget(LogTarget *t, Tcl_Interp *interp, Tcl_Obj *command, unsigned gen)
{
    if (t->command) Tcl_DecrRefCount(t->command);
    t->interp = interp;
    t->command = command;
    if (command) Tcl_IncrRefCount(command);
    t->gen = gen;
}

static int
LogEventProc(Tcl_Event *evPtr, int flags)
{
    LogEvent *e = (LogEvent *) evPtr;
    LogTarget *t = Target();
    Tcl_Interp *interp = t->interp;
    Tcl_Obj *cmd;
    (void) flags;
    if (interp == NULL || t->command == NULL || t->gen != e->gen) return 1;
    cmd = Tcl_DuplicateObj(t->command);
    Tcl_IncrRefCount(cmd);
    Tcl_ListObjAppendElement(NULL, cmd, Tcl_NewStringObj(LOG_LEVELS[e->level], -1));
    Tcl_ListObjAppendElement(NULL, cmd, Tcl_NewStringObj(e->line, -1));
    Tcl_Preserve(interp);
    if (Tcl_EvalObjEx(interp, cmd, TCL_EVAL_GLOBAL) != TCL_OK) {
        Tcl_BackgroundException(interp, TCL_ERROR);
    }
    Tcl_Release(interp);
    Tcl_DecrRefCount(cmd);
    return 1;
}

static void
OnLog(void *user, tacky_media_log_level level, const char *line)
{
    size_t n = strlen(line);
    LogEvent *e;
    (void) user;
    if ((int) level < TACKY_MEDIA_LOG_FATAL || level > TACKY_MEDIA_LOG_VERBOSE) return;
    atomic_fetch_add(&logUsers, 1);
    if (!atomic_load(&logDead)) {
        Tcl_MutexLock(&logMutex);
        if (logOn) {
            e = (LogEvent *) Tcl_Alloc(sizeof *e + n + 1);
            e->header.proc = LogEventProc;
            e->level = level;
            e->gen = logGen;
            memcpy(e->line, line, n + 1);
            Tcl_ThreadQueueEvent(logThread, &e->header, TCL_QUEUE_TAIL | TCL_QUEUE_ALERT_IF_EMPTY);
        }
        Tcl_MutexUnlock(&logMutex);
    }
    atomic_fetch_sub(&logUsers, 1);
}

/* This thread no longer takes lines: its target cleared, and the sink off
 * if it was the one the lines went to. */
static void
LogStop(void)
{
    LogTarget *t = Target();
    SetTarget(t, NULL, NULL, 0);
    Tcl_MutexLock(&logMutex);
    if (logOn && logThread == Tcl_GetCurrentThread()) logOn = 0;
    Tcl_MutexUnlock(&logMutex);
}

/* The interp that holds this thread's sink goes away: no line runs against
 * it, and none is queued for it. */
static void
LogInterpDeleted(void *cd, Tcl_Interp *interp)
{
    (void) cd;
    if (Target()->interp == interp) LogStop();
}

/* A thread ends: nothing is queued to it any more. */
static void
LogThreadExit(void *cd)
{
    (void) cd;
    LogStop();
}

/* Tcl_Finalize: OnLog says nothing from now on, and no call of it is
 * inside the mutex Tcl is about to finalize. */
static void
LogExit(void *cd)
{
    (void) cd;
    atomic_store(&logDead, 1);
    while (atomic_load(&logUsers) > 0) Tcl_Sleep(1);
}

/* -- errors -------------------------------------------------------------- */

static const char *
code_name(int rc)
{
    switch (rc) {
    case TACKY_MEDIA_E_INVALID:     return "INVALID";
    case TACKY_MEDIA_E_CLOSED:      return "CLOSED";
    case TACKY_MEDIA_E_UNSUPPORTED: return "UNSUPPORTED";
    case TACKY_MEDIA_E_NOMEM:       return "NOMEM";
    case TACKY_MEDIA_E_EXISTS:      return "EXISTS";
    case TACKY_MEDIA_E_STATE:       return "STATE";
    case TACKY_MEDIA_E_VERSION:     return "VERSION";
    case TACKY_MEDIA_E_FAILURE:     return "FAILURE";
    case TACKYMEDIA_E_LOAD:         return "LOAD";
    default:                        return "OTHER";
    }
}

/* A refusal of `what`: "<what>: <the library's text>". */
static int
Refused(Tcl_Interp *interp, const Backend *be, int rc, const char *what)
{
    char msg[256];
    snprintf(msg, sizeof msg, "%s: %s", what, be->api->tacky_media_strerror(rc));
    return atcl_error(interp, PKG, rc, code_name(rc), msg);
}

/* -- arguments ----------------------------------------------------------- */

static atcl_handles *Handles(Tcl_Interp *interp);

/* objv[first..objc) as -option value pairs, each one of names[]: vals[i] is
 * what was given for names[i], or NULL. */
static int
GetOptions(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], Tcl_Size first,
           const char *const names[], Tcl_Obj *vals[])
{
    Tcl_Size i;
    int idx;
    for (i = 0; names[i]; i++) vals[i] = NULL;
    if ((objc - first) % 2) {
        return atcl_error(interp, PKG, TACKY_MEDIA_E_INVALID, "INVALID",
                          "options come in -name value pairs");
    }
    for (i = first; i < objc; i += 2) {
        if (Tcl_GetIndexFromObj(interp, objv[i], names, "option", 0, &idx) != TCL_OK) {
            return TCL_ERROR;
        }
        vals[idx] = objv[i + 1];
    }
    return TCL_OK;
}

/* An option's text, or NULL when it was not given. */
static const char *
Str(Tcl_Obj *val)
{
    return val ? Tcl_GetString(val) : NULL;
}

static int
Bool(Tcl_Interp *interp, Tcl_Obj *val, int *out)
{
    *out = 0;
    return val ? Tcl_GetBooleanFromObj(interp, val, out) : TCL_OK;
}

/* An enum value from its name: table[i] is the value `base + i`. */
static int
Enum(Tcl_Interp *interp, Tcl_Obj *val, const char *const table[], const char *what,
     int base, int dflt, int *out)
{
    int idx;
    *out = dflt;
    if (val == NULL) return TCL_OK;
    if (Tcl_GetIndexFromObj(interp, val, table, what, 0, &idx) != TCL_OK) return TCL_ERROR;
    *out = base + idx;
    return TCL_OK;
}

static const char *const MEDIA_KINDS[] = { "audio", "video", NULL };            /* from 1 */
static const char *const AUDIO_KINDS[] = { "capture", "playback", NULL };       /* from 1 */
static const char *const DIRECTIONS[] = { "sendrecv", "sendonly", "recvonly", "inactive", NULL };
static const char *const ROLES[] = { "auto", "offerer", "answerer", NULL };

static Backend *
GetBackend(Tcl_Interp *interp, Tcl_Obj *name)
{
    return (Backend *) atcl_handle_get(interp, Handles(interp), name, PKG);
}

/* objv[1] the backend, objv[2] a live pc's id. */
static int
GetPc(Tcl_Interp *interp, Tcl_Obj *const objv[], Backend **be, tacky_media_pc **pc)
{
    char msg[200];
    *be = GetBackend(interp, objv[1]);
    if (*be == NULL) return TCL_ERROR;
    *pc = (*be)->api->tacky_media_peer((*be)->b, Tcl_GetString(objv[2]));
    if (*pc != NULL) return TCL_OK;
    snprintf(msg, sizeof msg, "no such peer connection: %.150s", Tcl_GetString(objv[2]));
    return atcl_error(interp, PKG, TACKY_MEDIA_E_CLOSED, "CLOSED", msg);
}

/* -- values out ---------------------------------------------------------- */

static Tcl_Obj *
Text(const char *s)
{
    return Tcl_NewStringObj(s ? s : "", -1);
}

static void
Put(Tcl_Obj *dict, const char *key, Tcl_Obj *val)
{
    Tcl_ListObjAppendElement(NULL, dict, Tcl_NewStringObj(key, -1));
    Tcl_ListObjAppendElement(NULL, dict, val);
}

/* -- events -------------------------------------------------------------- */

/* One event, as the contract's `pc type ?key value ...?` after the command. */
static void
OnEvent(void *user, const tacky_media_event *ev)
{
    Backend *be = (Backend *) user;
    const Api *a = be->api;
    Tcl_Interp *interp = be->interp;
    Tcl_Obj *cmd, *ch;
    const char *type = NULL;

    if (be->closing) return;
    cmd = Tcl_DuplicateObj(be->command);
    Tcl_IncrRefCount(cmd);
    Tcl_ListObjAppendElement(NULL, cmd, Text(ev->pc));
#define TYPE(t) Tcl_ListObjAppendElement(NULL, cmd, Tcl_NewStringObj(type = (t), -1))
    switch (ev->type) {
    case TACKY_MEDIA_EV_LOCAL_DESCRIPTION:
        TYPE("localDescription");
        Put(cmd, "sdp", Text(ev->u.local_description.sdp));
        Put(cmd, "sdpType", Text(ev->u.local_description.sdp_type));
        break;
    case TACKY_MEDIA_EV_ICE_CANDIDATE:
        TYPE("iceCandidate");
        Put(cmd, "candidate", Text(ev->u.ice_candidate.candidate));
        Put(cmd, "mid", Text(ev->u.ice_candidate.mid));
        break;
    case TACKY_MEDIA_EV_GATHERING_STATE:
        TYPE("gatheringState");
        Put(cmd, "state", Text(a->tacky_media_gathering_state_name(ev->u.gathering_state.state)));
        break;
    case TACKY_MEDIA_EV_CONNECTION_STATE:
        TYPE("connectionState");
        Put(cmd, "state", Text(a->tacky_media_connection_state_name(ev->u.connection_state.state)));
        break;
    case TACKY_MEDIA_EV_TRACK:
        TYPE("track");
        Put(cmd, "track", Text(ev->u.track.track));
        Put(cmd, "kind", Text(a->tacky_media_media_kind_name(ev->u.track.kind)));
        Put(cmd, "mid", Text(ev->u.track.mid));
        break;
    case TACKY_MEDIA_EV_VIDEO_CHANNEL:
        TYPE("videoChannel");
        Put(cmd, "track", Text(ev->u.video_channel.track));
        Put(cmd, "direction", Text(a->tacky_media_video_direction_name(ev->u.video_channel.direction)));
        Put(cmd, "mid", Text(ev->u.video_channel.mid));
        ch = Tcl_NewListObj(0, NULL);
        Put(ch, "kind", Text(a->tacky_media_channel_kind_name(ev->u.video_channel.channel.kind)));
        if (ev->u.video_channel.channel.kind == TACKY_MEDIA_CHANNEL_HOST) {
            Put(ch, "id", Text(ev->u.video_channel.channel.id));
        } else {
            Put(ch, "name", Text(ev->u.video_channel.channel.name));
        }
        Put(cmd, "channel", ch);
        break;
    case TACKY_MEDIA_EV_DEVICE_FALLBACK:
        TYPE("deviceFallback");
        Put(cmd, "kind", Text(a->tacky_media_device_kind_name(ev->u.device_fallback.kind)));
        Put(cmd, "id", Text(ev->u.device_fallback.id));
        Put(cmd, "reason", Text(ev->u.device_fallback.reason));
        break;
    case TACKY_MEDIA_EV_ERROR:
        TYPE("error");
        Put(cmd, "op", Text(ev->u.error.op));
        Put(cmd, "reason", Text(ev->u.error.reason));
        Put(cmd, "fatal", Tcl_NewBooleanObj(ev->u.error.fatal));
        if (ev->u.error.kind != TACKY_MEDIA_DEVICE_NONE) {
            Put(cmd, "kind", Text(a->tacky_media_device_kind_name(ev->u.error.kind)));
        }
        if (ev->u.error.sdp_type) Put(cmd, "sdpType", Text(ev->u.error.sdp_type));
        break;
    case TACKY_MEDIA_EV_DATA_CHANNEL:
        TYPE("dataChannel");
        Put(cmd, "state", Text(a->tacky_media_data_state_name(ev->u.data_channel.state)));
        Put(cmd, "label", Text(ev->u.data_channel.label));
        break;
    case TACKY_MEDIA_EV_DATA_MESSAGE:
        TYPE("dataMessage");
        Put(cmd, "bytes", atcl_new_bytes(ev->u.data_message.bytes, ev->u.data_message.size));
        break;
    case TACKY_MEDIA_EV_DATA_LOW:
        TYPE("dataLow");
        break;
    case TACKY_MEDIA_EV_DEVICE_LOST:
        TYPE("deviceLost");
        Put(cmd, "kind", Text(a->tacky_media_device_kind_name(ev->u.device_lost.kind)));
        Put(cmd, "id", Text(ev->u.device_lost.id));
        Put(cmd, "reason", Text(ev->u.device_lost.reason));
        break;
    }
#undef TYPE
    /* A type this file does not know cannot come: open names the ABI minor
     * this file was built against, and the header delivers no later one. */
    if (type != NULL) {
        Tcl_Preserve(interp);
        if (Tcl_EvalObjEx(interp, cmd, TCL_EVAL_GLOBAL) != TCL_OK) {
            Tcl_BackgroundException(interp, TCL_ERROR);
        }
        Tcl_Release(interp);
    }
    Tcl_DecrRefCount(cmd);
}

static int Dispatch(Backend *be);
static void FinishClose(Backend *be);

/* The descriptor is readable. Inside a round (a callback running a nested
 * event loop: update, vwait, a Tk dialog) the outer round drains the
 * queue, and the descriptor stays readable until it does: its handler is
 * taken away until the round is over, or the nested loop would find it
 * readable on every pass and never end. */
#ifndef _WIN32
static void
OnReadable(void *cd, int mask)
{
    Backend *be = (Backend *) cd;
    (void) mask;
    if (be->depth > 0) {
        if (!be->muted) {
            Tcl_DeleteFileHandler(be->fd);
            be->muted = 1;
        }
        return;
    }
    (void) Dispatch(be);
}
#endif

/* An implementation without a descriptor, polled every POLL_MS. A round
 * that finished a close has freed `be`: nothing touches it then. */
static void
OnTimer(void *cd)
{
    Backend *be = (Backend *) cd;
    be->timer = NULL;
    if (!Dispatch(be)) be->timer = Tcl_CreateTimerHandler(POLL_MS, OnTimer, be);
}

/* Deliver what is queued: 1 when the round finished a close (and `be` is
 * freed), else 0. A close asked for from inside a callback, which
 * tacky_media_close refuses there, is finished once the round is over. One
 * round at a time: a nested event loop inside a callback does not poll
 * again (the implementation's poll is not re-entered, and its round goes
 * on delivering after the nested one), so the close waits for the
 * outermost round, which is the only one. */
static int
Dispatch(Backend *be)
{
    if (be->depth > 0) return 0;
    be->depth++;
    be->api->tacky_media_poll(be->b, 0);
    be->depth--;
    if (be->closing) {
        FinishClose(be);
        return 1;
    }
#ifndef _WIN32
    if (be->muted) {
        be->muted = 0;
        Tcl_CreateFileHandler(be->fd, TCL_READABLE, OnReadable, be);
    }
#endif
    return 0;
}

/* -- the backend --------------------------------------------------------- */

/* The backend closed and freed: no handler, no timer and no list entry
 * names it any more. */
static void
FinishClose(Backend *be)
{
    Unregister(be);
#ifndef _WIN32
    if (be->fd >= 0 && !be->muted) Tcl_DeleteFileHandler(be->fd);
#endif
    if (be->timer) Tcl_DeleteTimerHandler(be->timer);
    be->timer = NULL;
    be->api->tacky_media_close(be->b);
    Tcl_DecrRefCount(be->command);
    /* RTLD_NODELETE keeps it mapped: libdatachannel's threads, shared by
     * every implementation in the process, outlive tacky_media_close. */
    if (be->dl) dlclose(be->dl);
    /* Zeroed before it goes, so a use after the free (a timer or a round
     * that still named it) fails at once on a NULL api or command instead of
     * reading what the allocator left. */
    memset(be, 0, sizeof *be);
    Tcl_Free((char *) be);
}

/* The handle table's closer (`close`, and the interp going away). */
static void
CloseBackend(void *ptr)
{
    Backend *be = (Backend *) ptr;
    if (be->depth > 0) {
        be->closing = 1;
        return;
    }
    FinishClose(be);
}

static atcl_handles *
Handles(Tcl_Interp *interp)
{
    return atcl_handles_get(interp, PKG, "rtc", CloseBackend);
}

/* The library at `path`, every function of the table resolved in it. */
static int
LoadApi(Tcl_Interp *interp, const char *path, Backend *be)
{
    char msg[512];
    void *sym;
    be->dl = dlopen(path, RTLD_NOW | RTLD_LOCAL | RTLD_NODELETE);
    if (be->dl == NULL) {
        snprintf(msg, sizeof msg, "%s", dlerror());
        return atcl_error(interp, PKG, TACKYMEDIA_E_LOAD, "LOAD", msg);
    }
#define X(ret, name, params)                                                          \
    sym = dlsym(be->dl, #name);                                                       \
    memcpy(&be->loaded.name, &sym, sizeof sym);                                       \
    if (sym == NULL) {                                                                \
        snprintf(msg, sizeof msg, "%.400s has no %s: not an tacky_media.h library", path, #name); \
        dlclose(be->dl);                                                              \
        be->dl = NULL;                                                                \
        return atcl_error(interp, PKG, TACKYMEDIA_E_LOAD, "LOAD", msg);               \
    }
    ABI_FUNCTIONS(X)
#undef X
    sym = dlsym(be->dl, "tacky_media_test_camera");
    memcpy(&be->test_camera, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_test_streams");
    memcpy(&be->test_streams, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_test_screen");
    memcpy(&be->test_screen, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_set_frame_transform");
    memcpy(&be->set_frame_transform, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_set_codec_preference");
    memcpy(&be->set_codec_preference, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_set_screen_parent");
    memcpy(&be->set_screen_parent, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_restart_ice");
    memcpy(&be->restart_ice, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_republish_track");
    memcpy(&be->republish_track, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_set_video_layers");
    memcpy(&be->set_video_layers, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_generate_certificate");
    memcpy(&be->generate_certificate, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_add_screen_track");
    memcpy(&be->add_screen_track, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_remove_track");
    memcpy(&be->remove_track, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_set_screen_enabled");
    memcpy(&be->set_screen_enabled, &sym, sizeof sym);
    sym = dlsym(be->dl, "tacky_media_set_own_line");
    memcpy(&be->set_own_line, &sym, sizeof sym);
    be->api = &be->loaded;
    return TCL_OK;
}

/* tacky::media::rtc::open -command CMD ?-lib PATH? ?-frame-dir DIR?
 *                         ?-sanitize-sdp BOOL? -> handle */
static int
OpenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-command", "-lib", "-frame-dir", "-sanitize-sdp", NULL };
    Tcl_Obj *v[4];
    tacky_media_config cfg;
    Backend *be;
    uint32_t abi;
    int sanitize, rc;
    char msg[200];
    (void) cd;
    if (GetOptions(interp, objc, objv, 1, opts, v) != TCL_OK) return TCL_ERROR;
    if (v[0] == NULL) return atcl_wrong_args(interp, 1, objv, "-command cmd ?-option value ...?");
    if (Bool(interp, v[3], &sanitize) != TCL_OK) return TCL_ERROR;

    be = (Backend *) Tcl_Alloc(sizeof *be);
    memset(be, 0, sizeof *be);
    be->interp = interp;
#ifdef TACKYMEDIA_NO_LINKED
    if (v[1] == NULL) {
        Tcl_Free((char *) be);
        return atcl_error(interp, PKG, TACKYMEDIA_E_LOAD, "LOAD",
                          "no implementation is linked into this build: name its library with -lib");
    }
#else
    be->api = &linkedApi;
    be->set_frame_transform = tacky_media_set_frame_transform;
    be->set_codec_preference = tacky_media_set_codec_preference;
    be->generate_certificate = tacky_media_generate_certificate;
#endif
    if (v[1] != NULL && LoadApi(interp, Tcl_GetString(v[1]), be) != TCL_OK) {
        Tcl_Free((char *) be);
        return TCL_ERROR;
    }
    /* The ABI this file speaks, or the implementation's older minor: the
     * header says what an older caller is told instead of a newer event. */
    abi = be->api->tacky_media_abi_version();
    if ((abi >> 16) != TACKY_MEDIA_ABI_MAJOR) {
        if (be->dl) dlclose(be->dl);
        Tcl_Free((char *) be);
        snprintf(msg, sizeof msg, "the library implements ABI %u.%u, this binding speaks %d.x",
                 (unsigned) (abi >> 16), (unsigned) (abi & 0xffffu), TACKY_MEDIA_ABI_MAJOR);
        return atcl_error(interp, PKG, TACKY_MEDIA_E_VERSION, "VERSION", msg);
    }
    memset(&cfg, 0, sizeof cfg);
    cfg.abi = abi < TACKY_MEDIA_ABI_VERSION ? abi : TACKY_MEDIA_ABI_VERSION;
    be->abi = cfg.abi;
    /* An older minor's library may have a function of that name; the
     * ABI spoken says whether it is the header's. */
    if ((be->abi & 0xffffu) < 6) be->set_frame_transform = NULL, be->set_codec_preference = NULL;
    if ((be->abi & 0xffffu) < 9) be->generate_certificate = NULL;
    if ((be->abi & 0xffffu) < 10) be->add_screen_track = NULL, be->remove_track = NULL;
    cfg.frame_dir = Str(v[2]);
    cfg.on_event = OnEvent;
    cfg.user = be;
    cfg.on_log = OnLog;
    cfg.log_level = logLevel;
    cfg.flags = sanitize ? TACKY_MEDIA_FLAG_SANITIZE_SDP : 0;
    rc = be->api->tacky_media_open(&cfg, &be->b);
    if (rc != TACKY_MEDIA_OK) {
        Refused(interp, be, rc, "open");
        if (be->dl) dlclose(be->dl);
        Tcl_Free((char *) be);
        return TCL_ERROR;
    }
    be->command = v[0];
    Tcl_IncrRefCount(be->command);
    be->fd = be->api->tacky_media_poll_fd(be->b);
    Register(be);
#ifdef _WIN32
    /* Tcl has no file handlers on Windows, and tacky-media gives no
     * descriptor there (poll_fd is -1): the timer always. */
    be->fd = -1;
    be->timer = Tcl_CreateTimerHandler(POLL_MS, OnTimer, be);
#else
    if (be->fd >= 0) {
        Tcl_CreateFileHandler(be->fd, TCL_READABLE, OnReadable, be);
    } else {
        be->timer = Tcl_CreateTimerHandler(POLL_MS, OnTimer, be);
    }
#endif
    Tcl_SetObjResult(interp, atcl_handle_new(Handles(interp), be));
    return TCL_OK;
}

/* tacky::media::rtc::close H. Twice is harmless; inside the backend's own
 * event callback the close is finished when the callback returns. */
static int
CloseCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    be = (Backend *) atcl_handle_take(Handles(interp), objv[1]);
    if (be != NULL) CloseBackend(be);
    return TCL_OK;
}

/* tacky::media::rtc::status H -> {abi M.m name N peers n frameDir D} */
static int
StatusCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_status s;
    Tcl_Obj *d;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((be = GetBackend(interp, objv[1])) == NULL) return TCL_ERROR;
    memset(&s, 0, sizeof s);
    rc = be->api->tacky_media_status_get(be->b, &s, sizeof s);
    if (rc != TACKY_MEDIA_OK) return Refused(interp, be, rc, "status");
    d = Tcl_NewListObj(0, NULL);
    Put(d, "abi", Tcl_ObjPrintf("%u.%u", (unsigned) (s.abi >> 16), (unsigned) (s.abi & 0xffffu)));
    Put(d, "name", Text(s.name));
    Put(d, "peers", Tcl_NewWideIntObj((Tcl_WideInt) s.peers));
    Put(d, "frameDir", Text(s.frame_dir));
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* How many of the TACKY_MEDIA_CAP_* bits the ABI minor `abi` defines: an
 * older library knows no name for a later one (tacky_media_capability_name
 * answers NULL), so it is not asked. */
static int
CapCount(uint32_t abi)
{
    if ((abi & 0xffffu) < 2) return 14;     /* DATA_BACKPRESSURE is 1.2's */
    if ((abi & 0xffffu) < 4) return 15;     /* RENEGOTIATE, SCREEN_CAPTURE are 1.4's */
    if ((abi & 0xffffu) < 6) return 17;     /* MULTI_RECEIVE .. FRAME_TRANSFORM are 1.6's */
    if ((abi & 0xffffu) < 8) return 21;     /* SIMULCAST is 1.8's */
    if ((abi & 0xffffu) < 9) return 22;     /* CERTIFICATE is 1.9's */
    return TACKY_MEDIA_CAP_COUNT;
}

/* tacky::media::rtc::capabilities H -> every flag the ABI spoken defines,
 * 0 or 1 */
static int
CapabilitiesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    uint32_t flags = 0;
    Tcl_Obj *d;
    int i, rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((be = GetBackend(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = be->api->tacky_media_capabilities(be->b, &flags);
    if (rc != TACKY_MEDIA_OK) return Refused(interp, be, rc, "capabilities");
    d = Tcl_NewListObj(0, NULL);
    for (i = 0; i < CapCount(be->abi); i++) {
        const char *name = be->api->tacky_media_capability_name((tacky_media_cap) (1u << i));
        if (name == NULL) continue;     /* one the library does not name */
        Put(d, name, Tcl_NewBooleanObj((flags >> i) & 1u));
    }
    /* Not a flag of the ABI's: whether the library has the optional
     * tacky_media_restart_ice (restart-ice). */
    Put(d, "restartIce", Tcl_NewBooleanObj(be->restart_ice != NULL));
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* tacky::media::rtc::codecs H -> {audio {...} video {...}} */
static int
CodecsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    Tcl_Obj *d, *l;
    const char *const *names;
    size_t n, i;
    int k, rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((be = GetBackend(interp, objv[1])) == NULL) return TCL_ERROR;
    d = Tcl_NewListObj(0, NULL);
    for (k = TACKY_MEDIA_AUDIO; k <= TACKY_MEDIA_VIDEO; k++) {
        rc = be->api->tacky_media_codecs(be->b, (tacky_media_media_kind) k, &names, &n);
        if (rc != TACKY_MEDIA_OK) {
            Tcl_DecrRefCount(d);
            return Refused(interp, be, rc, "codecs");
        }
        l = Tcl_NewListObj(0, NULL);
        for (i = 0; i < n; i++) Tcl_ListObjAppendElement(NULL, l, Text(names[i]));
        Put(d, MEDIA_KINDS[k - 1], l);
    }
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* tacky::media::rtc::payload-types H -> {audio {{id name clockrate channels}}
 * video {{id name clockrate}}}, channels for audio only (media.tcl) */
static int
PayloadTypesCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    Tcl_Obj *d, *l, *e;
    tacky_media_payload_type *pt;
    size_t n, i;
    int k, rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((be = GetBackend(interp, objv[1])) == NULL) return TCL_ERROR;
    d = Tcl_NewListObj(0, NULL);
    for (k = TACKY_MEDIA_AUDIO; k <= TACKY_MEDIA_VIDEO; k++) {
        rc = be->api->tacky_media_payload_types(be->b, (tacky_media_media_kind) k, &pt, &n);
        if (rc != TACKY_MEDIA_OK) {
            Tcl_DecrRefCount(d);
            return Refused(interp, be, rc, "payload-types");
        }
        l = Tcl_NewListObj(0, NULL);
        for (i = 0; i < n; i++) {
            e = Tcl_NewListObj(0, NULL);
            Put(e, "id", Tcl_NewWideIntObj(pt[i].id));
            Put(e, "name", Text(pt[i].name));
            Put(e, "clockrate", Tcl_NewWideIntObj(pt[i].clockrate));
            if (k == TACKY_MEDIA_AUDIO) Put(e, "channels", Tcl_NewWideIntObj(pt[i].channels));
            Tcl_ListObjAppendElement(NULL, l, e);
        }
        be->api->tacky_media_free(pt);
        Put(d, MEDIA_KINDS[k - 1], l);
    }
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* tacky::media::rtc::enumerate-audio-devices H
 *   -> {capture {{name N id I default 0|1} ...} playback {...}} */
static int
EnumerateAudioCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_device *dev;
    Tcl_Obj *side[2], *e, *d;
    size_t n, i;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((be = GetBackend(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = be->api->tacky_media_enumerate_audio_devices(be->b, &dev, &n);
    if (rc != TACKY_MEDIA_OK) return Refused(interp, be, rc, "enumerate-audio-devices");
    side[0] = Tcl_NewListObj(0, NULL);
    side[1] = Tcl_NewListObj(0, NULL);
    for (i = 0; i < n; i++) {
        e = Tcl_NewListObj(0, NULL);
        Put(e, "name", Text(dev[i].name));
        Put(e, "id", Text(dev[i].id));
        Put(e, "default", Tcl_NewBooleanObj(dev[i].is_default));
        Tcl_ListObjAppendElement(NULL, side[dev[i].kind == TACKY_MEDIA_DEVICE_PLAYBACK], e);
    }
    be->api->tacky_media_free(dev);
    d = Tcl_NewListObj(0, NULL);
    Put(d, "capture", side[0]);
    Put(d, "playback", side[1]);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* tacky::media::rtc::enumerate-cameras H -> {{name N id I facing F} ...} */
static int
EnumerateCamerasCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_device *dev;
    Tcl_Obj *l, *e;
    size_t n, i;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((be = GetBackend(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = be->api->tacky_media_enumerate_cameras(be->b, &dev, &n);
    if (rc != TACKY_MEDIA_OK) return Refused(interp, be, rc, "enumerate-cameras");
    l = Tcl_NewListObj(0, NULL);
    for (i = 0; i < n; i++) {
        e = Tcl_NewListObj(0, NULL);
        Put(e, "name", Text(dev[i].name));
        Put(e, "id", Text(dev[i].id));
        Put(e, "facing", Tcl_NewWideIntObj(dev[i].facing));
        Tcl_ListObjAppendElement(NULL, l, e);
    }
    be->api->tacky_media_free(dev);
    Tcl_SetObjResult(interp, l);
    return TCL_OK;
}

/* tacky::media::rtc::log-level LEVEL ?CMD?: the native log at LEVEL and
 * more severe, each line to `{*}CMD level line` on this thread; none, or no
 * CMD, silences it. Process-wide, as the header's sink is: every open
 * backend's library is told, this interp's, another's and another
 * thread's alike (beAll), and the next one opened. Each library keeps it
 * when the backend holding its sink closes (it passes the sink to another
 * open backend, tacky_media.h's tacky_media_open), and a backend told here
 * takes the sink over (tacky_media_set_log_level), so a close never leaves
 * the others silent. */
static int
LogLevelCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    LogTarget *t;
    unsigned gen;
    int level;
    (void) cd;
    if (objc != 2 && objc != 3) return atcl_wrong_args(interp, 1, objv, "level ?command?");
    if (Tcl_GetIndexFromObj(interp, objv[1], LOG_LEVELS, "level", 0, &level) != TCL_OK) {
        return TCL_ERROR;
    }
    if (objc == 2) level = TACKY_MEDIA_LOG_NONE;
    t = Target();
    if (!t->exitHandler) {
        Tcl_CreateThreadExitHandler(LogThreadExit, NULL);
        t->exitHandler = 1;
    }
    Tcl_MutexLock(&logMutex);
    gen = ++logGen;
    logThread = Tcl_GetCurrentThread();
    logOn = level != TACKY_MEDIA_LOG_NONE;
    logLevel = (tacky_media_log_level) level;
    Tcl_MutexUnlock(&logMutex);
    if (level != TACKY_MEDIA_LOG_NONE) SetTarget(t, interp, objv[2], gen);
    else SetTarget(t, NULL, NULL, gen);
    Tcl_MutexLock(&beMutex);
    for (be = beAll; be; be = be->next) be->api->tacky_media_set_log_level(be->b, (tacky_media_log_level) level);
    Tcl_MutexUnlock(&beMutex);
    return TCL_OK;
}

/* -- peer connections ---------------------------------------------------- */

/* tacky::media::rtc::create-peer H PC ?-ice-servers L? ?-data B? ?-role R?
 *                                ?-disable-video B? ?-bind-address A?
 *                                ?-relay-only B? */
static int
CreatePeerCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = {
        "-ice-servers", "-data", "-role", "-disable-video", "-bind-address", "-relay-only",
        "-certificate", NULL
    };
    Tcl_Obj *v[7], **servers = NULL;
    const char *urls[64];
    tacky_media_peer_config pcfg;
    tacky_media_pc *pc;
    Backend *be;
    Tcl_Size n = 0, i;
    int role, rc;
    (void) cd;
    if (objc < 3) return atcl_wrong_args(interp, 1, objv, "handle pc ?-option value ...?");
    if ((be = GetBackend(interp, objv[1])) == NULL) return TCL_ERROR;
    if (GetOptions(interp, objc, objv, 3, opts, v) != TCL_OK) return TCL_ERROR;
    memset(&pcfg, 0, sizeof pcfg);
    /* The scalars first: the URLs point into the list's elements, which a
     * later conversion of the same object (one literal given as
     * -ice-servers and as -data) would free with the list. */
    if (Bool(interp, v[1], &pcfg.data) != TCL_OK
        || Enum(interp, v[2], ROLES, "role", 0, TACKY_MEDIA_ROLE_AUTO, &role) != TCL_OK
        || Bool(interp, v[3], &pcfg.disable_video) != TCL_OK
        || Bool(interp, v[5], &pcfg.relay_only) != TCL_OK) {
        return TCL_ERROR;
    }
    pcfg.role = (tacky_media_role) role;
    if (v[0] && Tcl_ListObjGetElements(interp, v[0], &n, &servers) != TCL_OK) return TCL_ERROR;
    if (n > 64) return Refused(interp, be, TACKY_MEDIA_E_INVALID, "create-peer: more than 64 ICE servers");
    for (i = 0; i < n; i++) urls[i] = Tcl_GetString(servers[i]);
    pcfg.ice_servers = urls;
    pcfg.ice_server_count = (size_t) n;
    pcfg.bind_address = Str(v[4]);
    /* A library speaking an ABI before 1.5 reads no relay_only and would
     * gather every address: refused rather than leak them. */
    if (pcfg.relay_only && (be->abi & 0xffffu) < 5)
        return Refused(interp, be, TACKY_MEDIA_E_INVALID, "create-peer: -relay-only needs ABI 1.5");
    /* A certificate a call bound in its signalling: a library that would
     * ignore it (before 1.9) is refused rather than offer another. */
    pcfg.certificate = Str(v[6]);
    if (pcfg.certificate && (be->abi & 0xffffu) < 9)
        return Refused(interp, be, TACKY_MEDIA_E_INVALID, "create-peer: -certificate needs ABI 1.9");
    rc = be->api->tacky_media_create_peer(be->b, Tcl_GetString(objv[2]), &pcfg, &pc);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "create-peer");
}

/* tacky::media::rtc::close-peer H PC: no event of it after this returns */
static int
ClosePeerCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle pc");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    be->api->tacky_media_close_peer(pc);
    return TCL_OK;
}

/* tacky::media::rtc::add-track H PC TRACK ?-kind audio|video? ?-direction D?
 *                              ?-layers 1|2|3? ?-source screen?
 * -layers: a video track's simulcast layers (tacky_media_set_video_layers,
 * said to the library before each video track it has the symbol for; more
 * than 1 is UNSUPPORTED where it has not).
 * -own-line 1 (ABI 1.11): the track on a line of its own, never on one the pc
 * has that only brings the peer's (tacky_media_set_own_line).
 * -source screen (ABI 1.10): the shared screen's own send-only video track
 * beside the camera's (tacky_media_add_screen_track; -kind video
 * -direction sendonly, one layer); UNSUPPORTED where the library has none. */
static int
AddTrackCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-kind", "-direction", "-layers", "-source", "-own-line", NULL };
    Tcl_Obj *v[5];
    Backend *be;
    tacky_media_pc *pc;
    int kind, dir, rc, layers = 1, own = 0;
    (void) cd;
    if (objc < 4) return atcl_wrong_args(interp, 1, objv, "handle pc track ?-kind k? ?-direction d?");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK
        || GetOptions(interp, objc, objv, 4, opts, v) != TCL_OK
        || Enum(interp, v[0], MEDIA_KINDS, "kind", 1, TACKY_MEDIA_AUDIO, &kind) != TCL_OK
        || Enum(interp, v[1], DIRECTIONS, "direction", 0, TACKY_MEDIA_SENDRECV, &dir) != TCL_OK) {
        return TCL_ERROR;
    }
    if (v[2] && Tcl_GetIntFromObj(interp, v[2], &layers) != TCL_OK) return TCL_ERROR;
    if (v[4] && Tcl_GetBooleanFromObj(interp, v[4], &own) != TCL_OK) return TCL_ERROR;
    if (layers < 1 || layers > 3 || (layers > 1 && kind != TACKY_MEDIA_VIDEO))
        return Refused(interp, be, TACKY_MEDIA_E_INVALID, "add-track: -layers is 1 to 3, of a video track");
    if (v[3] && *Tcl_GetString(v[3]) != '\0') {
        if (strcmp(Tcl_GetString(v[3]), "screen") != 0 || kind != TACKY_MEDIA_VIDEO
            || dir != TACKY_MEDIA_SENDONLY || layers != 1)
            return Refused(interp, be, TACKY_MEDIA_E_INVALID,
                           "add-track: -source is screen, of a sendonly video track of one layer");
        if (be->add_screen_track == NULL)
            return Refused(interp, be, TACKY_MEDIA_E_UNSUPPORTED,
                           "add-track: this library sends no screen on a track of its own");
        rc = be->add_screen_track(pc, Tcl_GetString(objv[3]));
        return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "add-track");
    }
    if (layers > 1 && be->set_video_layers == NULL)
        return Refused(interp, be, TACKY_MEDIA_E_UNSUPPORTED, "add-track: this library sends no simulcast layers");
    if (kind == TACKY_MEDIA_VIDEO && be->set_video_layers != NULL
        && (rc = be->set_video_layers(pc, layers)) != TACKY_MEDIA_OK) {
        return Refused(interp, be, rc, "add-track");
    }
    if (own && be->set_own_line == NULL)
        return Refused(interp, be, TACKY_MEDIA_E_UNSUPPORTED, "add-track: this library has no -own-line");
    if (kind == TACKY_MEDIA_VIDEO && be->set_own_line != NULL
        && (rc = be->set_own_line(pc, own)) != TACKY_MEDIA_OK) {
        return Refused(interp, be, rc, "add-track");
    }
    rc = be->api->tacky_media_add_track(pc, Tcl_GetString(objv[3]), (tacky_media_media_kind) kind,
                                        (tacky_media_direction) dir);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "add-track");
}

/* The three that hand SDP or a candidate in: a pc and two strings. */
enum { LOCAL, REMOTE, CANDIDATE };

static int
Description(Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[], int which,
            const char *const opts[], const char *what, const char *usage)
{
    Tcl_Obj *v[2];
    Backend *be;
    tacky_media_pc *pc;
    int rc;
    if (objc < 3) return atcl_wrong_args(interp, 1, objv, usage);
    if (GetPc(interp, objv, &be, &pc) != TCL_OK
        || GetOptions(interp, objc, objv, 3, opts, v) != TCL_OK) {
        return TCL_ERROR;
    }
    switch (which) {
    case LOCAL:  rc = be->api->tacky_media_set_local_description(pc, Str(v[0]), Str(v[1])); break;
    case REMOTE: rc = be->api->tacky_media_set_remote_description(pc, Str(v[0]), Str(v[1])); break;
    default:     rc = be->api->tacky_media_add_remote_candidate(pc, Str(v[0]), Str(v[1])); break;
    }
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, what);
}

static const char *const SDP_OPTS[] = { "-sdp", "-type", NULL };

/* tacky::media::rtc::set-local-description H PC ?-sdp S? ?-type T? */
static int
SetLocalCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return Description(interp, objc, objv, LOCAL, SDP_OPTS, "set-local-description",
                       "handle pc ?-sdp s? ?-type t?");
}

/* tacky::media::rtc::set-remote-description H PC -sdp S -type T */
static int
SetRemoteCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    (void) cd;
    return Description(interp, objc, objv, REMOTE, SDP_OPTS, "set-remote-description",
                       "handle pc -sdp s -type t");
}

/* tacky::media::rtc::add-remote-candidate H PC -candidate C ?-mid M? */
static int
AddCandidateCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-candidate", "-mid", NULL };
    (void) cd;
    return Description(interp, objc, objv, CANDIDATE, opts, "add-remote-candidate",
                       "handle pc -candidate c ?-mid m?");
}

/* -- the data channel ---------------------------------------------------- */

/* tacky::media::rtc::open-data-channel H PC ?-label L? */
static int
OpenDataCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-label", NULL };
    Tcl_Obj *v[1];
    Backend *be;
    tacky_media_pc *pc;
    int rc;
    (void) cd;
    if (objc < 3) return atcl_wrong_args(interp, 1, objv, "handle pc ?-label l?");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK
        || GetOptions(interp, objc, objv, 3, opts, v) != TCL_OK) {
        return TCL_ERROR;
    }
    rc = be->api->tacky_media_open_data_channel(pc, Str(v[0]));
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "open-data-channel");
}

/* tacky::media::rtc::send-data H PC BYTES: one message, as bytes */
static int
SendDataCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    const unsigned char *bytes;
    Tcl_Size n;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "handle pc bytes");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    if ((bytes = atcl_bytes(interp, objv[3], &n)) == NULL) return TCL_ERROR;
    rc = be->api->tacky_media_send_data(pc, bytes, (size_t) n);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "send-data");
}

/* tacky::media::rtc::buffered-amount H PC -> bytes not yet sent */
static int
BufferedCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    size_t n = 0;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle pc");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    rc = be->api->tacky_media_buffered_amount(pc, &n);
    if (rc != TACKY_MEDIA_OK) return Refused(interp, be, rc, "buffered-amount");
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj((Tcl_WideInt) n));
    return TCL_OK;
}

/* tacky::media::rtc::close-data H PC */
static int
CloseDataCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle pc");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    rc = be->api->tacky_media_close_data(pc);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "close-data");
}

/* -- audio --------------------------------------------------------------- */

/* tacky::media::rtc::attach-audio H PC TRACK ?-input ID? ?-output ID?
 *                                 ?-input-volume V? ?-output-volume V? */
static int
AttachAudioCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = {
        "-input", "-output", "-input-volume", "-output-volume", NULL
    };
    tacky_media_audio_options o = TACKY_MEDIA_AUDIO_OPTIONS_INIT;
    Tcl_Obj *v[4];
    Backend *be;
    tacky_media_pc *pc;
    double vol;
    int rc;
    (void) cd;
    if (objc < 4) return atcl_wrong_args(interp, 1, objv, "handle pc track ?-option value ...?");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK
        || GetOptions(interp, objc, objv, 4, opts, v) != TCL_OK) {
        return TCL_ERROR;
    }
    o.input = Str(v[0]);
    o.output = Str(v[1]);
    if (v[2]) {
        if (Tcl_GetDoubleFromObj(interp, v[2], &vol) != TCL_OK) return TCL_ERROR;
        o.input_volume = (float) vol;
    }
    if (v[3]) {
        if (Tcl_GetDoubleFromObj(interp, v[3], &vol) != TCL_OK) return TCL_ERROR;
        o.output_volume = (float) vol;
    }
    rc = be->api->tacky_media_attach_audio(pc, Tcl_GetString(objv[3]), &o);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "attach-audio");
}

/* tacky::media::rtc::set-audio-device H PC -kind capture|playback -id ID */
static int
SetAudioDeviceCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-kind", "-id", NULL };
    Tcl_Obj *v[2];
    Backend *be;
    tacky_media_pc *pc;
    int kind, rc;
    (void) cd;
    if (objc < 3) return atcl_wrong_args(interp, 1, objv, "handle pc -kind k -id id");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK
        || GetOptions(interp, objc, objv, 3, opts, v) != TCL_OK
        || Enum(interp, v[0], AUDIO_KINDS, "kind", 1, TACKY_MEDIA_DEVICE_NONE, &kind) != TCL_OK) {
        return TCL_ERROR;
    }
    rc = be->api->tacky_media_set_audio_device(pc, (tacky_media_device_kind) kind, Str(v[1]));
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "set-audio-device");
}

/* tacky::media::rtc::set-audio-volume H PC -kind capture|playback -volume V */
static int
SetAudioVolumeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-kind", "-volume", NULL };
    Tcl_Obj *v[2];
    Backend *be;
    tacky_media_pc *pc;
    double vol = 1.0;
    int kind, rc;
    (void) cd;
    if (objc < 3) return atcl_wrong_args(interp, 1, objv, "handle pc -kind k -volume v");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK
        || GetOptions(interp, objc, objv, 3, opts, v) != TCL_OK
        || Enum(interp, v[0], AUDIO_KINDS, "kind", 1, TACKY_MEDIA_DEVICE_NONE, &kind) != TCL_OK
        || (v[1] && Tcl_GetDoubleFromObj(interp, v[1], &vol) != TCL_OK)) {
        return TCL_ERROR;
    }
    rc = be->api->tacky_media_set_audio_volume(pc, (tacky_media_device_kind) kind, (float) vol);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "set-audio-volume");
}

/* -- video --------------------------------------------------------------- */

/* tacky::media::rtc::attach-video-sender H PC TRACK ?-device-id ID? */
static int
AttachSenderCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-device-id", NULL };
    Tcl_Obj *v[1];
    Backend *be;
    tacky_media_pc *pc;
    int rc;
    (void) cd;
    if (objc < 4) return atcl_wrong_args(interp, 1, objv, "handle pc track ?-device-id id?");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK
        || GetOptions(interp, objc, objv, 4, opts, v) != TCL_OK) {
        return TCL_ERROR;
    }
    rc = be->api->tacky_media_attach_video_sender(pc, Tcl_GetString(objv[3]), Str(v[0]));
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "attach-video-sender");
}

/* tacky::media::rtc::attach-video-receiver H PC TRACK */
static int
AttachReceiverCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "handle pc track");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    rc = be->api->tacky_media_attach_video_receiver(pc, Tcl_GetString(objv[3]));
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "attach-video-receiver");
}

/* tacky::media::rtc::set-video-enabled H PC -on B */
static int
SetVideoEnabledCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-on", NULL };
    Tcl_Obj *v[1];
    Backend *be;
    tacky_media_pc *pc;
    int on = 1, rc;
    (void) cd;
    if (objc < 3) return atcl_wrong_args(interp, 1, objv, "handle pc -on b");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK
        || GetOptions(interp, objc, objv, 3, opts, v) != TCL_OK
        || (v[0] && Tcl_GetBooleanFromObj(interp, v[0], &on) != TCL_OK)) {
        return TCL_ERROR;
    }
    rc = be->api->tacky_media_set_video_enabled(pc, on);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "set-video-enabled");
}

/* tacky::media::rtc::set-video-device H PC -id ID */
static int
SetVideoDeviceCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-id", NULL };
    Tcl_Obj *v[1];
    Backend *be;
    tacky_media_pc *pc;
    int rc;
    (void) cd;
    if (objc < 3) return atcl_wrong_args(interp, 1, objv, "handle pc -id id");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK
        || GetOptions(interp, objc, objv, 3, opts, v) != TCL_OK) {
        return TCL_ERROR;
    }
    rc = be->api->tacky_media_set_video_device(pc, Str(v[0]));
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "set-video-device");
}

/* tacky::media::rtc::open-preview H NAME ?-device-id ID? */
static int
OpenPreviewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-device-id", NULL };
    Tcl_Obj *v[1];
    Backend *be;
    int rc;
    (void) cd;
    if (objc < 3) return atcl_wrong_args(interp, 1, objv, "handle name ?-device-id id?");
    if ((be = GetBackend(interp, objv[1])) == NULL
        || GetOptions(interp, objc, objv, 3, opts, v) != TCL_OK) {
        return TCL_ERROR;
    }
    rc = be->api->tacky_media_open_preview(be->b, Tcl_GetString(objv[2]), Str(v[0]), NULL);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "open-preview");
}

/* tacky::media::rtc::close-preview H NAME */
static int
ClosePreviewCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle name");
    if ((be = GetBackend(interp, objv[1])) == NULL) return TCL_ERROR;
    rc = be->api->tacky_media_close_preview(be->b, Tcl_GetString(objv[2]));
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "close-preview");
}

/* -- encoded frames (ABI 1.6) ------------------------------------------- */

static int
NotThere(Tcl_Interp *interp, const char *what)
{
    char msg[200];
    snprintf(msg, sizeof msg, "%s: the implementation is older than ABI 1.6", what);
    return atcl_error(interp, PKG, TACKY_MEDIA_E_UNSUPPORTED, "UNSUPPORTED", msg);
}

/* An address as Tcl holds it: a non-negative wide integer. */
static int
Address(Tcl_Interp *interp, Tcl_Obj *val, void **out)
{
    Tcl_WideInt w;
    if (Tcl_GetWideIntFromObj(interp, val, &w) != TCL_OK) return TCL_ERROR;
    if (w < 0 || (sizeof(void *) < sizeof w && (unsigned long long) w > (uintptr_t) -1)) {
        Tcl_SetObjResult(interp, Tcl_ObjPrintf("not an address: %s", Tcl_GetString(val)));
        Tcl_SetErrorCode(interp, "TACKY", PKG, "-1", "INVALID", NULL);
        return TCL_ERROR;
    }
    *out = (void *) (uintptr_t) w;
    return TCL_OK;
}

/* tacky::media::rtc::set-frame-transform H PC FN CTX. The pair comes from
 * the native library that owns the function (its binding hands it to Tcl
 * as two integers), native to native: this file only passes it on. */
static int
SetFrameTransformCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    void *fn, *ctx;
    tacky_media_frame_transform_fn f;
    int rc;
    (void) cd;
    if (objc != 5) return atcl_wrong_args(interp, 1, objv, "handle pc fn ctx");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK || Address(interp, objv[3], &fn) != TCL_OK
        || Address(interp, objv[4], &ctx) != TCL_OK) {
        return TCL_ERROR;
    }
    if (be->set_frame_transform == NULL) return NotThere(interp, "set-frame-transform");
    memcpy(&f, &fn, sizeof f);
    rc = be->set_frame_transform(pc, f, fn != NULL ? ctx : NULL);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "set-frame-transform");
}

/* tacky::media::rtc::set-codec-preference H PC -kind K -codecs L */
static int
SetCodecPreferenceCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const opts[] = { "-kind", "-codecs", NULL };
    Tcl_Obj *v[2], **elems = NULL;
    Backend *be;
    tacky_media_pc *pc;
    Tcl_Size n = 0, i;
    const char **names;
    int kind, rc;
    (void) cd;
    if (objc < 3) return atcl_wrong_args(interp, 1, objv, "handle pc -kind k -codecs list");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK
        || GetOptions(interp, objc, objv, 3, opts, v) != TCL_OK
        || Enum(interp, v[0], MEDIA_KINDS, "kind", 1, TACKY_MEDIA_VIDEO, &kind) != TCL_OK
        || (v[1] && Tcl_ListObjGetElements(interp, v[1], &n, &elems) != TCL_OK)) {
        return TCL_ERROR;
    }
    if (be->set_codec_preference == NULL) return NotThere(interp, "set-codec-preference");
    names = (const char **) Tcl_Alloc((n > 0 ? (size_t) n : 1) * sizeof *names);
    for (i = 0; i < n; i++) names[i] = Tcl_GetString(elems[i]);
    rc = be->set_codec_preference(pc, (tacky_media_media_kind) kind, names, (size_t) n);
    Tcl_Free((char *) names);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "set-codec-preference");
}

/* tacky::media::rtc::set-screen-parent H PC WINDOW: the window the screen
 * picker comes up over. Nothing to do where the library has no picker. */
static int
SetScreenParentCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "handle pc window");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    if (be->set_screen_parent == NULL) return TCL_OK;
    rc = be->set_screen_parent(pc, Tcl_GetString(objv[3]));
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "set-screen-parent");
}

/* tacky::media::rtc::set-screen-enabled H PC BOOL (ABI 1.11): the screen
 * track's picture, or black with the capture kept. */
static int
SetScreenEnabledCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    int rc, on;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "handle pc bool");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK || Tcl_GetBooleanFromObj(interp, objv[3], &on) != TCL_OK)
        return TCL_ERROR;
    if (be->set_screen_enabled == NULL) return NotThere(interp, "set-screen-enabled");
    rc = be->set_screen_enabled(pc, on);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "set-screen-enabled");
}

/* tacky::media::rtc::remove-track H PC TRACK (ABI 1.10): the pc's screen
 * track off it, its capture let go (tacky_media_remove_track). */
static int
RemoveTrackCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "handle pc track");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    if (be->remove_track == NULL) return NotThere(interp, "remove-track");
    rc = be->remove_track(pc, Tcl_GetString(objv[3]));
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "remove-track");
}

/* tacky::media::rtc::republish-track H PC TRACK: the track on a line of its
 * own, under new SSRCs, in the pc's next offer. */
static int
RepublishTrackCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    int rc;
    (void) cd;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "handle pc track");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    if (be->republish_track == NULL) return NotThere(interp, "republish-track");
    rc = be->republish_track(pc, Tcl_GetString(objv[3]));
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "republish-track");
}

/* tacky::media::rtc::generate-certificate H -> {pem P fingerprint F} */
static int
GenerateCertificateCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    char *pem = NULL, *fp = NULL;
    Tcl_Obj *d;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    if ((be = GetBackend(interp, objv[1])) == NULL) return TCL_ERROR;
    if (be->generate_certificate == NULL)
        return atcl_error(interp, PKG, TACKY_MEDIA_E_UNSUPPORTED, "UNSUPPORTED",
                          "generate-certificate: the implementation makes no certificate ahead");
    rc = be->generate_certificate(be->b, &pem, &fp);
    if (rc != TACKY_MEDIA_OK) return Refused(interp, be, rc, "generate-certificate");
    d = Tcl_NewListObj(0, NULL);
    Put(d, "pem", Text(pem));
    Put(d, "fingerprint", Text(fp));
    memset(pem, 0, strlen(pem));
    be->api->tacky_media_free(pem);
    be->api->tacky_media_free(fp);
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* tacky::media::rtc::restart-ice H PC: the pc's next offer is under new ICE
 * credentials. UNSUPPORTED where the library has no tacky_media_restart_ice. */
static int
RestartIceCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle pc");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    if (be->restart_ice == NULL)
        return atcl_error(interp, PKG, TACKY_MEDIA_E_UNSUPPORTED, "UNSUPPORTED",
                          "restart-ice: the implementation has no ICE restart");
    rc = be->restart_ice(pc);
    return rc == TACKY_MEDIA_OK ? TCL_OK : Refused(interp, be, rc, "restart-ice");
}

/* -- stats --------------------------------------------------------------- */

/* tacky::media::rtc::stats H PC -> the pc's tacky_media_stats as a dict */
static int
StatsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    tacky_media_stats s;
    Tcl_Obj *d;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle pc");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    /* A library before 1.6 fills no audio level, one before 1.7 no loss,
     * jitter, round trip or frames: unmeasured unless it does. */
    memset(&s, 0, sizeof s);
    s.audio_level_sent = s.audio_level_received = -1;
    s.rtp_packets_lost = s.rtp_remote_packets_lost = -1;
    s.jitter_ms = s.rtt_ms = -1;
    s.video_frames_sent = s.video_frames_received = -1;
    rc = be->api->tacky_media_pc_stats(pc, &s, (be->abi & 0xffffu) >= 7 ? sizeof s
                                       : (be->abi & 0xffffu) >= 6 ? offsetof(tacky_media_stats, rtp_packets_lost)
                                       : offsetof(tacky_media_stats, audio_level_sent));
    if (rc != TACKY_MEDIA_OK) return Refused(interp, be, rc, "stats");
    d = Tcl_NewListObj(0, NULL);
    Put(d, "connectionState", Text(be->api->tacky_media_connection_state_name(s.connection_state)));
    Put(d, "gatheringState", Text(be->api->tacky_media_gathering_state_name(s.gathering_state)));
    Put(d, "signalingState", Text(be->api->tacky_media_signaling_state_name(s.signaling_state)));
    Put(d, "localCandidate", Text(s.local_candidate));
    Put(d, "remoteCandidate", Text(s.remote_candidate));
    Put(d, "localAddress", Text(s.local_address));
    Put(d, "remoteAddress", Text(s.remote_address));
    Put(d, "tracks", Tcl_NewWideIntObj((Tcl_WideInt) s.tracks));
    Put(d, "audioCapture", Tcl_NewBooleanObj(s.audio_capture));
    Put(d, "audioPlayback", Tcl_NewBooleanObj(s.audio_playback));
    Put(d, "videoSender", Tcl_NewBooleanObj(s.video_sender));
    Put(d, "videoReceiver", Tcl_NewBooleanObj(s.video_receiver));
    Put(d, "dataOpen", Tcl_NewBooleanObj(s.data_open));
    Put(d, "bufferedAmount", Tcl_NewWideIntObj((Tcl_WideInt) s.buffered_amount));
    Put(d, "dataMessagesSent", Tcl_NewWideIntObj(s.data_messages_sent));
    Put(d, "dataBytesSent", Tcl_NewWideIntObj(s.data_bytes_sent));
    Put(d, "dataMessagesReceived", Tcl_NewWideIntObj(s.data_messages_received));
    Put(d, "dataBytesReceived", Tcl_NewWideIntObj(s.data_bytes_received));
    Put(d, "rtpPacketsSent", Tcl_NewWideIntObj(s.rtp_packets_sent));
    Put(d, "rtpBytesSent", Tcl_NewWideIntObj(s.rtp_bytes_sent));
    Put(d, "rtpPacketsReceived", Tcl_NewWideIntObj(s.rtp_packets_received));
    Put(d, "rtpBytesReceived", Tcl_NewWideIntObj(s.rtp_bytes_received));
    Put(d, "audioLevelSent", Tcl_NewDoubleObj(s.audio_level_sent));
    Put(d, "audioLevelReceived", Tcl_NewDoubleObj(s.audio_level_received));
    Put(d, "rtpPacketsLost", Tcl_NewWideIntObj(s.rtp_packets_lost));
    Put(d, "rtpRemotePacketsLost", Tcl_NewWideIntObj(s.rtp_remote_packets_lost));
    Put(d, "jitterMs", Tcl_NewDoubleObj(s.jitter_ms));
    Put(d, "rttMs", Tcl_NewDoubleObj(s.rtt_ms));
    Put(d, "videoFramesSent", Tcl_NewWideIntObj(s.video_frames_sent));
    Put(d, "videoFramesReceived", Tcl_NewWideIntObj(s.video_frames_received));
    Put(d, "videoWidthReceived", Tcl_NewIntObj(s.video_width_received));
    Put(d, "videoHeightReceived", Tcl_NewIntObj(s.video_height_received));
    Put(d, "videoFpsReceived", Tcl_NewDoubleObj(s.video_fps_received));
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* -- test hooks ---------------------------------------------------------- */

static int
NoHooks(Tcl_Interp *interp, const char *what)
{
    char msg[200];
    snprintf(msg, sizeof msg, "%s: the implementation has no test hooks", what);
    return atcl_error(interp, PKG, TACKY_MEDIA_E_UNSUPPORTED, "UNSUPPORTED", msg);
}

/* tacky::media::rtc::test-camera H -> the shared camera's state */
static int
TestCameraCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    TestCameraState st;
    Tcl_Obj *d;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    be = GetBackend(interp, objv[1]);
    if (be == NULL) return TCL_ERROR;
    if (be->test_camera == NULL) return NoHooks(interp, "test-camera");
    memset(&st, 0, sizeof st);
    be->test_camera(&st);
    d = Tcl_NewListObj(0, NULL);
    Put(d, "open", Tcl_NewBooleanObj(st.open));
    Put(d, "opens", Tcl_NewIntObj(st.opens));
    Put(d, "users", Tcl_NewIntObj(st.users));
    Put(d, "preview", Tcl_NewWideIntObj((Tcl_WideInt) st.preview_frames));
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* tacky::media::rtc::test-screen H -> the shared screen's state */
static int
TestScreenCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    int open = 0, users = 0;
    Tcl_Obj *d;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "handle");
    be = GetBackend(interp, objv[1]);
    if (be == NULL) return TCL_ERROR;
    if (be->test_screen == NULL) return NoHooks(interp, "test-screen");
    be->test_screen(&open, &users);
    d = Tcl_NewListObj(0, NULL);
    Put(d, "open", Tcl_NewBooleanObj(open));
    Put(d, "users", Tcl_NewIntObj(users));
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* tacky::media::rtc::test-streams H PC -> the pc's frame counts */
static int
TestStreamsCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Backend *be;
    tacky_media_pc *pc;
    uint64_t preview = 0, incoming = 0;
    Tcl_Obj *d;
    int rc;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "handle pc");
    if (GetPc(interp, objv, &be, &pc) != TCL_OK) return TCL_ERROR;
    if (be->test_streams == NULL) return NoHooks(interp, "test-streams");
    rc = be->test_streams(pc, &preview, &incoming);
    if (rc != TACKY_MEDIA_OK) return Refused(interp, be, rc, "test-streams");
    d = Tcl_NewListObj(0, NULL);
    Put(d, "preview", Tcl_NewWideIntObj((Tcl_WideInt) preview));
    Put(d, "incoming", Tcl_NewWideIntObj((Tcl_WideInt) incoming));
    Tcl_SetObjResult(interp, d);
    return TCL_OK;
}

/* -- init ---------------------------------------------------------------- */

#ifdef _WIN32
#define TACKYMEDIA_EXPORT __declspec(dllexport)
#else
#define TACKYMEDIA_EXPORT __attribute__((visibility("default")))
#endif

TACKYMEDIA_EXPORT int
Tackymedia_Init(Tcl_Interp *interp)
{
    static const struct { const char *name; Tcl_ObjCmdProc2 *proc; } cmds[] = {
        { "open", OpenCmd },
        { "close", CloseCmd },
        { "status", StatusCmd },
        { "capabilities", CapabilitiesCmd },
        { "codecs", CodecsCmd },
        { "payload-types", PayloadTypesCmd },
        { "enumerate-audio-devices", EnumerateAudioCmd },
        { "enumerate-cameras", EnumerateCamerasCmd },
        { "log-level", LogLevelCmd },
        { "create-peer", CreatePeerCmd },
        { "close-peer", ClosePeerCmd },
        { "add-track", AddTrackCmd },
        { "set-local-description", SetLocalCmd },
        { "set-remote-description", SetRemoteCmd },
        { "add-remote-candidate", AddCandidateCmd },
        { "open-data-channel", OpenDataCmd },
        { "send-data", SendDataCmd },
        { "buffered-amount", BufferedCmd },
        { "close-data", CloseDataCmd },
        { "attach-audio", AttachAudioCmd },
        { "set-audio-device", SetAudioDeviceCmd },
        { "set-audio-volume", SetAudioVolumeCmd },
        { "attach-video-sender", AttachSenderCmd },
        { "attach-video-receiver", AttachReceiverCmd },
        { "set-video-enabled", SetVideoEnabledCmd },
        { "set-video-device", SetVideoDeviceCmd },
        { "open-preview", OpenPreviewCmd },
        { "close-preview", ClosePreviewCmd },
        { "set-frame-transform", SetFrameTransformCmd },
        { "set-codec-preference", SetCodecPreferenceCmd },
        { "set-screen-parent", SetScreenParentCmd },
        { "set-screen-enabled", SetScreenEnabledCmd },
        { "restart-ice", RestartIceCmd },
        { "republish-track", RepublishTrackCmd },
        { "remove-track", RemoveTrackCmd },
        { "generate-certificate", GenerateCertificateCmd },
        { "stats", StatsCmd },
        { "test-camera", TestCameraCmd },
        { "test-screen", TestScreenCmd },
        { "test-streams", TestStreamsCmd },
    };
    char name[64];
    size_t i;
    TACKY_INIT_STUBS(interp, "9.0");
    Tcl_CreateNamespace(interp, NS "", NULL, NULL);
    for (i = 0; i < sizeof cmds / sizeof cmds[0]; i++) {
        snprintf(name, sizeof name, NS "%s", cmds[i].name);
        Tcl_CreateObjCommand2(interp, name, cmds[i].proc, NULL, NULL);
    }
#ifdef TACKYMEDIA_NO_LINKED
    Tcl_SetVar2Ex(interp, NS "linked", NULL, Tcl_NewBooleanObj(0), TCL_GLOBAL_ONLY);
#else
    Tcl_SetVar2Ex(interp, NS "linked", NULL, Tcl_NewBooleanObj(1), TCL_GLOBAL_ONLY);
#endif
    Tcl_CallWhenDeleted(interp, LogInterpDeleted, NULL);
    Tcl_MutexLock(&logMutex);
    if (!logExitHandler) {
        Tcl_CreateExitHandler(LogExit, NULL);
        logExitHandler = 1;
    }
    Tcl_MutexUnlock(&logMutex);
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
