# Test of the tackymatrixrtc extension under tclsh 9: tacky-matrixrtc through
# the Tcl commands alone. Plain asserts like the sibling suites. What the
# crate does with the bytes is its own suites' business (tacky-matrixrtc/
# tests); this one holds the glue: every command, what each converts, every
# refusal, a LiveKit join against a scripted server, a call's keys from the
# policy into two cryptors with frames between them, and LiveKit's own frame
# vectors read back through it.
#
# Usage: tclsh9.0 test_matrixrtc.tcl /path/to/_build/ext/matrixrtc /path/to/tacky-matrixrtc/tests/vectors
set extdir [file normalize [lindex $argv 0]]
set vectors [file normalize [lindex $argv 1]]
lappend auto_path $extdir
package require tacky::matrixrtc 0.1

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc ecode {script} {
    if {[catch [list uplevel 1 $script] msg opts]} { return [dict get $opts -errorcode] }
    return OK
}
proc unhex {h} { binary decode hex $h }
proc hex {b} { binary encode hex $b }

set ARG      {TACKY tacky::matrixrtc 1 ARG}
set ENCODING {TACKY tacky::matrixrtc -2 MATRIXRTC ENCODING}
set CRYPTO   {TACKY tacky::matrixrtc -3 MATRIXRTC CRYPTO}
set STATE    {TACKY tacky::matrixrtc -4 MATRIXRTC STATE}
set ARGUMENT {TACKY tacky::matrixrtc -8 MATRIXRTC ARGUMENT}
set UNSUPP   {TACKY tacky::matrixrtc -9 MATRIXRTC UNSUPPORTED}

# The protobuf a LiveKit server writes, enough of it for a scripted server.
proc pb_varint {v} {
    set out ""
    while {$v >= 0x80} { append out [binary format c [expr {($v & 0x7f) | 0x80}]]; set v [expr {$v >> 7}] }
    append out [binary format c $v]
}
proc pb_len {field bytes} { return [pb_varint [expr {($field << 3) | 2}]][pb_varint [string length $bytes]]$bytes }
proc pb_str {field text} { pb_len $field [encoding convertto utf-8 $text] }
proc pb_int {field v} { return [pb_varint [expr {$field << 3}]][pb_varint $v] }

# =============================================================================
puts "-- package and command surface"
check "package version" {[package present tacky::matrixrtc] eq "0.1"}
check "an ensemble of three" {[lsort [namespace eval ::tacky::matrixrtc {namespace export}]] eq {cryptor policy session}}
proc cmds {ns} { lsort [lmap c [info commands ::tacky::matrixrtc::${ns}::*] {namespace tail $c}] }
check "session has seventeen" {[cmds session] eq {add_track answer connect_url events feed free leave mute new offer out state subscribe sync_state tick track_settings trickle}}
check "cryptor has fourteen" {[cmds cryptor] eq {bind_track decrypt drop encrypt events free new ratchet release set_key sif_trailer transform unbind_track use}}
check "policy has six" {[cmds policy] eq {actions current_index free membership new tick}}
foreach a {
    {session connect_url x} {session feed} {session events} {session out} {session add_track}
    {session offer x} {session answer x} {session trickle x y} {session mute x y} {session subscribe x y}
    {session track_settings x} {session leave} {session sync_state} {session tick x} {session state} {session free}
    {cryptor set_key a b c} {cryptor use} {cryptor ratchet a b} {cryptor drop} {cryptor bind_track a b}
    {cryptor unbind_track a} {cryptor sif_trailer a} {cryptor encrypt a b c d e} {cryptor decrypt a b c d}
    {cryptor events} {cryptor transform} {cryptor release} {cryptor free}
    {policy membership a b} {policy tick a} {policy actions} {policy current_index} {policy free}
} {
    check "wrong # args: $a" {[catch {tacky::matrixrtc {*}$a} msg] && [string match "wrong # args*" $msg]}
}
check "an unknown handle is ARG" {[ecode {tacky::matrixrtc session state nosuch}] eq $ARG}
check "a handle of another kind is ARG" {[ecode {tacky::matrixrtc policy actions [tacky::matrixrtc session new]}] eq $ARG}

# =============================================================================
puts "-- session: a join against a scripted server"
set s [tacky::matrixrtc session new -sdk tacky -version 1.3.0]
check "a session handle" {[string match mrtcsession* $s]}
check "idle at first" {[tacky::matrixrtc session state $s] eq "idle"}
check "a resume of nothing is STATE" {[ecode {tacky::matrixrtc session connect_url $s wss://sfu.example jwt -reconnect 1 -sid PA_x}] eq $STATE}
check "another protocol is ARG" {[ecode {tacky::matrixrtc session new -protocol 16}] eq $ARG}
check "a bad base is ENCODING" {[ecode {tacky::matrixrtc session connect_url $s ftp://x jwt}] eq $ENCODING}
check "an unknown option is ARG" {[ecode {tacky::matrixrtc session connect_url $s wss://h jwt -bogus}] eq $ARG}
set url [tacky::matrixrtc session connect_url $s wss://sfu.example/path a.b.c]
check "the join URL" {$url eq "wss://sfu.example/path/rtc?access_token=a.b.c&auto_subscribe=1&sdk=tacky&version=1.3.0&protocol=17"}
check "connecting" {[tacky::matrixrtc session state $s] eq "connecting"}
set long [string repeat x 3000]
check "a URL longer than the first buffer" {[string length [tacky::matrixrtc session connect_url $s wss://h $long]] > 3000}
check "a frame that is no protobuf is ENCODING" {[ecode {tacky::matrixrtc session feed $s \x0b 0}] eq $ENCODING}

set me [pb_str 1 PA_me][pb_str 2 @ann:a.test:DEV]
set bob [pb_str 1 PA_bob][pb_str 2 @bob:b.test:BOB][pb_len 4 [pb_str 1 TR_b][pb_int 2 1][pb_int 16 1]]
set join [pb_len 1 [pb_len 1 [pb_str 2 !room:example.org]][pb_len 2 $me][pb_len 3 $bob][pb_int 6 1][pb_int 11 5][pb_len 13 \xc0\xff\xee]]
set ev [tacky::matrixrtc session feed $s $join 1000]
check "joined" {[tacky::matrixrtc session state $s] eq "joined"}
set j [lindex $ev 0]
check "feed answers the Joined event" {[llength $ev] == 1 && [dict get $j type] eq "Joined"}
check "its sid, identity and room" {[dict get $j sid] eq "PA_me" && [dict get $j identity] eq "@ann:a.test:DEV" && [dict get $j room] eq "!room:example.org"}
check "the trailer as bytes" {[dict get $j sif_trailer] eq "\xc0\xff\xee"}
check "the ping interval in ms, the default timeout" {[dict get $j ping_interval_ms] == 5000 && [dict get $j ping_timeout_ms] == 10000}
check "subscriber primary as 1" {[dict get $j subscriber_primary] == 1}
set p [lindex [dict get $j participants] 0]
set t [lindex [dict get $p tracks] 0]
check "a participant with its track" {[dict get $p identity] eq "@bob:b.test:BOB" && [dict get $p state] eq "JOINING" && [dict get $t sid] eq "TR_b" && [dict get $t kind] eq "video" && [dict get $t encrypted] == 1}
check "nothing more" {[tacky::matrixrtc session events $s] eq {}}

set offer [pb_len 3 [pb_str 1 offer][pb_str 2 "v=0 sub"][pb_int 3 4][pb_len 4 [pb_str 1 0][pb_str 2 TR_b]]]
set o [lindex [tacky::matrixrtc session feed $s $offer] 0]
check "the subscriber offer with its mids" {[dict get $o type] eq "SubscriberOffer" && [dict get $o sdp] eq "v=0 sub" && [dict get $o id] == 4 && [dict get $o mids] eq {0 TR_b}}
tacky::matrixrtc session answer $s "v=0 ans"
tacky::matrixrtc session trickle $s subscriber {{"candidate":"c"}}
tacky::matrixrtc session trickle $s 0 {} -final
check "a bad target is ARG" {[ecode {tacky::matrixrtc session trickle $s nowhere x}] eq $ARG}
tacky::matrixrtc session add_track $s -cid mic -kind audio -name microphone -source microphone -stereo 1 -disable-dtx yes
tacky::matrixrtc session add_track $s -cid cam -kind video -source 1 -width 640 -height 360 -muted 0 -encrypted 1
check "a repeated cid is ARGUMENT" {[ecode {tacky::matrixrtc session add_track $s -cid cam -kind video}] eq $ARGUMENT}
check "no -cid is ARG" {[ecode {tacky::matrixrtc session add_track $s -kind video}] eq $ARG}
check "a bad kind is ARG" {[ecode {tacky::matrixrtc session add_track $s -cid x -kind data}] eq $ARG}
check "a source out of range is ARG" {[ecode {tacky::matrixrtc session add_track $s -cid x -kind audio -source 9}] eq $ARG}
check "an unknown source name is ARG" {[ecode {tacky::matrixrtc session add_track $s -cid x -kind audio -source radio}] eq $ARG}
check "an option with no value is ARG" {[ecode {tacky::matrixrtc session add_track $s -cid x -kind audio -source}] eq $ARG}
check "the held offer's id" {[tacky::matrixrtc session offer $s "v=0 pub"] == 1}
tacky::matrixrtc session mute $s TR_x 1
tacky::matrixrtc session subscribe $s {TR_b TR_c} 0
tacky::matrixrtc session track_settings $s TR_b -disabled 1 -quality 0 -width 320 -height 180
check "a quality out of range is ARG" {[ecode {tacky::matrixrtc session track_settings $s TR_b -quality 7}] eq $ARG}
check "tick answers its events (none)" {[tacky::matrixrtc session tick $s 7000] eq {}}
set frames [tacky::matrixrtc session out $s]
# Each frame's SignalRequest field number: answer 2, trickle 3, add_track 4,
# mute 5, subscription 6, track_setting 7, ping 16 (two bytes of key).
set kinds [lmap f $frames { binary scan $f c k; expr {($k & 0xff) >> 3} }]
check "the frames, the offer held" {$kinds eq {2 3 3 4 4 5 6 7 16}}
check "frames are bytes" {[string index [lindex $frames 0] 0] eq "\x12"}
check "drained" {[tacky::matrixrtc session out $s] eq {}}
# The tracks are published: the held offer goes.
set pubs [tacky::matrixrtc session feed $s [pb_len 6 [pb_str 1 mic][pb_len 2 [pb_str 1 TR_mic]]] 7100]
lappend pubs {*}[tacky::matrixrtc session feed $s [pb_len 6 [pb_str 1 cam][pb_len 2 [pb_str 1 TR_cam][pb_int 2 1]]] 7200]
check "the offer once published" {[llength [tacky::matrixrtc session out $s]] == 1}
check "two TrackPublished" {[lmap e $pubs {dict get $e type}] eq {TrackPublished TrackPublished} && [dict get [lindex $pubs 1] track kind] eq "video"}
check "nothing left over" {[tacky::matrixrtc session events $s] eq {}}
# A resume.
set l [lindex [tacky::matrixrtc session feed $s [pb_len 8 [pb_int 1 1][pb_int 3 1]] 8000] 0]
check "Leave with action RESUME" {[dict get $l type] eq "Leave" && [dict get $l action] eq "RESUME" && [dict get $l can_reconnect] == 1}
check "the resume URL" {[string match *&reconnect=1&sid=PA_me&* [tacky::matrixrtc session connect_url $s wss://sfu.example jwt2 -reconnect 1 -sid PA_me]]}
check "resuming" {[tacky::matrixrtc session state $s] eq "resuming"}
check "Reconnected" {[dict get [lindex [tacky::matrixrtc session feed $s [pb_len 19 ""] 8100] 0] type] eq "Reconnected"}
tacky::matrixrtc session sync_state $s
check "a sync_state frame (12)" {[binary scan [lindex [tacky::matrixrtc session out $s] 0] c k] && (($k & 0xff) >> 3) == 12}
# Ping and pong; a refresh token.
tacky::matrixrtc session tick $s 13200
tacky::matrixrtc session out $s
check "Pong with its rtt" {[dict get [lindex [tacky::matrixrtc session feed $s [pb_len 20 [pb_int 1 13200][pb_int 2 1]] 13240] 0] rtt_ms] == 40}
check "RefreshToken with its jwt" {[lindex [tacky::matrixrtc session feed $s [pb_str 16 x.y.z] 13300] 0] eq {type RefreshToken jwt x.y.z}}
check "Timeout once the pongs stop" {[lmap e [tacky::matrixrtc session tick $s 60000] {dict get $e type}] eq {Timeout}}
check "feed takes the clock when no time is given" {[tacky::matrixrtc session feed $s [pb_len 20 [pb_int 1 1]]] ne {}}
tacky::matrixrtc session leave $s
check "closed" {[tacky::matrixrtc session state $s] eq "closed"}
check "after the end, STATE" {[ecode {tacky::matrixrtc session answer $s x}] eq $STATE}
check "now is an integer" {[catch {tacky::matrixrtc session tick $s soon}]}
tacky::matrixrtc session free $s
check "freed" {[ecode {tacky::matrixrtc session state $s}] eq $ARG}
check "no auto subscribe" {[string match *auto_subscribe=0* [tacky::matrixrtc session connect_url [tacky::matrixrtc session new -protocol 17 -auto-subscribe 0] wss://h t]]}

# =============================================================================
puts "-- cryptor and policy: a call's keys and frames"
set alice [tacky::matrixrtc cryptor new]
set bobc [tacky::matrixrtc cryptor new -keyring-size 256 -key-size 128 -ratchet-window 8 -failure-tolerance 10]
check "a cryptor handle" {[string match mrtccryptor* $alice]}
check "bad options are ARGUMENT" {[ecode {tacky::matrixrtc cryptor new -keyring-size 0}] eq $ARGUMENT && [ecode {tacky::matrixrtc cryptor new -key-size 100}] eq $ARGUMENT}
check "no key to send with is STATE" {[ecode {tacky::matrixrtc cryptor encrypt $alice opus 0 1 1 \xfcabc}] eq $STATE}
set pol [tacky::matrixrtc policy new [clock milliseconds] -use-delay-ms 1000]
check "a policy handle" {[string match mrtcpolicy* $pol]}
check "no key yet is STATE" {[ecode {tacky::matrixrtc policy current_index $pol}] eq $STATE}
check "a negative delay is ARG" {[ecode {tacky::matrixrtc policy new -grace-ms -1}] eq $ARG}
set acts [tacky::matrixrtc policy membership $pol 0 {@bob:b|BOB|1}]
set key [binary decode hex [string repeat 5a 32]]
check "nothing left to take" {[tacky::matrixrtc policy actions $pol] eq {}}
check "first key: new_key, use, send" {[lmap a $acts {dict get $a type}] eq {new_key use send} && [dict get [lindex $acts 2] to] eq {@bob:b|BOB|1}}
foreach a $acts {
    switch [dict get $a type] {
        new_key { tacky::matrixrtc cryptor set_key $alice "" [dict get $a index] $key }
        use     { tacky::matrixrtc cryptor use $alice [dict get $a index] }
        send    { tacky::matrixrtc cryptor set_key $bobc alice [dict get $a index] $key }
    }
}
check "index 0" {[tacky::matrixrtc policy current_index $pol] == 0}
set vp8 [binary decode hex 5002009d012a10001000[string repeat 0123456789abcdef 4]]
set enc [tacky::matrixrtc cryptor encrypt $alice vp8 1 1234 90000 $vp8]
check "a frame 30 bytes longer, its header in clear" {[string length $enc] == [string length $vp8] + 30 && [string range $enc 0 9] eq [string range $vp8 0 9]}
check "decrypted by Bob" {[tacky::matrixrtc cryptor decrypt $bobc alice vp8 1 $enc] eq $vp8}
check "codecs by number too" {[tacky::matrixrtc cryptor decrypt $bobc alice 2 yes $enc] eq $vp8}
check "an empty frame passes" {[tacky::matrixrtc cryptor encrypt $alice opus 0 1 1 ""] eq ""}
check "an unknown codec name is ARG" {[ecode {tacky::matrixrtc cryptor encrypt $alice mp3 0 1 1 x}] eq $ARG}
check "an unknown codec number is ARGUMENT" {[ecode {tacky::matrixrtc cryptor encrypt $alice 9 0 1 1 x}] eq $ARGUMENT}
check "AV1 is UNSUPPORTED" {[ecode {tacky::matrixrtc cryptor encrypt $alice av1 1 1 1 xxxxxxxxxxxx}] eq $UNSUPP}
check "an ssrc out of range is ARG" {[ecode {tacky::matrixrtc cryptor encrypt $alice opus 0 -1 1 x}] eq $ARG}
check "an index out of range is ARG" {[ecode {tacky::matrixrtc cryptor use $alice 256}] eq $ARG}
check "a key at an index with none is STATE" {[ecode {tacky::matrixrtc cryptor use $alice 9}] eq $STATE}
check "material that is no byte array is Tcl's error" {[catch {tacky::matrixrtc cryptor set_key $alice "" 1 Ā}]}
set bad [string replace $enc 12 12 [binary format c [expr {([scan [string index $enc 12] %c] ^ 1)}]]]
foreach _ {1 2 3 4 5 6 7 8 9 10 11} { set rc [ecode {tacky::matrixrtc cryptor decrypt $bobc alice vp8 1 $bad}] }
check "a tampered frame is CRYPTO" {$rc eq $CRYPTO}
set evs [tacky::matrixrtc cryptor events $bobc]
check "one undecryptable event" {[llength $evs] == 1 && [dict get [lindex $evs 0] type] eq "undecryptable" && [dict get [lindex $evs 0] participant] eq "alice" && [dict get [lindex $evs 0] index] == 0}
check "the index is now STATE" {[ecode {tacky::matrixrtc cryptor decrypt $bobc alice vp8 1 $enc}] eq $STATE}
tacky::matrixrtc cryptor set_key $bobc alice 0 $key
check "a new key clears it" {[tacky::matrixrtc cryptor decrypt $bobc alice vp8 1 $enc] eq $vp8}
# A ratchet on the sender is followed by the receiver's window.
set m [tacky::matrixrtc cryptor ratchet $alice "" 0]
check "a ratchet gives 32 bytes of new material" {[string length $m] == 32 && $m ne $key}
set enc2 [tacky::matrixrtc cryptor encrypt $alice vp8 0 1234 93000 [string range $vp8 0 40]]
check "the ratcheted frame decrypts" {[tacky::matrixrtc cryptor decrypt $bobc alice vp8 0 $enc2] eq [string range $vp8 0 40]}
check "no key to ratchet is STATE" {[ecode {tacky::matrixrtc cryptor ratchet $alice "" 7}] eq $STATE}
# Tracks, leavers, the SFU's trailer.
tacky::matrixrtc cryptor bind_track $bobc TR_a alice
tacky::matrixrtc cryptor unbind_track $bobc TR_a
check "an empty track is ARGUMENT" {[ecode {tacky::matrixrtc cryptor bind_track $bobc "" alice}] eq $ARGUMENT}
tacky::matrixrtc cryptor sif_trailer $bobc \xc0\xff\xee
set silence \xf8\xff\xfe[string repeat \x00 77]
check "an injected silence frame passes" {[tacky::matrixrtc cryptor decrypt $bobc anyone opus 0 $silence\xc0\xff\xee] eq $silence}
check "another injected frame is ENCODING" {[ecode {tacky::matrixrtc cryptor decrypt $bobc anyone opus 0 abc\xc0\xff\xee}] eq $ENCODING}
tacky::matrixrtc cryptor drop $bobc alice
check "a leaver's frames are STATE" {[ecode {tacky::matrixrtc cryptor decrypt $bobc alice vp8 1 $enc}] eq $STATE}
# The transform pair for the media hook.
lassign [tacky::matrixrtc cryptor transform $alice] fn ctx
check "fn and ctx as integers" {[string is wideinteger -strict $fn] && $fn != 0 && [string is wideinteger -strict $ctx] && $ctx != 0}
tacky::matrixrtc cryptor free $alice
tacky::matrixrtc cryptor release $ctx
check "a zero context is ARG" {[ecode {tacky::matrixrtc cryptor release 0}] eq $ARG}
# The policy rotates when a member leaves, and uses the key after the delay.
check "the last leaver rotates for the next" {[tacky::matrixrtc policy membership $pol 500 {}] eq {}}
check "a fresh key for carol" {[lmap a [tacky::matrixrtc policy membership $pol 600 {carol}] {dict get $a type}] eq {new_key send}}
check "not yet used" {[tacky::matrixrtc policy tick $pol 1599] eq {}}
check "used after the delay" {[tacky::matrixrtc policy tick $pol 1600] eq {{type use index 1}}}
check "a members list that is no list is Tcl's error" {[catch {tacky::matrixrtc policy membership $pol 0 "\{"}]}
tacky::matrixrtc policy free $pol
tacky::matrixrtc cryptor free $bobc

# =============================================================================
puts "-- LiveKit's own frames (tacky-matrixrtc/tests/vectors)"
set f [open [file join $vectors livekit-e2ee.json]]
set json [read $f]
close $f
set n 0
# One frame object per "name" key (Tcl's regexp would take a non-greedy
# span greedily here), each up to its "decrypted" line.
set frames [lrange [split [string map [list {"name": } \x01] [lindex [split [string map [list {"sif":} \x02] $json] \x02] 0]] \x01] 1 end]
foreach body $frames {
    regexp {^"([^"]+)"} $body - name
    foreach k {codec key encrypted decrypted} { regexp "\"$k\": (\"(\[^\"\]*)\"|null)" $body - - $k }
    foreach k {key_index keyframe} { regexp "\"$k\": (\[a-z0-9\]+)" $body - $k }
    if {$decrypted eq ""} continue
    set c [tacky::matrixrtc cryptor new]
    tacky::matrixrtc cryptor set_key $c sender $key_index [unhex $key]
    check "$name decrypts" {[hex [tacky::matrixrtc cryptor decrypt $c sender $codec $keyframe [unhex $encrypted]]] eq $decrypted}
    tacky::matrixrtc cryptor free $c
    incr n
}
check "nine of them" {$n == 9}

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
