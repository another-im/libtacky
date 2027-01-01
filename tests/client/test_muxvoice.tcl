# MUX voice channels, the client side (since 1.3.0,
# tacky/xmpp/mux/muxvoice.tcl, the MUX service's
# docs/protocol/mux-voice-0.md): groupcall's verbs on a voice channel
# routed here, the <join/> IQ and its token, the occupancy node as the
# subscription gate, <state/>, <moderate/>, <leave/>, <moved/>, XEP-0482
# invites with <voice/>, and the SFU half livekit.tcl's engine over
# tacky::livekit alone (no MatrixRTC module needed): against an in-process
# fake of the component and stubs of the native parts.
#
#   tacky::livekit         session stub recording every call (::vc::lk),
#                          feed answering the events a test queued
#   tacky::core::net::ws   connect recording its URL (::vc::ws)
#   tacky::media           mockmedia
# protocols: livekit
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mockmedia

# ---- the native stubs -------------------------------------------------------------

namespace eval ::vc::lk { variable Log {}; variable Feed {}; variable Seq 0 }
proc ::vc::lk::calls {kind sub} {
    set out {}
    foreach e $::vc::lk::Log {
        if {[lindex $e 0] eq $kind && [lindex $e 1] eq $sub} { lappend out [lrange $e 2 end] }
    }
    return $out
}
namespace eval ::tacky::livekit {}
proc ::tacky::livekit::session {sub args} {
    lappend ::vc::lk::Log [list session $sub {*}$args]
    switch -- $sub {
        new { return lk[incr ::vc::lk::Seq] }
        connect_url { lassign $args h base jwt; return "$base/rtc?access_token=$jwt" }
        feed { set e $::vc::lk::Feed; set ::vc::lk::Feed {}; return $e }
        out - tick { return {} }
        default { return "" }
    }
}
proc ::tacky::livekit::cryptor {sub args} {
    lappend ::vc::lk::Log [list cryptor $sub {*}$args]
    # `events` is a list of event dicts (none here): a handle there made
    # livekit.tcl's CryptorEvents raise "missing value to go with key" at each Tick.
    if {$sub eq "events"} { return {} }
    return cr[incr ::vc::lk::Seq]
}
proc ::tacky::livekit::policy {sub args} {
    lappend ::vc::lk::Log [list policy $sub {*}$args]
    return {}
}
namespace eval ::tacky::livekit { namespace export session cryptor policy; namespace ensemble create }
package provide tacky::livekit 0.1

# Answer: what a dial comes to.
namespace eval ::vc::ws { variable Conns {}; variable Seq 0; variable Answer {ok 1} }
namespace eval ::tacky::core::net::ws {}
proc ::tacky::core::net::ws::connect {url args} {
    # A refused dial says its URL, as tacky::core::net::ws's parse errors do.
    if {[info exists ::vc::ws::Refuse] && $::vc::ws::Refuse} { error "invalid port in URL $url" }
    set h ::vc::ws::h[incr ::vc::ws::Seq]
    lappend ::vc::ws::Conns [dict create url $url handle $h opts $args]
    proc $h {sub args} {}
    after idle [list {*}[dict get $args -command] $h $::vc::ws::Answer]
    return $h
}
# The SFU's next frame: these LiveKit session events.
proc ::vc::sfu {args} {
    set ::vc::lk::Feed $args
    set c [lindex $::vc::ws::Conns end]
    {*}[dict get [dict get $c opts] -event] [dict get $c handle] [dict create type binary data FRAME]
    pump
}

# The frame E2EE (tacky::media::e2ee): every voice channel's media is encrypted,
# so each call here opens it. set_key and use_key are recorded in ::vk(e2ee)
# while that exists; FrameCapable is no while ::vk(incapable) does.
tacky::type::method tacky_muxvoice FrameCapable {} { expr {![info exists ::vk(incapable)]} }
namespace eval ::tacky::media::e2ee {}
foreach v {set_key use_key} {
    proc ::tacky::media::e2ee::$v {s args} [string map [list VERB $v] {
        if {[info exists ::vk(e2ee)]} { lappend ::vk(e2ee) [list VERB {*}[lrange $args 0 1]] }
    }]
}
proc ::tacky::media::e2ee::open {s args} { return transform }
proc ::tacky::media::e2ee::close {s} {}
# The frame hooks on our pcs taken (an encrypted call fails without them).
proc ::tacky::media::e2ee::bind {s args} {}
proc ::tacky::media::e2ee::attach {s args} {}
proc ::tacky::media::e2ee::status {s} { return {} }
proc ::tacky::media::e2ee::mode {args} { return transform }
catch {package provide tacky::media::e2ee 9.9}

set vc_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222 -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {
    fake_reset
    mockmedia::reset
    ::tacky::media open mock
    set ::vc::lk::Log {}
    set ::vc::lk::Seq 0
    set ::vc::ws::Conns {}
    set ::vc::ws::Refuse 0
    [c cget -owner] setting set -key matrix_rtc_private_focus -value ""
    # The room's channel list as a host reads it first (mux channels):
    # both voice channels known as such, so groupcall routes them here.
    foreach ch [list $::VC $::VC2] { c mux KeepChannel $ch [list room $::ROOM kind voice] }
} -extra-cleanup {
    catch {[c cget -owner] setting set -key matrix_rtc_private_focus -value ""}
}]

set NS https://ns.another.im/mux/voice/0
set NODE https://ns.another.im/mux/voice/0#participants
set M2 https://ns.another.im/mux/0
set ROOM proj@mux.test.example.com
set VC lounge@mux.test.example.com
set VC2 afk@mux.test.example.com
set ME occ-me
set SFU wss://sfu.example.org

# -- the fake component ---------------------------------------------------------
#
# ::handlers: TAG -> a lambda {iq payload} answering {result NODE} or {error
# CONDITION ?TEXT? ?EXTRA?}; TAG the payload's name, a pubsub's
# pubsub:<child>, a disco's info/items. ::seen: TAG -> the iqs asked.

proc fake_reset {} {
    set ::handlers {}
    set ::answered {}
    set ::seen {}
    voice_defaults
}

proc on {tag lambda} { dict set ::handlers $tag $lambda }
proc ok {{node ""}} { list result $node }
proc Payload {iq} { lindex [dict get $iq children] 0 }

proc TagOf {iq} {
    set p [Payload $iq]
    if {$p eq ""} { return "" }
    set tag [dict get $p tag]
    if {$tag eq "pubsub"} { return pubsub:[dict get [lindex [dict get $p children] 0] tag] }
    if {$tag eq "query"} { return [lindex [split [dict get $p ns] #] end] }
    return $tag
}

proc fake_run {} {
    for {set round 0} {$round < 20} {incr round} {
        set todo {}
        foreach st [c.conn get_written] {
            if {[dict get $st tag] ne "iq" || [xsearch $st -get @type] ni {get set}} continue
            set id [xsearch $st -get @id]
            if {$id in $::answered} continue
            lappend ::answered $id
            lappend todo $st
        }
        if {![llength $todo]} return
        foreach st $todo {
            set tag [TagOf $st]
            dict lappend ::seen $tag $st
            if {[dict exists $::handlers $tag]} {
                set a [{*}[dict get $::handlers $tag] $st [Payload $st]]
            } else {
                set a {error feature-not-implemented}
            }
            if {$a eq "hold"} continue
            Reply $st $a
        }
    }
}

proc Reply {iq answer} {
    lassign $answer kind node text extra
    set to [xsearch $iq -get @to]
    set id [xsearch $iq -get @id]
    if {$kind eq "result"} {
        c.conn feed [j iq -type result -from $to -id $id { if {$node ne ""} { j #as-is $node } }]
        return
    }
    set cond $node
    c.conn feed [j iq -type error -from $to -id $id {
        j error -type cancel {
            j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
            if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
            if {$extra ne ""} { j #as-is $extra }
        }
    }]
}

proc pump {} {
    for {set i 0} {$i < 6} {incr i} { fake_run; update }
    fake_run
}

proc asked {tag} { lindex [dict getdef $::seen $tag {}] end }
proc nasked {tag} { llength [dict getdef $::seen $tag {}] }

proc form {type fields} {
    j x -ns jabber:x:data -type result {
        j field -var FORM_TYPE -type hidden { j value -body $type }
        foreach {var vals} $fields { j field -var $var { foreach v $vals { j value -body $v } } }
    }
}

# A participant item's node.
proc item {occ nick args} {
    j item -id $occ {
        j participant -ns $::NS -nick $nick -since 2026-11-22T10:00:00Z {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
            foreach f $args { j {*}$f -ns $::NS }
        }
    }
}

# The component's default answers: a voice channel's disco#info (E2EE
# $::E2EE), the occupancy ($::ITEMS: {occ nick ..}), <join/> with a token.
proc voice_defaults {} {
    set ::E2EE pairwise
    set ::ITEMS [list $::ME me occ-bob bob]
    set ::URL $::SFU
    on info {apply {{iq p} {
        set to [xsearch $iq -get @to]
        if {$to ni [list $::VC $::VC2]} { return {error item-not-found} }
        ok [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type audio-video -name Lounge
            foreach f [list $::M2 $::NS urn:xmpp:occupant-id:0 urn:xmpp:spaces:0 \
                    {*}[expr {[info exists ::PRIV] ? $::PRIV : {}}]] { j feature -var $f }
            j #as-is [form ${::M2}#channel [list kind voice room $::ROOM]]
            j #as-is [form ${::NS}#info [list voice#room $::ROOM voice#transport livekit \
                voice#participants 2 voice#max 25 voice#video 1 voice#screen 1 \
                voice#stage [expr {[info exists ::STAGE] ? $::STAGE : 0}] voice#e2ee $::E2EE]]
        }]
    }}}
    on destroy {apply {{iq p} { ok }}}
    on pubsub:subscribe {apply {{iq p} {
        ok [j pubsub -ns http://jabber.org/protocol/pubsub {
            j subscription -node $::NODE -jid user@test.example.com -subscription subscribed
        }]
    }}}
    on pubsub:items {apply {{iq p} {
        ok [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::NODE { foreach {o n} $::ITEMS { j #as-is [item $o $n] } }
        }]
    }}}
    on join {apply {{iq p} {
        ok [j join -ns $::NS -url $::URL -token JWT-V -identity $::ME \
            -expires 2026-11-22T10:10:00Z -e2ee $::E2EE]
    }}}
    on state {apply {{iq p} { ok }}}
    on keys {apply {{iq p} { ok }}}
    on leave {apply {{iq p} { ok }}}
    on moderate {apply {{iq p} { ok }}}
}

# Our join of the voice channel through groupcall, the SFU's JoinResponse
# naming PARTICIPANTS ({sid identity ?tracks?} ..).
proc joined {{participants {}} {video 0}} {
    c groupcall join -jid $::VC -video $video
    pump
    ::vc::sfu [dict create type Joined sid PA-me identity $::ME ice_servers {} participants $participants]
}

proc emitted {event {kind ""}} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "groupcall" && [lindex $e 0] ne "muxvoice"} continue
        if {[lindex $e 1] ne $event} continue
        lappend out [lrange $e 2 end]
    }
    return $out
}

# The occupancy notification of the channel FROM: items and retracts.
proc notify {from items {retracts {}}} {
    c.conn feed [j message -from $from -to user@test.example.com/res -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::NODE {
                foreach {o n} $items { j #as-is [item $o $n] }
                foreach r $retracts { j retract -id $r }
            }
        }
    }]
    pump
}

# -- the parsers ------------------------------------------------------------------

test muxvoice-an-item-is-parsed-into-its-flags \
    {participant reads the nick, since, client and server flags with their moderator (a server mute per source: the microphone's, the camera's, the screen's), the hand's time and the stage flag; an occupant-id naming another than the item id is no item} \
    -body {
        set i [item occ-a ann {self-mute} {server-mute -media camera -by occ-mod} {server-mute -by occ-mod} {camera} {hand -since 2026-11-22T10:01:00Z}]
        set p [::tacky::muxvoice::participant $i]
        set bad [j item -id occ-a { j participant -ns $::NS -nick x { j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-b } }]
        list [dict get $p occupant_id] [dict get $p nick] [expr {[dict get $p since] > 0}] \
            [dict get $p self_mute] [dict get $p self_deaf] [dict get $p server_mute] [dict get $p server_mute_by] \
            [dict get $p camera] [dict get $p screen] [dict get $p hand] [expr {[dict get $p hand_since] > [dict get $p since]}] \
            [dict get $p server_mute_camera] [dict get $p server_mute_screen] \
            [::tacky::muxvoice::participant $bad]
    } -result {occ-a ann 1 1 0 1 occ-mod 1 0 1 1 1 0 {}}

test muxvoice-a-join-answer-and-an-info-form-are-read \
    {answer reads url, token, identity, expires and e2ee; info reads the #info form and refuses a disco#info without the voice feature; `chat` is its voice#chat (since 1.3.0-rc9, mux-voice-0 §12), 0 when the form does not say, 1 in a channel answered by its text face too (conference/text first, the MUC feature)} \
    -body {
        set a [::tacky::muxvoice::answer [j iq -type result { j join -ns $::NS -url wss://x -token T -identity I -expires 2026-11-22T10:10:00Z -e2ee none }]]
        set q [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type audio-video -name L
            j feature -var $::NS
            j #as-is [form ${::NS}#info {voice#room r@s voice#max 9 voice#video 1 voice#screen 0 voice#e2ee none}]
        }]
        set i [::tacky::muxvoice::info $q]
        set none [::tacky::muxvoice::info [j query -ns http://jabber.org/protocol/disco#info { j feature -var x }]]
        set c [::tacky::muxvoice::info [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name L
            j identity -category conference -type audio-video -name L
            j feature -var http://jabber.org/protocol/muc
            j feature -var $::NS
            j #as-is [form ${::NS}#info {voice#room r@s voice#e2ee pairwise voice#chat 1}]
        }]]
        lappend none [dict get $i chat] [dict get $c chat] [dict get $c e2ee] [dict get $c name]
        list [dict get $a url] [dict get $a token] [dict get $a identity] [expr {[dict get $a expires] > 0}] [dict get $a e2ee] \
            [dict get $i name] [dict get $i room] [dict get $i max] [dict get $i video] [dict get $i screen] \
            [dict get $i transport] [dict get $i e2ee] $none
    } -result {wss://x T I 1 none L r@s 9 1 0 livekit none {0 1 pairwise L}}

# -- routing ------------------------------------------------------------------------

test muxvoice-groupcall-routes-a-voice-channel-of-the-rooms-list-here \
    {a channel the room's space node lists as kind voice is muxvoice's: groupcall status says kind muxvoice and sfu; a text channel stays Muji's} \
    {*}$vc_env -body {
        on pubsub:items {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    foreach {jid kind} [list $::VC voice dev@mux.test.example.com text] {
                        j item -id $jid {
                            j conference -ns urn:xmpp:bookmarks:1 -name $jid {
                                j extensions { j channel -ns $::M2 -kind $kind }
                            }
                        }
                    }
                }
            }]
        }}}
        c mux channels -room $ROOM -command [list apply {{r} {}}] -onerror [list apply {{e} {}}]
        pump
        set s [c groupcall status -jid $VC]
        list [lindex [c groupcall Way $VC] end] [lindex [c groupcall Way dev@mux.test.example.com] end] \
            [dict get $s kind] [dict get $s mode] [c mux ChannelOf $VC]
    } -result {muxvoice {} muxvoice sfu {room proj@mux.test.example.com kind voice}}

test muxvoice-a-channels-disco-info-keeps-what-the-rooms-list-said \
    {the disco#info a join reads of a voice channel the room's list named with requires megolm/0 keeps that (mux IsMegolmChannel stays 1) and its rotation; a channel known from nothing else is kept as room and kind} \
    {*}$vc_env -body {
        set mgns https://ns.another.im/megolm/0
        c mux KeepChannel $VC [list room $ROOM kind voice requires [list $mgns] rotation_period_ms 3600000 rotation_period_msgs 5]
        c mux KeepChannel $VC2 ""
        set q [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type audio-video -name L
            j feature -var https://ns.another.im/mux/voice/0
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/voice/0#info }
                j field -var voice#room { j value -body $::ROOM }
                j field -var voice#e2ee { j value -body megolm }
            }
        }]
        foreach ch [list $VC $VC2] {
            c muxvoice Learn $ch [j iq -type result -from $ch { j #as-is $q }]
        }
        list [c mux IsMegolmChannel $VC] [dict get [c mux MegolmRotation $VC] msgs] [c mux ChannelOf $VC2]
    } -result [list 1 5 [list room $::ROOM kind voice]]

# -- joining ---------------------------------------------------------------------------

test muxvoice-a-join-asks-the-token-and-dials-the-sfu-with-it \
    {join reads the channel's disco#info, subscribes to and reads its occupancy, asks <join/> (no attribute) of the channel and dials the token's SFU URL with it; the JoinResponse is <Joined> with kind muxvoice and the focus, our <state/> goes out, and no MatrixRTC session is made} \
    {*}$vc_env -body {
        joined
        set j [Payload [asked join]]
        set e [lindex [emitted <Joined>] 0]
        list [llength [lmap i [dict getdef $::seen info {}] { if {[xsearch $i -get @to] ne $::VC} continue; set i }]] \
            [xsearch [asked pubsub:subscribe] -get @to] [xsearch [Payload [asked pubsub:subscribe]] subscribe -get @node] \
            [xsearch [asked join] -get @to] [dict get $j ns] [dict size [dict get $j attrs]] \
            [dict get [lindex $::vc::ws::Conns 0] url] [dict get $e -kind] [dict get $e -focus] \
            [nasked state] [llength [dict get [Payload [asked state]] children]] [c groupcall in_call -jid $VC] \
            [expr {![c has matrixrtc] || ![c matrixrtc InCall -jid $VC]}]
    } -result [list 1 $VC $NODE $VC $NS 0 $SFU/rtc?access_token=JWT-V muxvoice [list type livekit url $SFU] 1 0 1 1]

test muxvoice-is-a-group-call-from-the-join-to-the-leave \
    {groupcall live_count, what `storage close_main` waits for, is 1 from the join on, before the SFU has answered, and 0 after the leave} \
    {*}$vc_env -body {
        set out [c groupcall live_count]
        c groupcall join -jid $::VC -video 0
        lappend out [c groupcall live_count]
        pump
        lappend out [c groupcall live_count]
        ::vc::sfu [dict create type Joined sid PA-me identity $::ME ice_servers {} participants {}]
        lappend out [c groupcall live_count] [c calls live_count]
        c groupcall leave -jid $::VC
        pump
        lappend out [c groupcall live_count]
    } -result {0 1 1 1 0 0}

test muxvoice-a-pages-reports-reach-the-voice-channels-pcs \
    {on the page's media (the remote backend) calls.tcl's RemotePc finds a voice channel's two pcs by their sids (<channel>#pub, <channel>#sub), so the page's offer, answer and candidates reach the call (since 1.3.0-rc1; they were dropped and the web client never got in); an unknown sid is none} \
    {*}$vc_env -body {
        ::tacky::media open remote -sfu-caps {multiReceive recvonlyOffer sendonly}
        joined
        set pub [c muxvoice Pc $::VC pub]
        set sub [c muxvoice Pc $::VC sub]
        list [expr {$pub ne "" && [c calls RemotePc "$::VC#pub"] eq $pub}] \
            [expr {$sub ne "" && [c calls RemotePc "$::VC#sub"] eq $sub}] [c calls RemotePc "nobody@x#sub"]
    } -result {1 1 {}}

test muxvoice-an-encrypted-channel-is-refused-before-any-join \
    {a channel whose voice#e2ee is mls (a 1.3 beta's: MLS is not in 1.3) is refused: a <Warning> with code no-e2ee and <Left>, no <join/>, no SFU dialled} \
    {*}$vc_env -body {
        set ::E2EE mls
        c groupcall join -jid $VC
        pump
        set w [lindex [emitted <Warning>] 0]
        list [dict get $w -code] [dict get $w -kind] [llength [emitted <Left>]] [nasked join] [llength $::vc::ws::Conns] \
            [c groupcall in_call -jid $VC]
    } -result {no-e2ee muxvoice 1 0 0 0}

test muxvoice-a-full-channel-is-said-with-its-condition \
    {a <join/> refused not-allowed with <channel-full/> is a <Warning> code channel-full in words, then <Left>; start's is <StartFailed> too} \
    {*}$vc_env -body {
        on join {apply {{iq p} { list error not-allowed "" [j channel-full -ns $::NS] }}}
        c groupcall start -chat $VC
        pump
        set w [lindex [emitted <Warning>] 0]
        list [dict get $w -code] [dict get $w -reason] [llength [emitted <StartFailed>]] [llength [emitted <Left>]] \
            [llength $::vc::ws::Conns]
    } -result {channel-full {The voice channel is full} 1 1 0}

test muxvoice-a-refused-sfu-connection-has-a-code \
    {a channel's media server that answers the dial with an HTTP status: <Warning> code sfu-refused with the status and <Left>; a server not reached has no code} \
    {*}$vc_env -body {
        set out {}
        try {
            foreach {kind why} {
                handshake "the server answered 500 Internal Server Error"
                io        "the browser could not open the WebSocket (1006)"
                timeout   "no answer to the upgrade in time"
            } {
                set ::vc::ws::Answer [dict create ok 0 kind $kind error $why]
                set ::_emitted {}
                c groupcall join -jid $VC
                pump
                set w [lindex [emitted <Warning>] 0]
                lappend out [list [dict getdef $w -code ""] [dict getdef $w -status ""] [dict get $w -kind] [llength [emitted <Left>]]]
            }
        } finally { set ::vc::ws::Answer {ok 1} }
        set out
    } -result {{sfu-refused 500 muxvoice 1} {sfu-refused {} muxvoice 1} {{} {} muxvoice 1}}

test muxvoice-a-refusal-for-a-non-member-or-a-ban-says-so \
    {a <join/> refused forbidden with <not-member/> or <banned/> is a <Warning> whose code is the app condition, in words} \
    {*}$vc_env -body {
        set out {}
        foreach app {not-member banned} {
            set ::_emitted {}
            on join [list apply {{app iq p} { list error forbidden "" [j $app -ns $::NS] }} $app]
            c groupcall join -jid $VC
            pump
            set w [lindex [emitted <Warning>] 0]
            lappend out [dict get $w -code] [dict get $w -reason]
        }
        set out
    } -result {not-member {Only the room's members join its voice channels} banned {We are banned from this voice channel}}

test muxvoice-a-channel-without-a-media-server-is-not-joined \
    {voice#transport none (no LiveKit configured) is refused before any <join/>, with code sfu-down} \
    {*}$vc_env -body {
        on info {apply {{iq p} {
            ok [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type audio-video -name Lounge
                j feature -var $::NS
                j #as-is [form ${::NS}#info [list voice#room $::ROOM voice#transport none voice#e2ee none]]
            }]
        }}}
        c groupcall join -jid $VC
        pump
        list [dict get [lindex [emitted <Warning>] 0] -code] [nasked join]
    } -result {sfu-down 0}

test muxvoice-a-token-for-a-private-or-plain-sfu-is-refused \
    {a token naming ws: or a loopback SFU is refused (focus-untrusted) unless matrix_rtc_private_focus is 1} \
    {*}$vc_env -body {
        set out {}
        foreach url {ws://sfu.example.org wss://127.0.0.1:7880} {
            set ::_emitted {}
            set ::URL $url
            c groupcall join -jid $VC
            pump
            lappend out [dict get [lindex [emitted <Warning>] 0] -code] [llength $::vc::ws::Conns]
        }
        [c cget -owner] setting set -key matrix_rtc_private_focus -value 1
        c groupcall join -jid $VC
        pump
        lappend out [llength $::vc::ws::Conns]
    } -result {focus-untrusted 0 focus-untrusted 0 1}

test muxvoice-a-test-rigs-plain-ws-sfu-is-dialled-with-the-private-setting \
    {with matrix_rtc_private_focus 1 a token naming ws: on a loopback host is dialled, and ws: on a public host is still refused} \
    {*}$vc_env -body {
        [c cget -owner] setting set -key matrix_rtc_private_focus -value 1
        set out {}
        foreach url {ws://sfu.example.org ws://127.0.0.1:7880} {
            set ::_emitted {}
            set ::vc::ws::Conns {}
            set ::URL $url
            c groupcall join -jid $VC
            pump
            set w [lindex [emitted <Warning>] 0]
            lappend out [expr {$w eq "" ? "" : [dict get $w -code]}] [lmap c $::vc::ws::Conns { dict get $c url }]
        }
        set out
    } -result {focus-untrusted {} {} ws://127.0.0.1:7880/rtc?access_token=JWT-V}

test muxvoice-the-calls-state-goes-out-as-groupcall-events \
    {a voice call's snapshots reach the host as groupcall <State> (kind muxvoice): live once joined, ended once left (then idle while others stay)} \
    {*}$vc_env -body {
        joined
        update
        set live [lmap e [emitted <State>] { dict get $e -phase }]
        c groupcall leave -jid $VC
        pump
        set all [lmap e [emitted <State>] { list [dict get $e -kind] [dict get $e -phase] }]
        list [expr {"live" in $live}] [expr {{muxvoice ended} in $all}]
    } -result {1 1}

test muxvoice-an-unwatch-in-the-call-keeps-the-occupancy-until-it-ends \
    {the host's unwatch while we are in the channel's call (its list's row turning into the call's) unsubscribes nothing and keeps the kind; the call's end unsubscribes then; an unwatch out of any call unsubscribes at once} \
    {*}$vc_env -body {
        joined
        pump
        set u0 [nasked pubsub:unsubscribe]
        c muxvoice unwatch -jid $VC
        pump
        set during [list [expr {[nasked pubsub:unsubscribe] - $u0}] [c pubsub subscribed $VC $NODE]]
        c groupcall leave -jid $VC
        pump
        after 10
        update
        pump
        set after [list [expr {[nasked pubsub:unsubscribe] - $u0}] [c pubsub subscribed $VC $NODE]]
        c muxvoice watch -jid $VC
        pump
        c muxvoice unwatch -jid $VC
        pump
        list $during $after [expr {[nasked pubsub:unsubscribe] - $u0}]
    } -result {{0 muxvoice} {1 -} 2}

# -- the occupancy gate --------------------------------------------------------------------

test muxvoice-a-participant-not-in-the-occupancy-is-not-subscribed \
    {someone at the SFU whose identity is no occupancy item is unsubscribed; once the component publishes their item, their tracks are subscribed and they are a peer} \
    {*}$vc_env -body {
        joined [list [dict create sid PA-me identity $ME] [dict create sid PA-b identity occ-bob] \
            [dict create sid PA-x identity occ-x tracks [list [dict create sid TR-x kind audio source 2]]]]
        set before [::vc::lk::calls session subscribe]
        set peersBefore [lmap e [emitted <PeerJoined>] { dict get $e -sid }]
        notify $VC [list occ-x xavier]
        set after [::vc::lk::calls session subscribe]
        list $before [lrange $after 1 end] $peersBefore [lmap e [emitted <PeerJoined>] { dict get $e -sid }]
    } -result {{{lk1 TR-x 0}} {{lk1 TR-x 1}} occ-bob {occ-bob occ-x}}

test muxvoice-an-occupancy-notification-from-elsewhere-is-not-taken \
    {a notification of the node from another JID than the channel changes nothing; the channel's own retract makes the participant leave} \
    {*}$vc_env -body {
        joined
        notify evil@elsewhere.example [list occ-x xavier]
        set a [lmap e [emitted <PeerJoined>] { dict get $e -sid }]
        notify $VC {} [list occ-bob]
        list $a [lmap e [emitted <PeerLeft>] { dict get $e -sid }] \
            [lmap p [c groupcall participants -jid $VC] { dict get $p sid }]
    } -result {occ-bob occ-bob {}}

test muxvoice-the-state-rows-carry-the-voice-flags \
    {groupcall get's participant rows carry occupant_id and voice from the item, and the call's own voice and e2ee pairwise} \
    {*}$vc_env -body {
        set ::ITEMS {}
        joined
        notify $VC {}
        c.conn feed [j message -from $VC -to user@test.example.com/res -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NODE {
                    j #as-is [item occ-bob bob {server-mute -by occ-mod} {screen}]
                    j #as-is [item $::ME me]
                }
            }
        }]
        pump
        set st [lindex [c groupcall get -jid $VC] 0]
        set p [lindex [dict get $st participants] 0]
        list [dict get $st kind] [dict get $st e2ee] [dict get $st voice occupant_id] [dict get $st count] \
            [dict get $p nick] [dict get $p occupant_id] [dict get $p voice server_mute] \
            [dict get $p voice server_mute_by] [dict get $p voice screen] [dict get $p jid]
    } -result {muxvoice pairwise occ-me 2 bob occ-bob 1 occ-mod 1 {}}

test muxvoice-watch-follows-a-channel-without-joining \
    {watch subscribes and reads the occupancy, answering its rows with nicks; groupcall get then shows the channel idle with its participants} \
    {*}$vc_env -body {
        set ::ITEMS {occ-bob bob occ-ann ann}
        set ::got NONE
        c muxvoice watch -jid $VC -command [list apply {{r} { set ::got $r }}]
        pump
        set st [lindex [c groupcall get -jid $VC] 0]
        list [lmap r $::got { dict get $r nick }] [dict get $st phase] [dict get $st count] \
            [c pubsub subscribed $VC $NODE] [c groupcall in_call -jid $VC]
    } -result {{bob ann} idle 2 muxvoice 0}

# -- our state, moderation, leaving ---------------------------------------------------------

test muxvoice-mute-deafen-and-hand-say-our-whole-state \
    {set_mute, muxvoice set_deafen and set_hand each send <state/> with every flag that is on; deafening unsubscribes every participant's audio at the SFU and undeafening subscribes it again} \
    {*}$vc_env -body {
        set ::STAGE 1
        joined [list [dict create sid PA-b identity occ-bob tracks [list [dict create sid TR-b kind audio source 2] \
            [dict create sid TV-b kind video source 1]]]]
        c groupcall set_mute -jid $VC -enabled 1
        pump
        c muxvoice set_deafen -jid $VC -enabled 1
        pump
        c muxvoice set_hand -jid $VC -raised 1
        pump
        set deaf [::vc::lk::calls session subscribe]
        c muxvoice set_deafen -jid $VC -enabled 0
        pump
        unset ::STAGE
        set states [lmap s [lrange [dict get $::seen state] 1 end] { lmap c [dict get [Payload $s] children] { dict get $c tag } }]
        list $states $deaf [lindex [::vc::lk::calls session subscribe] end] \
            [dict get [lindex [c groupcall get -jid $VC] 0] voice self_deaf]
    } -result {{self-mute {self-mute self-deaf} {self-mute self-deaf hand} {self-mute hand}} {{lk1 TR-b 0}} {lk1 TR-b 1} 0}

test muxvoice-a-hand-is-raised-on-a-stage-channel-alone \
    {on a channel whose voice#stage is 0 set_hand 1 is an error and sends nothing, and a later set_mute's <state/> carries no <hand/> (the service would refuse the whole <state/>)} \
    {*}$vc_env -body {
        joined
        set n0 [llength [dict get $::seen state]]
        set err [catch {c muxvoice set_hand -jid $VC -raised 1} msg]
        pump
        set n1 [llength [dict get $::seen state]]
        c groupcall set_mute -jid $VC -enabled 1
        pump
        set last [lindex [dict get $::seen state] end]
        list $err [string match "*no stage channel*" $msg] [expr {$n1 - $n0}] \
            [lmap c [dict getdef [Payload $last] children {}] { dict get $c tag }]
    } -result {1 1 0 self-mute}

test muxvoice-deafen-mutes-too-and-the-undeafen-puts-the-microphone-back \
    {set_deafen alone (the API, not the app's own mute first) sends <self-mute/><self-deaf/> in one <state/> and mutes the microphone; the undeafen sends an empty <state/> and opens it again; deafened while muted, the undeafen leaves it muted} \
    {*}$vc_env -body {
        joined
        set n0 [llength [dict get $::seen state]]
        c muxvoice set_deafen -jid $VC -enabled 1
        pump
        set v1 [dict get [lindex [c groupcall get -jid $VC] 0] voice]
        c muxvoice set_deafen -jid $VC -enabled 0
        pump
        set v2 [dict get [lindex [c groupcall get -jid $VC] 0] voice]
        c groupcall set_mute -jid $VC -enabled 1
        pump
        c muxvoice set_deafen -jid $VC -enabled 1
        pump
        c muxvoice set_deafen -jid $VC -enabled 0
        pump
        set v3 [dict get [lindex [c groupcall get -jid $VC] 0] voice]
        set states [lmap s [lrange [dict get $::seen state] $n0 end] { lmap c [dict getdef [Payload $s] children {}] { dict get $c tag } }]
        list $states [dict get $v1 self_mute] [dict get $v1 self_deaf] [dict get $v2 self_mute] [dict get $v2 self_deaf] \
            [dict get $v3 self_mute] [dict get $v3 self_deaf]
    } -result {{{self-mute self-deaf} {} self-mute {self-mute self-deaf} self-mute} 1 1 0 0 1 0}

test muxvoice-moderate-sends-one-action-and-says-a-refusal-in-words \
    {moderate sends <moderate occupant-id/> with the action's element (server-mute value 0, ban until, move to, ban value 0, server-mute media screen); a refusal reaches -onerror in words} \
    {*}$vc_env -body {
        set ::err ""
        set opts [list -command [list apply {{r} {}}] -onerror [list apply {{e} { set ::err $e }}]]
        c muxvoice moderate -jid $VC -occupant_id occ-bob -action server_mute -value 0 {*}$opts
        c muxvoice moderate -jid $VC -occupant_id occ-bob -action ban -until 1795341600000000 {*}$opts
        c muxvoice moderate -jid $VC -occupant_id occ-bob -action move -to $VC2 {*}$opts
        c muxvoice moderate -jid $VC -occupant_id occ-bob -action ban -value 0 {*}$opts
        c muxvoice moderate -jid $VC -occupant_id occ-bob -action server_mute -media screen {*}$opts
        pump
        set got [lmap s [dict get $::seen moderate] {
            set m [Payload $s]
            set ch [lindex [dict get $m children] 0]
            list [xsearch $m -get @occupant-id] [dict get $ch tag] [dict get $ch attrs]
        }]
        on moderate {apply {{iq p} { list error forbidden }}}
        c muxvoice moderate -jid $VC -occupant_id occ-bob -action disconnect {*}$opts
        pump
        list $got $::err
    } -result [list [list {occ-bob server-mute {value 0}} {occ-bob ban {until 2026-11-22T10:00:00Z}} [list occ-bob move [list to $VC2]] {occ-bob ban {value 0}} {occ-bob server-mute {media screen}}] {We may not do that to that member}]

test muxvoice-a-server-mute-mutes-us-and-keeps-our-unmute-out \
    {our own item server-muted mutes our microphone, and set_mute 0 is refused while it lasts} \
    {*}$vc_env -body {
        joined
        notify $VC {}
        c.conn feed [j message -from $VC -to user@test.example.com/res -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NODE { j #as-is [item $::ME me {server-mute -by occ-mod}] }
            }
        }]
        pump
        set muted [dict get [lindex [c groupcall get -jid $VC] 0] muted]
        list $muted [catch {c groupcall set_mute -jid $VC -enabled 0} e] $e
    } -result {1 1 {set_mute: a moderator muted us in this voice channel}}

test muxvoice-leave-tells-the-sfu-and-the-channel \
    {leave sends LiveKit's leave and a courtesy <leave/>, and <Left> carries kind muxvoice} \
    {*}$vc_env -body {
        joined
        c groupcall leave -jid $VC
        pump
        list [llength [::vc::lk::calls session leave]] [nasked leave] [xsearch [asked leave] -get @to] \
            [dict get [lindex [emitted <Left>] 0] -kind] [c groupcall in_call -jid $VC]
    } -result [list 1 1 $VC muxvoice 0]

test muxvoice-a-rejoin-the-sfu-asks-for-takes-a-new-token \
    {a LiveKit leave with action RECONNECT asks the channel for a new token with another <join/> and dials again} \
    {*}$vc_env -body {
        joined
        ::vc::sfu [dict create type Leave action RECONNECT]
        pump
        list [nasked join] [llength $::vc::ws::Conns]
    } -result {2 2}

# -- moved, invites -----------------------------------------------------------------------------

test muxvoice-a-move-takes-us-to-the-other-channel \
    {a <moved to/> headline from the channel of our call is <Moved>, <Left> and a join of the channel named; one from another JID is not taken} \
    {*}$vc_env -body {
        joined
        c.conn feed [j message -from evil@mux.test.example.com -to user@test.example.com/res -type headline {
            j moved -ns $::NS -to $::VC2
        }]
        pump
        set a [llength [emitted <Moved>]]
        c.conn feed [j message -from $VC -to user@test.example.com/res -type headline {
            j moved -ns $::NS -to $::VC2 -by occ-mod
        }]
        pump
        set m [lindex [emitted <Moved>] 0]
        list $a [dict get $m -to] [dict get $m -by] [llength [emitted <Left>]] [xsearch [asked join] -get @to] \
            [c groupcall in_call -jid $VC] [c groupcall in_call -jid $VC2]
    } -result [list 0 $VC2 occ-mod 1 $VC2 0 1]

test muxvoice-a-move-after-the-sfu-removed-us-is-still-followed \
    {LiveKit's removal (Leave DISCONNECT) ends the call before the <moved/> headline comes: within MOVED_GRACE_MS the move is still <Moved> and a join of the channel named; past it, or after our own leave, it is not taken} \
    {*}$vc_env -body {
        joined
        ::vc::sfu [dict create type Leave action DISCONNECT]
        pump
        set out [c groupcall in_call -jid $VC]
        c.conn feed [j message -from $VC -to user@test.example.com/res -type headline {
            j moved -ns $::NS -to $::VC2 -by occ-mod
        }]
        pump
        set m [lindex [emitted <Moved>] 0]
        set r1 [list $out [dict get $m -to] [xsearch [asked join] -get @to] [c groupcall in_call -jid $VC2]]
        # Our own leave: a late <moved/> does not take us anywhere.
        c groupcall leave -jid $VC2
        pump
        set nj [nasked join]
        c.conn feed [j message -from $VC2 -to user@test.example.com/res -type headline {
            j moved -ns $::NS -to $::VC -by occ-mod
        }]
        pump
        set r2 [list [llength [emitted <Moved>]] [expr {[nasked join] - $nj}]]
        list $r1 $r2
    } -result [list [list 0 $VC2 $VC2 1] {1 0}]

test muxvoice-a-move-past-the-grace-after-the-sfu-removed-us-is-not-followed \
    {a <moved/> later than MOVED_GRACE_MS after the SFU ended the call is dropped, as one with no call} \
    {*}$vc_env -body {
        set keep $::tacky::xmpp::client::muxvoice::MOVED_GRACE_MS
        set ::tacky::xmpp::client::muxvoice::MOVED_GRACE_MS -1
        try {
            joined
            ::vc::sfu [dict create type Leave action DISCONNECT]
            pump
            set nj [nasked join]
            c.conn feed [j message -from $VC -to user@test.example.com/res -type headline {
                j moved -ns $::NS -to $::VC2 -by occ-mod
            }]
            pump
            list [llength [emitted <Moved>]] [expr {[nasked join] - $nj}] [c groupcall in_call -jid $VC2]
        } finally {
            set ::tacky::xmpp::client::muxvoice::MOVED_GRACE_MS $keep
        }
    } -result {0 0 0}

# What a call's media began with: the microphone's gain at its attach and
# every one set after, whether the last <State> before the attach said it
# muted, how the microphone and the camera were announced, whether a camera
# was opened, and <State>'s mute, deafening and camera now.
proc began_note {cmd op} {
    if {[lindex $cmd 1] ne "AttachAudio" || [lindex $cmd 3] ne "audio"} return
    lappend ::began [dict getdef [lindex [emitted <State>] end] -muted ""]
}
proc began_mark {} {
    set ::began {}
    set ::began_at [list [llength [mockmedia::log]] [llength [::vc::lk::calls session add_track]]]
    trace add execution ::mockmedia::Op enter began_note
}
proc began {jid} {
    trace remove execution ::mockmedia::Op enter began_note
    lassign $::began_at m a
    set gains {}
    set cams 0
    foreach e [lrange [mockmedia::log] $m end] {
        switch -- [lindex $e 0] {
            AttachAudio { if {[lindex $e 2] eq "audio"} { lappend gains [dict get [lrange $e 3 end] -input-volume] } }
            SetAudioVolume { lappend gains [dict get [lrange $e 2 end] -volume] }
            AttachVideoSender { incr cams }
        }
    }
    set said [lmap o [lrange [::vc::lk::calls session add_track] $a end] {
        set o [lrange $o 1 end]
        list [dict get $o -cid] [dict getdef $o -muted 0]
    }]
    set st [lindex [c groupcall get -jid $jid] 0]
    list [expr {[llength $gains] ? [::tcl::mathfunc::max {*}$gains] : "none"}] $::began $said $cams \
        [dict get $st muted] [dict get $st voice self_deaf] [dict get $st camera]
}
proc move_to {from to} {
    c.conn feed [j message -from $from -to user@test.example.com/res -type headline {
        j moved -ns $::NS -to $to -by occ-mod
    }]
    pump
}
proc sfu_in {} {
    ::vc::sfu [dict create type Joined sid PA-me identity $::ME ice_servers {} participants {}]
    pump
}
proc last_state {} { lmap c [dict get [Payload [asked state]] children] { dict get $c tag } }

test muxvoice-a-move-keeps-the-microphone-muted \
    {moved while muted, the new call begins muted: the microphone attached at no gain, <State> saying it before, announced muted, <self-mute/> said; again when the SFU's removal came before the <moved/>, and through a second move before the first one's token came} \
    {*}$vc_env -body {
        set r {}
        foreach way {plain removed twice} {
            joined
            c groupcall set_mute -jid $VC -enabled 1
            pump
            if {$way eq "removed"} { ::vc::sfu [dict create type Leave action DISCONNECT]; pump }
            began_mark
            if {$way eq "twice"} {
                set on [dict get $::handlers join]
                on join {apply {{iq p} { return hold }}}
                move_to $VC $VC2
                on join $on
                move_to $VC2 $VC
                sfu_in
                lappend r [began $VC] [last_state]
            } else {
                move_to $VC $VC2
                sfu_in
                lappend r [began $VC2] [last_state]
                c groupcall leave -jid $VC2
                pump
            }
        }
        set r
    } -result [lrepeat 3 {0.0 1 {{audio 1}} 0 1 0 0} self-mute]

test muxvoice-a-move-keeps-the-deafening \
    {moved while deafened, the new call begins deafened and muted, nobody's sound subscribed, and the undeafen there puts the microphone back as it was before the deafen: on, or left muted} \
    {*}$vc_env -body {
        set r {}
        foreach was {0 1} {
            joined
            if {$was} { c groupcall set_mute -jid $VC -enabled 1 }
            c muxvoice set_deafen -jid $VC -enabled 1
            pump
            began_mark
            move_to $VC $VC2
            sfu_in
            lappend r [began $VC2] [last_state]
            c muxvoice set_deafen -jid $VC2 -enabled 0
            pump
            set st [lindex [c groupcall get -jid $VC2] 0]
            lappend r [dict get $st muted] [dict get $st voice self_deaf] [last_state]
            c groupcall leave -jid $VC2
            pump
        }
        set r
    } -result {{0.0 1 {{audio 1}} 0 1 1 0} {self-mute self-deaf} 0 0 {} {0.0 1 {{audio 1}} 0 1 1 0} {self-mute self-deaf} 1 0 self-mute}

test muxvoice-a-move-opens-no-camera-that-was-off \
    {a call entered with the camera, turned off, then moved: no camera is opened where the backend can add one later, and where it cannot the video goes muted; a camera that was on goes on} \
    {*}$vc_env -body {
        set r {}
        foreach {adds on} {1 0 0 0 1 1} {
            mockmedia::reset
            mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate $adds]
            ::tacky::media open mock
            joined {} 1
            if {!$on} { c groupcall set_video -jid $VC -on 0 }
            pump
            began_mark
            move_to $VC $VC2
            sfu_in
            lappend r [began $VC2]
            c groupcall leave -jid $VC2
            pump
        }
        set r
    } -match glob -result {{*.* 0 {{audio 0}} 0 0 0 0} {*.* 0 {{audio 0} {video 1}} 1 0 0 0} {*.* 0 {{audio 0} {video 0}} 1 0 0 1}}

test muxvoice-what-is-turned-off-before-the-token-comes-starts-off \
    {set_mute and set_video while the <join/> is unanswered, and set_mute just before the SFU's JoinResponse, count: the call begins so} \
    {*}$vc_env -body {
        set on [dict get $::handlers join]
        on join {apply {{iq p} { return hold }}}
        c groupcall join -jid $VC -video 1
        pump
        c groupcall set_mute -jid $VC -enabled 1
        c groupcall set_video -jid $VC -on 0
        began_mark
        Reply [asked join] [{*}$on [asked join] ""]
        pump
        sfu_in
        set r [list [began $VC]]
        c groupcall leave -jid $VC
        pump
        on join $on
        c groupcall join -jid $VC
        pump
        began_mark
        c groupcall set_mute -jid $VC -enabled 1
        sfu_in
        lappend r [began $VC]
    } -result {{0.0 1 {{audio 1} {video 1}} 1 1 0 0} {0.0 1 {{audio 1}} 0 1 0 0}}

test muxvoice-an-invite-with-voice-is-a-call-row-naming-the-channel \
    {an XEP-0482 invite with <voice channel/> is a call_invite row with voice and room the channel, and joining from it goes to the channel's <join/>} \
    {*}$vc_env -body {
        c.conn feed [j message -from friend@test.example.com/pc -to user@test.example.com/res -type chat -id inv1 {
            j body -body "Come to voice"
            j invite -ns urn:xmpp:call-invites:0 -id i-1 -video false { j voice -ns $::NS -channel $::VC }
        }]
        pump
        set ::rows {}
        c message history -chat friend@test.example.com -limit 5 -command [list apply {{r} { set ::rows $r }}]
        pump
        set row [lindex $::rows end]
        set cnt [dict get $row content]
        c groupcall join -chat friend@test.example.com -message_id [dict get $row id]
        pump
        list [dict get $cnt type] [dict get $cnt room] [dict get $cnt voice] [xsearch [asked join] -get @to]
    } -result [list call_invite $VC 1 $VC]

test muxvoice-groupcall-invite-sends-voice-to-the-contact \
    {groupcall invite on a voice channel sends the contact an XEP-0482 <invite/> with <voice channel/>} \
    {*}$vc_env -body {
        joined
        # The contact's chat in the clear (its OMEMO would wait for keys).
        c omemo set_enabled -jid friend@test.example.com -value 0
        c groupcall invite -jid $VC -to friend@test.example.com
        pump
        set m [lindex [lmap s [c.conn get_written] { if {[dict get $s tag] ne "message"} continue; set s }] end]
        list [xsearch $m -get @to] [xsearch $m invite voice -get @channel] [xsearch $m invite -get @multi]
    } -result [list friend@test.example.com $VC true]

# -- out of the room: out of its call ----------------------------------------------------------

# Our call in VC ended: the reason <Left> gave, LiveKit's leave, the <leave/>
# to the channel, and <State> ended.
proc voice_ended {} {
    set left [lmap e [emitted <Left>] { if {[dict get $e -jid] ne $::VC} continue; dict get $e -reason }]
    set toVc [llength [lmap i [dict getdef $::seen leave {}] { if {[xsearch $i -get @to] ne $::VC} continue; set i }]]
    set ended [llength [lmap e [emitted <State>] { if {[dict get $e -phase] ne "ended"} continue; set e }]]
    list $left [llength [::vc::lk::calls session leave]] $toVc $ended [c groupcall in_call -jid $::VC]
}

proc mcmd {} { list -command [list apply {{r} {}}] -onerror [list apply {{e} { set ::merr $e }}] }

test muxvoice-leaving-the-room-leaves-its-call \
    {mux leave of the channel's room ends our voice call at once: <Left>, LiveKit's leave, <leave/> to the channel, <State> ended} \
    {*}$vc_env -body {
        joined
        c mux leave -room $ROOM {*}[mcmd]
        pump
        voice_ended
    } -result {{{we left the room}} 1 1 1 0}

test muxvoice-destroying-the-room-leaves-its-call \
    {mux destroy of the channel's room ends our voice call at once} \
    {*}$vc_env -body {
        joined
        c mux destroy -room $ROOM {*}[mcmd]
        pump
        voice_ended
    } -result {{{the room was destroyed}} 1 1 1 0}

test muxvoice-removing-the-voice-channel-leaves-its-call-and-no-other \
    {the voice channel removed (mux delete_channel, <ChannelsChanged> -removed) ends our call there; another channel's removal leaves it alone} \
    {*}$vc_env -body {
        joined
        c bus publish mux:<ChannelsChanged> -room $ROOM -changed {} -removed [list dev@mux.test.example.com]
        pump
        set a [c groupcall in_call -jid $VC]
        c mux delete_channel -jid $VC {*}[mcmd]
        pump
        list $a [voice_ended]
    } -result {1 {{{the channel was removed}} 1 1 1 0}}

test muxvoice-being-put-out-of-the-room-leaves-its-call \
    {the room's MUC face putting us out (an involuntary <Left> with 307) ends our call; a voluntary leave of the lobby's chat does not} \
    {*}$vc_env -body {
        joined
        c bus publish muc:<Left> -jid $ROOM -nick me -involuntary 0 -codes {}
        pump
        set a [c groupcall in_call -jid $VC]
        c bus publish muc:<Left> -jid $ROOM -nick me -involuntary 1 -codes {307}
        pump
        list $a [voice_ended]
    } -result {1 {{{the room put us out}} 1 1 1 0}}

# -- one call on one microphone ------------------------------------------------------------------

proc ring_in {sid} {
    c.conn feed [j message -from peer@example.com/phone -to user@test.example.com -type chat {
        j propose -ns urn:xmpp:jingle-message:0 -id $sid {
            j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
        }
    }]
    pump
    # Our device is on its list, as a session that is up has it (calls
    # SendOpening waits for that).
    foreach v [c.omemo.listing info vars] {
        if {[string match *::Lists $v]} { dict set $v [list [c bare] legacy] [c omemo device_id] }
    }
}

proc proceed_sent {sid} {
    llength [lmap w [c.conn get_written] {
        if {[dict get $w tag] ne "message" || [xsearch $w proceed -get @id] ne $sid} continue
        set w
    }]
}

test muxvoice-answering-a-call-leaves-the-voice-call-first \
    {calls accept of a one-to-one call while in a voice channel leaves the voice call first (<Left>, LiveKit's leave, <leave/>, <State> ended), then answers} \
    {*}$vc_env -body {
        joined
        ring_in v1-call
        set a [c groupcall in_call -jid $VC]
        c calls accept -sid v1-call
        pump
        list $a [voice_ended] [proceed_sent v1-call]
    } -result {1 {{{another call was answered}} 1 1 1 0} 1}

test muxvoice-answering-a-call-with-no-group-call-is-unchanged \
    {calls accept with no group or voice call answers as before: a proceed, nothing left} \
    {*}$vc_env -body {
        ring_in v2-call
        c calls accept -sid v2-call
        pump
        list [proceed_sent v2-call] [llength [emitted <Left>]] [llength [::vc::lk::calls session leave]]
    } -result {1 0 0}

test muxvoice-starting-a-call-leaves-the-voice-call-first \
    {calls start of a one-to-one call while in a voice channel leaves the voice call first} \
    {*}$vc_env -body {
        joined
        c calls start -to peer@example.com
        pump
        lindex [voice_ended] 0
    } -result {{another call was started}}

test muxvoice-a-technical-removal-from-the-room-keeps-the-call \
    {an involuntary <Left> with 307 and 333 (a technical removal: the service's legacy face going away) leaves the voice call alone} \
    {*}$vc_env -body {
        joined
        c bus publish muc:<Left> -jid $ROOM -nick me -involuntary 1 -codes {110 307 333}
        pump
        list [c groupcall in_call -jid $VC] [llength [emitted <Left>]]
    } -result {1 0}

test muxvoice-a-refused-dial-keeps-the-token-out-of-its-words \
    {a dial the WebSocket refuses with an error quoting its URL is told without the URL's query: no access_token in the <Warning>} \
    {*}$vc_env -body {
        set ::vc::ws::Refuse 1
        c groupcall join -jid $VC
        pump
        set w [dict get [lindex [emitted <Warning>] 0] -reason]
        list [string match *access_token* $w] [string match *JWT-V* $w] [string match "*wss://sfu.example.org/rtc*" $w]
    } -result {0 0 1}

test muxvoice-every-spelling-of-a-loopback-address-is-private \
    {a call's server named 127.1, 2130706433, 0x7f.1, 0177.0.0.1, [0:0:0:0:0:0:0:1], [::ffff:127.0.0.1] or [::ffff:7f00:1] is no public address; a public name, IPv4 and IPv6 address is} \
    -body {
        lmap u {wss://127.1 wss://2130706433 wss://0x7f.1 wss://0177.0.0.1 {wss://[0:0:0:0:0:0:0:1]}
                {wss://[::ffff:127.0.0.1]} {wss://[::ffff:7f00:1]} wss://10.1 wss://sfu.example.org
                wss://8.8.8.8 {wss://[2001:db8::1]}} {
            ::tacky_muxvoice::UrlOk $u {wss} 0
        }
    } -result {0 0 0 0 0 0 0 0 1 1 1}

# -- watching a shared screen by choice (since 1.3.0-beta6) ----------------------------------

# Bob at the SFU with his microphone, camera, and (SCREEN 1) a shared screen
# with its sound; MUTED 1 for a stopped share (the track kept, muted).
proc bob {{screen 1} {muted 0} {ssid TS-b}} {
    set t [list [dict create sid TR-b kind audio source 2] [dict create sid TV-b kind video source 1]]
    if {$screen} {
        lappend t [dict create sid $ssid kind video source 3 muted $muted] \
            [dict create sid TSA-b kind audio source 4 muted $muted]
    }
    dict create sid PA-b identity occ-bob tracks $t
}

# A subscribed track of Bob's arriving on the subscriber pc: the offer's
# m-line MID names his participant sid and TSID.
proc bob_track {mid tsid kind} {
    set sub [lindex [mockmedia::calls CreatePeer] 0 0]
    ::vc::sfu [dict create type SubscriberOffer sdp "v=0\r\nm=$kind 9 x 0\r\na=mid:$mid\r\na=msid:PA-b|$tsid $tsid\r\n"]
    ::tacky::media::emit $sub track track tr$mid kind $kind mid $mid
    pump
}

proc bob_row {} {
    set p [lindex [dict get [lindex [c groupcall get -jid $::VC] 0] participants] 0]
    list [dict get $p watching] [expr {[dict get $p screen] ne ""}]
}

proc watch_ev {} {
    lmap e [emitted <StreamWatch>] {
        if {[dict get $e -occupant_id] ne "occ-[dict get $e -nick]"} { error "StreamWatch -occupant_id: $e" }
        list [dict get $e -nick] [dict get $e -watching] [expr {[dict get $e -stream] ne ""}] [dict get $e -kind]
    }
}

proc share_ev {} { lmap e [emitted <ScreenShare>] { list [dict get $e -nick] [dict get $e -enabled] } }

test muxvoice-a-shared-screen-is-not-subscribed-until-watched \
    {bob's screen tracks (its video and its sound) are unsubscribed at the SFU as they appear, his microphone and camera left alone; <ScreenShare> says he shares, his row says not watching and no screen, and a screen track come before the SFU had the unsubscription is not played} \
    {*}$vc_env -body {
        joined [list [bob]]
        set subs [::vc::lk::calls session subscribe]
        bob_track 3 TS-b video
        list $subs [share_ev] [bob_row] [watch_ev] [llength [mockmedia::calls AttachVideoReceiver]]
    } -result {{{lk1 {TS-b TSA-b} 0}} {{bob 1}} {0 0} {} 0}

test muxvoice-watch-stream-subscribes-the-screen-and-says-its-stream \
    {watch_stream -enabled 1 subscribes bob's screen tracks; once its video plays <StreamWatch> -watching 1 names its stream, his row says watching with the screen; -enabled 0 unsubscribes them, <StreamWatch> -watching 0 with no stream, and the row has no screen} \
    {*}$vc_env -body {
        joined [list [bob]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        set a [list [lindex [::vc::lk::calls session subscribe] end] [watch_ev] [bob_row]]
        bob_track 3 TS-b video
        lappend a [watch_ev] [bob_row]
        c groupcall watch_stream -jid $VC -nick bob -enabled 0
        pump
        lappend a [lindex [::vc::lk::calls session subscribe] end] [lindex [watch_ev] end] [bob_row]
    } -result {{lk1 {TS-b TSA-b} 1} {} {1 0} {{bob 1 1 muxvoice}} {1 1} {lk1 {TS-b TSA-b} 0} {bob 0 0 muxvoice} {0 0}}

test muxvoice-a-screen-held-back-plays-once-watched-and-again-when-rewatched \
    {a screen track that came before our unsubscription, not played, is played on watch_stream without a new track (the SFU reuses its transceiver): <StreamWatch> -watching 1 with its stream; unwatched and watched again, the same stream is shown again at once} \
    {*}$vc_env -body {
        joined [list [bob]]
        bob_track 3 TS-b video
        set a [list [llength [mockmedia::calls AttachVideoReceiver]]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        lappend a [llength [mockmedia::calls AttachVideoReceiver]] [watch_ev] [bob_row]
        set s1 [dict get [lindex [emitted <StreamWatch>] end] -stream]
        c groupcall watch_stream -jid $VC -nick bob -enabled 0
        pump
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        lappend a [llength [mockmedia::calls AttachVideoReceiver]] [lindex [watch_ev] end] [bob_row] \
            [expr {[dict get [lindex [emitted <StreamWatch>] end] -stream] eq $s1}]
    } -result {0 1 {{bob 1 1 muxvoice}} {1 1} 1 {bob 1 1 muxvoice} {1 1} 1}

test muxvoice-a-held-back-screen-plays-with-its-sound-once-watched \
    {bob's screen video and its sound both come before our unsubscription and are held back; watch_stream plays both on the transceivers they had: the sound attached as audio (one more than our own microphone), the video as the screen} \
    {*}$vc_env -body {
        joined [list [bob]]
        set sub [lindex [mockmedia::calls CreatePeer] 0 0]
        ::vc::sfu [dict create type SubscriberOffer sdp "v=0\r\nm=video 9 x 0\r\na=mid:3\r\na=msid:PA-b|TS-b TS-b\r\nm=audio 9 x 0\r\na=mid:4\r\na=msid:PA-b|TSA-b TSA-b\r\n"]
        ::tacky::media::emit $sub track track tr3 kind video mid 3
        ::tacky::media::emit $sub track track tr4 kind audio mid 4
        pump
        set a [list [llength [mockmedia::calls AttachAudio]] [llength [mockmedia::calls AttachVideoReceiver]]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        lappend a [llength [mockmedia::calls AttachAudio]] [llength [mockmedia::calls AttachVideoReceiver]] [watch_ev]
    } -result {1 0 2 1 {{bob 1 1 muxvoice}}}

test muxvoice-a-track-reported-again-is-attached-once \
    {FX leftover: bob's microphone come before the SFU named him and reported again while held (a renegotiation) is played once when he is named; reported again after it plays, it is not attached a second time (one AttachAudio for him beside our own microphone)} \
    {*}$vc_env -body {
        joined
        set sub [lindex [mockmedia::calls CreatePeer] 0 0]
        ::vc::sfu [dict create type SubscriberOffer sdp "v=0\r\nm=audio 9 x 0\r\na=mid:2\r\na=msid:PA-b|TR-b TR-b\r\n"]
        ::tacky::media::emit $sub track track tr2 kind audio mid 2
        ::tacky::media::emit $sub track track tr2 kind audio mid 2
        pump
        set a [list [llength [mockmedia::calls AttachAudio]]]
        ::vc::sfu [dict create type ParticipantUpdate participants [list [bob 0]]]
        lappend a [llength [mockmedia::calls AttachAudio]]
        ::tacky::media::emit $sub track track tr2 kind audio mid 2
        pump
        lappend a [llength [mockmedia::calls AttachAudio]]
    } -result {1 2 2}

test muxvoice-a-screen-come-before-its-source-is-named-waits-for-it \
    {FX leftover: bob's screen video and sound arriving before the ParticipantUpdate that names their LiveKit sids are not taken for his camera and microphone: held, then (named a screen) held back for a watch; watch_stream plays them as his screen, <StreamWatch> 1 with its stream, the sound attached once} \
    {*}$vc_env -body {
        joined [list [bob 0]]
        set sub [lindex [mockmedia::calls CreatePeer] 0 0]
        ::vc::sfu [dict create type SubscriberOffer sdp "v=0\r\nm=video 9 x 0\r\na=mid:3\r\na=msid:PA-b|TS-b TS-b\r\nm=audio 9 x 0\r\na=mid:4\r\na=msid:PA-b|TSA-b TSA-b\r\n"]
        ::tacky::media::emit $sub track track tr3 kind video mid 3
        ::tacky::media::emit $sub track track tr4 kind audio mid 4
        pump
        set a [list [llength [mockmedia::calls AttachAudio]] [llength [mockmedia::calls AttachVideoReceiver]] [bob_row]]
        ::vc::sfu [dict create type ParticipantUpdate participants [list [bob]]]
        lappend a [llength [mockmedia::calls AttachAudio]] [llength [mockmedia::calls AttachVideoReceiver]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        ::tacky::media::emit $sub track track tr4 kind audio mid 4
        pump
        lappend a [llength [mockmedia::calls AttachAudio]] [llength [mockmedia::calls AttachVideoReceiver]] [watch_ev] [bob_row]
    } -result {1 0 {0 0} 1 0 2 1 {{bob 1 1 muxvoice}} {1 1}}

test muxvoice-a-share-restarted-on-a-new-track-never-names-the-old-stream \
    {watched, unwatched, the share stopped (its track gone) and started on a new track: watching again names no stream until the new track plays, then <StreamWatch> 1 with the new one; a share stopped by a mute and started again on its own track shows the stream it had at once} \
    {*}$vc_env -body {
        joined [list [bob]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        bob_track 3 TS-b video
        c groupcall watch_stream -jid $VC -nick bob -enabled 0
        pump
        ::vc::sfu [dict create type ParticipantUpdate participants [list [bob 0]]]
        ::vc::sfu [dict create type ParticipantUpdate participants [list [bob 1 0 TS-c]]]
        set n [llength [emitted <StreamWatch>]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        set a [list [llength [lrange [emitted <StreamWatch>] $n end]] [bob_row]]
        bob_track 4 TS-c video
        lappend a [lmap e [lrange [emitted <StreamWatch>] $n end] { list [dict get $e -watching] [dict get $e -stream] }]
        # Stopped by a mute, started again on TS-c itself.
        c groupcall watch_stream -jid $VC -nick bob -enabled 0
        pump
        ::vc::sfu [dict create type ParticipantUpdate participants [list [bob 1 1 TS-c]]]
        ::vc::sfu [dict create type ParticipantUpdate participants [list [bob 1 0 TS-c]]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        lappend a [lrange [lindex [emitted <StreamWatch>] end] 0 end] [bob_row]
        lmap x $a { string map [list $::VC VC] $x }
    } -result {0 {1 0} {{1 /tmp/tv-mock2.sock}} {-acc user@test.example.com -jid VC -nick bob -occupant_id occ-bob -watching 1 -stream /tmp/tv-mock2.sock -kind muxvoice} {1 1}}

test muxvoice-watch-stream-takes-the-occupant-id-exactly \
    {two members named bob: -occupant_id watches the one it names (the second), -nick the first; a wrong occupant id is not-sharing; <StreamWatch> names the watched one by their occupant id} \
    {*}$vc_env -body {
        set ::ITEMS [list $::ME me occ-bob bob occ-bob2 bob]
        set bob2 [dict create sid PA-b2 identity occ-bob2 tracks [list [dict create sid TS-2 kind video source 3]]]
        joined [list [bob 0] $bob2]
        c groupcall watch_stream -jid $VC -occupant_id occ-bob2 -enabled 1
        pump
        set a [list [lindex [::vc::lk::calls session subscribe] end]]
        lappend a [catch {c groupcall watch_stream -jid $VC -nick bob -enabled 1} e] $e
        lappend a [catch {c groupcall watch_stream -jid $VC -occupant_id occ-nobody -enabled 1} e] $e
        lappend a [catch {c groupcall watch_stream -jid $VC -enabled 1} e] $e
        set rows [dict get [lindex [c groupcall get -jid $VC] 0] participants]
        lappend a [lmap r $rows { list [dict get $r occupant_id] [dict get $r watching] }]
        c groupcall watch_stream -jid $VC -occupant_id occ-bob2 -enabled 0
        pump
        set e [lindex [emitted <StreamWatch>] end]
        lappend a [list [dict get $e -nick] [dict get $e -occupant_id] [dict get $e -watching]]
        lmap x $a { string map [list $::VC VC] $x }
    } -result {{lk1 TS-2 1} 1 {watch_stream: not-sharing: bob shares no screen in VC} 1 {watch_stream: not-sharing: occ-nobody shares no screen in VC} 1 {watch_stream: -occupant_id or -nick required} {{occ-bob 0} {occ-bob2 1}} {bob occ-bob2 0}}

# -- our permission to publish, taken away and given back (issue #105) --------------------

proc pub_log {} {
    set out {}
    set pub [c muxvoice Pc $::VC pub]
    foreach e [lrange $mockmedia::Log $::pub_from end] {
        if {[lindex $e 0] ni {RepublishTrack SetLocalDescription} || [lindex $e 1] ne $pub} continue
        lappend out [expr {[lindex $e 0] eq "RepublishTrack" ? [list again [lindex $e 2]] : "offer"}]
    }
    foreach x [lrange [::vc::lk::calls session add_track] $::add_from end] { lappend out [list add [lindex $x 2] [dict getdef [lrange $x 1 end] -muted 0]] }
    foreach x [lrange [::vc::lk::calls session mute] $::mute_from end] { lappend out [list mute {*}[lrange $x 1 end]] }
    pub_mark
    return $out
}
proc pub_mark {} {
    set ::pub_from [llength $mockmedia::Log]
    set ::add_from [llength [::vc::lk::calls session add_track]]
    set ::mute_from [llength [::vc::lk::calls session mute]]
}
proc mic_up {sid {muted 0}} { ::vc::sfu [dict create type TrackPublished cid audio track [dict create sid $sid kind audio muted $muted]] }
proc mic_gone {sid} { ::vc::sfu [dict create type TrackUnpublished cid audio sid $sid] }
proc pub_offered {} {
    ::tacky::media::emit [c muxvoice Pc $::VC pub] localDescription sdp "v=0\r\nm=audio 9 X 111\r\na=sendonly\r\n" sdpType offer
    pump
}
proc pub_answered {} { ::vc::sfu [dict create type PublisherAnswer sdp "v=0" id 1 mids {}] }

# The gains set on the call's connections since FROM in the media's log.
proc gains_since {from} {
    lmap e [lrange [mockmedia::log] $from end] {
        if {[lindex $e 0] ne "SetAudioVolume"} continue
        list [lindex [split [lindex $e 1] /] end] [dict get [lrange $e 2 end] -kind] [expr {double([dict get [lrange $e 2 end] -volume])}]
    }
}
proc own_item {args} {
    c.conn feed [j message -from $::VC -to user@test.example.com/res -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::NODE { j #as-is [item $::ME me {*}$args] }
        }
    }]
}
proc mic_volume {v} {
    if {![info exists ::_own_client]} { tacky_own_client c }
    tacky audio set_volume -kind capture -volume $v
}

test muxvoice-the-microphones-volume-reaches-the-call \
    {audio set_volume capture in a call: our publisher has each at once, 0 too, once, through a resume as well, and the call is no more muted than before; the speakers' volume is none of its} \
    {*}$vc_env -body {
        joined
        set n [llength [mockmedia::log]]
        foreach v {1.0 0.5 0 1.0} { mic_volume $v }
        set r [list [gains_since $n]]
        set n [llength [mockmedia::log]]
        ::vc::sfu [dict create type Timeout]
        mic_volume 0
        tacky audio set_volume -kind playback -volume 0.3
        lappend r [gains_since $n] [dict get [lindex [c groupcall get -jid $VC] 0] muted]
    } -cleanup [string cat {tacky_own_client_gone;} [dict get $vc_env -cleanup]] \
    -result {{{pub capture 1.0} {pub capture 0.5} {pub capture 0.0} {pub capture 1.0}} {{pub capture 0.0}} 0}

test muxvoice-a-mute-stands-when-only-the-volume-moves \
    {muted by set_mute, by a deafen and by a moderator: a new volume opens nothing, and is the one the unmute sets} \
    {*}$vc_env -body {
        joined
        set r {}
        foreach {off on} {
            {c groupcall set_mute -jid $VC -enabled 1} {c groupcall set_mute -jid $VC -enabled 0}
            {c groupcall set_deafen -jid $VC -enabled 1} {c groupcall set_deafen -jid $VC -enabled 0}
        } {
            eval $off
            pump
            set n [llength [mockmedia::log]]
            mic_volume 0.5
            mic_volume 0.7
            set while [gains_since $n]
            eval $on
            pump
            lappend r $while [gains_since $n]
        }
        set r
    } -cleanup [string cat {tacky_own_client_gone;} [dict get $vc_env -cleanup]] \
    -result {{} {{pub capture 0.7}} {} {{pub capture 0.7}}}

test muxvoice-volume-zero-and-a-mute-are-lifted-only-together \
    {volume 0 and set_mute close together, in either order, and lifted in either order: the gain is 0 until both are, whichever goes first; while a moderator's mute refuses the unmute a new volume opens nothing, and neither does the end of that mute} \
    {*}$vc_env -body {
        set steps [dict create v0 {mic_volume 0} v1 {mic_volume 1.0} \
            m1 {c groupcall set_mute -jid $VC -enabled 1} m0 {c groupcall set_mute -jid $VC -enabled 0} \
            held {own_item {server-mute -by occ-mod}} let {own_item}]
        joined
        set r {}
        foreach order {{v0 m1 v1 m0} {v0 m1 m0 v1} {m1 v0 v1 m0} {m1 v0 m0 v1} {v0 m1 held m0 v1 let m0}} {
            set g {}
            foreach step $order {
                set n [llength [mockmedia::log]]
                set no [catch [dict get $steps $step]]
                pump
                # What the microphone is at: the last gain set.
                foreach e [gains_since $n] { set now [lindex $e 2] }
                lappend g [expr {$no ? "refused" : $now}]
            }
            lappend r $g
        }
        set r
    } -cleanup [string cat {tacky_own_client_gone;} [dict get $vc_env -cleanup]] \
    -result {{0.0 0.0 0.0 1.0} {0.0 0.0 0.0 1.0} {0.0 0.0 0.0 1.0} {0.0 0.0 0.0 1.0} {0.0 0.0 0.0 refused 0.0 0.0 1.0}}

test muxvoice-the-volume-set-before-counts-at-the-join-and-the-rejoin \
    {volume 0 before the join, and again before the SFU has us join anew: the microphone is attached at no gain each time and nothing opens it until the volume is up; so it is when another's sound comes} \
    {*}$vc_env -body {
        mic_volume 0
        began_mark
        joined
        set r [list [lindex [began $VC] 0]]
        mic_volume 1.0
        mic_volume 0
        began_mark
        ::vc::sfu [dict create type Leave action RECONNECT]
        ::vc::sfu [dict create type Joined sid PA-me2 identity $::ME ice_servers {} participants {}]
        lappend r [lindex [began $VC] 0]
        set n [llength [mockmedia::log]]
        mic_volume 1.0
        lappend r [gains_since $n]
    } -cleanup [string cat {tacky_own_client_gone;} [dict get $vc_env -cleanup]] \
    -result {0 0 {{pub capture 1.0}}}

test muxvoice-anothers-sound-leaves-the-microphones-volume \
    {the microphone at half, and someone's sound comes: their track is attached with the microphone's gain as it is, not at full} \
    {*}$vc_env -body {
        mic_volume 0.5
        joined
        set n [llength [mockmedia::calls AttachAudio]]
        c muxvoice PlayTrack $VC [dict create track T9 kind audio mid 0] occ-bob
        lmap e [lrange [mockmedia::calls AttachAudio] $n end] { dict get [lrange $e 2 end] -input-volume }
    } -cleanup [string cat {tacky_own_client_gone;} [dict get $vc_env -cleanup]] -result 0.5

foreach {backend opts} {
    host   {-emit mv_host}
    remote {}
} {
    test muxvoice-the-volume-where-the-$backend-side-has-the-microphone \
        {a backend that owns the microphone is asked for no gain, in a call or not: <Volume> tells it, and the state's `muted` is set_mute's alone} \
        {*}$vc_env -body [string map [list @B@ $backend @O@ $opts] {
            set ::mv_ops {}
            proc mv_host {args} { lappend ::mv_ops $args }
            ::tacky::media open @B@ {*}{@O@} -sfu-caps {multiReceive recvonlyOffer sendonly}
            joined
            set ::mv_ops {}
            set ::_emitted {}
            mic_volume 0
            pump
            set r [list $::mv_ops [lmap e $::_emitted { if {[lrange $e 0 1] ne "audio <Volume>"} continue; dict get [lrange $e 2 end] -volume }] [llength [emitted <State>]] [dict get [lindex [c groupcall get -jid $VC] 0] muted]]
            c groupcall set_mute -jid $VC -enabled 1
            pump
            lappend r [dict get [lindex [c groupcall get -jid $VC] 0] muted] [dict get [lindex [emitted <State>] end] -muted]
        }] -cleanup [string cat {tacky_own_client_gone;} [dict get $vc_env -cleanup]] -result {{} 0 0 0 1 1}
}

test muxvoice-a-microphone-taken-down-is-published-again-in-the-call \
    {the SFU takes our microphone down (our permission withdrawn) and publishes it again (given back): announced again at once for the session to hold back, and once published on a new line in a new offer, after an offer under way is answered; mutes go to the new track; the call is never left} \
    {*}$vc_env -body {
        joined
        mic_up TR_a
        pub_offered
        pub_answered
        pub_mark
        mic_gone TR_a
        set r [list [pub_log]]
        mic_up TR_b
        lappend r [pub_log]
        pub_offered
        # Again before that offer is answered.
        mic_gone TR_b
        mic_up TR_c
        lappend r [pub_log]
        pub_answered
        lappend r [pub_log]
        pub_offered
        pub_answered
        lappend r [pub_log]
        c groupcall set_mute -jid $VC -enabled 1
        lappend r [pub_log]
        mic_gone TR_c
        mic_up TR_d 1
        lappend r [pub_log]
        # A track that is none of ours.
        mic_gone TR_b
        lappend r [pub_log] [nasked join] [llength [emitted <Left>]] [c groupcall in_call -jid $VC]
    } -result {{{add audio 0}} {{again audio} offer} {{add audio 0}} {{again audio} offer} {} {{mute TR_c 1}} {{again audio} offer {add audio 1}} {} 1 0 1}

test muxvoice-a-microphone-muted-while-it-waited-is-published-so \
    {the microphone published with another mute than ours now (muted, or unmuted, while the permission was missing): the SFU is told ours} \
    {*}$vc_env -body {
        joined
        pub_mark
        c groupcall set_mute -jid $VC -enabled 1
        mic_up TR_a 0
        set r [list [pub_log]]
        mic_gone TR_a
        c groupcall set_mute -jid $VC -enabled 0
        pub_mark
        mic_up TR_b 1
        lappend r [lsearch -inline -index 0 [pub_log] mute]
    } -result {{{mute TR_a 1}} {mute TR_b 0}}

test muxvoice-a-track-the-server-does-not-take-is-said \
    {the SFU refusing our microphone for another reason than our permission is a <Warning> -code track-refused naming it, in the state too, and the call goes on} \
    {*}$vc_env -body {
        joined
        ::vc::sfu [dict create type TrackRefused cid audio reason LIMIT_EXCEEDED]
        set e [lindex [emitted <Warning>] end]
        list [dict get $e -code] [dict get $e -track] [dict get $e -reason] \
            [dict get [lindex [c groupcall get -jid $VC] 0] warning] [c groupcall in_call -jid $VC]
    } -result {track-refused microphone {the call's server did not take our microphone (LIMIT_EXCEEDED)} {the call's server did not take our microphone (LIMIT_EXCEEDED)} 1}

test muxvoice-a-backend-that-republishes-nothing-joins-the-sfu-anew \
    {on the page's or the host app's media a microphone taken down stays announced; once the SFU publishes it the SFU is joined anew with a new token, the call going on} \
    {*}$vc_env -body {
        mockmedia::fail RepublishTrack "republishTrack: the page publishes no track of a pc anew"
        joined
        mic_up TR_a
        pub_offered
        pub_answered
        pub_mark
        mic_gone TR_a
        set r [list [pub_log] [nasked join]]
        mic_up TR_b
        lappend r [nasked join] [llength $::vc::ws::Conns] [llength [emitted <Left>]]
        ::vc::sfu [dict create type Joined sid PA-me2 identity $::ME ice_servers {} participants {}]
        lappend r [dict get [lindex [c groupcall get -jid $VC] 0] phase] [c groupcall in_call -jid $VC]
    } -result {{{add audio 0}} 1 2 2 0 live 1}

test muxvoice-a-soft-resume-keeps-the-watch \
    {the SFU's socket dropped and the session resumed on a second socket, the same session (Reconnected, bob named again with his screen): the watch, its stream and his screen's subscription stay, and no <StreamWatch> 0 is said} \
    {*}$vc_env -body {
        set saved $::tacky::xmpp::client::muxvoice::RESUME_DELAYS_MS
        set ::tacky::xmpp::client::muxvoice::RESUME_DELAYS_MS {20 40}
        try {
            joined [list [bob]]
            c groupcall watch_stream -jid $VC -nick bob -enabled 1
            pump
            bob_track 3 TS-b video
            set n [llength [::vc::lk::calls session subscribe]]
            set conn [lindex $::vc::ws::Conns end]
            {*}[dict get [dict get $conn opts] -event] [dict get $conn handle] [dict create type close code 1006 reason gone]
            after 80 {set ::resumed 1}
            vwait ::resumed
            pump
            ::vc::sfu [dict create type Reconnected]
            ::vc::sfu [dict create type ParticipantUpdate participants [list [bob]]]
            list [llength $::vc::ws::Conns] [llength [::vc::lk::calls session new]] \
                [lrange [::vc::lk::calls session subscribe] $n end] [watch_ev] [bob_row] \
                [dict get [lindex [c groupcall get -jid $VC] 0] phase]
        } finally {
            set ::tacky::xmpp::client::muxvoice::RESUME_DELAYS_MS $saved
        }
    } -result {2 1 {} {{bob 1 1 muxvoice}} {1 1} live}

# -- the watch over the two media connections (issue #208) --------------------------------

# The watch's times made short for BODY: told after 100 ms, something done
# about it after 300, given up after BUDGET.
proc media_fast {body {budget 20000}} {
    set ns ::tacky::xmpp::client::muxvoice
    set tick [set ${ns}::TICK_MS]
    set delays [set ${ns}::RESUME_DELAYS_MS]
    set ${ns}::TICK_MS 20
    set ${ns}::RESUME_DELAYS_MS {20 40}
    set ${ns}::MEDIA_WARN_MS 100
    set ${ns}::PUB_BACK_MS 300
    set ${ns}::MEDIA_BUDGET_MS $budget
    try { uplevel 1 $body } finally {
        set ${ns}::TICK_MS $tick
        set ${ns}::RESUME_DELAYS_MS $delays
        unset ${ns}::MEDIA_WARN_MS ${ns}::PUB_BACK_MS ${ns}::MEDIA_BUDGET_MS
    }
}
proc media_wait {ms} {
    after $ms {set ::media_waited 1}
    vwait ::media_waited
    pump
}
# Waits until EXPR holds, 5 s at most.
proc media_until {expr} {
    set end [expr {[clock milliseconds] + 5000}]
    while {![uplevel 1 [list expr $expr]] && [clock milliseconds] < $end} { media_wait 10 }
    uplevel 1 [list expr $expr]
}
proc leg_state {which state} {
    ::tacky::media::emit [c muxvoice Pc $::VC $which] connectionState state $state
    pump
}
# Both legs asked for, as a join does: the SFU's first offer answered, our
# microphone published and our offer sent and answered.
proc legs_asked {} {
    ::vc::sfu [dict create type SubscriberOffer sdp "v=0"]
    ::tacky::media::emit [c muxvoice Pc $::VC sub] localDescription sdp "v=0" sdpType answer
    pub_offered
    mic_up TR_a
    pub_answered
}
proc media_said {} { lmap e [emitted <Warning>] { dict getdef $e -code "" } }
proc media_phase {} {
    set st [lindex [c groupcall get -jid $::VC] 0]
    list [dict getdef $st phase ""] [dict getdef $st warning ""]
}

test muxvoice-a-first-join-whose-publisher-never-connects-is-told \
    {the publisher of a first join stays connecting: a <Warning> -code media-down, once, and the phase is joining; connected, the phase is live and the warning gone, and nothing was joined anew} \
    {*}$vc_env -body {
        media_fast {
            joined
            legs_asked
            leg_state pub connecting
            leg_state sub connected
            set out [list [media_phase]]
            media_wait 180
            lappend out [media_said] [media_phase]
            leg_state pub connected
            lappend out [media_phase]
            media_wait 500
            lappend out [media_said] [media_phase] [llength $::vc::ws::Conns] [nasked join]
        }
    } -result {{live {}} media-down {joining {your media does not reach the call: the others do not hear you}} {live {}} media-down {live {}} 1 1}

test muxvoice-a-first-join-whose-subscriber-never-connects-is-told \
    {the same for the subscriber, in words of its own, and for both} \
    {*}$vc_env -body {
        media_fast {
            joined
            legs_asked
            leg_state pub connecting
            leg_state sub connecting
            media_wait 180
            set out [list [media_phase]]
            leg_state pub connected
            media_wait 40
            lappend out [media_phase]
            leg_state sub connected
            lappend out [media_phase] [media_said]
        }
    } -result {{joining {the call's media is not connected: the others do not hear you, and you do not hear them}} {joining {the call's media does not reach you: you do not hear the others}} {live {}} media-down}

test muxvoice-a-media-connection-that-never-comes-is-tried-again-and-ends \
    {never connected: one resume of the session, two joins of the SFU with a new token each, then a <Warning> -code media-down and out; no more dials after that} \
    {*}$vc_env -body {
        media_fast {
            joined
            legs_asked
            leg_state pub connecting
            leg_state sub connected
            set out {}
            lappend out [media_until {[llength $::vc::ws::Conns] == 2}] [nasked join]
            ::vc::sfu [dict create type Reconnected]
            foreach n {2 3} {
                lappend out [media_until {[nasked join] == $n}] [llength $::vc::ws::Conns]
                ::vc::sfu [dict create type Joined sid PA-me$n identity $::ME ice_servers {} participants {}]
                lappend out [lindex [media_phase] 0]
                legs_asked
                leg_state sub connected
                leg_state pub connecting
                lappend out [lindex [media_phase] 0]
            }
            lappend out [media_until {[llength [emitted <Left>]]}]
            set n [llength $::vc::ws::Conns]
            media_wait 500
            set left [lindex [emitted <Left>] 0]
            set ended [lsearch -inline [emitted <State>] "*-phase ended *"]
            lappend out [expr {[llength $::vc::ws::Conns] - $n}] [nasked join] [media_said] \
                [dict get $left -reason] [dict getdef $left -code -] \
                [dict get $ended -phase] [dict getdef $ended -code -] \
                [expr {[dict get [lindex [emitted <Warning>] end] -reason] eq [dict get $left -reason]}] \
                [c groupcall in_call -jid $VC]
        }
    } -result {1 1 1 3 joining joining 1 4 joining joining 1 0 3 {media-down media-down} {the call's media could not be connected} media-down ended media-down 1 0}

test muxvoice-resumes-the-sfu-asks-for-do-not-keep-a-dead-call \
    {a media connection that fails after every resume, each of which starts the check over, is given up once MEDIA_BUDGET_MS is over} \
    {*}$vc_env -body {
        media_fast {
            joined
            legs_asked
            leg_state sub connected
            set end [expr {[clock milliseconds] + 8000}]
            while {[c groupcall in_call -jid $VC] && [clock milliseconds] < $end} {
                leg_state pub connecting
                media_wait 60
                if {![c groupcall in_call -jid $VC]} break
                leg_state pub failed
                media_wait 50
                if {![c groupcall in_call -jid $VC]} break
                ::vc::sfu [dict create type Reconnected]
            }
            list [c groupcall in_call -jid $VC] [nasked join] [llength [emitted <Left>]] [media_said]
        } 800
    } -result {0 1 1 {media-down media-down}}

test muxvoice-an-attempt-outlasts-livekits-own-limit \
    {each attempt has more than the 15 s after which LiveKit, on either side, gives ICE up, and more than the one before; they fit in the budget} \
    -body {
        set t [lmap n {0 1 2 3} { ::tacky_muxvoice::PubBackMs $n }]
        list $t [expr {[::tcl::mathop::+ {*}$t] < [::tacky_muxvoice::MediaBudgetMs]}]
    } -result {{20000 25000 30000 35000} 1}

test muxvoice-a-host-app-that-tells-no-state-is-not-told-down \
    {the same for the host app's media: nothing told, nothing dialled, the call goes on} \
    {*}$vc_env -body {
        rename ::tacky::media::backend ::tacky::media::backend_was
        proc ::tacky::media::backend {args} { return host }
        try {
            media_fast {
                joined
                legs_asked
                media_wait 900
                list [media_said] [media_phase] [llength $::vc::ws::Conns] [c groupcall in_call -jid $VC]
            }
        } finally {
            rename ::tacky::media::backend {}
            rename ::tacky::media::backend_was ::tacky::media::backend
        }
    } -result {{} {live {}} 1 1}

foreach leg {pub sub} {
    test muxvoice-a-blip-of-the-$leg-after-a-resume-joins-nothing-anew \
        {both connections up after a resume, one gone for a moment when the resume's time is over: nothing is joined anew} \
        {*}$vc_env -body [string map [list @LEG@ $leg] {
            media_fast {
                joined
                legs_asked
                leg_state sub connected
                leg_state pub connected
                ::vc::sfu [dict create type Leave action RESUME]
                media_until {[llength $::vc::ws::Conns] == 2}
                ::vc::sfu [dict create type Reconnected]
                media_wait 260
                leg_state @LEG@ disconnected
                media_wait 80
                leg_state @LEG@ connected
                media_wait 200
                list [nasked join] [llength $::vc::ws::Conns] [media_said] [media_phase]
            }
        }] -result {1 2 {} {live {}}}
}

test muxvoice-time-without-the-signalling-is-not-the-medias \
    {the network gone for longer than the whole budget, the signalling with it: back, the media has its time, and the call goes on} \
    {*}$vc_env -body {
        media_fast {
            joined
            legs_asked
            foreach leg {sub pub} { leg_state $leg connected; leg_state $leg disconnected }
            media_wait 60
            ::vc::sfu [dict create type Timeout]
            media_until {[llength $::vc::ws::Conns] == 2}
            media_wait 900
            ::vc::sfu [dict create type Reconnected]
            media_wait 150
            set in [c groupcall in_call -jid $VC]
            foreach leg {sub pub} { leg_state $leg connected }
            list $in [media_phase] [nasked join]
        } 500
    } -result {1 {live {}} 1}

test muxvoice-a-failed-dial-of-a-fresh-join-is-that-attempt-alone \
    {the SFU joined anew in an outage and its dial failed: no end, the next join is made and the call is live; the dial failing in every attempt ends it} \
    {*}$vc_env -body {
        set out {}
        foreach good {1 0} {
            media_fast {
                joined
                legs_asked
                leg_state sub connected
                leg_state pub connecting
                set j [nasked join]
                set n [llength $::vc::ws::Conns]
                media_until {[llength $::vc::ws::Conns] == $n + 1}
                ::vc::sfu [dict create type Reconnected]
                set ::vc::ws::Answer {ok 0 kind timeout error "timed out"}
                media_until {[nasked join] == $j + 1}
                if {$good} {
                    set ::vc::ws::Answer {ok 1}
                    lappend out [c groupcall in_call -jid $VC]
                }
                media_until {[nasked join] == $j + 2}
                if {$good} {
                    ::vc::sfu [dict create type Joined sid PA-me3 identity $::ME ice_servers {} participants {}]
                    legs_asked
                    leg_state sub connected
                    leg_state pub connected
                    lappend out [media_phase] [llength [emitted <Left>]]
                    c groupcall leave -jid $VC
                    pump
                } else {
                    lappend out [media_until {![c groupcall in_call -jid $VC]}]
                    media_wait 200
                    lappend out [expr {[nasked join] - $j}] [dict get [lindex [emitted <Left>] end] -reason]
                }
            }
        }
        set out
    } -cleanup [string cat {set ::vc::ws::Answer {ok 1};} [dict get $vc_env -cleanup]] \
    -result {1 {live {}} 0 1 2 {the call's server dropped us (timed out)}}

test muxvoice-a-join-anew-forgets-that-our-offer-had-gone \
    {the SFU publishing our track makes us join it anew (a backend that republishes nothing): in the new session our offer has not gone out yet, and its publisher is not watched} \
    {*}$vc_env -body {
        mockmedia::fail RepublishTrack "no"
        media_fast {
            joined
            legs_asked
            leg_state sub connected
            leg_state pub connected
            mic_gone TR_a
            mic_up TR_b
            set joins [nasked join]
            ::vc::sfu [dict create type Joined sid PA-me2 identity $::ME ice_servers {} participants {}]
            pub_offered
            leg_state sub connected
            media_wait 250
            list $joins [media_said] [media_phase]
        }
    } -result {2 {} {live {}}}

test muxvoice-a-leg-with-nothing-to-connect-is-not-told-down \
    {a listener who may publish nothing (the session holds our offer, the SFU publishes no track of ours), a page that has not made its offer yet, an SFU that has offered nothing: no warning, the call live, nothing joined anew} \
    {*}$vc_env -body {
        media_fast {
            set out {}
            # Nothing offered either way.
            joined
            media_wait 500
            lappend out [media_said] [media_phase]
            # A listener: our offer made and held, the subscriber up.
            ::vc::sfu [dict create type SubscriberOffer sdp "v=0"]
            ::tacky::media::emit [c muxvoice Pc $::VC sub] localDescription sdp "v=0" sdpType answer
            leg_state sub connected
            pub_offered
            media_wait 500
            lappend out [media_said] [media_phase]
            # May speak now: published, the offer goes out, and is watched.
            mic_up TR_a
            pub_answered
            leg_state pub connecting
            media_wait 180
            lappend out [media_said]
            leg_state pub connected
            lappend out [media_phase] [llength $::vc::ws::Conns] [nasked join]
        }
    } -result {{} {live {}} {} {live {}} media-down {live {}} 1 1}

test muxvoice-a-page-that-tells-no-state-is-not-told-down \
    {on the page's media a pc whose state the page never tells is not taken to be down; one it says is connecting is} \
    {*}$vc_env -body {
        rename ::tacky::media::backend ::tacky::media::backend_was
        proc ::tacky::media::backend {args} { return remote }
        try {
            media_fast {
                joined
                legs_asked
                media_wait 250
                set out [list [media_said] [media_phase]]
                leg_state pub connecting
                media_wait 180
                lappend out [media_said]
            }
        } finally {
            rename ::tacky::media::backend {}
            rename ::tacky::media::backend_was ::tacky::media::backend
        }
        set out
    } -result {{} {live {}} media-down}

test muxvoice-a-path-lost-in-the-call-is-told-and-comes-back-by-itself \
    {a connection that was up and is disconnected for a while: told, and told again when it is back; a short gap is not; no resume of ours meanwhile, and another warning said since stays} \
    {*}$vc_env -body {
        media_fast {
            joined
            legs_asked
            leg_state pub connected
            leg_state sub connected
            leg_state pub disconnected
            media_wait 20
            leg_state pub connected
            set out [list [media_said] [media_phase]]
            leg_state pub disconnected
            media_wait 400
            lappend out [media_said] [lindex [media_phase] 0]
            ::vc::sfu [dict create type TrackRefused cid audio reason LIMIT_EXCEEDED]
            leg_state pub connected
            lappend out [media_phase] [llength $::vc::ws::Conns]
        }
    } -result {{} {live {}} media-down joining {live {the call's server did not take our microphone (LIMIT_EXCEEDED)}} 1}

# -- the watch of a shared screen, over its changes ---------------------------------------

test muxvoice-a-screen-republished-while-watched-stays-watched \
    {bob's screen published again on a new track while we watch it: the new track is not unsubscribed, no <ScreenShare> or <StreamWatch> 0 is said, and once it plays <StreamWatch> 1 names its stream} \
    {*}$vc_env -body {
        joined [list [bob]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        bob_track 3 TS-b video
        set n [llength [::vc::lk::calls session subscribe]]
        ::vc::sfu [dict create type ParticipantUpdate participants [list [bob 1 0 TS-c]]]
        bob_track 4 TS-c video
        list [lrange [::vc::lk::calls session subscribe] $n end] [share_ev] \
            [lmap e [emitted <StreamWatch>] { list [dict get $e -watching] [dict get $e -stream] }] [bob_row]
    } -result {{} {{bob 1}} {{1 /tmp/tv-mock1.sock} {1 /tmp/tv-mock2.sock}} {1 1}}

test muxvoice-a-watch-ends-when-the-share-stops \
    {bob stopping his share (its track muted) ends the watch: <StreamWatch> -watching 0 before <ScreenShare> off, his screen tracks unsubscribed; sharing again (unmuted, or a new track) is not watched and a new screen track is unsubscribed as it comes} \
    {*}$vc_env -body {
        joined [list [bob]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        bob_track 3 TS-b video
        ::vc::sfu [dict create type ParticipantUpdate participants [list [bob 1 1]]]
        set order [lmap e $::_emitted { if {[lindex $e 1] ni {<StreamWatch> <ScreenShare>}} continue; lindex $e 1 }]
        set a [list [lrange $order end-1 end] [lindex [watch_ev] end] [lindex [share_ev] end] \
            [lindex [::vc::lk::calls session subscribe] end]]
        ::vc::sfu [dict create type ParticipantUpdate participants [list [bob 1 0 TS-c]]]
        lappend a [lindex [share_ev] end] [lindex [::vc::lk::calls session subscribe] end] [bob_row]
    } -result {{<StreamWatch> <ScreenShare>} {bob 0 0 muxvoice} {bob 0} {lk1 {TS-b TSA-b} 0} {bob 1} {lk1 TS-c 0} {0 0}}

test muxvoice-a-watch-ends-when-the-sharer-or-we-leave \
    {bob leaving the channel (his occupancy item retracted) ends the watch of his screen with <StreamWatch> -watching 0; so does our own leave} \
    {*}$vc_env -body {
        set ::ITEMS [list $::ME me occ-bob bob occ-ann ann]
        set ann [dict create sid PA-a identity occ-ann tracks [list [dict create sid TS-a kind video source 3]]]
        joined [list [bob] $ann]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        c groupcall watch_stream -jid $VC -nick ann -enabled 1
        pump
        notify $VC {} [list occ-bob]
        set a [watch_ev]
        c groupcall leave -jid $VC
        pump
        list $a [watch_ev]
    } -result {{{bob 0 0 muxvoice}} {{bob 0 0 muxvoice} {ann 0 0 muxvoice}}}

test muxvoice-watch-stream-refuses-no-screen-and-another-call \
    {watch_stream for a member who shares no screen is not-sharing; outside the call, and on a chat that is no voice channel, it is an error; -enabled 0 for a screen not watched is nothing} \
    {*}$vc_env -body {
        joined [list [bob 0]]
        set a [list [catch {c groupcall watch_stream -jid $VC -nick bob -enabled 1} e o] $e [dict get $o -errorcode]]
        lappend a [catch {c groupcall watch_stream -jid $VC -nick bob -enabled 0} e] $e
        lappend a [catch {c groupcall watch_stream -jid $VC2 -nick bob -enabled 1} e] $e
        lappend a [catch {c groupcall watch_stream -jid room@conference.test.example.com -nick bob -enabled 1} e] $e
        lappend a [watch_ev]
    } -result [list 1 "watch_stream: not-sharing: bob shares no screen in $VC" {TACKY GROUPCALL NOT_SHARING} \
        0 {} 1 "watch_stream: not in a call in $VC2" \
        1 {watch_stream: a MatrixRTC or MUX voice call only; a Muji call shows every shared screen} {}]

test muxvoice-deafened-a-watched-screen-comes-without-its-sound \
    {watching while deafened subscribes the screen's video alone; undeafening subscribes the sound of a watched screen with the rest, but never that of a screen not watched} \
    {*}$vc_env -body {
        set ::ITEMS [list $::ME me occ-bob bob occ-ann ann]
        set ann [dict create sid PA-a identity occ-ann tracks [list [dict create sid TA-a kind audio source 2] \
            [dict create sid TS-a kind video source 3] [dict create sid TSA-a kind audio source 4]]]
        joined [list [bob] $ann]
        c muxvoice set_deafen -jid $VC -enabled 1
        pump
        set n [llength [::vc::lk::calls session subscribe]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        set a [lrange [::vc::lk::calls session subscribe] $n end]
        set n [llength [::vc::lk::calls session subscribe]]
        c muxvoice set_deafen -jid $VC -enabled 0
        pump
        list $a [lsort [lrange [::vc::lk::calls session subscribe] $n end]]
    } -result {{{lk1 TS-b 1}} {{lk1 TA-a 1} {lk1 {TR-b TSA-b} 1}}}

# "Mute for me" (muxvoice set_listen, since 1.3.0-rc7): calls after N.
proc subs_since {n} { lrange [::vc::lk::calls session subscribe] $n end }

test muxvoice-set-listen-off-unsubscribes-their-sound-alone \
    {set_listen -enabled 0 unsubscribes bob's microphone and his watched screen's sound at the SFU, nothing else and nobody else's; no <state/> goes out; the state lists him in listen_off; -enabled 1 subscribes them again and empties it; the same value twice is nothing} \
    {*}$vc_env -body {
        set ::ITEMS [list $::ME me occ-bob bob occ-ann ann]
        set ann [dict create sid PA-a identity occ-ann tracks [list [dict create sid TA-a kind audio source 2]]]
        joined [list [bob] $ann]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        set states [nasked state]
        set n [llength [::vc::lk::calls session subscribe]]
        c muxvoice set_listen -jid $VC -occupant_id occ-bob -enabled 0
        c muxvoice set_listen -jid $VC -occupant_id occ-bob -enabled 0
        pump
        set a [list [subs_since $n] [dict get [lindex [c groupcall get -jid $VC] 0] listen_off]]
        set n [llength [::vc::lk::calls session subscribe]]
        c muxvoice set_listen -jid $VC -occupant_id occ-bob -enabled 1
        c muxvoice set_listen -jid $VC -occupant_id occ-bob -enabled 1
        pump
        lappend a [subs_since $n] [dict get [lindex [c groupcall get -jid $VC] 0] listen_off] \
            [expr {[nasked state] - $states}] [dict get [lindex [c groupcall get -jid $VC] 0] voice self_deaf]
    } -result {{{lk1 {TR-b TSA-b} 0}} occ-bob {{lk1 {TR-b TSA-b} 1}} {} 0 0}

test muxvoice-set-listen-keeps-their-sound-off-through-new-tracks-undeafen-and-a-watch \
    {bob muted for us: a microphone track of his that comes later is unsubscribed as it comes (his new screen's sound is the screen gate's); watching his screen subscribes its video alone; deafening and undeafening touch ann's sound alone; on again, all his sound comes back, the watched screen's with it} \
    {*}$vc_env -body {
        set ::ITEMS [list $::ME me occ-bob bob occ-ann ann]
        set ann [dict create sid PA-a identity occ-ann tracks [list [dict create sid TA-a kind audio source 2]]]
        joined [list [bob 0] $ann]
        set n [llength [::vc::lk::calls session subscribe]]
        c muxvoice set_listen -jid $VC -occupant_id occ-bob -enabled 0
        pump
        set more [dict create sid PA-b identity occ-bob tracks [list [dict create sid TR-b kind audio source 2] \
            [dict create sid TR-c kind audio source 2] [dict create sid TS-b kind video source 3] \
            [dict create sid TSA-b kind audio source 4]]]
        ::vc::sfu [dict create type ParticipantUpdate participants [list $more]]
        set a [list [subs_since $n]]
        set n [llength [::vc::lk::calls session subscribe]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        lappend a [subs_since $n]
        set n [llength [::vc::lk::calls session subscribe]]
        c muxvoice set_deafen -jid $VC -enabled 1
        pump
        c muxvoice set_deafen -jid $VC -enabled 0
        pump
        lappend a [subs_since $n]
        set n [llength [::vc::lk::calls session subscribe]]
        c muxvoice set_listen -jid $VC -occupant_id occ-bob -enabled 1
        pump
        lappend a [subs_since $n]
    } -result {{{lk1 TR-b 0} {lk1 {TS-b TSA-b} 0} {lk1 TR-c 0}} {{lk1 TS-b 1}} {{lk1 TA-a 0} {lk1 TA-a 1}} {{lk1 {TR-b TR-c TSA-b} 1}}}

test muxvoice-a-sound-that-comes-though-deafened-is-refused-again \
    {the SFU subscribes us to bob's microphone after we, deafened, asked it not to (issue #168): his track coming, the same is asked again, and undeafened his sound is subscribed; with nothing off a track asks for nothing} \
    {*}$vc_env -body {
        joined [list [bob 0]]
        c muxvoice set_deafen -jid $VC -enabled 1
        pump
        set n [llength [::vc::lk::calls session subscribe]]
        bob_track 3 TR-b audio
        set a [list [subs_since $n]]
        set n [llength [::vc::lk::calls session subscribe]]
        c muxvoice set_deafen -jid $VC -enabled 0
        pump
        lappend a [subs_since $n]
        set n [llength [::vc::lk::calls session subscribe]]
        bob_track 3 TR-b audio
        lappend a [subs_since $n]
    } -result {{{lk1 TR-b 0}} {{lk1 TR-b 1}} {}}

test muxvoice-set-listen-on-while-deafened-waits-for-the-undeafen \
    {bob heard again while we are deafened subscribes nothing; the undeafen then subscribes his sound with the rest} \
    {*}$vc_env -body {
        joined [list [bob 0]]
        c muxvoice set_listen -jid $VC -occupant_id occ-bob -enabled 0
        c muxvoice set_deafen -jid $VC -enabled 1
        pump
        set n [llength [::vc::lk::calls session subscribe]]
        c muxvoice set_listen -jid $VC -occupant_id occ-bob -enabled 1
        pump
        set a [list [subs_since $n]]
        c muxvoice set_deafen -jid $VC -enabled 0
        pump
        lappend a [subs_since $n]
    } -result {{} {{lk1 TR-b 1}}}

test muxvoice-set-listen-outlives-a-rejoin-and-ends-with-the-call \
    {a full rejoin the SFU asks for keeps bob muted for us (his microphone unsubscribed in the new session as it comes); after our leave a new call hears him} \
    {*}$vc_env -body {
        joined [list [bob 0]]
        c muxvoice set_listen -jid $VC -occupant_id occ-bob -enabled 0
        pump
        ::vc::sfu [dict create type Leave action RECONNECT]
        pump
        set n [llength [::vc::lk::calls session subscribe]]
        ::vc::sfu [dict create type Joined sid PA-me identity $ME ice_servers {} participants [list [bob 0]]]
        set a [list [subs_since $n] [dict get [lindex [c groupcall get -jid $VC] 0] listen_off]]
        c groupcall leave -jid $VC
        pump
        set n [llength [::vc::lk::calls session subscribe]]
        joined [list [bob 0]]
        lappend a [subs_since $n] [dict get [lindex [c groupcall get -jid $VC] 0] listen_off]
    } -result {{{lk3 TR-b 0}} occ-bob {} {}}

test muxvoice-set-listen-refuses-outside-the-call-and-an-unknown-participant \
    {set_listen without a channel, outside its call, for an occupant id that is no participant (ours included) or none is an error, and nothing is unsubscribed} \
    {*}$vc_env -body {
        set a [list [catch {c muxvoice set_listen -jid $VC -occupant_id occ-bob -enabled 0} e] $e]
        lappend a [catch {c muxvoice set_listen -occupant_id occ-bob -enabled 0} e] $e
        joined [list [bob 0]]
        set n [llength [::vc::lk::calls session subscribe]]
        foreach occ {occ-nobody occ-me ""} {
            lappend a [catch {c muxvoice set_listen -jid $VC -occupant_id $occ -enabled 0} e] $e
        }
        lappend a [subs_since $n] [dict get [lindex [c groupcall get -jid $VC] 0] listen_off]
        lmap x $a { string map [list $::VC VC] $x }
    } -result {1 {set_listen: not in the voice channel VC} 1 {set_listen: -jid required} 1 {set_listen: no participant occ-nobody in VC} 1 {set_listen: no participant occ-me in VC} 1 {set_listen: -occupant_id required} {} {}}

test muxvoice-a-rejoin-watches-nobody \
    {a full rejoin the SFU asks for ends every watch (<StreamWatch> -watching 0), and bob's screen in the new session is unsubscribed again} \
    {*}$vc_env -body {
        joined [list [bob]]
        c groupcall watch_stream -jid $VC -nick bob -enabled 1
        pump
        ::vc::sfu [dict create type Leave action RECONNECT]
        pump
        set a [watch_ev]
        set n [llength [::vc::lk::calls session subscribe]]
        ::vc::sfu [dict create type Joined sid PA-me identity $ME ice_servers {} participants [list [bob]]]
        list $a [lrange [::vc::lk::calls session subscribe] $n end] [bob_row]
    } -result {{{bob 0 0 muxvoice}} {{lk3 {TS-b TSA-b} 0}} {0 0}}


# -- frame E2EE stubs ----------------------------------------------------------------
#
# The frame E2EE stubs are at the top of this file. vk_setup is the pairwise
# section's pk_setup (MLS is not in 1.3).
proc vk_setup {} { pk_setup }
proc vk_cleanup {} { unset -nocomplain ::vk }

# -- pairwise frame keys (mux-voice-0 §9.1, since 1.3.0-rc7) -------------------------
#
# The component's side faked: the info form says pairwise, <join/> echoes
# it and keeps our public key (::pk(mine)), the items carry each
# participant's <key pub/> (bob's and carol's key pairs made here), <keys/>
# is answered and recorded. The frame E2EE stubs are the section's above.

proc pk_item {occ nick pub} {
    j item -id $occ {
        j participant -ns $::NS -nick $nick -since 2026-11-22T10:00:00Z {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
            if {$pub ne ""} { j key -ns $::NS -pub [binary encode base64 $pub] }
        }
    }
}

proc pk_setup {} {
    set ::vk(sent) {}
    set ::vk(e2ee) {}
    set ::vk(left) {}
    set ::E2EE pairwise
    set ::pk(answer) pairwise
    set ::pk(mine) ""
    set ::pk(bob) [::tacky::crypto::generate_keypair]
    set ::pk(carol) [::tacky::crypto::generate_keypair]
    set ::pk(occ-bob) $::pk(bob)
    on join {apply {{iq p} {
        set ::pk(mine) [binary decode base64 [xsearch $p key -get @pub]]
        ok [j join -ns $::NS -url $::URL -token JWT-V -identity $::ME \
            -expires 2026-11-22T10:10:00Z -e2ee $::pk(answer)]
    }}}
    on pubsub:items {apply {{iq p} {
        ok [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::NODE {
                j #as-is [pk_item $::ME me $::pk(mine)]
                j #as-is [pk_item occ-bob bob [lindex $::pk(bob) 1]]
            }
        }]
    }}}
    on keys {apply {{iq p} { ok }}}
}

test muxvoice-a-device-that-cannot-encrypt-never-joins-an-encrypted-channel {without a frame hook a pairwise voice channel is refused no-e2ee, nothing joined} \
    {*}$vc_env -body {
        vk_setup
        set ::vk(incapable) 1
        c groupcall join -jid $VC
        pump
        after 50 {set ::vk(t) 1}
        vwait ::vk(t)
        pump
        set r [list [dict get [lindex [emitted <Warning>] 0] -code] [nasked join] [llength $::vc::ws::Conns]]
        vk_cleanup
        set r
    } -result {no-e2ee 0 0}

# The <key/>s sealed to OCC in every <keys/> we sent: {index key} each, opened
# with OCC's private key.
proc pk_got {occ} {
    set out {}
    foreach iq [dict getdef $::seen keys {}] {
        set ks [Payload $iq]
        foreach k [xsearch $ks key] {
            if {[xsearch $k -get @to] ne $occ} continue
            set index [xsearch $ks -get @index]
            lappend out [list $index [::tacky::muxvoice::unwrap [lindex $::pk($occ) 0] [lindex $::pk($occ) 1] \
                $::pk(mine) $::VC $::ME $occ $index [xsearch $k -get body]]]
        }
    }
    return $out
}

# What was sealed after each key to OCC (its OMEMO binding, "" for none).
proc pk_bindings {occ} {
    set out {}
    foreach iq [dict getdef $::seen keys {}] {
        set ks [Payload $iq]
        foreach k [xsearch $ks key] {
            if {[xsearch $k -get @to] ne $occ} continue
            lappend out [lindex [::tacky::muxvoice::open_key [lindex $::pk($occ) 0] [lindex $::pk($occ) 1] \
                $::pk(mine) $::VC $::ME $occ [xsearch $ks -get @index] [xsearch $k -get body]] 1]
        }
    }
    return $out
}

# A <keys/> the channel relays from OCC: its KEY at INDEX sealed to us.
proc pk_relay {occ index key {from ""}} {
    if {$from eq ""} { set from $::VC }
    set w [::tacky::muxvoice::wrap [lindex $::pk($occ) 0] [lindex $::pk($occ) 1] $::pk(mine) \
        $::VC $occ $::ME $index $key]
    c.conn feed [j message -from $from -to user@test.example.com/res -type headline {
        j keys -ns $::NS -from $occ -index $index { j key -to $::ME -body $w }
    }]
    pump
}

test muxvoice-pairwise-keys-seal-one-way-only \
    {wrap/unwrap: a frame key sealed from A to B opens with B's private key and A's public one; not as B's to A, not in another channel, not under another index or recipient; pubkey reads a 32-byte <key pub/> and nothing else; the code is the same whatever the order of the keys} \
    -body {
        lassign [::tacky::crypto::generate_keypair] ap apub
        lassign [::tacky::crypto::generate_keypair] bp bpub
        set k [string repeat K 32]
        set w [::tacky::muxvoice::wrap $ap $apub $bpub ch@x occ-a occ-b 3 $k]
        set r [list [expr {[::tacky::muxvoice::unwrap $bp $bpub $apub ch@x occ-a occ-b 3 $w] eq $k}]]
        foreach bad [list \
                [list $ap $apub $bpub ch@x occ-a occ-b 3] \
                [list $bp $bpub $apub other@x occ-a occ-b 3] \
                [list $bp $bpub $apub ch@x occ-a occ-b 4] \
                [list $bp $bpub $apub ch@x occ-a occ-c 3]] {
            lappend r [catch {::tacky::muxvoice::unwrap {*}$bad $w}]
        }
        set ok [j item -id o { j participant -ns $::NS { j key -ns $::NS -pub [binary encode base64 $apub] } }]
        set short [j item -id o { j participant -ns $::NS { j key -ns $::NS -pub [binary encode base64 abc] } }]
        lappend r [expr {[::tacky::muxvoice::pubkey $ok] eq $apub}] [::tacky::muxvoice::pubkey $short] \
            [::tacky::muxvoice::pubkey [item o n]]
        set c1 [::tacky::muxvoice::code [list $apub $bpub]]
        lappend r [expr {$c1 eq [::tacky::muxvoice::code [list $bpub $apub]]}] [llength $c1] \
            [expr {$c1 ne [::tacky::muxvoice::code [list $apub [lindex [::tacky::crypto::generate_keypair] 1]]]}]
    } -result {1 1 1 1 1 1 {} {} 1 7 1}

test muxvoice-an-omemo-binding-rides-sealed-after-the-key \
    {wrap with a binding: open_key gives the key and the binding, unwrap the key alone; a key sealed without one opens with none; binding_parse reads binding_encode's and refuses nonsense; binding_bytes covers the channel, occupant id, key, JID and device} \
    -body {
        lassign [::tacky::crypto::generate_keypair] ap apub
        lassign [::tacky::crypto::generate_keypair] bp bpub
        set k [string repeat K 32]
        set sig [string repeat S 64]
        set b [::tacky::muxvoice::binding_encode alice@x.example 4242 $sig]
        set w [::tacky::muxvoice::wrap $ap $apub $bpub ch@x occ-a occ-b 3 $k $b]
        lassign [::tacky::muxvoice::open_key $bp $bpub $apub ch@x occ-a occ-b 3 $w] key bind
        set plain [::tacky::muxvoice::wrap $ap $apub $bpub ch@x occ-a occ-b 3 $k]
        set r [list [expr {$key eq $k}] [expr {[::tacky::muxvoice::unwrap $bp $bpub $apub ch@x occ-a occ-b 3 $w] eq $k}] \
            [dict get [::tacky::muxvoice::binding_parse $bind] jid] [dict get [::tacky::muxvoice::binding_parse $bind] device] \
            [expr {[dict get [::tacky::muxvoice::binding_parse $bind] sig] eq $sig}] \
            [lindex [::tacky::muxvoice::open_key $bp $bpub $apub ch@x occ-a occ-b 3 $plain] 1]]
        foreach bad [list "" "\x02[string range $b 1 end]" [string range $b 0 end-1] \
                [::tacky::muxvoice::binding_encode alice@x.example/res 1 $sig] \
                [::tacky::muxvoice::binding_encode alice@x.example 0 $sig]] {
            lappend r [::tacky::muxvoice::binding_parse $bad]
        }
        set one [::tacky::muxvoice::binding_bytes ch@x occ-a $apub alice@x.example 1]
        foreach other [list [::tacky::muxvoice::binding_bytes ch2@x occ-a $apub alice@x.example 1] \
                [::tacky::muxvoice::binding_bytes ch@x occ-b $apub alice@x.example 1] \
                [::tacky::muxvoice::binding_bytes ch@x occ-a $bpub alice@x.example 1] \
                [::tacky::muxvoice::binding_bytes ch@x occ-a $apub bob@x.example 1] \
                [::tacky::muxvoice::binding_bytes ch@x occ-a $apub alice@x.example 2]] {
            lappend r [expr {$one ne $other}]
        }
        set r
    } -result {1 1 alice@x.example 4242 1 {} {} {} {} {} {} 1 1 1 1 1}

test muxvoice-a-private-channel-names-each-participants-omemo-binding \
    {a pairwise call in a channel whose members see each other's JIDs: the state's keys list each participant's binding: none until one came, and none while the room's channels never paired the occupant id with a JID; one over bob's own key naming the JID the channel pairs with his occupant id is weighed (its device unknown here, so not authenticated); one naming another member than the channel's (a member's binding on someone else's slot) is bad; one over another key than the item's counts for none} \
    {*}$vc_env -body {
        pk_setup
        set ::PRIV {muc_membersonly muc_nonanonymous}
        joined
        set TXT proj.general@mux.test.example.com
        c mux KeepChannel $TXT [list room $::ROOM kind text]
        set k0 [dict get [lindex [c groupcall get -jid $VC] 0] keys]
        set before [list [dict get $k0 omemo] [dict get $k0 authenticated]]
        set sig [string repeat s 64]
        c muxvoice TakeBinding $VC occ-bob [lindex $::pk(bob) 1] \
            [::tacky::muxvoice::binding_encode bob@test.example.com 77 $sig]
        set unpaired [dict get [lindex [dict get [dict get [lindex [c groupcall get -jid $VC] 0] keys] omemo] 0] verify]
        c.omemo.roomsender LearnOccupant $TXT occ-bob bob@test.example.com
        set k1 [dict get [lindex [c groupcall get -jid $VC] 0] keys]
        set row [lindex [dict get $k1 omemo] 0]
        c muxvoice TakeBinding $VC occ-bob [lindex $::pk(bob) 1] \
            [::tacky::muxvoice::binding_encode mallory@test.example.com 78 $sig]
        set k2 [dict get [lindex [c groupcall get -jid $VC] 0] keys]
        c muxvoice TakeBinding $VC occ-bob [lindex $::pk(carol) 1] \
            [::tacky::muxvoice::binding_encode bob@test.example.com 77 $sig]
        set k3 [dict get [lindex [c groupcall get -jid $VC] 0] keys]
        set r [list $before $unpaired [dict get $row jid] [dict get $row device] [dict get $row verify] \
            [dict get $k1 authenticated] [dict get [lindex [dict get $k2 omemo] 0] verify] [dict get $k2 authenticated] \
            [dict get [lindex [dict get $k3 omemo] 0] verify]]
        vk_cleanup
        unset ::PRIV
        set r
    } -result {{{{occupant_id occ-bob jid {} device 0 verify none trust {} verified 0}} 0} none bob@test.example.com 77 unknown 0 bad 0 none}

test muxvoice-a-first-sender-without-a-binding-is-no-error \
    {an empty binding of the first participant, before any was kept (a guest without OMEMO who joins a member who was alone), is taken as none and does not fail} \
    {*}$vc_env -body {
        pk_setup
        set ::PRIV {muc_membersonly muc_nonanonymous}
        joined
        set r [list [catch { c muxvoice TakeBinding $VC occ-bob [lindex $::pk(bob) 1] "" } e] $e]
        vk_cleanup
        unset ::PRIV
        set r
    } -result {0 {}}

test muxvoice-an-open-channel-binds-no-omemo \
    {a pairwise call in a channel that does not say it is members-only and non-anonymous (a lobby-like one): no binding sent or listed, the code alone} \
    {*}$vc_env -body {
        pk_setup
        joined
        set keys [dict get [lindex [c groupcall get -jid $VC] 0] keys]
        set r [list [dict exists $keys omemo] [dict exists $keys authenticated] [pk_bindings occ-bob]]
        vk_cleanup
        set r
    } -result {0 0 {{}}}

test muxvoice-a-pairwise-join-carries-our-key-and-seals-key-0-to-each-participant \
    {a pairwise channel: <join/> carries our X25519 public key; at the JoinResponse our cryptor opens, key 0 is set and taken, and sealed to bob (his item's key) in a <keys index=0/> IQ to the channel that bob's private key opens; the state's keys say pairwise, partial (bob's key missing) and a seven-emoji code over both keys} \
    {*}$vc_env -body {
        pk_setup
        joined
        set st [lindex [c groupcall get -jid $VC] 0]
        set keys [dict get $st keys]
        set got [pk_got occ-bob]
        set r [list [string length $::pk(mine)] [dict get $st e2ee] [lsearch -all -inline -index 0 $::vk(e2ee) use_key] \
            [llength $got] [lindex $got 0 0] [expr {[lindex $got 0 1] ne "" && [string length [lindex $got 0 1]] == 32}] \
            [xsearch [asked keys] -get @to] [dict get $keys mode] [dict get $keys state] [dict get $keys missing] \
            [expr {[dict get $keys sas] eq [::tacky::muxvoice::code [list $::pk(mine) [lindex $::pk(bob) 1]]]}] \
            [llength [dict get $keys sas_emoji]] $::vk(sent)]
        vk_cleanup
        set r
    } -result [list 32 pairwise [list [list use_key $ME 0]] 1 0 1 $VC pairwise partial occ-bob 1 7 {}]

test muxvoice-a-relayed-key-is-opened-with-the-senders-item-key \
    {a <keys/> from the channel naming occ-bob opens with bob's item key and is set for occ-bob (the call ready); one from another JID, or under a key we cannot open, is dropped} \
    {*}$vc_env -body {
        pk_setup
        joined
        pk_relay occ-bob 0 [string repeat k 32] someone@else.example
        set before [expr {[list set_key occ-bob 0] in $::vk(e2ee)}]
        # Carol is no participant: her item never came, so her key is held.
        pk_relay carol 0 [string repeat c 32]
        set held [expr {[list set_key carol 0] in $::vk(e2ee)}]
        pk_relay occ-bob 0 [string repeat k 32]
        set st [lindex [c groupcall get -jid $VC] 0]
        set r [list $before $held [expr {[list set_key occ-bob 0] in $::vk(e2ee)}] [dict get $st keys state]]
        vk_cleanup
        set r
    } -result {0 0 1 ready}

test muxvoice-a-key-held-until-its-senders-item-comes \
    {a key from a participant whose item has not come yet is held, and set once the item with its public key arrives} \
    {*}$vc_env -body {
        pk_setup
        joined
        set ::pk(occ-carol) $::pk(carol)
        pk_relay occ-carol 0 [string repeat c 32]
        set before [expr {[list set_key occ-carol 0] in $::vk(e2ee)}]
        c.conn feed [j message -from $VC -to user@test.example.com/res -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NODE { j #as-is [pk_item occ-carol carol [lindex $::pk(carol) 1]] }
            }
        }]
        pump
        set r [list $before [expr {[list set_key occ-carol 0] in $::vk(e2ee)}]]
        vk_cleanup
        set r
    } -result {0 1}

test muxvoice-a-key-from-someone-unnamed-reads-the-occupancy-again \
    {a key from carol, whose item event never reached us (a server's CSI queue keeps only a node's newest event), has the occupancy read again, once within REFETCH_MS; the items read name her, so her key is set and ours is sealed to her} \
    {*}$vc_env -body {
        pk_setup
        joined
        set ::pk(occ-carol) $::pk(carol)
        on pubsub:items {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::NODE {
                    j #as-is [pk_item $::ME me $::pk(mine)]
                    j #as-is [pk_item occ-bob bob [lindex $::pk(bob) 1]]
                    j #as-is [pk_item occ-carol carol [lindex $::pk(carol) 1]]
                }
            }]
        }}}
        set n0 [nasked pubsub:items]
        pk_relay occ-carol 0 [string repeat c 32]
        pk_relay occ-carol 1 [string repeat d 32]
        set r [list [expr {[nasked pubsub:items] - $n0}] [expr {[list set_key occ-carol 0] in $::vk(e2ee)}] \
            [expr {[list set_key occ-carol 1] in $::vk(e2ee)}] [llength [pk_got occ-carol]]]
        vk_cleanup
        set r
    } -result {1 1 1 1}

test muxvoice-a-newcomer-gets-our-key-and-a-leaver-makes-a-new-one \
    {carol's item arriving seals our current key (0) to her alone; her retraction makes key 1, sealed to bob (not carol), and taken a second later} \
    {*}$vc_env -body {
        pk_setup
        joined
        set ::pk(occ-carol) $::pk(carol)
        set n0 [nasked keys]
        c.conn feed [j message -from $VC -to user@test.example.com/res -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NODE { j #as-is [pk_item occ-carol carol [lindex $::pk(carol) 1]] }
            }
        }]
        pump
        set toCarol [lmap k [xsearch [Payload [asked keys]] key] { xsearch $k -get @to }]
        set n1 [nasked keys]
        notify $VC {} occ-carol
        after 1100 {set ::vk(t) 1}
        vwait ::vk(t)
        set last [Payload [asked keys]]
        set r [list $n0 [expr {$n1 - $n0}] $toCarol [xsearch $last -get @index] \
            [lmap k [xsearch $last key] { xsearch $k -get @to }] [lmap g [pk_got occ-bob] { lindex $g 0 }] \
            [lsearch -all -inline -index 0 $::vk(e2ee) use_key]]
        vk_cleanup
        set r
    } -result [list 1 1 occ-carol 1 occ-bob {0 1} [list [list use_key $ME 0] [list use_key $ME 1]]]

test muxvoice-a-pairwise-answer-saying-none-is-a-downgrade-and-refused \
    {the disco#info says pairwise, the <join/> answer none: refused no-e2ee, the SFU never dialled; a device without a frame hook is refused before any <join/>} \
    {*}$vc_env -body {
        pk_setup
        set ::pk(answer) none
        c groupcall join -jid $VC
        pump
        set r [list [dict get [lindex [emitted <Warning>] 0] -code] [llength $::vc::ws::Conns] [c groupcall in_call -jid $VC]]
        set ::_emitted {}
        set ::pk(answer) pairwise
        set n [nasked join]
        set ::vk(incapable) 1
        c groupcall join -jid $VC
        pump
        lappend r [dict get [lindex [emitted <Warning>] 0] -code] [expr {[nasked join] - $n}]
        vk_cleanup
        set r
    } -result {no-e2ee 0 0 no-e2ee 0}

# The frame transform/cryptor refused on our publisher (bind ... -direction
# send) or subscriber (attach) of an encrypted call: the call must fail no-e2ee
# with nothing published, not go on with the microphone in clear.
proc stub_e2ee_verb {verb script} {
    set ::e2ee_saved($verb) [expr {[info commands ::tacky::media::e2ee::$verb] ne ""
        ? [list [info args ::tacky::media::e2ee::$verb] [info body ::tacky::media::e2ee::$verb]] : ""}]
    proc ::tacky::media::e2ee::$verb {args} $script
}
proc restore_e2ee_verb {verb} {
    if {$::e2ee_saved($verb) eq ""} {
        rename ::tacky::media::e2ee::$verb {}
    } else {
        proc ::tacky::media::e2ee::$verb {*}$::e2ee_saved($verb)
    }
    unset ::e2ee_saved($verb)
}
foreach {xcase xverb xscript} {
    send-bind-fails bind {
        if {"-direction" in $args && [lindex $args end] eq "send"} { error "setFrameTransform: sender not found" }
    }
    attach-fails attach { error "setFrameTransform: receiver transform refused" }
    control-both-work bind { lappend ::e2ee_bound $args }
} {
    test muxvoice-an-encrypted-call-whose-transform-fails-publishes-nothing-$xcase "($xcase) in a pairwise voice channel, our frame transform refused on the publisher or the subscriber fails the call no-e2ee: no track added to the SFU session, no offer sent" \
        {*}$vc_env -body [string map [list @VERB@ $xverb @SCRIPT@ [list $xscript]] {
            vk_setup
            set ::e2ee_bound {}
            stub_e2ee_verb @VERB@ @SCRIPT@
            try {
                joined
                pump
                set tracks [llength [::vc::lk::calls session add_track]]
                set warn [lmap w [emitted <Warning>] { dict getdef $w -code "" }]
            } finally {
                restore_e2ee_verb @VERB@
                vk_cleanup
            }
            if {"@VERB@" eq "bind" && [string match *lappend* @SCRIPT@]} {
                # the control: transforms work, the call publishes
                list [expr {$tracks > 0}] $warn
            } else {
                list $tracks [expr {"no-e2ee" in $warn}]
            }
        }] -result [expr {$xcase eq "control-both-work" ? {1 {}} : {0 1}}]
}

test muxvoice-an-encrypted-calls-pcs-say-so \
    {both pcs of a call in a pairwise voice channel are created -e2ee 1, for the host or the page to fail one with no frame hook} \
    {*}$vc_env -body {
        vk_setup
        try {
            joined
            pump
            lmap c [mockmedia::calls CreatePeer] { dict get [lrange $c 1 end] -e2ee }
        } finally {
            vk_cleanup
        }
    } -result {1 1}

# A pairwise rotation while the XMPP stream is down: no <keys/> can
# go, yet sent_to is marked; once the stream is back (PairwiseSync, as
# OnReady -> Fetch -> Moved runs it) bob must get our key 1.
test muxvoice-a-pairwise-key-made-while-the-stream-is-down-is-sent-once-it-is-up \
    {NewKey 1 while iq IsLive is 0 sends nothing; the next PairwiseSync with the stream up seals key 1 to bob} \
    {*}$vc_env -body {
        pk_setup
        joined
        set before [lmap g [pk_got occ-bob] { lindex $g 0 }]
        set ::iq_live [info class definition ::iq IsLive]
        oo::define ::iq method IsLive -export {} { return 0 }
        try {
            c muxvoice NewKey $VC 1
            pump
        } finally {
            oo::define ::iq method IsLive -export {*}$::iq_live
        }
        set down [lmap g [pk_got occ-bob] { lindex $g 0 }]
        c muxvoice PairwiseSync $VC
        pump
        set up [lmap g [pk_got occ-bob] { lindex $g 0 }]
        vk_cleanup
        list $before $down $up
    } -result {0 0 {0 1}}

# A rotation's delayed use outliving a full rejoin (the SFU's RECONNECT
# within USE_DELAY_MS): the new session's key 0 stays in use.
test muxvoice-a-rotation-timer-outliving-a-rejoin-changes-nothing \
    {NewKey 3 (taken in 1 s), then a RECONNECT and the new JoinResponse (key 0 at once): a second later our key is still 0} \
    {*}$vc_env -body {
        vk_setup
        joined
        c muxvoice NewKey $VC 3
        ::vc::sfu [dict create type Leave action RECONNECT]
        pump
        ::vc::sfu [dict create type Joined sid PA-me identity $ME ice_servers {} participants {}]
        set r [list [dict get [c muxvoice VoiceKeys $VC] index]]
        after 1100 {set ::vk(t) 1}
        vwait ::vk(t)
        lappend r [dict get [c muxvoice VoiceKeys $VC] index]
        vk_cleanup
        set r
    } -result {0 0}

# -- the pinned frame encryption (mux-voice-0 §9, since 1.3.0-rc7, R4-V3) ---------
#
# The channel's disco#info read afresh (the join's cache is a minute): what
# the fake component answers now.
proc vc_relearn {{jid ""}} {
    if {$jid eq ""} { set jid $::VC }
    lassign [{*}[dict get $::handlers info] [j iq -to $jid] {}] - node
    c muxvoice Learn $jid [j iq -type result -from $jid { j #as-is $node }]
}
proc pin_row {jid} {
    [c store] module_get_text [c account_id] muxvoice pin:$jid
}
proc warn_codes {} {
    lmap w [emitted <Warning>] { list [dict getdef $w -code ""] [dict getdef $w -pinned ""] }
}

foreach {pinned allow} {0 0 0 1 1 0 1 1} {
    test muxvoice-a-channel-that-says-none-is-never-joined-pinned-$pinned-allow-$allow \
        {since 1.5.0: a voice channel whose voice#e2ee is none (made so by an earlier version or another client, or a service that is not honest) is refused no-e2ee with words that say so, seen encrypted before (its pin kept) or not, with -allow_downgrade too: no <join/> sent, no SFU dialled, no pc made; once an admin turned the encryption on it is joined, the channel asked again at once} \
        {*}$vc_env -body {
            set r {}
            if {$pinned} {
                joined
                lappend r [c muxvoice PinOf $VC] [dict get [pin_row $VC] mode] [dict get [pin_row $VC] room]
                c groupcall leave -jid $VC
                pump
            }
            set ::E2EE none
            vc_relearn
            set ::_emitted {}
            set n [nasked join]
            set ws [llength $::vc::ws::Conns]
            set pcs [llength [mockmedia::calls CreatePeer]]
            c groupcall join -jid $VC -allow_downgrade $allow
            pump
            lappend r [warn_codes] [string match "*not encrypted*admin*" [dict get [lindex [emitted <Warning>] 0] -reason]] \
                [llength [emitted <Left>]] [expr {[nasked join] - $n}] [expr {[llength $::vc::ws::Conns] - $ws}] \
                [expr {[llength [mockmedia::calls CreatePeer]] - $pcs}] [c groupcall in_call -jid $VC] [c muxvoice PinOf $VC]
            set ::E2EE pairwise
            joined
            lappend r [expr {[nasked join] - $n}] [dict get [lindex [c groupcall get -jid $VC] 0] e2ee]
        } -result [list {*}[expr {$pinned ? [list pairwise pairwise $ROOM] : {}}] {{no-e2ee {}}} 1 1 0 0 0 0 \
            [expr {$pinned ? "pairwise" : "none"}] 1 pairwise]
}

foreach {how vars} {info {} info {feature} item {}} {
    test muxvoice-a-voice-channel-marked-clear-never-publishes-unencrypted-$how-[llength $vars] \
        {since 1.5.0-beta1: a voice channel whose item or disco#info carries the clear mark (https://ns.another.im/mux/clear/0) and whose voice#e2ee is none: refused no-e2ee, with -allow_downgrade too, no <join/> sent and no SFU dialled; also once the mark is gone; its chat is an encrypted channel; a call with frame encryption is joined} \
        {*}$vc_env -body {
            set mark https://ns.another.im/mux/clear/0
            set ::E2EE none
            if {$how eq "item"} {
                c mux LearnItem $ROOM [dict create jid $VC name x kind voice position 1 category "" requires [list $mark] \
                    encryption omemo autojoin 0 node ""]
            } else {
                set plain [dict get $::handlers info]
                on info [list apply {{plain mark vars iq p} {
                    lassign [{*}$plain $iq $p] kind q
                    if {$kind ne "result"} { return [list $kind $q] }
                    set kids [lmap n [dict get $q children] {
                        if {[llength $vars] || [dict get $n tag] ne "x"
                                || [lindex [xsearch $n field value -gather body] 0] ne "https://ns.another.im/mux/0#channel"} {
                            set n
                        } else {
                            form https://ns.another.im/mux/0#channel [list kind voice room $::ROOM requires $mark]
                        }
                    }]
                    if {[llength $vars]} { lappend kids [j feature -var $mark] }
                    ok [dict replace $q children $kids]
                }} $plain $mark $vars]
            }
            set r {}
            foreach extra {{} {-allow_downgrade 1}} {
                set ::_emitted {}
                c groupcall join -jid $VC {*}$extra
                pump
                lappend r [warn_codes] [nasked join] [llength $::vc::ws::Conns] [c groupcall in_call -jid $VC]
            }
            if {$how ne "item"} { on info $plain }
            vc_relearn
            c groupcall join -jid $VC -allow_downgrade 1
            pump
            lappend r [nasked join] [c mux EncryptionOf $VC] [c mux IsClearChannel $VC] [c mux VoiceSealed $VC]
            pk_setup
            vc_relearn
            c groupcall join -jid $VC
            pump
            lappend r [nasked join]
        } -result {{{no-e2ee {}}} 0 0 0 {{no-e2ee {}}} 0 0 0 0 omemo 0 1 1}
}

test muxvoice-a-channel-that-turns-to-none-in-a-call-never-takes-it-into-the-clear \
    {since 1.5.0: the channel says none, and carries the clear mark, while we are in its encrypted call: the call goes on as encrypted as it was joined (its <State> says pairwise, our key goes on); the SFU then asking for a full rejoin, whose <join/> answers none, ends it: <Warning> no-e2ee and <Left>, no SFU dialled again, no pc made} \
    {*}$vc_env -body {
        joined
        set ::E2EE none
        c muxvoice AskInfo $VC [list apply {{args} {}}]
        c mux LearnItem $ROOM [dict create jid $VC name x kind voice position 1 category "" \
            requires https://ns.another.im/mux/clear/0 encryption omemo autojoin 0 node ""]
        pump
        set st [lindex [c groupcall get -jid $VC] 0]
        set r [list [c groupcall in_call -jid $VC] [dict get $st phase] [dict get $st e2ee] [dict get $st keys mode]]
        set ::_emitted {}
        set ws [llength $::vc::ws::Conns]
        set pcs [llength [mockmedia::calls CreatePeer]]
        ::vc::sfu [dict create type Leave action RECONNECT]
        pump
        lappend r [nasked join] [warn_codes] [llength [emitted <Left>]] [c groupcall in_call -jid $VC] \
            [expr {[llength $::vc::ws::Conns] - $ws}] [expr {[llength [mockmedia::calls CreatePeer]] - $pcs}]
    } -result {1 live pairwise pairwise 2 {{no-e2ee {}}} 1 0 0 0}

test muxvoice-a-downgrade-the-user-confirms-joins-and-pins-the-weaker-mode \
    {groupcall join -allow_downgrade 1 on a channel pinned megolm that now says pairwise: joined encrypted as the user chose, and pairwise the pin; a later plain join is not refused} \
    {*}$vc_env -body {
        c muxvoice Pin $VC megolm
        set before [dict get [pin_row $VC] mode]
        c groupcall join -jid $VC -allow_downgrade 1
        pump
        ::vc::sfu [dict create type Joined sid PA-me identity $::ME ice_servers {} participants {}]
        set r [list $before [warn_codes] [nasked join] [c groupcall in_call -jid $VC] [c muxvoice PinOf $VC] [dict get [pin_row $VC] mode]]
        c groupcall leave -jid $VC
        pump
        set ::_emitted {}
        c groupcall join -jid $VC
        pump
        lappend r [warn_codes] [nasked join]
    } -result {megolm {} 1 1 pairwise pairwise {} 2}

test muxvoice-a-beta-mls-pin-reads-as-pairwise \
    {a 1.3 beta's stored pin `mls` (MLS is not in 1.3) is pairwise from the next start, written back so; a pairwise join is not refused, a clear one is a downgrade} \
    {*}$vc_env -body {
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] muxvoice pin:$VC \
            [dict create mode mls room $ROOM]]]
        set mv [tacky_muxvoice %AUTO% -client c]
        set r [list [$mv PinOf $VC] [dict get [pin_row $VC] mode]]
        $mv destroy
        # A client has one of them: the second took the first's answers along.
        c ask answer groupWay muxvoice {::c.muxvoice AskGroupWay}
        c muxvoice Pin $VC pairwise
        pk_setup
        c groupcall join -jid $VC
        pump
        lappend r [warn_codes] [nasked join]
        vk_cleanup
        set r
    } -result {pairwise pairwise {} 1}

test muxvoice-the-pin-goes-with-the-channel-and-the-room \
    {a removed channel's pin goes (another channel's stays); leaving the room drops its channels' pins; a room destroyed too} \
    {*}$vc_env -body {
        c muxvoice Pin $VC pairwise
        c muxvoice Pin $VC2 pairwise
        c bus publish mux:<ChannelsChanged> -room $ROOM -changed {} -removed [list $VC]
        pump
        set r [list [c muxvoice PinOf $VC] [pin_row $VC] [c muxvoice PinOf $VC2]]
        c bus publish mux:<Left> -acc user@test.example.com -room $ROOM
        pump
        lappend r [c muxvoice PinOf $VC2] [pin_row $VC2]
        c muxvoice Pin $VC pairwise
        c bus publish mux:<RoomChanged> -room $ROOM -gone 1
        pump
        lappend r [c muxvoice PinOf $VC]
    } -result {none {} pairwise none {} none}

# -- a track added mid-call whose encryption is refused (since 1.3.0-rc7) -----------
#
# The camera, the screen or its sound added to an encrypted call under way, their
# send-side bind refused: that track alone stays out, the call goes on.
proc vt_bind_fails {track} {
    stub_e2ee_verb bind [string map [list @T@ $track] {
        if {[lindex $args 2] eq "@T@"} { error "setFrameTransform: sender not found" }
    }]
}
proc vt_state {} { lindex [c groupcall get -jid $::VC] 0 }
proc vt_warns {} {
    lmap w [emitted <Warning>] { list [dict getdef $w -code ""] [dict getdef $w -track ""] }
}

test muxvoice-the-camera-goes-as-simulcast-layers-where-the-backend-sends-them \
    {since 1.3.0-rc9: on a backend with the capability simulcast a video join adds the camera's track with -layers 2 (the microphone's without) and announces the camera with -layers 2 and the top layer's size; without the capability, no -layers anywhere} \
    {*}$vc_env -body {
        set r {}
        foreach sim {1 0} {
            mockmedia::reset
            mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1 simulcast $sim]
            ::tacky::media open mock
            vk_setup
            set tracks [llength [::vc::lk::calls session add_track]]
            joined {} 1
            pump
            set added {}
            foreach c [mockmedia::calls AddTrack] {
                dict set added [lindex $c 1] [dict getdef [lrange $c 2 end] -layers ""]
            }
            set cam {}
            foreach c [lrange [::vc::lk::calls session add_track] $tracks end] {
                set o [lrange $c 1 end]
                if {[dict get $o -cid] eq "video"} {
                    set cam [lmap k {-layers -width -height} { dict getdef $o $k "" }]
                }
            }
            lappend r $added $cam
            c groupcall leave -jid $VC
            pump
            vk_cleanup
        }
        set r
    } -result {{audio {} video 2} {2 640 480} {audio {} video {}} {{} {} {}}}

test muxvoice-a-camera-whose-encryption-is-refused-mid-call-stays-off \
    {set_video -on 1 in a pairwise call joined without video, the camera's bind refused: <Warning> e2ee-track camera, no <Left>, no offer, nothing announced, its line taken off, camera off, still in the call} \
    {*}$vc_env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        vk_setup
        joined
        set offers [llength [mockmedia::calls SetLocalDescription]]
        set tracks [llength [::vc::lk::calls session add_track]]
        vt_bind_fails video
        try {
            c groupcall set_video -jid $VC -on 1
            pump
        } finally {
            restore_e2ee_verb bind
        }
        set r [list [vt_warns] [llength [emitted <Left>]] \
            [expr {[llength [mockmedia::calls SetLocalDescription]] - $offers}] \
            [expr {[llength [::vc::lk::calls session add_track]] - $tracks}] \
            [lmap c [mockmedia::calls RemoveTrack] { lindex $c 1 }] [dict get [vt_state] camera] \
            [c groupcall in_call -jid $VC]]
        vk_cleanup
        set r
    } -result {{{e2ee-track camera}} 0 0 0 video 0 1}

test muxvoice-a-screen-whose-encryption-is-refused-mid-call-is-not-shared \
    {set_screen_share -enabled 1 in a pairwise call, the screen's bind refused: <Warning> e2ee-track screen, <ScreenShare> off for us, no offer, nothing announced, its line taken off, the call goes on} \
    {*}$vc_env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        vk_setup
        joined
        set offers [llength [mockmedia::calls SetLocalDescription]]
        set tracks [llength [::vc::lk::calls session add_track]]
        vt_bind_fails screen
        try {
            c groupcall set_screen_share -jid $VC -enabled 1
            pump
        } finally {
            restore_e2ee_verb bind
        }
        set r [list [vt_warns] [llength [emitted <Left>]] \
            [expr {[llength [mockmedia::calls SetLocalDescription]] - $offers}] \
            [expr {[llength [::vc::lk::calls session add_track]] - $tracks}] \
            [lmap c [mockmedia::calls RemoveTrack] { lindex $c 1 }] \
            [lmap e [emitted <ScreenShare>] { dict get $e -enabled }] [dict get [vt_state] screen] \
            [c groupcall in_call -jid $VC]]
        vk_cleanup
        set r
    } -result {{{e2ee-track screen}} 0 0 0 screen 0 0 1}

test muxvoice-a-screens-sound-whose-encryption-is-refused-is-left-out \
    {set_screen_share -enabled 1 -audio 1, only the sound's bind refused: the picture announced and offered, the sound never announced, <Warning> e2ee-track screen_audio, the call goes on} \
    {*}$vc_env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        vk_setup
        joined
        set offers [llength [mockmedia::calls SetLocalDescription]]
        set tracks [llength [::vc::lk::calls session add_track]]
        vt_bind_fails screen_audio
        try {
            c groupcall set_screen_share -jid $VC -enabled 1 -audio 1
            pump
        } finally {
            restore_e2ee_verb bind
        }
        set r [list [vt_warns] [llength [emitted <Left>]] \
            [expr {[llength [mockmedia::calls SetLocalDescription]] - $offers}] \
            [lmap c [lrange [::vc::lk::calls session add_track] $tracks end] { dict get [lrange $c 1 end] -cid }] \
            [lmap e [emitted <ScreenShare>] { dict get $e -enabled }] [c groupcall in_call -jid $VC]]
        vk_cleanup
        set r
    } -result {{{e2ee-track screen_audio}} 0 1 screen 1 1}

test muxvoice-a-refused-track-a-backend-keeps-holds-back-later-offers \
    {a backend that keeps its tracks (removeTrack refused): the camera refused mid-call is turned off and held back; a screen share asked then is refused in words (no track added, no offer), the call goes on} \
    {*}$vc_env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        mockmedia::fail RemoveTrack "removeTrack: this backend keeps a pc's tracks"
        vk_setup
        joined
        vt_bind_fails video
        try {
            c groupcall set_video -jid $VC -on 1
            pump
        } finally {
            restore_e2ee_verb bind
        }
        set offers [llength [mockmedia::calls SetLocalDescription]]
        set added [llength [mockmedia::calls AddTrack]]
        set bad [catch {c groupcall set_screen_share -jid $VC -enabled 1} err]
        pump
        set r [list [vt_warns] [lindex [mockmedia::calls SetVideoEnabled] end] $bad [string match "*could not encrypt*" $err] \
            [expr {[llength [mockmedia::calls AddTrack]] - $added}] \
            [expr {[llength [mockmedia::calls SetLocalDescription]] - $offers}] [c groupcall in_call -jid $VC]]
        vk_cleanup
        string map [list [c muxvoice Pc $VC pub] PUB] $r
    } -result {{{e2ee-track camera}} {PUB -on 0} 1 1 0 0 1}

cleanupTests

# -- a join given up before its answer (since 1.5.0-rc1) ------------------------------

# A join of ours whose answer waits in ::held (each {iq answer}, answer_held
# hands out the next), with ::ITEMS as the occupancy.
proc hold_joins {{items {occ-bob bob}}} {
    set ::ITEMS $items
    set ::held {}
    on join {apply {{iq p} { lappend ::held $iq; return hold }}}
}
proc answer_held {{answer {}}} {
    set ::held [lassign $::held iq]
    if {![llength $answer]} {
        set answer [ok [j join -ns $::NS -url $::URL -token JWT-V -identity $::ME \
            -expires 2026-11-22T10:10:00Z -e2ee $::E2EE]]
    }
    Reply $iq $answer
    pump
}
proc notify_item {node} {
    c.conn feed [j message -from $::VC -to user@test.example.com/res -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event { j items -node $::NODE { j #as-is $node } }
    }]
    pump
}
# The <leave/>s sent, the sockets dialled, the call here, <Left>s.
proc given_up {} {
    list [lmap i [dict getdef $::seen leave {}] { xsearch $i -get @to }] [llength $::vc::ws::Conns] \
        [c groupcall in_call -jid $::VC] [llength [emitted <Left>]]
}

test muxvoice-a-join-given-up-is-given-back-once-answered \
    {the user leaves before the <join/> is answered: <Left> at once and no <leave/> yet (it would overtake the token); the answer starts no call and brings one <leave/>; a refusal brings none} \
    {*}$vc_env -body {
        set out {}
        foreach answer {{} {error not-allowed}} {
            set ::seen {}
            hold_joins
            c groupcall join -jid $VC
            pump
            c groupcall leave -jid $VC
            pump
            lappend out [given_up]
            answer_held $answer
            lappend out [given_up]
        }
        set out
    } -result [list {{} 0 0 1} [list $VC 0 0 1] {{} 0 0 2} {{} 0 0 2}]

test muxvoice-a-join-given-up-before-it-is-sent-sends-nothing \
    {the user leaves while the channel's disco#info is still asked: no <join/> and no <leave/>} \
    {*}$vc_env -body {
        hold_joins
        c groupcall join -jid $VC
        c groupcall leave -jid $VC
        pump
        list [nasked join] [given_up]
    } -result {0 {{} 0 0 1}}

test muxvoice-a-join-tried-again-keeps-its-place \
    {given up and joined again before the first answer: that answer sends no <leave/> and starts nothing, the second one the call; refused instead, or given up too, one <leave/> gives the first's place back} \
    {*}$vc_env -body {
        set out {}
        foreach how {taken refused dropped} {
            set ::seen {}
            hold_joins
            set ::vc::ws::Conns {}
            c groupcall join -jid $VC
            pump
            c groupcall leave -jid $VC
            c groupcall join -jid $VC
            pump
            answer_held
            lappend out $how [lrange [given_up] 0 2]
            if {$how eq "dropped"} { c groupcall leave -jid $VC }
            answer_held [expr {$how eq "taken" ? {} : {error resource-constraint}}]
            lappend out [lrange [given_up] 0 2]
            catch {c groupcall leave -jid $VC}
            pump
        }
        set out
    } -result [list taken {{} 0 0} {{} 1 1} refused {{} 0 0} [list $VC 0 0] dropped {{} 0 0} [list $VC 0 0]]

test muxvoice-a-join-tried-again-and-never-sent-gives-the-first-back \
    {given up, tried again, the first answered meanwhile; the second never gets to its <join/>: the channel's disco#info is refused, or the user gives up while it is asked. One <leave/> for the first} \
    {*}$vc_env -body {
        set out {}
        foreach how {refused dropped} {
            set ::seen {}
            hold_joins
            set info [dict get $::handlers info]
            c groupcall join -jid $VC
            pump
            c groupcall leave -jid $VC
            # (a channel last known as unencrypted is asked again)
            set ::E2EE none
            vc_relearn
            set ::E2EE pairwise
            on info {apply {{iq p} { set ::infoIq $iq; return hold }}}
            c groupcall join -jid $VC
            pump
            answer_held
            lappend out $how [nasked join] [lindex [given_up] 0]
            if {$how eq "refused"} { Reply $::infoIq {error service-unavailable} } else { c groupcall leave -jid $VC }
            pump
            lappend out [lindex [given_up] 0]
            on info $info
        }
        set out
    } -result [list refused 1 {} $VC dropped 1 {} $VC]

test muxvoice-a-given-up-join-leaves-another-devices-place \
    {our member is in the call by another device (its item has another call key, or none): the given-up join's answer sends no <leave/>; with an item of our own key it does} \
    {*}$vc_env -body {
        set out {}
        foreach whose {none other ours} {
            set ::seen {}
            hold_joins
            c groupcall join -jid $VC
            pump
            if {$whose ne "none"} {
                set pub [expr {$whose eq "ours" ? [binary decode base64 [xsearch [Payload [asked join]] key -get @pub]]
                    : [lindex [::tacky::crypto::generate_keypair] 1]}]
                notify_item [pk_item $ME me $pub]
            } else {
                notify_item [item $ME me]
            }
            c groupcall leave -jid $VC
            answer_held
            lappend out $whose [lindex [given_up] 0]
        }
        set out
    } -result [list none {} other {} ours $VC]

test muxvoice-answering-a-call-gives-up-a-join-still-asked \
    {calls accept while the voice channel's disco#info or our <join/> is not answered yet: <Left> with the reason, the answer opens nothing, and a token given meanwhile is given back (issue #164)} \
    {*}$vc_env -body {
        set out {}
        foreach at {info join} {
            set ::seen {}
            hold_joins
            set info [dict get $::handlers info]
            if {$at eq "info"} { on info {apply {{iq p} { set ::infoIq $iq; return hold }}} }
            c groupcall start -chat $VC
            pump
            ring_in v3-$at
            c calls accept -sid v3-$at
            pump
            if {$at eq "info"} { on info $info; Reply $::infoIq {error service-unavailable}; pump }
            if {[llength $::held]} { answer_held }
            lappend out $at [given_up] [proceed_sent v3-$at] [dict get [lindex [emitted <Left>] end] -reason]
            c calls hangup -sid v3-$at
        }
        set out
    } -result [list info {{} 0 0 1} 1 {another call was answered} \
        join [list $VC 0 0 2] 1 {another call was answered}]

test muxvoice-a-given-up-join-of-a-room-we-left-sends-nothing \
    {given up, then the room is left before the answer: no <leave/>} \
    {*}$vc_env -body {
        hold_joins
        c groupcall join -jid $VC
        pump
        c groupcall leave -jid $VC
        c mux destroy -room $ROOM {*}[mcmd]
        pump
        answer_held
        given_up
    } -result {{} 0 0 1}

# -- a Megolm channel's call: a MatrixRTC session (mux-voice-0 §9.2) -------------
#
# The key transport is the matrix module's (megolm-0's device, the
# supervisor's matrix.tcl); stubbed here: ResolveDevice answers from
# ::mg(devs) (full JID -> {mxid device trust}, absent: no published
# device), SendCallKey records {DEVS ROOM CONTENT}, RoomIdOf names
# ::mg(room). The key policy is stubbed too (::tacky::livekit policy):
# each membership answers what ::mg(policy) makes of the members told.

proc mg_item {occ nick full} {
    j item -id $occ {
        j participant -ns $::NS -nick $nick -since 2026-11-22T10:00:00Z \
                {*}[expr {$full eq "" ? {} : [list -jid $full]}] {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        }
    }
}

proc mg_setup {} {
    set ::vk(sent) {}
    set ::vk(e2ee) {}
    set ::vk(left) {}
    set ::E2EE megolm
    set ::mg(room) {!abc:mux.test.example.com}
    set ::mg(sent) {}
    set ::mg(members) {}
    set ::mg(asked) {}
    set ::mg(devs) [dict create bob@test.example.com/phone {mxid @bob:test.example.com device BOBDEV trust verified}]
    set ::mg(eds) [dict create @bob:test.example.com/BOBDEV BOBED @carol:test.example.com/CARDEV CARED \
        @dave:test.example.com/DAVEDEV DAVEED @bob:test.example.com/OTHERDEV OTHERED]
    set ::mg(roomasked) {}
    set ::mg(items) [list $::ME me user@test.example.com/res occ-bob bob bob@test.example.com/phone]
    on join {apply {{iq p} {
        set ::mg(joinkey) [llength [xsearch $p key]]
        ok [j join -ns $::NS -url $::URL -token JWT-V -identity $::ME \
            -expires 2026-11-22T10:10:00Z -e2ee megolm]
    }}}
    on pubsub:items {apply {{iq p} {
        ok [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::NODE { foreach {o n f} $::mg(items) { j #as-is [mg_item $o $n $f] } }
        }]
    }}}
}
proc mg_cleanup {} { unset -nocomplain ::mg; vk_cleanup }
proc mg_resolve {} { set l $::mg(late); unset ::mg(late); foreach c $l { {*}$c } }

tacky::type::method tacky_matrix RoomIdOf {chat} {
    # A channel's room is asked as a room's chat (room?join): the form
    # that never depends on what the mux module has learnt (a bare JID it
    # does not know as a channel is a 1:1 chat's).
    if {![string match {*\?join} $chat]} { error "RoomIdOf of $chat: not a room's chat" }
    lappend ::mg(roomasked) $chat
    return $::mg(room)
}
# The devices the matrix module holds of MXID, from ::mg(eds) (MXID/DEVICE
# -> its Ed25519 key): what a held key's identity is checked against.
tacky::type::method tacky_matrix devices {args} {
    set m [dict get $args -mxid]
    set out {}
    dict for {k ed} [dict getdef [array get ::mg] eds {}] {
        lassign [split $k /] km kd
        if {$km eq $m} { lappend out [dict create mxid $m device_id $kd ed25519 $ed trust unverified gone 0] }
    }
    return $out
}
tacky::type::method tacky_matrix ResolveDevice {full command} {
    lappend ::mg(asked) $full
    # ::mg(late): the answers wait until the case lets them go (mg_resolve).
    if {[info exists ::mg(late)]} { lappend ::mg(late) [list {*}$command [dict getdef $::mg(devs) $full {}]]; return }
    after 0 [list {*}$command [dict getdef $::mg(devs) $full {}]]
}
tacky::type::method tacky_matrix SendCallKey {devs room content command} {
    # DEVS flat, {mxid device ..}, as matrix SendOlm reads it.
    if {[llength $devs] % 2} { error "SendCallKey: DEVS is {mxid device ..}, not $devs" }
    lappend ::mg(sent) [list $devs $room $content]
    # As matrix SendOlm answers: the devices unreached, then those refused.
    after 0 [list {*}$command {} {}]
}
# ::mg(shut): the users whose identity changed.
tacky::type::method tacky_matrix CallKeyGoes {mxid dev} { expr {$mxid ni [dict getdef [array get ::mg] shut {}]} }
tacky::type::method tacky_matrix OwnMxid {} { return @user:test.example.com }
tacky::type::method tacky_matrix OwnDevice {} { return USERDEV }

# The policy stub while ::mg exists: a first membership with members makes
# key 0, sends it to them and uses it; a later one sends key 0 to those new
# to it, and one with a member gone makes key 1 for those left.
rename ::tacky::livekit::policy ::vc::lk::policy0
proc ::tacky::livekit::policy {sub args} {
    if {[info exists ::mg] && $sub eq "new"} { lappend ::vc::lk::Log [list policy new {*}$args]; return lkpolicy1 }
    if {![info exists ::mg] || $sub ne "membership"} { return [::vc::lk::policy0 $sub {*}$args] }
    lappend ::vc::lk::Log [list policy $sub {*}$args]
    lassign $args h now who
    set was $::mg(members)
    set ::mg(members) $who
    set new [lmap w $who { expr {$w in $was ? [continue] : $w} }]
    set gone [lmap w $was { expr {$w in $who ? [continue] : $w} }]
    if {![info exists ::mg(index)]} {
        set ::mg(index) 0
        return [list [dict create type new_key index 0] [dict create type send index 0 to $who] \
            [dict create type use index 0]]
    }
    if {[llength $gone]} {
        incr ::mg(index)
        return [list [dict create type new_key index $::mg(index)] \
            [dict create type send index $::mg(index) to $who] [dict create type use index $::mg(index)]]
    }
    if {[llength $new]} { return [list [dict create type send index $::mg(index) to $new]] }
    return {}
}

# A key of Bob's as the matrix module hands it over (OnCallKey).
proc mg_key {index key {dev BOBDEV} {mxid @bob:test.example.com} {room ""}} {
    if {$room eq ""} { set room $::mg(room) }
    set J ::tacky::xmpp::matrix
    set k [${J}::jobj index [${J}::jint $index] key [${J}::jstr [string map {+ - / _} [string trimright [binary encode base64 $key] =]]]]
    set c [${J}::jobj keys [${J}::jarr $k] device_id [${J}::jstr $dev] room_id [${J}::jstr $room] \
        member [${J}::jobj id [${J}::jstr occ-bob] user_id [${J}::jstr $mxid] device_id [${J}::jstr $dev]] \
        call_id [${J}::jstr ""] sent_ts [${J}::jint 1]]
    c muxvoice OnCallKey $room $mxid $dev $c
}

test muxvoice-a-megolm-item-names-its-full-jid \
    {fulljid reads <participant jid/> as a full JID; a bare JID, none or a malformed one is ""} \
    -body {
        list [::tacky::muxvoice::fulljid [mg_item o n bob@x.example/phone]] \
            [::tacky::muxvoice::fulljid [mg_item o n bob@x.example]] [::tacky::muxvoice::fulljid [mg_item o n ""]]
    } -result {bob@x.example/phone {} {}}

test muxvoice-a-megolm-call-sends-our-key-over-olm-to-the-occupancys-devices \
    {a megolm channel: <join/> carries no key; at the JoinResponse our cryptor opens and the key policy is told bob's device (his item's full JID resolved): key 0 set, taken, and sent once through matrix SendCallKey to @bob BOBDEV in the channel's room, as io.element.call.encryption_keys naming our device, user and occupant id; nothing goes to the channel; the state says megolm, partial, bob missing, his device verified, authenticated} \
    {*}$vc_env -body {
        mg_setup
        joined
        pump
        set st [lindex [c groupcall get -jid $VC] 0]
        set keys [dict get $st keys]
        set s [lindex $::mg(sent) 0]
        set J ::tacky::xmpp::matrix
        set c [lindex $s 2]
        set r [list $::mg(joinkey) [dict get $st e2ee] [lsearch -all -inline -index 0 $::vk(e2ee) use_key] \
            [llength $::mg(sent)] [lindex $s 0] [lindex $s 1] [${J}::jval $c room_id] [${J}::jval $c device_id] \
            [${J}::jval $c member user_id] [${J}::jval $c member id] \
            [string length [binary decode base64 [string map {- + _ /} [${J}::jval $c keys key]]=]] \
            [nasked keys] [dict get $keys mode] [dict get $keys state] [dict get $keys missing] \
            [dict get $keys authenticated] [lmap d [dict get $keys megolm] { list [dict get $d occupant_id] [dict get $d user_id] [dict get $d device_id] [dict get $d trust] [dict get $d state] }] \
            [dict exists $keys sas] $::mg(members)]
        mg_cleanup
        set r
    } -result [list 0 megolm [list [list use_key $ME 0]] 1 {@bob:test.example.com BOBDEV} {!abc:mux.test.example.com} \
        {!abc:mux.test.example.com} USERDEV @user:test.example.com $ME 32 0 megolm partial occ-bob 1 \
        {{occ-bob @bob:test.example.com BOBDEV verified ok}} 0 {occ-bob|@bob:test.example.com|BOBDEV}]

test muxvoice-a-megolm-key-is-taken-only-from-the-device-the-occupancy-names \
    {OnCallKey of bob's device for our call's room sets his key under his occupant id (the call ready); one from another device of his, another user, a device claiming another id in its content, or another room is dropped (another room: not ours, 0)} \
    {*}$vc_env -body {
        mg_setup
        joined
        pump
        set k [string repeat k 32]
        set a [mg_key 0 $k OTHERDEV]
        set b [mg_key 0 $k BOBDEV @eve:test.example.com]
        set c0 [mg_key 0 $k BOBDEV @bob:test.example.com {!other:x}]
        set before [expr {[list set_key occ-bob 0] in $::vk(e2ee)}]
        set ok [mg_key 0 $k]
        set st [lindex [c groupcall get -jid $VC] 0]
        set r [list $a $b $c0 $before $ok [expr {[list set_key occ-bob 0] in $::vk(e2ee)}] [dict get $st keys state]]
        mg_cleanup
        set r
    } -result {1 1 0 0 1 1 ready}

test muxvoice-a-megolm-key-that-comes-before-its-device-is-resolved-is-held \
    {bob's key arrives while his item's device is still being asked of the matrix module: it is kept and taken once he resolves to that very device; one held from a device he does not resolve to is never taken} \
    {*}$vc_env -body {
        mg_setup
        set ::mg(late) {}
        joined
        pump
        set k [string repeat k 32]
        set early [mg_key 0 $k]
        set other [mg_key 0 [string repeat x 32] OTHERDEV]
        set before [expr {[list set_key occ-bob 0] in $::vk(e2ee)}]
        mg_resolve
        pump
        set st [lindex [c groupcall get -jid $VC] 0]
        set r [list $early $other $before [expr {[list set_key occ-bob 0] in $::vk(e2ee)}] \
            [llength [lsearch -all -inline -index 1 $::vk(e2ee) occ-bob]] [dict get $st keys state]]
        mg_cleanup
        set r
    } -result {1 1 0 1 1 ready}

test muxvoice-a-megolm-newcomers-key-before-its-item-is-held-then-taken \
    {carol's key comes over Olm before the occupancy names her, with bob already in the call: held (not dropped); her item then arrives, she resolves to CARDEV, and the held key is set under her occupant id, so she is heard} \
    {*}$vc_env -body {
        mg_setup
        dict set ::mg(devs) carol@test.example.com/laptop {mxid @carol:test.example.com device CARDEV trust unverified}
        joined
        pump
        set k [string repeat c 32]
        set r0 [mg_key 0 $k CARDEV @carol:test.example.com]
        set held [llength [dict getdef [set [lindex [c muxvoice info vars HeldKeys] 0]] $VC {}]]
        set before [expr {[list set_key occ-carol 0] in $::vk(e2ee)}]
        notify $VC {}
        c.conn feed [j message -from $VC -to user@test.example.com/res -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NODE { j #as-is [mg_item occ-carol carol carol@test.example.com/laptop] }
            }
        }]
        pump
        set after [expr {[list set_key occ-carol 0] in $::vk(e2ee)}]
        set left [llength [dict getdef [set [lindex [c muxvoice info vars HeldKeys] 0]] $VC {}]]
        mg_cleanup
        list $r0 $held $before $after $left
    } -result {1 1 0 1 0}

test muxvoice-a-megolm-key-of-a-device-never-named-expires-unused \
    {dave's key comes while nobody is dave in the call: held; past MG_HELD_MS it is dropped (PruneHeld), and an item naming dave afterwards takes nothing of it} \
    {*}$vc_env -body {
        mg_setup
        dict set ::mg(devs) dave@test.example.com/pc {mxid @dave:test.example.com device DAVEDEV trust unverified}
        joined
        pump
        mg_key 0 [string repeat d 32] DAVEDEV @dave:test.example.com
        set held [llength [dict getdef [set [lindex [c muxvoice info vars HeldKeys] 0]] $VC {}]]
        tacky::clock shift [expr {$::tacky::xmpp::client::muxvoice::MG_HELD_MS + 1000}]
        c muxvoice PruneHeld $VC
        set left [llength [dict getdef [set [lindex [c muxvoice info vars HeldKeys] 0]] $VC {}]]
        c.conn feed [j message -from $VC -to user@test.example.com/res -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NODE { j #as-is [mg_item occ-dave dave dave@test.example.com/pc] }
            }
        }]
        pump
        tacky::clock shift [expr {-($::tacky::xmpp::client::muxvoice::MG_HELD_MS + 1000)}]
        set used [expr {[lsearch -index 1 $::vk(e2ee) occ-dave] >= 0}]
        mg_cleanup
        list $held $left $used
    } -result {1 0 0}

test muxvoice-a-megolm-held-key-whose-identity-changed-is-refused \
    {bob's key is held while his device is asked; before the answer the matrix module's Ed25519 key of BOBDEV changes: the occupancy names BOBDEV, but the held key's Olm sender was another identity, so it is refused, not set} \
    {*}$vc_env -body {
        mg_setup
        set ::mg(late) {}
        joined
        pump
        mg_key 0 [string repeat k 32]
        dict set ::mg(eds) @bob:test.example.com/BOBDEV NEWBOBED
        mg_resolve
        pump
        set r [list [expr {[lsearch -index 1 $::vk(e2ee) occ-bob] >= 0}] \
            [llength [dict getdef [set [lindex [c muxvoice info vars HeldKeys] 0]] $VC {}]]]
        mg_cleanup
        set r
    } -result {0 0}

test muxvoice-a-megolm-call-holds-at-most-MG_HELD_MAX-keys \
    {twenty keys from devices nobody in the call is: MG_HELD_MAX (16) are held, the newest; the four oldest are gone} \
    {*}$vc_env -body {
        mg_setup
        joined
        pump
        for {set i 0} {$i < 20} {incr i} {
            mg_key $i [string repeat [format %c [expr {65 + $i}]] 32] DEV$i @x$i:test.example.com
        }
        set held [dict getdef [set [lindex [c muxvoice info vars HeldKeys] 0]] $VC {}]
        mg_cleanup
        list [llength $held] [lindex $held 0 2] [lindex $held end 2]
    } -result {16 DEV4 DEV19}

test muxvoice-a-megolm-channel's-room-is-asked-as-a-room's-chat \
    {the call's Megolm room id is asked of the matrix module as the channel's room?join chat (the form that holds whether or not the mux module has learnt the channel): RoomIdOf of lounge?join, and the call's keys name that room} \
    {*}$vc_env -body {
        mg_setup
        joined
        pump
        set c [lindex [lindex $::mg(sent) 0] 2]
        set r [list [lsort -unique $::mg(roomasked)] [::tacky::xmpp::matrix::jval $c room_id]]
        mg_cleanup
        set r
    } -result [list $::VC?join {!abc:mux.test.example.com}]

test muxvoice-a-megolm-participant-that-is-no-published-device-gets-no-key \
    {carol's item names a full JID that ResolveDevice says is no device of hers: she is told to the policy never, no key goes to her and hers is dropped; her row says state none; a blocked device is left out the same way; the call is not authenticated} \
    {*}$vc_env -body {
        mg_setup
        lappend ::mg(items) occ-carol carol carol@test.example.com/laptop occ-dan dan dan@test.example.com/pc
        dict set ::mg(devs) dan@test.example.com/pc {mxid @dan:test.example.com device DANDEV trust blocked}
        joined
        pump
        set keys [dict get [lindex [c groupcall get -jid $VC] 0] keys]
        set r [list [lsort $::mg(asked)] $::mg(members) [lmap s $::mg(sent) { lindex $s 0 }] \
            [mg_key 0 [string repeat c 32] DANDEV @dan:test.example.com] [expr {[list set_key occ-dan 0] in $::vk(e2ee)}] \
            [lmap d [dict get $keys megolm] { list [dict get $d occupant_id] [dict get $d state] [dict get $d trust] }] \
            [dict get $keys authenticated]]
        mg_cleanup
        set r
    } -result [list {bob@test.example.com/phone carol@test.example.com/laptop dan@test.example.com/pc} \
        {occ-bob|@bob:test.example.com|BOBDEV} {{@bob:test.example.com BOBDEV}} 1 0 \
        {{occ-bob ok verified} {occ-carol none {}} {occ-dan ok blocked}} 0]

test muxvoice-a-megolm-newcomer-gets-our-key-and-a-leaver-rotates \
    {carol's item (a published device) arriving: the policy is told her and our key 0 goes to her alone; her retraction: the policy is told she left and makes key 1, sent to bob alone and taken; an unverified device makes the call unauthenticated} \
    {*}$vc_env -body {
        mg_setup
        dict set ::mg(devs) carol@test.example.com/laptop {mxid @carol:test.example.com device CARDEV trust unverified}
        joined
        pump
        set n0 [llength $::mg(sent)]
        c.conn feed [j message -from $VC -to user@test.example.com/res -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NODE { j #as-is [mg_item occ-carol carol carol@test.example.com/laptop] }
            }
        }]
        pump
        set toCarol [lrange $::mg(sent) $n0 end]
        set auth [dict get [dict get [lindex [c groupcall get -jid $VC] 0] keys] authenticated]
        set n1 [llength $::mg(sent)]
        notify $VC {} occ-carol
        set last [lrange $::mg(sent) $n1 end]
        set J ::tacky::xmpp::matrix
        set r [list [lmap s $toCarol { lindex $s 0 }] [lmap s $toCarol { ${J}::jval [lindex $s 2] keys index }] \
            $auth [lmap s $last { lindex $s 0 }] [lmap s $last { ${J}::jval [lindex $s 2] keys index }] \
            [lsearch -all -inline -index 0 $::vk(e2ee) use_key]]
        mg_cleanup
        set r
    } -result [list {{@carol:test.example.com CARDEV}} 0 0 {{@bob:test.example.com BOBDEV}} 1 [list [list use_key $ME 0] [list use_key $ME 1]]]

test muxvoice-a-megolm-participant-whose-identity-changes-gets-no-key \
    {bob has our key; the matrix module says his device is to have none any more (his identity changed, <KeyChanged>): a new key is made and sent to nobody; accepted (<Members> of the channel's chat), he is sent it} \
    {*}$vc_env -body {
        mg_setup
        joined
        pump
        set r [list [llength $::mg(sent)] $::mg(index)]
        set ::mg(shut) @bob:test.example.com
        c emit matrix <KeyChanged> -mxid @bob:test.example.com -device ""
        pump
        lappend r $::mg(members) $::mg(index) [lmap s [lrange $::mg(sent) 1 end] { lindex $s 0 }]
        set ::mg(shut) {}
        c emit matrix <Members> -jid $VC
        pump
        lappend r $::mg(members) $::mg(index) [lmap s [lrange $::mg(sent) 1 end] { lindex $s 0 }]
        mg_cleanup
        set r
    } -result {1 0 {} 1 {} occ-bob|@bob:test.example.com|BOBDEV 1 {{@bob:test.example.com BOBDEV}}}

test muxvoice-a-megolm-device-change-is-asked-again \
    {matrix <KeyChanged> for bob: his full JID is resolved again; now no published device, he is out of the policy (a rotation) and his row says none} \
    {*}$vc_env -body {
        mg_setup
        joined
        pump
        set ::mg(devs) {}
        c bus publish matrix:<KeyChanged> -mxid @bob:test.example.com -device BOBDEV
        pump
        set keys [dict get [lindex [c groupcall get -jid $VC] 0] keys]
        set r [list [llength $::mg(asked)] $::mg(members) [lmap d [dict get $keys megolm] { dict get $d state }]]
        mg_cleanup
        set r
    } -result {2 {} none}

test muxvoice-a-megolm-channel-without-olm-is-refused \
    {a megolm channel on a device whose matrix module names no room id (no Olm device) is refused no-e2ee before any <join/>; a megolm join pins megolm} \
    {*}$vc_env -body {
        mg_setup
        set ::mg(room) ""
        c groupcall join -jid $VC
        pump
        set w [dict get [lindex [emitted <Warning>] 0] -code]
        set n [nasked join]
        set ::mg(room) {!abc:mux.test.example.com}
        joined
        pump
        set r [list $w $n [c muxvoice PinOf $VC]]
        mg_cleanup
        set r
    } -result {no-e2ee 0 megolm}

test muxvoice-a-megolm-channel-turned-pairwise-is-a-downgrade \
    {a channel pinned megolm whose disco#info now says pairwise is refused e2ee-downgrade before any <join/>} \
    {*}$vc_env -body {
        c muxvoice Pin $VC megolm
        pk_setup
        c groupcall join -jid $VC
        pump
        set r [list [warn_codes] [nasked join]]
        vk_cleanup
        set r
    } -result {{{e2ee-downgrade megolm}} 0}

test muxvoice-groupcall-set-deafen-and-set-listen-are-muxvoices \
    {groupcall set_deafen and set_listen on a voice channel (since 1.3.0-rc11) are muxvoice set_deafen's and set_listen's: the deafen said in <state/> with the microphone, bob's sound off for us alone in listen_off} \
    {*}$vc_env -body {
        set ::ITEMS [list $::ME me occ-bob bob]
        joined [list [bob]]
        set n0 [llength [dict get $::seen state]]
        c groupcall set_deafen -jid $VC -enabled 1
        pump
        set v1 [dict get [lindex [c groupcall get -jid $VC] 0] voice]
        c groupcall set_deafen -jid $VC -enabled 0
        pump
        c groupcall set_listen -jid $VC -occupant_id occ-bob -enabled 0
        pump
        set off [dict get [lindex [c groupcall get -jid $VC] 0] listen_off]
        c groupcall set_listen -jid $VC -occupant_id occ-bob -enabled 1
        pump
        set states [lmap s [lrange [dict get $::seen state] $n0 end] { lmap c [dict getdef [Payload $s] children {}] { dict get $c tag } }]
        list $states [dict get $v1 self_deaf] $off [dict get [lindex [c groupcall get -jid $VC] 0] listen_off]
    } -result {{{self-mute self-deaf} {}} 1 occ-bob {}}
