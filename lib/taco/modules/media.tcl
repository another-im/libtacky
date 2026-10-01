# Which media backend the process runs on. Process-global, like `audio` and
# `video`: one backend serves every account, and it is opened once at startup
# before any client exists.
#
# tacky media backend      ?-command $cb?  ;# the backend's name
# tacky media list         ?-command $cb?  ;# backends registered so far
# tacky media backends     ?-command $cb?  ;# name -> open|available|loadable, every
#                                          ;# backend compiled into this build
# tacky media status       ?-command $cb?  ;# backend requested fallback reason
# tacky media capabilities ?-command $cb?  ;# flag -> bool, see lib/tackymedia/media.tcl
# tacky media host_event   -pc $pc -type $t ...  ;# host backend only
#
# tacky listen media <HostCommand> $cmd  ;# -op $verb -pc $pc ...
#
# The backend is the embedder's decision, made when the client was built, and
# taco_type's -media-backend is how it is passed: datachannel, webrtc, host or
# remote, exactly one, required (`rtc`, the datachannel backend's name until
# 2026-09-29, is still taken for it). There is no stored preference (an old
# `media_backend` setting is ignored).
#
# The two in-process backends are each other's fallback (the user's ruling,
# 2026-09-29): when this build carries both webrtc (libtacky_webrtc beside
# the executable, or -webrtc-lib) and datachannel (libdatachannel with
# rtc-ma and rtc-mv, linked in), the one named is the primary and the other
# opens when the primary fails to initialise -- the library missing, its
# init failing, the natives absent. The fallback is logged as a warning and
# reported by `media status` (fallback 1, requested, reason) and by `calls
# status`. A backend that opens neither way is an error and taco_type does
# not construct; host and remote have no fallback.
#
# -webrtc-lib says where to load libtacky_webrtc.so from; empty means beside
# the executable, which is where every package puts it. -frame-dir is where
# backends open their video frame streams.
#
# On the `host` backend the media half is the frontend's: every command
# leaves as a <HostCommand> event and every answer comes back through
# `host_event`. See lib/tackymedia/media_host.tcl. `remote` is the same idea in
# the shape the browser client already speaks -- four `calls` events out,
# four `calls` reports in (lib/tackymedia/media_remote.tcl); taco_type's
# `-media remote` is its older spelling.

package require tackymedia
package require tackymedia::datachannel
package require tackymedia::host
package require tackymedia::remote

snit::type taco_media {
    option -taco       -default ""
    option -backend    -default ""
    option -webrtc-lib -default ""
    option -frame-dir  -default ""

    constructor args {
        $self configurelist $args
        $self PrepareFrameDir
        $self Open
    }

    # Streams a crashed run left behind refuse connections; rtcmv clears
    # those. A build without it (the browser, or one on the lib/stubs
    # stand-in, which provides the package but refuses every command) has no
    # streams to clear.
    method PrepareFrameDir {} {
        set dir $options(-frame-dir)
        if {$dir eq ""} return
        appdirs_mkprivate $dir
        if {[::tacky::media::datachannel::Have video]} {
            ::tacky::media::datachannel::video::stream::sweep $dir
        }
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

    # The backend that was asked for, its fallback when it will not
    # initialise, or an error. Opening runs inside taco_type's constructor,
    # so the error is taco_type's: the embedder sees its backend fail to
    # start, and the log says which backend and why.
    method Open {} {
        set name $options(-backend)
        if {$name eq ""} {
            error "-media-backend is required: datachannel, webrtc, host or remote"
        }
        if {$name eq "rtc"} { set name datachannel }
        ::tacky::media loader webrtc [mymethod ProbeWebrtc] [mymethod LoadWebrtc]
        set common {}
        if {$options(-frame-dir) ne ""} {
            lappend common -frame-dir $options(-frame-dir)
        }
        set perBackend [dict create datachannel $common webrtc $common \
            remote $common]
        if {$options(-webrtc-lib) ne ""} {
            dict lappend perBackend webrtc -lib $options(-webrtc-lib)
        }
        # host is a conversation with the frontend: with no taco to emit
        # through there is nobody on the other end.
        if {$name eq "host"} {
            if {$options(-taco) eq ""} {
                $self Fail $name "no event channel"
            }
            dict set perBackend host [concat $common [list -emit \
                [list $options(-taco) emit media <HostCommand>]]]
        }
        set fallback ""
        if {$name in {webrtc datachannel}} {
            set fallback [expr {$name eq "webrtc" ? "datachannel" : "webrtc"}]
        }
        if {[catch {::tacky::media init -backend $name -fallback $fallback \
                -options $perBackend} opened]} {
            $self Fail $name $opened
        }
        set st [::tacky::media status]
        if {[dict get $st fallback]} {
            jlog warn "media backend $name would not open\
                ([dict get $st reason]); running on the fallback $opened"
        }
        jlog inform "media backend $opened"
        return
    }

    method Fail {name reason} {
        jlog error "media backend $name would not open ($reason)"
        error "media backend $name would not open: $reason"
    }

    # The webrtc backend is compiled in when its library is where it is
    # looked for (a bare name is the dynamic linker's to find, as on
    # Android, and counts as there); it registers itself on load.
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
        return ""
    }

    method LoadWebrtc {} {
        set path [$self WebrtcPath]
        load $path Tackymediawebrtc
        # -webrtc-debug-level was applied before the library existed.
        catch {jlog applynative -source webrtc}
        return
    }

    # Next to the running executable, which is where the packages put it.
    method DefaultWebrtcLib {} {
        return [file join [file dirname [info nameofexecutable]] \
            libtacky_webrtc[info sharedlibextension]]
    }
}
