# Which media backend the process runs on. Process-global, like `audio` and
# `video`: one backend serves every account, and it is opened once at startup
# before any client exists.
#
# tacky media backend      ?-command $cb?  ;# the backend's name
# tacky media list         ?-command $cb?  ;# backends registered so far
# tacky media backends     ?-command $cb?  ;# name -> open|available|loadable, every
#                                          ;# backend compiled into this build
# tacky media status       ?-command $cb?  ;# backend requested fallback reason
# tacky media capabilities ?-command $cb?  ;# flag -> bool, see tacky/media/media.tcl
# tacky media host_event   -pc $pc -type $t ...  ;# host backend only
#
# tacky listen media <HostCommand> $cmd  ;# -op $verb -pc $pc ...
#
# The backend is the embedder's decision, made when the client was built, and
# tacky_type's -media-backend is how it is passed, exactly one, required:
#
#   webrtc   libwebrtc in process: libtackymedia_webrtc beside the
#            executable, or where -webrtc-lib says (tacky-media
#            builds it), opened by path under the binding tacky::media::rtc.
#            The backend wherever libwebrtc is bundled (Android, iOS,
#            Windows, the desktop packages).
#   datachannel    tacky-media's other stack in process (libtackymedia:
#            libdatachannel with rtc-ma and rtc-mv, linked into the binding
#            tacky::media::rtc), for a build that bundles no libwebrtc.
#   host     the embedding app's own stack (tacky/media/media_host.tcl).
#   remote   the browser page's (tacky/media/media_remote.tcl).
#   auto     webrtc when -webrtc-lib names a library or the one beside the
#            executable loads, else datachannel when its binding loads with
#            libtackymedia linked in, else an error naming both.
#
# The datachannel backend's earlier names -- its first name until the
# repository was renamed (OLD_NAMES), `another-rtc` from 2026-10-05 to
# 2026-10-07 and `rtc` before 2026-09-29 -- are still read as datachannel, with a warning
# once per process, for one release. There is no stored preference (an old `media_backend` setting
# is ignored).
#
# One native backend per build: a build carries webrtc or datachannel,
# never both, and the one named is the one that runs. Nothing switches
# to the other in-process backend. `media status` keeps
# its `fallback` field, always 0.
#
# A backend that will not open -- the library missing, its init failing,
# the natives absent, auto finding neither -- leaves media unavailable and
# tacky_type constructs all the same (the call engine must never
# lock the user out of their messages): the reason is logged as an error,
# `media status` says backend "" with it, `media backend` names none and
# `calls status` carries the same, the calls features are not advertised,
# and `calls start`, `calls accept`, `groupcall start` and `groupcall join`
# answer an error naming it. A missing or unknown -media-backend is the
# embedder's mistake, not the build's, and is still an error.
#
# -webrtc-lib says where to load libtackymedia_webrtc.so from; empty means
# beside the executable, which is where every package puts it. -frame-dir is
# where backends open their video frame streams.
#
# On the `host` backend the media half is the frontend's: every command
# leaves as a <HostCommand> event and every answer comes back through
# `host_event`. See tacky/media/media_host.tcl. `remote` is the same idea in
# the shape the browser client already speaks -- four `calls` events out,
# four `calls` reports in (tacky/media/media_remote.tcl); tacky_type's
# `-media remote` is its older spelling.

package require tacky::media
package require tacky::media::host
package require tacky::media::remote

tacky::type tacky_media {
    # The backend names -media-backend takes, and the old names read as one
    # of them (warned about once per process: OldNameWarned).
    typevariable NAMES {webrtc datachannel host remote auto}
    typevariable OLD_NAMES {fartc datachannel another-rtc datachannel rtc datachannel}
    typevariable OldNameWarned 0

    option -owner       -default ""
    option -backend    -default ""
    option -webrtc-lib -default ""
    option -frame-dir  -default ""
    option -ice-restart -default 0
    option -renegotiate -default 0
    option -frame-e2ee  -default {}
    option -sfu-caps    -default {}

    constructor args {
        $self configurelist $args
        $self PrepareFrameDir
        $self Open
    }

    # The directory the backend opens its video frame streams in. Clearing
    # the streams a crashed run left there is the backend's own, when it
    # opens (tacky_media_open, either implementation): backend knows neither
    # backend's streams.
    method PrepareFrameDir {} {
        set dir $options(-frame-dir)
        if {$dir eq ""} return
        appdirs_mkprivate $dir
    }

    tackymethod backend {args} {
        return [::tacky::media backend]
    }

    tackymethod list {args} {
        return [::tacky::media available]
    }

    tackymethod backends {args} {
        return [::tacky::media backends]
    }

    tackymethod status {args} {
        return [::tacky::media status]
    }

    tackymethod capabilities {args} {
        return [::tacky::media capabilities]
    }

    # The frontend's half of the host backend. On any other backend this is
    # a mistake worth an error: nothing asked the frontend for it.
    tackymethod host_event {args} {
        if {[::tacky::media backend] ne "host"} {
            error "media host_event: the host backend is not open"
        }
        set ev {}
        foreach {key value} $args {
            dict set ev [string trimleft $key -] $value
        }
        ::tacky::media::host::event $ev
        return
    }

    # The backend that was asked for, opened, or media left unavailable:
    # opening runs inside tacky_type's constructor, and a backend that will
    # not open must not stop it (the header). The log says which backend and
    # why, and `media status` keeps the reason. Only a -media-backend that
    # names no backend (Canonical) is an error. `auto` is resolved to webrtc
    # or datachannel first (Pick).
    method Open {} {
        set name [$self Canonical $options(-backend)]
        ::tacky::media loader webrtc [mymethod ProbeWebrtc] [mymethod LoadWebrtc]
        ::tacky::media loader datachannel [mymethod ProbeDatachannel] [mymethod LoadDatachannel]
        if {[catch {$self OpenNamed $name} err opts]} {
            set code [dict get $opts -errorcode]
            set reason [if {[lindex $code 0] eq "TACKY_MEDIA"} {lindex $code 2} else {string cat $err}]
            ::tacky::media::unavailable $name $reason
            jlog error "media is unavailable, calls are off: $err"
        }
        return
    }

    method OpenNamed {name} {
        set requested $name
        if {$name eq "auto"} { set name [$self Pick] }
        set common {}
        # A native backend reads one word of it, twoVideos (media_native.tcl).
        set native [list -sfu-caps $options(-sfu-caps)]
        if {$options(-frame-dir) ne ""} {
            lappend common -frame-dir $options(-frame-dir)
        }
        set perBackend [dict create datachannel [concat $common $native] \
            webrtc [concat $common $native [list -lib [$self WebrtcPath]]] \
            remote [concat $common [list -frame-e2ee $options(-frame-e2ee) \
                -sfu-caps $options(-sfu-caps)]]]
        # host is a conversation with the frontend: with no backend to emit
        # through there is nobody on the other end.
        if {$name eq "host"} {
            if {$options(-owner) eq ""} {
                $self Fail $name "no event channel"
            }
            # -ice-restart before -emit: tools/api reads what follows an
            # emit on its line as the event's args.
            dict set perBackend host [concat $common [list \
                -ice-restart $options(-ice-restart) \
                -renegotiate $options(-renegotiate) \
                -frame-e2ee $options(-frame-e2ee) \
                -sfu-caps $options(-sfu-caps) \
                -emit [list $options(-owner) emit media <HostCommand>]]]
        }
        if {[catch {::tacky::media init -backend $name -requested $requested \
                -options $perBackend} opened]} {
            $self Fail $name $opened
        }
        jlog inform "media backend $opened[expr {$requested eq "auto" ? " (auto)" : ""}]"
        return
    }

    # The name -media-backend gave, as one of NAMES: an old name is read as
    # the one it became (a warning, once per process), anything else not in
    # NAMES is refused here with the list.
    method Canonical {name} {
        if {$name eq ""} {
            error "-media-backend is required: [join $NAMES {, }]"
        }
        if {[dict exists $OLD_NAMES $name]} {
            set new [dict get $OLD_NAMES $name]
            if {!$OldNameWarned} {
                set OldNameWarned 1
                jlog warn "-media-backend $name is the old name of $new;\
                    read as $new for this release"
            }
            return $new
        }
        if {$name ni $NAMES} {
            $self Fail $name "not a media backend (one of [join $NAMES {, }])"
        }
        return $name
    }

    # auto: webrtc when -webrtc-lib names a library (that one, loaded by
    # init; failing to load it is the error) or the library beside the
    # executable loads; else datachannel when its natives are the real extension;
    # else an error naming both and why each is not there.
    method Pick {} {
        if {$options(-webrtc-lib) ne ""} { return webrtc }
        set webrtcWhy [::tacky::media::Missing webrtc]
        if {$webrtcWhy eq ""} {
            if {[catch {::tacky::media::Load webrtc} err]} {
                set webrtcWhy "would not load: $err"
            } else {
                return webrtc
            }
        }
        set nanoWhy [::tacky::media::Missing datachannel]
        if {$nanoWhy eq ""} { return datachannel }
        $self Fail auto "neither webrtc ($webrtcWhy) nor datachannel ($nanoWhy)\
            is in this build"
    }

    # The error a backend that will not open is, with the reason alone in
    # its -errorcode (TACKY_MEDIA name reason) for `media status`.
    method Fail {name reason} {
        jlog error "media backend $name would not open ($reason)"
        return -code error -errorcode [list TACKY_MEDIA $name $reason] \
            "media backend $name would not open: $reason"
    }

    # The webrtc backend is compiled in when its library is where it is
    # looked for (a bare name is the dynamic linker's to find, as on
    # Android, and counts as there; on Windows only an absolute path is
    # loaded, never one found on PATH or in the current directory: media.c)
    # and the binding that opens it is here;
    # loading it registers it over that binding (tacky::media::native).
    method WebrtcPath {} {
        set path $options(-webrtc-lib)
        if {$path eq ""} { set path [$self DefaultWebrtcLib] }
        return $path
    }

    method ProbeWebrtc {} {
        set path [$self WebrtcPath]
        if {[file tail $path] ne $path && ![file exists $path]} {
            return "no library at $path"
        }
        set why [$self ProbeNative]
        if {$why eq "" && !$::tacky::media::native::Binding} {
            return "its native binding is not in this build"
        }
        return $why
    }

    method LoadWebrtc {} {
        package require tacky::media::native
        ::tacky::media::native::RegisterWebrtc
        # -webrtc-debug-level was applied before the library existed.
        catch {jlog applynative -source webrtc}
        return
    }

    # Both native backends are the adapter tacky::media::native over the
    # binding tacky::media::rtc, required only when one of them is asked for
    # (or `auto` gets that far): a build with neither does not carry it.
    method ProbeNative {} {
        if {[package versions tacky::media::native] eq ""
                && [catch {package present tacky::media::native}]} {
            return "not in this build"
        }
        if {[catch {package require tacky::media::native} err]} {
            return "would not load: $err"
        }
        return ""
    }

    # datachannel: in the build when its implementation is linked into the
    # binding (a webrtc build's binding links none).
    method ProbeDatachannel {} {
        set why [$self ProbeNative]
        if {$why eq "" && ![::tacky::media::native::Compiled]} {
            return "its native binding is not in this build"
        }
        return $why
    }

    method LoadDatachannel {} {
        package require tacky::media::native
        # The native log levels set before the binding was there.
        catch {jlog applynative -source libdatachannel}
        catch {jlog applynative -source rtcma}
        catch {jlog applynative -source rtcmv}
        return
    }

    # Next to the running executable, which is where the packages put it.
    method DefaultWebrtcLib {} {
        return [file join [file dirname [info nameofexecutable]] \
            libtackymedia_webrtc[info sharedlibextension]]
    }
}
