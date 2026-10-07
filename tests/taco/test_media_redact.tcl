# What the media layer keeps out of the log: lib/tackymedia's redact, as
# native/tacky-media's ar_redact does it for the engines' lines (an ICE pwd,
# a password or credential, a ufrag beside a pwd, a STUN or TURN URL's
# user:pass@), applied to every error event's reason a backend emits and to
# every engine line the native adapter hands jlog.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tackymedia
package require tackymedia::native
package require tackymedia::host

test media-redact-sdp {an SDP's ice-pwd, and its ufrag beside it} -body {
    ::tacky::media redact "v=0\r\na=ice-ufrag:Ab1x\r\na=ice-pwd:S3cretPwd0123456789abcd\r\n"
} -result "v=0\r\na=ice-ufrag:***\r\na=ice-pwd:***\r\n"

test media-redact-engine-lines {libjuice's and libwebrtc's ufrag and pwd} -body {
    list [::tacky::media redact {Parsed remote description: ufrag="uf1", pwd="pw1", candidates=2}] \
        [::tacky::media redact {Set ICE ufrag: uf3 pwd: pw3 on transport audio}]
} -result {{Parsed remote description: ufrag="***", pwd="***", candidates=2} {Set ICE ufrag: *** pwd: *** on transport audio}}

test media-redact-candidates {libwebrtc's candidates, IPv4 and IPv6: their ufrag and pwd} -body {
    list [::tacky::media redact {Gathered candidate: Cand[:2134748263:1:udp:2121867007:10.13.13.x:33285:host::0:mciz:3zx20YT4W1fj5OmnZB0eUn+n:3:10:0]}] \
        [::tacky::media redact {Cand[0:1:1:udp:1:[2001:db8::1]:9:host:[::]:0:uf:pw:1:10:0], next}]
} -result {{Gathered candidate: Cand[:2134748263:1:udp:2121867007:10.13.13.x:33285:host::0:***:***:3:10:0]} {Cand[0:1:1:udp:1:[2001:db8::1]:9:host:[::]:0:***:***:1:10:0], next}}

test media-redact-json {ice-pwd and a credential in JSON-ish text} -body {
    list [::tacky::media redact {{"type":"answer","ice-pwd":"pw2","iceUfrag": "uf2"}}] \
        [::tacky::media redact {{"urls":"turn:relay","username":"u","credential":"c"}}] \
        [::tacky::media redact {ICE_PWD=x; Password = y}]
} -result {{{"type":"answer","ice-pwd":"***","iceUfrag": "***"}} {{"urls":"turn:relay","username":"u","credential":"***"}} {ICE_PWD=***; Password = ***}}

test media-redact-turn-urls {a TURN URL's user:pass@, turn: and turns:} -body {
    list [::tacky::media redact {Invalid ICE server URL: turn:alice:hunter2@turn.example:3478?transport=udp}] \
        [::tacky::media redact {turns:1696700000%3Aalice:p%40ss@[::1]:5349 refused}] \
        [::tacky::media redact {"TURNS://bob:pw@relay", stun:s:p@x}]
} -result {{Invalid ICE server URL: turn:***@turn.example:3478?transport=udp} {turns:***@[::1]:5349 refused} {"TURNS://***@relay", stun:***@x}}

test media-redact-leaves-the-rest {no secret: as it was} -body {
    set out {}
    foreach t {
        a=ice-ufrag:alone {candidate:1 1 UDP 2122 10.0.0.1 9 typ host ufrag uf}
        stun:stun.example.org:3478 {Using TURN server "relay.example:3478"}
        {no pwd} password: cwd=/tmp a=ice-pwdx:y return:a@b mailto:a@b turn:@relay
        Cand\[a:b:c\] Cand\[1:2:3:4:5:6 {}
    } {
        if {[::tacky::media redact $t] ne $t} { lappend out $t }
    }
    set out
} -result {}

proc mr_sink {args} {}
proc mr_pc_sink {ev} { lappend ::mr_events $ev }

test media-redact-error-reason {a backend's error event reaches the pc's command redacted} -setup {
    set ::mr_was [::tacky::media backend]
    set ::mr_events {}
    ::tacky::media open host -emit mr_sink
    ::tacky::media createPeer p1 -command mr_pc_sink
} -body {
    ::tacky::media::host::event {pc p1 type error op createPeer fatal 1
        reason {Invalid ICE server URL: turn:alice:hunter2@:3478}}
    dict get [lindex $::mr_events end] reason
} -cleanup {
    ::tacky::media close
    if {$::mr_was ne ""} { ::tacky::media open $::mr_was }
} -result {Invalid ICE server URL: turn:***@:3478}

proc mr_log {id level line} { lappend ::mr_lines [list $level $line] }

test media-redact-native-log {an engine line reaches jlog's command redacted} -setup {
    set ::mr_lines {}
    array set ::mr_saved [array get ::tacky::media::native::LogLevels]
    set ::tacky::media::native::LogLevels(libdatachannel) [list debug mr_log]
} -body {
    ::tacky::media::native::Log debug {rtc: Setting remote description: a=ice-pwd:S3cret0123456789abcdef}
    ::tacky::media::native::Log verbose {rtc: not wanted at this level}
    set ::mr_lines
} -cleanup {
    unset -nocomplain ::tacky::media::native::LogLevels
    array set ::tacky::media::native::LogLevels [array get ::mr_saved]
    unset ::mr_saved
} -result {{debug {rtc: Setting remote description: a=ice-pwd:***}}}
