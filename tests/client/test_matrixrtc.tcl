# MatrixRTC calls (tacky/xmpp/networks/matrix/matrixrtc.tcl, https://ns.another.im/matrix-rtc/0,
# docs/protocol/matrix-rtc-0.md): the membership model of both
# generations, the focus, the token, the ring, the keys and the groupcall
# verbs on a Matrix chat. On matrix_fixture.tcl's fake gateway (here also
# answering this extension's iqs: send, delayed, room-state, transports,
# openid) and scripted bob, with tacky::mockmedia for the media.
#
# The native parts are stubs, the seam the native lanes meet:
#   tacky::matrixrtc       session/cryptor/policy recording every call
#                          (::mxr::lk), feed answering the events a test
#                          queued, policy a minimal key policy
#   tacky::core::net::ws   connect recording its URL, the socket a command
#                          (::mxr::ws), its events driven by the test
#   tacky::media           mockmedia plus the frameTransform capability and
#                          setFrameTransform of media ABI 1.6
#   the JWT service        matrixrtc's HttpPost variable (::mxr::http)
# protocols: olm matrixrtc
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture
package require tacky::callshelpers
package require tacky::mockmedia
package require tacky::olm
package require tacky::xmpp::matrix

# ---- the native stubs -------------------------------------------------------------

namespace eval ::mxr {
    variable NS https://ns.another.im/matrix-rtc/0
    variable A org.matrix.msc3401.call.member
    variable FrameCap 1
}
namespace eval ::mxr::lk {
    variable Log {}
    variable Feed {}
    variable Out {}
    variable Seq 0
    variable Sent {}
    variable Started 0
    variable CrEvents {}
}
proc ::mxr::lk::reset {} {
    variable Log {}
    variable Feed {}
    variable Out {}
    variable Sent {}
    variable Started 0
    variable CrEvents {}
}
proc ::mxr::lk::calls {kind sub} {
    set out {}
    foreach e $::mxr::lk::Log {
        if {[lindex $e 0] eq $kind && [lindex $e 1] eq $sub} { lappend out [lrange $e 2 end] }
    }
    return $out
}

namespace eval ::tacky::matrixrtc {}
proc ::tacky::matrixrtc::session {sub args} {
    lappend ::mxr::lk::Log [list session $sub {*}$args]
    switch -- $sub {
        new { return lk[incr ::mxr::lk::Seq] }
        connect_url {
            lassign $args h base jwt
            set u "$base/rtc?access_token=$jwt&protocol=17"
            if {[dict getdef [lrange $args 3 end] -reconnect 0]} { append u "&reconnect=1" }
            return $u
        }
        feed { set e $::mxr::lk::Feed; set ::mxr::lk::Feed {}; return $e }
        out { set o $::mxr::lk::Out; set ::mxr::lk::Out {}; return $o }
        tick { return {} }
        offer {
            # The offer's id, as the native session answers it, where a
            # test counts them (OfferId).
            if {[info exists ::mxr::lk::OfferId]} { return [incr ::mxr::lk::OfferId] }
            return ""
        }
        default { return "" }
    }
}
proc ::tacky::matrixrtc::cryptor {sub args} {
    lappend ::mxr::lk::Log [list cryptor $sub {*}$args]
    switch -- $sub {
        new { return cr[incr ::mxr::lk::Seq] }
        transform { return {4096 8192} }
        events { set e $::mxr::lk::CrEvents; set ::mxr::lk::CrEvents {}; return $e }
        default { return "" }
    }
}
# The key policy, minimal: key 0 at the first membership, sent to every
# participant not sent it yet, used at once; a participant gone makes key 1.
# A send names its members as a list, all at once (tacky-matrixrtc's).
proc ::tacky::matrixrtc::policy {sub args} {
    lappend ::mxr::lk::Log [list policy $sub {*}$args]
    switch -- $sub {
        new { return po[incr ::mxr::lk::Seq] }
        membership {
            lassign $args h now who
            set out {}
            set idx [expr {$::mxr::lk::Started ? $::mxr::lk::Started - 1 : 0}]
            set gone [lmap p $::mxr::lk::Sent { if {$p in $who} continue; set p }]
            if {!$::mxr::lk::Started || [llength $gone]} {
                if {$::mxr::lk::Started} { incr idx }
                set ::mxr::lk::Started [expr {$idx + 1}]
                lappend out [dict create type new_key index $idx]
                set ::mxr::lk::Sent {}
                if {[llength $who]} { lappend out [dict create type send to $who index $idx] }
                lappend ::mxr::lk::Sent {*}$who
                lappend out [dict create type use index $idx]
                return $out
            }
            set new [lmap p $who { if {$p in $::mxr::lk::Sent} continue; set p }]
            if {[llength $new]} {
                lappend out [dict create type send to $new index $idx]
                lappend ::mxr::lk::Sent {*}$new
            }
            return $out
        }
        tick { return {} }
        default { return "" }
    }
}
namespace eval ::tacky::matrixrtc {
    namespace export session cryptor policy
    namespace ensemble create
}
package provide tacky::matrixrtc 0.1

namespace eval ::mxr::ws { variable Conns {}; variable Sent {}; variable Seq 0; variable Fail ""; variable Kind refused }
namespace eval ::tacky::core::net::ws {}
proc ::tacky::core::net::ws::connect {url args} {
    set h ::mxr::ws::h[incr ::mxr::ws::Seq]
    lappend ::mxr::ws::Conns [dict create url $url handle $h opts $args closed 0]
    proc $h {sub args} [string map [list %H $h] {
        switch -- $sub {
            send { lappend ::mxr::ws::Sent [list %H {*}$args] }
            close { ::mxr::ws::closed %H }
        }
    }]
    # tacky::core::net::ws's shapes: CB H {ok 1 protocol P ...} or
    # {ok 0 kind K error E}; events EV H {type ...}.
    if {$::mxr::ws::Fail ne ""} {
        after idle [list {*}[dict get $args -command] $h [dict create ok 0 kind $::mxr::ws::Kind error $::mxr::ws::Fail]]
    } else {
        after idle [list {*}[dict get $args -command] $h [dict create ok 1 protocol "" peer 192.0.2.1 port 443 tls 1 exception 0 pinned 0]]
    }
    return $h
}
proc ::mxr::ws::closed {h} {
    variable Conns
    set Conns [lmap c $Conns { if {[dict get $c handle] eq $h} { dict set c closed 1 }; set c }]
}
# An event of the newest connection.
proc ::mxr::ws::event {ev} {
    set c [lindex $::mxr::ws::Conns end]
    {*}[dict get [dict get $c opts] -event] [dict get $c handle] $ev
    ::mxg::pump
}
proc ::mxr::ws::reset {} {
    variable Conns {}
    variable Sent {}
    variable Fail ""
    variable Kind refused
}

# The LiveKit session's events, fed in as the SFU's next frame.
proc ::mxr::sfu {args} {
    set ::mxr::lk::Feed $args
    ::mxr::ws::event [dict create type binary data FRAME]
}

# media ABI 1.6's word and verb over mockmedia (the original kept in its
# namespace, where its variables are).
rename ::tacky::media::capability ::tacky::media::MxrCapOrig
proc ::tacky::media::capability {flag} {
    if {$flag eq "frameTransform"} { return $::mxr::FrameCap }
    tailcall ::tacky::media::MxrCapOrig $flag
}
proc ::tacky::media::setFrameTransform {pc args} {
    Dispatch SetFrameTransform $pc {*}$args
    return
}
namespace eval ::tacky::media { namespace export setFrameTransform }

# The JWT service.
namespace eval ::mxr::http { variable Asked {}; variable Answer {} }
proc ::mxr::http::post {url body private net cmd} {
    lappend ::mxr::http::Asked [list $url $body $private $net]
    set a $::mxr::http::Answer
    if {$a eq ""} {
        set a [dict create status 200 error "" \
            body {{"url":"wss://sfu.example.org","jwt":"JWT-1"}}]
    }
    after 0 [list {*}$cmd $a]
}

# ---- the gateway's matrix-rtc:0 ----------------------------------------------------

namespace eval ::mxr {
    variable Room
    variable Delayed
    variable Sends
    variable Seq 0
}
proc ::mxr::reset {} {
    set ::mxr::Room [dict create]
    set ::mxr::Delayed [dict create]
    set ::mxr::Sends {}
    set ::mxr::LastEv [dict create]
    set ::mxr::Refuse [dict create]
    set ::mxr::Transports [list [dict create type livekit livekit_service_url https://rtc.example.org/livekit/jwt]]
    set ::mxr::Format auto
    set ::mxr::FrameCap 1
    set ::mxr::Named [dict create]
    set ::mxr::http::Asked {}
    set ::mxr::http::Answer {}
    ::mxr::lk::reset
    ::mxr::ws::reset
    set ::tacky::xmpp::client::matrixrtc::HttpPost ::mxr::http::post
    set ::tacky::xmpp::client::matrixrtc::RESTART_MS 5000
    set ::tacky::xmpp::client::matrixrtc::EXPIRES_MS 14400000
    set ::tacky::xmpp::client::matrixrtc::REFRESH_HEADROOM_MS 5000
    set ::tacky::xmpp::client::matrixrtc::RESUME_DELAYS_MS {500 1000 2000 4000 7000}
    unset -nocomplain ::tacky::xmpp::client::matrixrtc::PUB_WAIT_MS ::mxr::lk::OfferId
    set ::tacky::xmpp::client::matrixrtc::RESUME_BUDGET_MS 30000
    set ::tacky::xmpp::client::matrixrtc::HOLD_MS 10000
    set ::tacky::xmpp::client::matrixrtc::KEY_WAIT_MS 10000
    set ::tacky::xmpp::client::matrixrtc::RESEND_MS 10000
}

# A <state/> message from JID (the chat) to our devices.
proc ::mxr::stateMsg {jid type evid room sender content args} {
    j message -type chat -from $jid -to juliet@capulet.lit {
        j state -ns $::mxr::NS -type $type -id $evid -room $room -sender $sender \
            -ts [clock milliseconds] {*}$args -body [::mxg::M jtext $content]
        j x -ns p1:matrix -room_id $room
        j no-store -ns urn:xmpp:hints
    }
}

proc ::mxr::deliverAll {stanza} {
    foreach cl {c e} {
        if {[info commands ::$cl] eq "" || $cl in $::mxg::Deaf} continue
        $cl conn feed $stanza
    }
}

# An event in the room of JID kept by the gateway (state, sticky) and sent
# to our devices.
proc ::mxr::roomEvent {jid type sender content args} {
    set room [::mxg::roomOfJid $jid]
    set evid "\$r[incr ::mxr::Seq]"
    set ev [dict create type $type id $evid room $room sender $sender content $content attrs $args]
    if {[dict exists $args -state_key]} {
        dict set ::mxr::Room $jid $type|[dict get $args -state_key] $ev
    } elseif {[dict exists $args -sticky_ms]} {
        dict set ::mxr::Room $jid $type|$sender|[::mxg::M jval $content sticky_key] $ev
    }
    deliverAll [stateMsg $jid $type $evid $room $sender $content {*}$args]
    ::mxg::pump
    return $evid
}

# Bob's generation A membership in JID's room (created MS ago).
proc ::mxr::bobJoins {jid {ago 1000} {foci ""} {selection oldest_membership} {dev BOBPHONEAA}} {
    if {$foci eq ""} { set foci https://rtc.matrix.org/livekit/jwt }
    set c [::mxg::M jobj application [::mxg::M jstr m.call] call_id [::mxg::M jstr ""] \
        scope [::mxg::M jstr m.room] device_id [::mxg::M jstr $dev] \
        membershipID [::mxg::M jstr "$::mxg::BOB:$dev"] \
        created_ts [::mxg::M jint [expr {[clock milliseconds] - $ago}]] expires [::mxg::M jint 14400000] \
        focus_active [::mxg::M jobj type [::mxg::M jstr livekit] focus_selection [::mxg::M jstr $selection]] \
        foci_preferred [::mxg::M jarr [::mxg::M jobj type [::mxg::M jstr livekit] \
            livekit_service_url [::mxg::M jstr $foci] livekit_alias [::mxg::M jstr [::mxg::roomOfJid $jid]]]] \
        m.call.intent [::mxg::M jstr audio]]
    roomEvent $jid $::mxr::A $::mxg::BOB $c -state_key "_$::mxg::BOB\_$dev"
}

proc ::mxr::bobLeaves {jid {dev BOBPHONEAA}} {
    roomEvent $jid $::mxr::A $::mxg::BOB [::mxg::M jobj] -state_key "_$::mxg::BOB\_$dev"
}

# Bob's ring.
proc ::mxr::bobRings {jid {lifetime 30000} {sent ""}} {
    if {$sent eq ""} { set sent [clock milliseconds] }
    roomEvent $jid org.matrix.msc4075.rtc.notification $::mxg::BOB \
        [::mxg::M jobj notification_type [::mxg::M jstr ring] lifetime [::mxg::M jint $lifetime] \
            sender_ts [::mxg::M jint $sent] call_intent [::mxg::M jstr video] \
            m.mentions [::mxg::M jobj user_ids [::mxg::M jarr [::mxg::M jstr $::mxg::ME]]]]
}

proc ::mxr::rtcAnswer {cl s payload} { ::mxg::answer $cl $s result $payload }

proc ::mxg::gw::send {cl s q to} {
    set type [xsearch $q -get @type]
    lappend ::mxr::Sends [list $cl $to $type [xsearch $q -get @state_key] [xsearch $q -get @sticky_ms] \
        [xsearch $q -get @delay_ms] [::mxg::M jparse [xsearch $q -get body]]]
    if {[dict exists $::mxr::Refuse $type]} {
        ::mxg::answer $cl $s error [j error -type cancel {
            j [lindex [dict get $::mxr::Refuse $type] 0] -ns urn:ietf:params:xml:ns:xmpp-stanzas
            set app [lindex [dict get $::mxr::Refuse $type] 1]
            if {$app ne ""} { j {*}$app -ns $::mxr::NS }
        }]
        return
    }
    set delay [xsearch $q -get @delay_ms]
    if {$delay ne ""} {
        set id d-[incr ::mxr::Seq]
        dict set ::mxr::Delayed $id [list $cl $to $type [xsearch $q -get @state_key] [xsearch $q -get body]]
        ::mxr::rtcAnswer $cl $s [j sent -ns $::mxr::NS -delay_id $id]
        return
    }
    set room [::mxg::roomOfJid $to]
    set evid "\$m[incr ::mxr::Seq]"
    dict set ::mxr::LastEv $type $evid
    ::mxr::rtcAnswer $cl $s [j sent -ns $::mxr::NS -event $evid]
    set content [::mxg::M jparse [xsearch $q -get body]]
    set attrs {}
    if {[xsearch $q -get @state_key] ne ""} {
        lappend attrs -state_key [xsearch $q -get @state_key]
        dict set ::mxr::Room $to $type|[xsearch $q -get @state_key] \
            [dict create type $type id $evid room $room sender $::mxg::ME content $content attrs $attrs]
    }
    # Echoed to the account's devices, ours included.
    after 0 [list ::mxr::deliverAll [::mxr::stateMsg $to $type $evid $room $::mxg::ME $content {*}$attrs]]
}

proc ::mxg::gw::delayed {cl s q to} {
    set id [xsearch $q -get @id]
    set action [xsearch $q -get @action]
    lappend ::mxr::Sends [list $cl delayed $id $action]
    if {![dict exists $::mxr::Delayed $id]} {
        ::mxg::refuse $cl $s item-not-found
        return
    }
    if {$action in {cancel send}} { dict unset ::mxr::Delayed $id }
    ::mxg::answer $cl $s result
}

proc ::mxg::gw::room-state {cl s q to} {
    if {[::mxg::roomOfJid $to] eq ""} { ::mxg::refuse $cl $s item-not-found; return }
    ::mxr::rtcAnswer $cl $s [j room-state -ns $::mxr::NS {
        dict for {k ev} [dict getdef $::mxr::Room $to {}] {
            j state -type [dict get $ev type] -id [dict get $ev id] -room [dict get $ev room] \
                -sender [dict get $ev sender] -ts [clock milliseconds] {*}[dict get $ev attrs] \
                -body [::mxg::M jtext [dict get $ev content]]
        }
    }]
}

proc ::mxg::gw::transports {cl s q to} {
    ::mxr::rtcAnswer $cl $s [j transports -ns $::mxr::NS -format $::mxr::Format {
        foreach t $::mxr::Transports { j transport {*}[concat {*}[lmap {k v} $t {list -$k $v}]] }
    }]
}

proc ::mxg::gw::openid {cl s q to} {
    ::mxr::rtcAnswer $cl $s [j openid -ns $::mxr::NS -access_token OPENID-1 -token_type Bearer \
        -matrix_server_name capulet.lit -expires_in 3600]
}

proc ::mxg::gw::livekit-token {cl s q to} {
    lappend ::mxr::Sends [list $cl livekit-token [xsearch $q -get @room] [xsearch $q -get @member_id]]
    ::mxr::rtcAnswer $cl $s [j livekit-token -ns $::mxr::NS -jwt JWT-B]
}

# Our sends to the gateway of TYPE: {to state_key sticky_ms delay_ms content}.
proc ::mxr::sends {type} {
    set out {}
    foreach e $::mxr::Sends {
        if {[lindex $e 2] eq $type} { lappend out [list [lindex $e 1] {*}[lrange $e 3 end]] }
    }
    return $out
}
proc ::mxr::delayedActions {} {
    lmap e $::mxr::Sends { if {[lindex $e 1] ne "delayed"} continue; lrange $e 2 3 }
}

# The call's events, without stamps.
proc ::mxr::ev {name} {
    lmap d [::mxg::events groupcall $name] { dict remove $d -acc -since -timestamp -id }
}

# Up with the gateway's RTC feature; the DM with bob made (encrypted).
proc ::mxr::up {} {
    ::mxg::up c
    ::mxg::dm
}

# Our join of bob's call in the DM, as far as the SFU's JoinResponse.
proc ::mxr::joined {{video 0}} {
    ::mxr::up
    ::mxr::bobJoins $::mxg::BOBJID
    c groupcall join -jid $::mxg::BOBJID -video $video
    ::mxg::pump
    ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
        ice_servers {} participants [list [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA"]]]
    ::mxg::pump
}

# The subscriber's tracks played on the speakers (the publisher's
# microphone is attached too, on track `audio`).
proc ::mxr::played {} {
    set sub [lindex [mockmedia::calls CreatePeer] 0 0]
    llength [lmap c [mockmedia::calls AttachAudio] { if {[lindex $c 0] ne $sub} continue; set c }]
}

namespace eval ::mxr {
    variable env [::mxg::makeEnv {} {
        mockmedia::reset
        ::tacky::media open mock
        set ::mxg::ExtraFeatures [list $::mxr::NS]
        ::mxr::reset
        c matrixrtc OnSetting olm_enabled 1
    }]
}

proc ::mxr::P {cmd args} { tailcall ::tacky_matrixrtc::$cmd {*}$args }

# ---- the model, pure -----------------------------------------------------------

test matrixrtc-the-livekit-room-name-is-msc4195s-hash \
    {generation B's LiveKit room is the unpadded base64 of the SHA-256 of canonical [room_id, slot_id] (MSC4195's vector), and a participant's identity is [sender, member.id] hashed the same way} \
    -body {
        list [::mxr::P LivekitRoom !roomid:example.com slot1234] \
            [::mxr::P RtcIdentity @bob:matrix.org memberid1]
    } -result {O8437W3+jmzMVjoIP3tNwbm+XxHQk2iKpOA7aqw3qSc vxtGEaB8oYLmFdKzIV5eKOokWL/5R5inrJ17tRYjeFM}

proc ::mxr::evA {sender key content {ts 1000}} {
    dict create type $::mxr::A id \$x room !r:x sender $sender ts $ts state_key $key \
        sticky_ms "" recv $ts content $content
}

test matrixrtc-a-generation-a-membership-lives-until-created-plus-expires \
    {created_ts + expires bounds a generation A membership, four hours when expires is absent; an empty content is a leave; another application's or call_id's membership is none of the room call's} \
    -body {
        set M ::tacky::xmpp::matrix
        set c [${M}::jobj application [${M}::jstr m.call] call_id [${M}::jstr ""] device_id [${M}::jstr DEV] \
            created_ts [${M}::jint 1000] expires [${M}::jint 5000]]
        set ev [::mxr::evA @a:x _@a:x_DEV $c]
        set live [dict get [::mxr::P MemberOfA $ev 5999] live]
        set dead [dict get [::mxr::P MemberOfA $ev 6000] live]
        set c2 [${M}::jdel $c expires]
        set def [dict get [::mxr::P MemberOfA [::mxr::evA @a:x _@a:x_DEV $c2] 1000] expires_at]
        set leave [dict get [::mxr::P MemberOfA [::mxr::evA @a:x _@a:x_DEV [${M}::jobj]] 1] left]
        set other [::mxr::P MemberOfA [::mxr::evA @a:x _@a:x_DEV [${M}::jput $c call_id [${M}::jstr x]]] 1]
        list $live $dead $def $leave $other
    } -result {1 0 14401000 1 {}}

test matrixrtc-a-membership-not-its-senders-fails-the-owner-check \
    {a generation A state key naming another user, and a generation B member whose user_id is not the sender or whose sticky_key is not member.id, fail the owner check; the sender's own pass} \
    -body {
        set M ::tacky::xmpp::matrix
        set a1 [::mxr::P OwnerOk [::mxr::evA @a:x _@a:x_DEV [${M}::jobj]]]
        set a2 [::mxr::P OwnerOk [::mxr::evA @mallory:x _@a:x_DEV [${M}::jobj]]]
        set a3 [::mxr::P OwnerOk [::mxr::evA @a:x junk [${M}::jobj]]]
        proc bc {user id key} {
            set M ::tacky::xmpp::matrix
            ${M}::jobj member [${M}::jobj user_id [${M}::jstr $user] device_id [${M}::jstr D] id [${M}::jstr $id]] \
                sticky_key [${M}::jstr $key]
        }
        set b [lmap {u i k} {@a:x m1 m1 @b:x m1 m1 @a:x m1 m2} {
            ::mxr::P OwnerOk [dict create type m.rtc.member sender @a:x content [bc $u $i $k]]
        }]
        list $a1 $a2 $a3 {*}$b
    } -result {1 0 0 1 0 0}

test matrixrtc-the-focus-is-the-oldest-members-unless-multi-sfu \
    {oldest_membership takes the oldest live member's first foci_preferred; multi_sfu (each publishes on its own) or nobody in the call takes the gateway's livekit transport; a generation B member's published m.livekit transport is taken as is; no member and no transport is no focus} \
    -body {
        set tr [list [dict create type livekit livekit_service_url https://ours/jwt]]
        set m1 [dict create gen A selection oldest_membership foci [list [dict create type livekit livekit_service_url https://theirs/jwt alias !r]]]
        set m2 [dict replace $m1 selection multi_sfu]
        set m3 [dict create gen B transports [list [dict create type m.livekit url wss://sfu.b server_name b]]]
        list [dict get [::mxr::P ChooseFocus [list k $m1] $tr] livekit_service_url] \
            [dict get [::mxr::P ChooseFocus [list k $m2] $tr] livekit_service_url] \
            [dict get [::mxr::P ChooseFocus {} $tr] livekit_service_url] \
            [dict get [::mxr::P ChooseFocus [list k $m3] $tr] url] \
            [::mxr::P ChooseFocus {} {}] \
            [::mxr::P WriteGen {} sticky] [::mxr::P WriteGen [list k $m3] legacy] [::mxr::P WriteGen {} auto]
    } -result {https://theirs/jwt https://ours/jwt https://ours/jwt wss://sfu.b {} B B A}

test matrixrtc-multi-sfu-with-no-focus-of-ours-takes-the-oldests \
    {under multi_sfu with no livekit transport from the gateway the oldest member's first focus is taken (the old way); a member naming no focus with a service URL, or a selection we do not know, leaves us the gateway's} \
    -body {
        set tr [list [dict create type livekit livekit_service_url https://ours/jwt]]
        proc m {sel url} { dict create gen A selection $sel foci [list [dict create type livekit livekit_service_url $url alias ""]] }
        list [dict get [::mxr::P ChooseFocus [list a [m multi_sfu https://first/jwt] b [m multi_sfu https://second/jwt]] {}] livekit_service_url] \
            [dict get [::mxr::P ChooseFocus [list k [m oldest_membership ""]] $tr] livekit_service_url] \
            [dict get [::mxr::P ChooseFocus [list k [m some_future https://theirs/jwt]] $tr] livekit_service_url]
    } -result {https://first/jwt https://ours/jwt https://ours/jwt}

# bob's DM call under multi_sfu on his own focus, ours the gateway's; our
# call up at both SFUs: the main connection's JoinResponse, then the one at
# bob's (the newest socket). PA_bob2 is bob at his SFU.
proc ::mxr::subsUp {} {
    ::mxr::up
    ::mxr::bobJoins $::mxg::BOBJID 1000 https://sfu.bob.example/livekit/jwt multi_sfu
    c groupcall join -jid $::mxg::BOBJID
    ::mxg::pump
    ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
        ice_servers {} participants {}]
    ::mxg::pump
    ::mxr::sfu [dict create type Joined sid PA_me2 identity "$::mxg::ME:[::mxg::devOf c]" \
        ice_servers {} participants [list [dict create sid PA_bob2 identity "$::mxg::BOB:BOBPHONEAA" \
            tracks [list [dict create sid TR_3 kind audio source 2 muted 0]]]]]
    ::mxg::pump
}

test matrixrtc-multi-sfu-we-publish-on-ours-and-subscribe-on-bobs \
    {bob's call under multi_sfu (Element Call 0.28 and later): our token is asked of our gateway's focus and our membership names it with multi_sfu; in the call a second token is asked of bob's focus, a second socket dialled, and at its JoinResponse a subscriber-only pc made through the call's frame E2EE} \
    {*}$::mxr::env -body {
        ::mxr::subsUp
        set m [lindex [lmap e [::mxr::sends org.matrix.msc3401.call.member] {
            set c [lindex $e end]; if {![llength [::mxg::M jkeys $c]]} continue; set c
        }] end]
        set pcs [c matrixrtc SubPcs $::mxg::BOBJID]
        set peers [lmap x [mockmedia::calls CreatePeer] { lindex $x 0 }]
        list [lmap a $::mxr::http::Asked { lindex $a 0 }] \
            [::mxg::M jval $m focus_active focus_selection] \
            [::mxg::M jval [lindex [::mxg::M jlist [::mxg::M jget $m foci_preferred]] 0] livekit_service_url] \
            [llength $::mxr::ws::Conns] [dict keys $pcs] [llength $peers] \
            [llength [lmap c [mockmedia::calls CreatePeer] { if {[lindex $c 0] ne [dict get $pcs https://sfu.bob.example/livekit/jwt]} continue; set c }]] \
            [llength [::mxr::lk::calls session new]]
    } -result {{https://rtc.example.org/livekit/jwt/sfu/get https://sfu.bob.example/livekit/jwt/sfu/get} multi_sfu https://rtc.example.org/livekit/jwt 2 https://sfu.bob.example/livekit/jwt 3 1 2}

test matrixrtc-a-track-at-bobs-sfu-is-bound-to-bob-and-played \
    {a track on the subscriber pc at bob's SFU whose offer names PA_bob2 (bob there) is bound to bob's identity on that pc for decryption (the call's keys) and played} \
    {*}$::mxr::env -body {
        ::mxr::subsUp
        set pc [dict get [c matrixrtc SubPcs $::mxg::BOBJID] https://sfu.bob.example/livekit/jwt]
        ::mxr::sfu [dict create type SubscriberOffer sdp "v=0\r\nm=audio 9 x 0\r\na=mid:3\r\na=msid:PA_bob2|TR_3 TR_3\r\n"]
        ::tacky::media::emit $pc track track tr3 kind audio mid 3
        ::mxg::pump
        set bound [lmap c [::mxr::lk::calls cryptor bind_track] { if {[lindex $c 1] ne "tr3"} continue; lrange $c 1 end }]
        set played [llength [lmap c [mockmedia::calls AttachAudio] { if {[lindex $c 0] ne $pc} continue; set c }]]
        list $bound $played
    } -result [list [list [list tr3 "$::mxg::BOB:BOBPHONEAA"]] 1]

foreach {mxr_name mxr_tracks mxr_want} {
    silent {} {{} {} live}
    carol  {{sid TR_9 kind audio source 2 muted 0}} {sfu-unreachable {} live}
} {
    test matrixrtc-our-sfus-subscriber-down-while-bob-is-heard-on-his-$mxr_name \
        {bob heard from his own SFU, the subscriber at ours never up: nobody publishing there, nothing is said; someone publishing there, sfu-unreachable; the call is live and goes on either way, past every limit} \
        {*}$::mxr::env -body [string map [list @TRACKS@ $mxr_tracks] {
            set ns ::tacky::xmpp::client::matrixrtc
            set tick [set ${ns}::TICK_MS]
            set ${ns}::TICK_MS 20
            set ${ns}::MEDIA_WARN_MS 60
            set ${ns}::PUB_BACK_MS 100
            set ${ns}::MEDIA_BUDGET_MS 300
            try {
                ::mxr::subsUp
                set jid $::mxg::BOBJID
                if {[llength {@TRACKS@}]} {
                    c matrixrtc OnParticipants $jid [list [dict create sid PA_c identity "@carol:x:CAROLPHONE" tracks {@TRACKS@}]]
                }
                foreach {k pc} [c matrixrtc SubPcs $jid] { ::tacky::media::emit $pc connectionState state connected }
                set sub [c matrixrtc Pc $jid sub]
                ::tacky::media::emit $sub localDescription sdp v=0 sdpType answer
                ::tacky::media::emit $sub connectionState state connecting
                after 900 {set ::mxr::heard 1}
                vwait ::mxr::heard
                list [lmap e [::mxr::ev <Warning>] { dict getdef $e -code "" }] [::mxr::ev <Left>] \
                    [dict get [lindex [c groupcall get -jid $jid] 0] phase]
            } finally {
                set ${ns}::TICK_MS $tick
                unset ${ns}::MEDIA_WARN_MS ${ns}::PUB_BACK_MS ${ns}::MEDIA_BUDGET_MS
            }
        }] -result $mxr_want
}

test matrixrtc-bob-leaving-closes-the-connection-at-his-sfu \
    {bob's membership gone, the next tick leaves the connection at his SFU: its socket closed, its pc closed, no subscriber pc there any more} \
    {*}$::mxr::env -body {
        ::mxr::subsUp
        set pc [dict get [c matrixrtc SubPcs $::mxg::BOBJID] https://sfu.bob.example/livekit/jwt]
        ::mxr::bobLeaves $::mxg::BOBJID
        after [expr {$::tacky::xmpp::client::matrixrtc::TICK_MS + 100}] {set ::mxr::subwait 1}
        vwait ::mxr::subwait
        ::mxg::pump
        list [dict size [c matrixrtc SubPcs $::mxg::BOBJID]] [dict get [lindex $::mxr::ws::Conns end] closed] \
            [expr {$pc in [lmap x [mockmedia::calls ClosePeer] { lindex $x 0 }]}]
    } -result {0 1 1}

test matrixrtc-a-member-sfu-lost-past-the-budget-is-given-up \
    {the socket at bob's SFU closing with no budget left: that connection is given up and said with <Warning> -code sfu-unreachable; the call itself goes on} \
    {*}$::mxr::env -body {
        ::mxr::subsUp
        set ::tacky::xmpp::client::matrixrtc::RESUME_BUDGET_MS 100
        ::mxr::ws::event [dict create type close code 1006 reason "" clean 0]
        list [dict size [c matrixrtc SubPcs $::mxg::BOBJID]] [lmap e [::mxr::ev <Warning>] { dict get $e -code }] \
            [lmap e [::mxr::ev <Left>] { dict get $e -kind }]
    } -result {0 sfu-unreachable {}}

test matrixrtc-a-focus-url-is-https-public-and-without-credentials \
    {the JWT service must be https, carry no user info and name no loopback, private or link-local address, unless matrix_rtc_private_focus allows private ones} \
    -body {
        lmap {u p} {
            https://rtc.example.org/jwt 0 http://rtc.example.org/jwt 0 https://u:p@rtc.example.org 0
            https://127.0.0.1/jwt 0 https://10.1.2.3/ 0 https://192.168.1.1:8443/x 0 https://[::1]/x 0
            https://localhost/x 0 https://169.254.1.1/ 0 https://8.8.8.8/x 0 https://10.1.2.3/ 1
        } { ::mxr::P UrlOk $u {https} $p }
    } -result {1 0 0 0 0 0 0 0 0 1 1}

# ---- the wire ----------------------------------------------------------------------

test matrixrtc-the-feature-is-advertised-while-matrix-is-on \
    {https://ns.another.im/matrix-rtc/0 is in our caps while olm_enabled is 1 and a Matrix gateway is found (none before, since 1.3.0), and withdrawn at 0} \
    {*}$::mxr::env -body {
        set before [expr {$::mxr::NS in [dict get [c caps own] features]}]
        ::mxg::up c
        set on [expr {$::mxr::NS in [dict get [c caps own] features]}]
        [c cget -owner] setting set -key olm_enabled -value 0
        c matrixrtc OnSetting olm_enabled 0
        set off [expr {$::mxr::NS in [dict get [c caps own] features]}]
        list $before $on $off
    } -result {0 1 0}

test matrixrtc-a-state-not-from-the-gateway-is-dropped \
    {a <state/> from a JID that is no Matrix gateway's, and a membership the gateway forwards whose state key names another user, never make a member} \
    {*}$::mxr::env -body {
        ::mxr::up
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        c conn feed [::mxr::stateMsg mallory@evil.example $::mxr::A \$f1 $room @mallory:evil.example \
            [::mxg::M jobj application [::mxg::M jstr m.call] device_id [::mxg::M jstr X]] -state_key _@mallory:evil.example_X]
        c conn feed [::mxr::stateMsg $::mxg::BOBJID $::mxr::A \$f2 $room $::mxg::BOB \
            [::mxg::M jobj application [::mxg::M jstr m.call] device_id [::mxg::M jstr X]] -state_key _@juliet:capulet.lit_X]
        ::mxg::pump
        list [c groupcall status -jid $::mxg::BOBJID] [llength [::mxg::rows c $::mxg::BOBJID]]
    } -result {{active 0 joined 0 count 0 mode sfu kind matrixrtc} 0}

test matrixrtc-a-state-right-after-a-start-is-taken \
    {the account's gateway sends bob's membership before its disco#info of this session has answered (its features not known yet): the call is counted} \
    {*}$::mxr::env -body {
        ::mxr::up
        set known [set [info object namespace ::c.matrixgateway]::Feats]
        set [info object namespace ::c.matrixgateway]::Feats {}
        ::mxr::bobJoins $::mxg::BOBJID
        set n [dict get [c groupcall status -jid $::mxg::BOBJID] count]
        list [expr {$known ne ""}] $n
    } -result {1 1}

# ---- ringing -------------------------------------------------------------------------

test matrixrtc-a-memberships-own-figures-are-clamped-to-its-event \
    {a generation A membership claiming created_ts 1 and expires 10^15 is taken as created no earlier than four hours before its event and living no longer than four hours after it; a generation B one's sticky_ms past an hour is an hour; a ring's lifetime past two minutes is two minutes} \
    -body {
        set M ::tacky::xmpp::matrix
        set ts 1800000000000
        set c [${M}::jobj application [${M}::jstr m.call] call_id [${M}::jstr ""] device_id [${M}::jstr DEV] \
            created_ts [${M}::jint 1] expires [${M}::jint 1000000000000000]]
        set m [::mxr::P MemberOfA [::mxr::evA @a:x _@a:x_DEV $c $ts] $ts]
        set a [list [expr {[dict get $m created] - $ts}] [expr {[dict get $m expires_at] - $ts}] \
            [dict get [::mxr::P MemberOfA [::mxr::evA @a:x _@a:x_DEV $c $ts] [expr {$ts + 14400000}]] live]]
        set cb [${M}::jobj slot_id [${M}::jstr m.call#ROOM] member [${M}::jobj user_id [${M}::jstr @a:x] \
            device_id [${M}::jstr DEV] id [${M}::jstr m1] membership [${M}::jstr join]] sticky_key [${M}::jstr m1]]
        set evb [dict create type m.rtc.member id \$y room !r:x sender @a:x ts $ts state_key "" \
            sticky_ms 1000000000000 recv $ts content $cb]
        lappend a [expr {[dict get [::mxr::P MemberOfB $evb $ts 1] expires_at] - $ts}]
        set r [::mxr::P RingOf [${M}::jobj notification_type [${M}::jstr ring] lifetime [${M}::jint 10000000000]] $ts]
        lappend a [expr {[dict get $r deadline] - $ts}]
    } -result {-14400000 14400000 0 3600000 120000}

test matrixrtc-bobs-ring-is-a-call-invite-row-and-rings \
    {a ring from bob while his membership is live writes the chat's call-invite row (kind call, room the chat, id <room>#m.call, pending) and groupcall <Invited> with -kind matrixrtc; the same ring again writes nothing; groupcall in_call on the chat is 0 and status counts bob} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        set evid [::mxr::bobRings $::mxg::BOBJID]
        set rows [lmap r [::mxg::rows c $::mxg::BOBJID] { if {[dict get $r invite] eq ""} continue; set r }]
        set inv [dict get [lindex $rows 0] invite]
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        set out [list [llength $rows] [dict get $inv kind] [dict get $inv room] \
            [expr {[dict get $inv id] eq "$room#m.call"}] [dict get [lindex $rows 0] invite_state] \
            [dict get $inv video] [::mxr::ev <Invited>]]
        # The gateway sends it again (a redelivery): nothing new.
        ::mxr::deliverAll [::mxr::stateMsg $::mxg::BOBJID org.matrix.msc4075.rtc.notification $evid $room $::mxg::BOB \
            [::mxg::M jobj notification_type [::mxg::M jstr ring]]]
        ::mxg::pump
        lappend out [llength [::mxr::ev <Invited>]] [c groupcall in_call -jid $::mxg::BOBJID] \
            [dict get [c groupcall status -jid $::mxg::BOBJID] count]
    } -result {1 call bob%matrix.org@mx.example 1 {} 1 {{-jid bob%matrix.org@mx.example -from bob%matrix.org@mx.example -chat bob%matrix.org@mx.example -video 1 -kind matrixrtc}} 1 0 1}

test matrixrtc-a-ring-from-nobody-in-the-call-or-too-late-does-not-ring \
    {a ring from bob with no membership of his rings nobody and writes no row; one past its lifetime and the clock slack is a missed row with no <Invited>; a pending row is ended when the last member leaves} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobRings $::mxg::BOBJID
        set none [llength [::mxg::rows c $::mxg::BOBJID]]
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobRings $::mxg::BOBJID 30000 [expr {[clock milliseconds] - 60000}]
        set late [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r invite_state }]
        ::mxr::bobRings $::mxg::BOBJID
        ::mxr::bobLeaves $::mxg::BOBJID
        set after [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r invite_state }]
        list $none $late [llength [::mxr::ev <Invited>]] $after
    } -result {0 missed 1 {missed ended}}

# ---- joining ---------------------------------------------------------------------------

test matrixrtc-joining-bobs-call-in-generation-a \
    {join reads the room's call state, takes bob's focus (oldest_membership), sends the delayed leave (empty content, 8000 ms) then our membership under _<mxid>_<device>, asks an OpenID token and POSTs /sfu/get with the LiveKit room (bob's alias), the token and our device, dials the SFU the service named, and is in the call at the JoinResponse: <Joined> -kind matrixrtc with the focus, a <PeerJoined> for bob, the row's state joined} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobRings $::mxg::BOBJID
        set dev [::mxg::devOf c]
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        set mem [::mxr::sends $::mxr::A]
        lassign [lindex $mem 0] to key sticky delay content
        set out [list [llength $mem] $to [expr {$key eq "_$::mxg::ME\_$dev"}] $delay [::mxg::M jtext $content]]
        lassign [lindex $mem 1] to key sticky delay content
        lappend out [expr {$key eq "_$::mxg::ME\_$dev"}] $delay [::mxg::M jval $content application] \
            [expr {[::mxg::M jval $content device_id] eq $dev}] [::mxg::M jval $content expires] \
            [::mxg::M jval $content focus_active focus_selection] \
            [::mxg::M jval [lindex [::mxg::M jlist [::mxg::M jget $content foci_preferred]] 0] livekit_service_url]
        lassign [lindex $::mxr::http::Asked 0] url body private
        set b [::mxg::M jparse $body]
        lappend out $url [expr {[::mxg::M jval $b room] eq [::mxg::roomOfJid $::mxg::BOBJID]}] \
            [::mxg::M jval $b openid_token access_token] [::mxg::M jval $b openid_token matrix_server_name] \
            [expr {[::mxg::M jval $b device_id] eq $dev}] $private \
            [dict get [lindex $::mxr::ws::Conns 0] url]
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:$dev" ice_servers {} \
            participants [list [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA"]]]
        lappend out [::mxr::ev <Joined>] [lmap e [::mxr::ev <PeerJoined>] { dict get $e -nick }] \
            [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r invite_state }] \
            [c groupcall in_call -jid $::mxg::BOBJID] [dict get [c groupcall status -jid $::mxg::BOBJID] joined]
    } -result {2 bob%matrix.org@mx.example 1 8000 {{}} 1 {} m.call 1 14400000 multi_sfu https://rtc.matrix.org/livekit/jwt https://rtc.matrix.org/livekit/jwt/sfu/get 1 OPENID-1 capulet.lit 1 0 wss://sfu.example.org/rtc?access_token=JWT-1&protocol=17 {{-jid bob%matrix.org@mx.example -chat bob%matrix.org@mx.example -kind matrixrtc -focus {type livekit url wss://sfu.example.org}}} @bob:matrix.org joined 1 1}

test matrixrtc-in-the-call-the-pcs-carry-the-frame-function-and-the-sfus-signalling \
    {at the JoinResponse two pcs are made and the publisher given the cryptor's frame function with our first track (and the subscriber, before its first track: a page attaches its receivers' transforms as they come); our audio goes on the publisher (sendonly) and to the session's add_track, its offer to the session; the SFU's subscriber offer is answered through the session; the SFU's trickle reaches the pc it names; a local candidate goes to the session with its target} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set pcs [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }]
        set out [list [llength $pcs] [llength [mockmedia::calls SetFrameTransform]] \
            [lindex [mockmedia::calls SetFrameTransform] 0 2] [lindex [mockmedia::calls SetFrameTransform] 0 4]]
        lassign $pcs sub pub
        lappend out [lrange [lindex [mockmedia::calls AddTrack] 0] 1 end] \
            [lmap c [::mxr::lk::calls session add_track] { lrange $c 1 end }]
        mockmedia::drive localDescription $pub "v=0 pub" offer
        ::mxr::sfu [dict create type SubscriberOffer sdp "v=0 sub"]
        mockmedia::drive localDescription $sub "v=0 answer" answer
        ::mxg::pump
        lappend out [lmap c [::mxr::lk::calls session offer] { lindex $c 1 }] \
            [lmap c [::mxr::lk::calls session answer] { lindex $c 1 }] \
            [lindex [lindex [mockmedia::calls SetRemoteDescription] end] 0]
        ::mxr::sfu [dict create type Trickle target 1 candidate {{"candidate":"candidate:1 1 udp 1 192.0.2.1 5000 typ host","sdpMid":"0"}}]
        lappend out [lindex [mockmedia::calls AddRemoteCandidate] end]
        mockmedia::drive iceCandidate $pub "candidate:9 1 udp 1 192.0.2.9 9 typ host" audio
        ::mxg::pump
        lappend out [lrange [lindex [::mxr::lk::calls session trickle] end] 1 end]
        string map [list $sub SUB $pub PUB] $out
    } -result {2 2 4096 8192 {audio -kind audio -direction sendonly} {{-cid audio -kind audio -source microphone}} {{v=0 pub}} {{v=0 answer}} SUB {SUB -candidate {candidate:1 1 udp 1 192.0.2.1 5000 typ host} -mid 0} {0 {{"candidate":"candidate:9 1 udp 1 192.0.2.9 9 typ host","sdpMid":"audio"}}}}

test matrixrtc-the-delayed-leave-is-pushed-back-and-made-again-when-gone \
    {the delayed leave is restarted every RESTART_MS; when the gateway no longer has it (it fired), a new one is made and our membership sent again} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::RESTART_MS 40
        ::mxr::joined
        after 100
        ::mxg::pump
        set acts [lsort -unique [lmap a [::mxr::delayedActions] { lindex $a 1 }]]
        set before [llength [::mxr::sends $::mxr::A]]
        set ::mxr::Delayed [dict create]
        after 60
        ::mxg::pump
        set ::tacky::xmpp::client::matrixrtc::RESTART_MS 5000
        set mem [::mxr::sends $::mxr::A]
        list $acts $before [llength $mem] [lindex $mem end-1 3] [::mxg::M jval [lindex $mem end 4] application]
    } -result {restart 2 4 8000 m.call}

test matrixrtc-our-membership-is-sent-again-before-it-expires-with-a-delayed-leave \
    {with a working delayed leave our generation A membership is still sent again REFRESH_HEADROOM_MS before its expires runs out, so it never lapses mid-call; the one delayed leave stays as it is} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::EXPIRES_MS 150
        set ::tacky::xmpp::client::matrixrtc::REFRESH_HEADROOM_MS 50
        ::mxr::joined
        set n [llength [::mxr::sends $::mxr::A]]
        after 250
        ::mxg::pump
        set mem [::mxr::sends $::mxr::A]
        set last [lindex $mem end]
        list $n [expr {[llength $mem] >= 3}] [lindex $last 3] [::mxg::M jval [lindex $last 4] application] \
            [::mxg::M jval [lindex $last 4] expires] \
            [dict size $::mxr::Delayed] [llength [lmap m $mem { if {[lindex $m 3] eq ""} continue; set m }]]
    } -result {2 1 {} m.call 150 1 1}

test matrixrtc-our-membership-ended-by-the-room-is-sent-again \
    {while we are in the call, an empty membership of ours the room shows (the gateway's switch fired) makes us send our membership again} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set n [llength [::mxr::sends $::mxr::A]]
        set dev [::mxg::devOf c]
        ::mxr::roomEvent $::mxg::BOBJID $::mxr::A $::mxg::ME [::mxg::M jobj] -state_key "_$::mxg::ME\_$dev"
        set mem [::mxr::sends $::mxr::A]
        list $n [llength $mem] [::mxg::M jval [lindex $mem end 4] application]
    } -result {2 4 m.call}

test matrixrtc-our-key-goes-to-everyone-again-when-we-were-out \
    {our membership ended by the room and written again: a new delayed leave first (the old one cancelled), and once the room shows us our key goes to bob again, who dropped it with our membership; a membership written again before it expires sends no key} \
    {*}$::mxr::env -body {
        ::mxr::joined
        proc keys {} { llength [lmap g $::mxg::peer::Got { if {[lindex $g 1] ne "io.element.call.encryption_keys"} continue; set g }] }
        set out [keys]
        set dev [::mxg::devOf c]
        set own [list ::mxr::roomEvent $::mxg::BOBJID $::mxr::A $::mxg::ME]
        # The room shows our own membership again (a refresh's echo).
        set mine [dict get $::mxr::Room $::mxg::BOBJID "$::mxr::A|_$::mxg::ME\_$dev" content]
        {*}$own $mine -state_key "_$::mxg::ME\_$dev"
        lappend out [keys]
        {*}$own [::mxg::M jobj] -state_key "_$::mxg::ME\_$dev"
        ::mxg::pump
        lappend out [keys] [lmap a [::mxr::delayedActions] { lindex $a 1 }] [dict size $::mxr::Delayed]
    } -result {1 1 2 cancel 1}

foreach {how cmd} {
    throws {apply {{args} { error "store is locked" }}}
    is-gone {::mxr_gone way}
} {
    test groupcall-a-way-that-$how-is-no-muji-call \
        "an owner of calls that $how when asked whether a chat's group call goes its way (client/ask.tcl groupWay): start, join and decline fail and nothing is written, neither a Muji call's room nor another way's; `list` and the ways that answer stand" \
        {*}$::mxr::env -body [string map [list @CMD@ [list $cmd]] {
            ::mxr::up
            c ask answer groupWay other @CMD@
            c conn clear
            set out {}
            foreach verb {{start -chat carol@example.org} {join -jid room@muc.example.org} {in_call -jid carol@example.org}} {
                lappend out [catch {c groupcall {*}$verb} err opts] [lrange [dict get $opts -errorcode] 0 2]
            }
            ::mxg::pump
            lappend out [llength [c conn get_written]] [c groupcall list] [llength [c groupcall get]]
        }] -result {1 {ASK CLOSED groupWay} 1 {ASK CLOSED groupWay} 1 {ASK CLOSED groupWay} 0 {} 0}
}

test groupcall-of-a-matrix-chat-in-a-build-without-matrixrtc \
    {in a build without MatrixRTC the verbs that make a call in a Matrix chat are refused {TACKY NOT_BUILT matrixrtc}, nothing is written, and there is no call to tell of; a chat of XMPP's own goes the Muji way} \
    {*}$::mxr::env -body {
        ::mxr::up
        c ask forget matrixrtc
        set mods [set [info object namespace ::c]::_modules]
        set [info object namespace ::c]::_modules [lsearch -all -inline -not -exact $mods matrixrtc]
        rename ::tacky::core::build::has ::mxr::has
        proc ::tacky::core::build::has {p} { expr {$p ne "matrixrtc" && [::mxr::has $p]} }
        set out {}
        try {
            c conn clear
            foreach verb {{start -chat %} {join -jid %} {set_screen_share -jid % -enabled 1}} {
                catch {c groupcall {*}[string map [list % $::mxg::BOBJID] $verb]} err opts
                lappend out [dict getdef $opts -errorcode ""]
            }
            ::mxg::pump
            lappend out [llength [c conn get_written]] [c groupcall in_call -jid $::mxg::BOBJID] \
                [c groupcall get -jid $::mxg::BOBJID] [c groupcall Way carol@example.org]
        } finally {
            rename ::tacky::core::build::has {}
            rename ::mxr::has ::tacky::core::build::has
            set [info object namespace ::c]::_modules $mods
        }
        set out
    } -result {{TACKY NOT_BUILT matrixrtc} {TACKY NOT_BUILT matrixrtc} {TACKY NOT_BUILT matrixrtc} 0 0 {} {}}

test matrixrtc-starting-a-call-rings-the-peer \
    {start in a DM with nobody in the call takes the gateway's focus, says <Started>, and after our membership sends one ring: notification_type ring, lifetime 30000, the peer in m.mentions, related to our membership's event} \
    {*}$::mxr::env -body {
        ::mxr::up
        c groupcall start -chat $::mxg::BOBJID -video 1
        ::mxg::pump
        set ring [lindex [::mxr::sends org.matrix.msc4075.rtc.notification] 0 4]
        set memEv [dict get [dict get $::mxr::Room $::mxg::BOBJID] "$::mxr::A|_$::mxg::ME\_[::mxg::devOf c]" id]
        list [::mxr::ev <Started>] [::mxg::M jval $ring notification_type] [::mxg::M jval $ring lifetime] \
            [::mxg::M jplain [::mxg::M jget $ring m.mentions user_ids]] [::mxg::M jval $ring call_intent] \
            [expr {[::mxg::M jval $ring m.relates_to event_id] eq $memEv}] \
            [lindex $::mxr::http::Asked 0 0]
    } -result {{{-jid bob%matrix.org@mx.example -chat bob%matrix.org@mx.example -kind matrixrtc -focus {type livekit url https://rtc.example.org/livekit/jwt}}} ring 30000 @bob:matrix.org video 1 https://rtc.example.org/livekit/jwt/sfu/get}

test matrixrtc-no-focus-fails-the-start-with-a-warning \
    {a start with nobody in the call and no transport at the gateway is <Warning> -code no-focus, <StartFailed>, <Left>; nothing is sent to the room} \
    {*}$::mxr::env -body {
        ::mxr::up
        set ::mxr::Transports {}
        c groupcall start -chat $::mxg::BOBJID
        ::mxg::pump
        list [lmap e [::mxr::ev <Warning>] { dict get $e -code }] [llength [::mxr::ev <StartFailed>]] \
            [lmap e [::mxr::ev <Left>] { dict get $e -kind }] [llength $::mxr::Sends] \
            [c groupcall in_call -jid $::mxg::BOBJID]
    } -result {no-focus 1 matrixrtc 0 0}

test matrixrtc-a-focus-on-a-private-address-is-refused \
    {a member's focus on a private address is refused (focus-untrusted) unless matrix_rtc_private_focus is 1, which also lets the JWT service's answer name a wss:// SFU on one; TLS is wanted either way: a plain http focus or a ws:// SFU is focus-untrusted with the setting at 1 too} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID 1000 https://10.0.0.5/jwt
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        set out [list [lmap e [::mxr::ev <Warning>] { dict get $e -code }]]
        [c cget -owner] setting set -key matrix_rtc_private_focus -value 1
        set ::mxr::http::Answer [dict create status 200 error "" body {{"url":"wss://10.0.0.6:7880","jwt":"J"}}]
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        lappend out [lindex $::mxr::http::Asked end 2] [dict get [lindex $::mxr::ws::Conns end] url]
        c groupcall leave -jid $::mxg::BOBJID
        ::mxg::pump
        set conns [llength $::mxr::ws::Conns]
        set ::mxr::http::Answer [dict create status 200 error "" body {{"url":"ws://10.0.0.6:7880","jwt":"J"}}]
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        lappend out [expr {[llength $::mxr::ws::Conns] - $conns}] [lindex [lmap e [::mxr::ev <Warning>] { dict get $e -code }] end]
        ::mxr::bobLeaves $::mxg::BOBJID
        ::mxr::bobJoins $::mxg::BOBJID 1000 http://10.0.0.5/jwt
        set asked [llength $::mxr::http::Asked]
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        [c cget -owner] setting set -key matrix_rtc_private_focus -value ""
        lappend out [expr {[llength $::mxr::http::Asked] - $asked}] [lindex [lmap e [::mxr::ev <Warning>] { dict get $e -code }] end]
    } -result {focus-untrusted 1 wss://10.0.0.6:7880/rtc?access_token=J&protocol=17 0 focus-untrusted 0 focus-untrusted}

test matrixrtc-a-media-backend-without-frame-access-cannot-join \
    {without media ABI 1.6's frameTransform the join is refused with <Warning> -code no-e2ee and <Left>: Element encrypts every call's frames} \
    {*}$::mxr::env -body {
        ::mxr::up
        set ::mxr::FrameCap 0
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        list [lmap e [::mxr::ev <Warning>] { dict get $e -code }] [llength [::mxr::ev <Left>]] [llength $::mxr::Sends]
    } -result {no-e2ee 1 0}

# ---- keys ------------------------------------------------------------------------------

test matrixrtc-our-key-goes-to-bobs-device-over-olm \
    {in the call the policy's key is drawn and set in the cryptor as ours, sent Olm-encrypted as io.element.call.encryption_keys to bob's device (room_id, media_key and keys the same object as Element Call writes them, claimed_device_id our device), and used} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set got [lmap g $::mxg::peer::Got { if {[lindex $g 1] ne "io.element.call.encryption_keys"} continue; set g }]
        lassign [lindex $got 0] dev type c
        set set [lindex [::mxr::lk::calls cryptor set_key] 0]
        list [llength $got] $dev [expr {[::mxg::M jval $c room_id] eq [::mxg::roomOfJid $::mxg::BOBJID]}] \
            [::mxg::M jval $c media_key index] [string length [::mxg::M unb64 [::mxg::M jval $c media_key key]]] \
            [::mxg::M jkind [::mxg::M jget $c keys]] [expr {[::mxg::M jval $c keys key] eq [::mxg::M jval $c media_key key]}] \
            [expr {[::mxg::M jval $c member claimed_device_id] eq [::mxg::devOf c]}] \
            [expr {[::mxg::M unb64 [::mxg::M jval $c media_key key]] eq [lindex $set 3]}] \
            [expr {[lindex $set 1] eq ""}] [lindex $set 2] \
            [lmap c [::mxr::lk::calls cryptor use] { lindex $c 1 }]
    } -result {1 BOBPHONEAA 1 0 32 object 1 1 1 1 0 0}

test matrixrtc-our-key-goes-to-every-member-the-policy-names-at-once \
    {a policy send naming several members at once (bob's phone and laptop both in the call when we join) sends our key to each of their devices} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobJoins $::mxg::BOBJID 900 "" oldest_membership BOBLAPTOPB
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" ice_servers {} \
            participants [list [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA"] \
                [dict create sid PA_bob2 identity "$::mxg::BOB:BOBLAPTOPB"]]]
        ::mxg::pump
        set got [lmap g $::mxg::peer::Got { if {[lindex $g 1] ne "io.element.call.encryption_keys"} continue; lindex $g 0 }]
        list [lsort $got] [lmap c [::mxr::lk::calls cryptor set_key] { lindex $c 2 }]
    } -result {{BOBLAPTOPB BOBPHONEAA} 0}

test matrixrtc-bobs-key-is-taken-only-over-olm-from-his-member-device \
    {bob's key from BOBPHONEAA claiming BOBPHONEAA, in Olm, is set for his identity; one claiming another device, one for a room we are not in a call in, one from a device with no membership, and one sent in the clear are dropped} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set dev [::mxg::devOf c]
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        proc key {room claimed idx} {
            set k [::mxg::M jobj index [::mxg::M jint $idx] key [::mxg::M jstr [::mxg::M b64 [string repeat [format %c [expr {65 + $idx}]] 32]]]]
            ::mxg::M jobj room_id [::mxg::M jstr $room] media_key $k keys [::mxg::M jarr $k] \
                member [::mxg::M jobj claimed_device_id [::mxg::M jstr $claimed]]
        }
        ::mxg::peer::olm BOBPHONEAA $dev io.element.call.encryption_keys [key $room BOBPHONEAA 3]
        ::mxg::pump
        ::mxg::peer::olm BOBPHONEAA $dev io.element.call.encryption_keys [key $room BOBLAPTOPB 4]
        ::mxg::peer::olm BOBPHONEAA $dev io.element.call.encryption_keys [key !other:matrix.org BOBPHONEAA 5]
        ::mxg::peer::olm BOBLAPTOPB $dev io.element.call.encryption_keys [key $room BOBLAPTOPB 6]
        ::mxg::toDevice $dev io.element.call.encryption_keys $::mxg::BOB [key $room BOBPHONEAA 7]
        ::mxg::pump
        set theirs [lmap c [::mxr::lk::calls cryptor set_key] {
            if {[lindex $c 1] ne "$::mxg::BOB:BOBPHONEAA"} continue
            list [lindex $c 2] [string index [lindex $c 3] 0]
        }]
        set st [lindex [::mxr::ev <State>] end]
        list $theirs [dict get [lindex [dict get $st -participants] 0] encrypted]
    } -result {{{3 D}} 1}

test matrixrtc-a-key-in-every-shape-element-call-writes-is-read \
    {CallKeyOf reads media_key; else keys as an object (Element Call before media_key) or an array's first; the key in padded or unpadded, standard or URL-safe base64; a key of 32 bytes (ours) or 16 (what Element Call makes); a keys string or a key of another length is malformed} \
    -body {
        set J ::tacky::xmpp::matrix
        set raw [binary format H* [string repeat fb 32]]
        set std [binary encode base64 $raw]
        set url [string map {+ - / _} [string trimright $std =]]
        proc mk {J idx enc} { ${J}::jobj index [${J}::jint $idx] key [${J}::jstr $enc] }
        set out {}
        foreach c [list \
                [${J}::jobj media_key [mk $J 1 $std] keys [mk $J 1 $std]] \
                [${J}::jobj keys [mk $J 2 $std]] \
                [${J}::jobj keys [${J}::jarr [mk $J 3 [string trimright $std =]]]] \
                [${J}::jobj keys [mk $J 4 $url]] \
                [${J}::jobj keys [${J}::jstr $std]] \
                [${J}::jobj media_key [mk $J 5 [string trimright [binary encode base64 [string range $raw 0 15]] =]]] \
                [${J}::jobj keys [mk $J 6 [binary encode base64 [string range $raw 0 14]]]]] {
            set ik [::mxr::P CallKeyOf $c]
            lappend out [expr {$ik eq "" ? "-" : [list [lindex $ik 0] [string length [lindex $ik 1]] [string equal -length [string length [lindex $ik 1]] [lindex $ik 1] $raw]]}]
        }
        set out
    } -result {{1 32 1} {2 32 1} {3 32 1} {4 32 1} - {5 16 1} -}

test matrixrtc-a-full-rejoin-keeps-the-members-keys \
    {the SFU's Leave RECONNECT (a full rejoin: a new token, a new session and frame E2EE) sets bob's key, taken before, in the new E2EE at the new JoinResponse: nobody sends it again for our reconnect} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set dev [::mxg::devOf c]
        set k [::mxg::M jobj index [::mxg::M jint 2] key [::mxg::M jstr [::mxg::M b64 [string repeat K 32]]]]
        ::mxg::peer::olm BOBPHONEAA $dev io.element.call.encryption_keys [::mxg::M jobj \
            room_id [::mxg::M jstr [::mxg::roomOfJid $::mxg::BOBJID]] media_key $k keys [::mxg::M jarr $k] \
            member [::mxg::M jobj claimed_device_id [::mxg::M jstr BOBPHONEAA]]]
        ::mxg::pump
        set bob "$::mxg::BOB:BOBPHONEAA"
        proc bobKeys {bob} { lmap c [::mxr::lk::calls cryptor set_key] { if {[lindex $c 1] ne $bob} continue; lindex $c 2 } }
        set out [list [bobKeys $bob] [llength $::mxr::http::Asked]]
        ::mxr::sfu [dict create type Leave action RECONNECT]
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me2 identity "$::mxg::ME:$dev" ice_servers {} \
            participants [list [dict create sid PA_bob identity $bob]]]
        ::mxg::pump
        lappend out [llength $::mxr::http::Asked] [bobKeys $bob] \
            [dict get [lindex [dict get [lindex [::mxr::ev <State>] end] -participants] 0] encrypted]
    } -result {2 1 2 {2 2} 1}

test matrixrtc-bob-leaving-drops-his-key-and-makes-ours-new \
    {bob's leave is <PeerLeft>, his keys dropped from the cryptor, and the policy's new key (index 1) is drawn} \
    {*}$::mxr::env -body {
        ::mxr::joined
        ::mxr::bobLeaves $::mxg::BOBJID
        list [lmap e [::mxr::ev <PeerLeft>] { dict get $e -reason }] \
            [lmap c [::mxr::lk::calls cryptor drop] { lindex $c 1 }] \
            [lmap c [::mxr::lk::calls cryptor set_key] { lindex $c 2 }]
    } -result [list {{left the call}} [list "$::mxg::BOB:BOBPHONEAA"] {0 1}]

# ---- the SFU ----------------------------------------------------------------------------

test matrixrtc-someone-in-the-sfu-without-membership-is-not-subscribed \
    {a LiveKit participant whose identity matches no live Matrix membership is unsubscribed and its tracks never played} \
    {*}$::mxr::env -body {
        ::mxr::joined
        ::mxr::sfu [dict create type ParticipantUpdate participants [list [dict create sid PA_m identity "@mallory:evil:X" tracks [list [dict create sid TR_m1]]]]]
        lmap c [::mxr::lk::calls session subscribe] { lrange $c 1 end }
    } -result {{TR_m1 0}}

proc ::mxr::wait {ms} { after $ms {set ::mxr::waited 1}; vwait ::mxr::waited; ::mxg::pump }

test matrixrtc-a-dropped-socket-is-resumed-with-the-sid \
    {the SFU's socket closing while in the call reconnects with reconnect=1 (the session adds its own sid; resuming) after the first back-off delay, not at once; the call is left once the next try would pass the budget since the drop} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::RESUME_DELAYS_MS {40 80 160}
        set ::tacky::xmpp::client::matrixrtc::RESUME_BUDGET_MS 400
        ::mxr::joined
        ::mxr::ws::event [dict create type close code 1006 reason gone]
        ::mxg::pump
        set out [list [llength $::mxr::ws::Conns]]
        ::mxr::wait 60
        lappend out [llength $::mxr::ws::Conns] [dict get [lindex $::mxr::ws::Conns end] url]
        set ::mxr::ws::Fail refused
        set t0 [clock milliseconds]
        ::mxr::ws::event [dict create type close code 1006 reason gone]
        while {![llength [::mxr::ev <Left>]] && [clock milliseconds] - $t0 < 2000} { ::mxr::wait 20 }
        lappend out [llength $::mxr::ws::Conns] [lmap e [::mxr::ev <Left>] { string match "*could not be reached again*" [dict get $e -reason] }]
    } -result {1 2 wss://sfu.example.org/rtc?access_token=JWT-1&protocol=17&reconnect=1 4 1}

test matrixrtc-a-refused-sfu-connection-has-a-code \
    {the SFU answering the first dial with an HTTP status: <Warning> code sfu-refused with the status, one with no status in a browser, which does not say why; no code for a server not reached or one that hung up; in a call whose resume runs out, the same} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::RESUME_DELAYS_MS {10 20}
        set ::tacky::xmpp::client::matrixrtc::RESUME_BUDGET_MS 60
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        set out {}
        foreach {in kind why} {
            0 handshake "the server answered 500 Internal Server Error"
            0 handshake "the server answered 401 Unauthorized"
            0 io        "the browser could not open the WebSocket (1006)"
            0 refused   "connection refused"
            0 handshake "the server hung up before answering the upgrade"
            1 handshake "the server answered 503 Service Unavailable"
            1 refused   "connection refused"
        } {
            set ::mxr::ws::Kind $kind
            if {!$in} { set ::mxr::ws::Fail $why }
            c groupcall join -jid $::mxg::BOBJID
            ::mxg::pump
            if {$in} {
                ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
                    ice_servers {} participants {}]
                set ::mxr::ws::Fail $why
                ::mxr::ws::event [dict create type close code 1006 reason gone]
            }
            set t0 [clock milliseconds]
            while {![llength [::mxr::ev <Left>]] && [clock milliseconds] - $t0 < 2000} { ::mxr::wait 20 }
            set w [lindex [::mxr::ev <Warning>] end]
            lappend out [list [dict getdef $w -code ""] [dict getdef $w -status ""] [dict get $w -kind] \
                [string match "*$why*" [dict get $w -reason]] [llength [::mxr::ev <Left>]]]
            set ::mxr::ws::Fail ""
            set ::_emitted {}
        }
        set out
    } -result {{sfu-refused 500 matrixrtc 1 1} {sfu-refused 401 matrixrtc 1 1} {sfu-refused {} matrixrtc 1 1} {{} {} matrixrtc 1 1} {{} {} matrixrtc 1 1} {sfu-refused 503 matrixrtc 1 1} {{} {} matrixrtc 1 1}}

test matrixrtc-a-resume-backs-off-until-the-sfu-is-back \
    {an SFU down for longer than the first tries (a restart) is tried again after growing delays, and the session's Reconnected puts the call back in joined with the back-off started over} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::RESUME_DELAYS_MS {30 60 120}
        set ::tacky::xmpp::client::matrixrtc::RESUME_BUDGET_MS 1000
        ::mxr::joined
        set ::mxr::ws::Fail refused
        set t0 [clock milliseconds]
        ::mxr::ws::event [dict create type close code 1006 reason gone]
        while {[llength $::mxr::ws::Conns] < 4 && [clock milliseconds] - $t0 < 2000} { ::mxr::wait 10 }
        set took [expr {[clock milliseconds] - $t0}]
        set ::mxr::ws::Fail ""
        ::mxr::wait 150
        ::mxr::sfu [dict create type Reconnected]
        set st [c groupcall status -jid $::mxg::BOBJID]
        set out [list [expr {$took >= 30 + 60 + 120}] [llength $::mxr::ws::Conns] [llength [::mxr::ev <Left>]] \
            [dict get $st joined]]
        # Dropped again: the first delay again.
        ::mxr::ws::event [dict create type close code 1006 reason gone]
        ::mxr::wait 50
        lappend out [llength $::mxr::ws::Conns]
    } -result {1 5 0 1 6}

test matrixrtc-a-resume-closes-the-socket-it-leaves \
    {the SFU's Leave RESUME while its socket is still open: that socket is closed (its events no longer the session's) and the resume dials a new one} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::RESUME_DELAYS_MS {30 60 120}
        ::mxr::joined
        set n [llength $::mxr::ws::Conns]
        ::mxr::sfu [dict create type Leave action RESUME]
        ::mxr::wait 80
        list [dict get [lindex $::mxr::ws::Conns [expr {$n - 1}]] closed] [expr {[llength $::mxr::ws::Conns] - $n}]
    } -result {1 1}

test matrixrtc-the-sfu-lost-or-back-has-the-stream-checked \
    {the SFU's socket lost: the stream, idle beside the call, is asked at once whether it is still there, once a drop however many dials fail, and not again when the session is resumed; a stream already gone is dialled no sooner for the loss, but at once when the session is resumed, once until it is up again} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::RESUME_DELAYS_MS {30 60 120}
        ::mxr::joined
        c conn connect
        c conn fire_state connected
        set was [c conn get_netchanged]
        set out {}
        foreach step {gone gone back  off gone back gone back  up gone back  off gone back} {
            switch -- $step {
                gone { ::mxr::ws::event [dict create type close code 1006 reason gone]; ::mxr::wait 60 }
                back { ::mxr::sfu [dict create type Reconnected] }
                off { c conn fire_state waiting }
                up { c conn fire_state connected }
            }
            lappend out [expr {[c conn get_netchanged] - $was}]
        }
        set out
    } -result {1 1 1 1 1 2 2 2 2 3 3 3 3 4}

test matrixrtc-of-two-offers-in-a-row-the-last-is-answered \
    {two offers of the SFU before our first answer is made (two resumes that arrived together): the first one's answer is not sent, the last one's is; the next offer alone is answered; an answer that never came holds none back for good} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set sub [lindex [mockmedia::calls CreatePeer] 0 0]
        set out {}
        foreach step {{o o a1 a2} {o a3} {o wait o a4}} {
            foreach s $step {
                switch -glob -- $s {
                    o { ::mxr::sfu [dict create type SubscriberOffer sdp "v=0 sub"] }
                    wait { set was [::tacky_matrixrtc::PubWaitMs]
                        set ::tacky::xmpp::client::matrixrtc::PUB_WAIT_MS 1
                        after 5 }
                    default { mockmedia::drive localDescription $sub $s answer; ::mxg::pump }
                }
            }
            lappend out [lmap a [::mxr::lk::calls session answer] { lindex $a end }]
        }
        set out
    } -result {a2 {a2 a3} {a2 a3 a4}}

# Bob's DM is another room from now on, ENCRYPTED or not.
proc ::mxr::movesTo {encrypted} {
    dict for {id r} $::mxg::Rooms {
        if {[dict get $r jid] eq $::mxg::BOBJID} { dict set ::mxg::Rooms $id jid gone@mx.example }
    }
    dict unset ::mxr::Room $::mxg::BOBJID
    return [::mxg::newRoom $::mxg::BOBJID 1 $encrypted [dict create $::mxg::ME join $::mxg::BOB join]]
}

test matrixrtc-a-chat-moved-to-another-room-during-the-call-is-left \
    {the DM becomes another, unencrypted room during our call: a call event of the new room has the gateway asked which it is now; the call is left, our delayed leave fired in the old room, nothing of ours written into the new one; an event of the old room, come late, is no reason and no member} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set old [::mxg::roomOfJid $::mxg::BOBJID]
        ::mxr::deliverAll [::mxr::stateMsg $::mxg::BOBJID $::mxr::A {$late} !before:matrix.org $::mxg::BOB \
            [::mxg::M jobj] -state_key "_$::mxg::BOB\_BOBPHONEAA"]
        ::mxg::pump
        set out [list [llength [::mxr::ev <Left>]] [dict get [c groupcall status -jid $::mxg::BOBJID] active]]
        set n [llength [::mxr::sends $::mxr::A]]
        ::mxr::movesTo 0
        ::mxr::bobJoins $::mxg::BOBJID
        lappend out [lmap e [::mxr::ev <Left>] { dict get $e -reason }] \
            [expr {[llength [::mxr::sends $::mxr::A]] - $n}] [lsort -unique [lmap a [::mxr::delayedActions] { lindex $a 1 }]] \
            [c groupcall in_call -jid $::mxg::BOBJID]
    } -result {0 1 {{the chat is another room now}} 0 send 0}

# Bob's call and ring in the DM's new room during our call in the old one, the
# gateway failing to say which room it is.
foreach {mxr_name mxr_then mxr_res} {
    asked-again { set ::mxr::roomFails 0; c matrixrtc LookAtRoom $::mxg::BOBJID; ::mxg::pump } {{the chat is another room now}}
    call-over-first { c groupcall leave -jid $::mxg::BOBJID; ::mxr::wait 20 } left
} {
    test matrixrtc-events-of-a-new-room-outlast-the-gateways-error-$mxr_name \
        {call events of another room, held while the gateway is asked and answered with an error: they are taken once it names the new room, or once our call is over, and the ring in them rings} \
        {*}$::mxr::env -body [string map [list @THEN@ $mxr_then] {
            ::mxr::joined
            set was $::tacky::xmpp::client::matrixrtc::ROOM_WAIT_MS
            set ::tacky::xmpp::client::matrixrtc::ROOM_WAIT_MS 0
            ::mxr::movesTo 1
            set ::mxr::roomFails 1
            rename ::mxg::gw::room-info ::mxr::roomInfoWas
            proc ::mxg::gw::room-info {cl s q to} {
                if {$::mxr::roomFails} { ::mxg::refuse $cl $s remote-server-timeout; return }
                ::mxr::roomInfoWas $cl $s $q $to
            }
            try {
                ::mxr::bobJoins $::mxg::BOBJID
                ::mxr::bobRings $::mxg::BOBJID
                ::mxg::pump
                set out [list [llength [::mxr::ev <Invited>]] [c groupcall in_call -jid $::mxg::BOBJID]]
                @THEN@
                lappend out [lmap e [::mxr::ev <Left>] { dict get $e -reason }] [llength [::mxr::ev <Invited>]] \
                    [llength [lsearch -all -glob [c matrixrtc LiveKeys $::mxg::BOBJID] $::mxg::BOB*]]
            } finally {
                rename ::mxg::gw::room-info {}
                rename ::mxr::roomInfoWas ::mxg::gw::room-info
                set ::tacky::xmpp::client::matrixrtc::ROOM_WAIT_MS $was
            }
            set out
        }] -result [list 0 1 $mxr_res 1 1]
}

test matrixrtc-a-membership-is-not-written-again-into-another-room \
    {the delayed leave fired while we were away and the chat is another room by now: our membership is not written there, the call is left} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set n [llength [::mxr::sends $::mxr::A]]
        ::mxr::movesTo 0
        c matrixrtc Again $::mxg::BOBJID
        ::mxg::pump
        list [expr {[llength [::mxr::sends $::mxr::A]] - $n}] [lmap e [::mxr::ev <Left>] { dict get $e -reason }]
    } -result {0 {{the chat is another room now}}}

test matrixrtc-a-call-is-in-the-room-the-gateway-names \
    {the room we knew the DM as is gone and the gateway names a new one: `start` holds the call in it (the room of the call's id and of the token), and a member of the old room's call is none of this one} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        set old [::mxg::roomOfJid $::mxg::BOBJID]
        set new [::mxr::movesTo 1]
        c groupcall start -chat $::mxg::BOBJID
        ::mxg::pump
        list [expr {$old ne $new}] [expr {[c matrixrtc RoomId $::mxg::BOBJID] eq $new}] \
            [lsearch -all -inline -glob [c matrixrtc LiveKeys $::mxg::BOBJID] $::mxg::BOB*]
    } -result {1 1 {}}

# ---- leaving ------------------------------------------------------------------------------

test matrixrtc-leaving-ends-our-membership-and-cancels-the-switch \
    {leave sends our empty membership, cancels the delayed leave, tells the SFU, closes the socket and both pcs, frees the native objects, logs the call in the chat, says <Left> and an ended <State> (then idle: bob is still in the call), and keeps no row} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set row [llength [dict keys [[c store] module_prefix [c account_id] matrixrtc]]]
        set n [llength [::mxr::ev <State>]]
        c groupcall leave -jid $::mxg::BOBJID
        ::mxg::pump
        set phases [lmap e [lrange [::mxr::ev <State>] $n end] { dict get $e -phase }]
        set mem [lindex [::mxr::sends $::mxr::A] end]
        list $row [::mxg::M jtext [lindex $mem 4]] [lindex $mem 3] [lsort -unique [lmap a [::mxr::delayedActions] { lindex $a 1 }]] \
            [llength [::mxr::lk::calls session leave]] [dict get [lindex $::mxr::ws::Conns end] closed] \
            [llength [mockmedia::calls ClosePeer]] [lsort [lmap c [lsearch -all -inline -index 1 $::mxr::lk::Log free] { lindex $c 0 }]] \
            [lmap c [calls_logged $::mxg::BOBJID] { lindex $c 0 }] [lmap e [::mxr::ev <Left>] { dict get $e -reason }] \
            [lindex $phases 0] [lindex $phases end] \
            [llength [dict keys [[c store] module_prefix [c account_id] matrixrtc]]] \
            [c groupcall in_call -jid $::mxg::BOBJID]
    } -result {1 {{}} {} cancel 1 1 2 {cryptor policy session} ended left ended idle 0 0}

test matrixrtc-leaving-releases-the-frame-contexts-after-the-hooks \
    {leaving closes the pcs before it clears their frame hooks (a hook cleared first would let the frames still on their way out leave in the clear), then releases each context the cryptor gave and frees it} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set ::mxr::lk::Log {}
        mockmedia::reset
        c groupcall leave -jid $::mxg::BOBJID
        ::mxg::pump
        set order [lmap c [mockmedia::log] {
            set op [lindex $c 0]
            if {$op ni {SetFrameTransform ClosePeer}} continue
            set op
        }]
        list $order [lindex [mockmedia::calls SetFrameTransform] 0 2] \
            [lmap c [::mxr::lk::calls cryptor release] { lindex $c 0 }] \
            [llength [::mxr::lk::calls cryptor free]]
    } -result {{ClosePeer ClosePeer SetFrameTransform SetFrameTransform} 0 {8192 8192} 1}

test matrixrtc-a-key-before-the-joinresponse-waits-for-it \
    {bob's call key arriving over Olm while we connect (no JoinResponse yet) is set in the cryptor for his identity once the call's frame encryption opens} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID -video 0
        ::mxg::pump
        set dev [::mxg::devOf c]
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        set k [::mxg::M jobj index [::mxg::M jint 2] key [::mxg::M jstr [::mxg::M b64 [string repeat B 32]]]]
        ::mxg::peer::olm BOBPHONEAA $dev io.element.call.encryption_keys [::mxg::M jobj room_id [::mxg::M jstr $room] \
            media_key $k keys [::mxg::M jarr $k] member [::mxg::M jobj claimed_device_id [::mxg::M jstr BOBPHONEAA]]]
        ::mxg::pump
        set before [llength [::mxr::lk::calls cryptor set_key]]
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:$dev" \
            ice_servers {} participants [list [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA"]]]
        ::mxg::pump
        set theirs [lmap c [::mxr::lk::calls cryptor set_key] {
            if {[lindex $c 1] ne "$::mxg::BOB:BOBPHONEAA"} continue
            list [lindex $c 2] [string index [lindex $c 3] 0]
        }]
        list $before $theirs
    } -result {0 {{2 B}}}

test matrixrtc-the-sockets-error-and-close-are-one-loss \
    {an error then the close of the SFU's socket resume once, with the error's words; a late event of the socket given up is nothing} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set old [lindex $::mxr::ws::Conns end]
        ::mxr::ws::event [dict create type error error "connection reset"]
        ::mxr::ws::event [dict create type close code 1006 reason "" clean 0]
        ::mxr::wait 700
        set n [llength $::mxr::ws::Conns]
        {*}[dict get [dict get $old opts] -event] [dict get $old handle] [dict create type close code 1006 reason "" clean 0]
        ::mxg::pump
        list $n [llength $::mxr::ws::Conns] [lindex [::mxr::lk::calls session connect_url] end end]
    } -result {2 2 1}

test matrixrtc-a-track-of-nobody-is-not-played \
    {a subscribed track whose participant the SFU never named is neither bound nor played} \
    {*}$::mxr::env -body {
        ::mxr::joined
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        ::mxr::sfu [dict create type SubscriberOffer sdp "v=0\r\na=mid:0\r\na=msid:PA_x|TR_x TR_x\r\n"]
        ::mxg::pump
        mockmedia::drive remoteTrack $sub audio
        ::mxg::pump
        list [llength [::mxr::lk::calls cryptor bind_track]] [::mxr::played]
    } -result {0 0}

test matrixrtc-a-pages-report-finds-the-pc-by-its-sid \
    {calls.tcl's RemotePc asks matrixrtc for a sid of its pcs (<chat>#sub, <chat>#pub); an unknown one is none} \
    {*}$::mxr::env -body {
        ::mxr::joined
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        list [expr {[c matrixrtc RemotePc "$::mxg::BOBJID#sub"] eq $sub}] \
            [expr {[c matrixrtc RemotePc "$::mxg::BOBJID#pub"] eq $pub}] \
            [c matrixrtc RemotePc "nobody#sub"] [c matrixrtc RemotePc nosharp]
    } -result {1 1 {} {}}

test matrixrtc-a-call-left-by-a-crash-fires-its-delayed-leave-at-the-next-start \
    {a resume row from an earlier run (its delayed leave's id) makes the next <Ready> ask the gateway to send that delayed leave now, and the row goes} \
    {*}$::mxr::env -body {
        ::mxr::up
        set ::mxr::Delayed [dict create d-old [list c x y z w]]
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] matrixrtc \
            rtc/!r:matrix.org/m.call [dict create jid $::mxg::BOBJID gw mx.example member_id m delay_id d-old key_index 0 joined_ts 1]]]
        # A fresh module over the store, as the next start makes it.
        tacky_matrixrtc ::mxr::m2 -client c
        ::mxr::m2 OnReady
        ::mxg::pump
        ::mxr::m2 destroy
        list [::mxr::delayedActions] [llength [dict keys [[c store] module_prefix [c account_id] matrixrtc]]]
    } -result {{{d-old send}} 0}

# ---- groupcall's verbs ----------------------------------------------------------------------

test matrixrtc-groupcall-verbs-on-a-matrix-chat-are-matrixrtcs \
    {groupcall status, participants, get, list and invite on a Matrix chat answer MatrixRTC's (mode sfu, kind matrixrtc), decline of a Matrix ring settles its row without a XEP-0482 reject, while a room of a XMPP service stays Muji's} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobRings $::mxg::BOBJID
        set row [lindex [lmap r [::mxg::rows c $::mxg::BOBJID] { if {[dict get $r invite] eq ""} continue; set r }] 0]
        c groupcall decline -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID [dict get $row timestamp]]
        ::mxg::pump
        set st [lindex [c groupcall get -jid $::mxg::BOBJID] 0]
        list [dict get [c groupcall status -jid $::mxg::BOBJID] mode] \
            [lmap p [c groupcall participants -jid $::mxg::BOBJID] { dict get $p nick }] \
            [dict get $st kind] [dict get $st phase] [dict get $st count] \
            [catch {c groupcall invite -jid $::mxg::BOBJID -to romeo@montague.lit}] \
            [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r invite_state }] \
            [llength [lsearch -all -index 0 $::mxg::Events message]] \
            [dict get [c groupcall status -jid room@conference.capulet.lit] mode]
    } -result {sfu @bob:matrix.org matrixrtc idle 1 1 declined 0 mesh}

# ---- generation B, the sealed ring, the token's request --------------------------------

# Bob's generation B membership (sticky) in JID's room, and the slot.
proc ::mxr::bobJoinsB {jid {sticky 3600000} {membership join}} {
    set c [::mxg::M jobj slot_id [::mxg::M jstr m.call#ROOM] \
        member [::mxg::M jobj user_id [::mxg::M jstr $::mxg::BOB] device_id [::mxg::M jstr BOBPHONEAA] \
            id [::mxg::M jstr bobmember1] membership [::mxg::M jstr $membership]] \
        application [::mxg::M jobj type [::mxg::M jstr m.call] intent [::mxg::M jstr audio]] \
        transports [::mxg::M jobj published [::mxg::M jarr [::mxg::M jobj type [::mxg::M jstr m.livekit] \
            url [::mxg::M jstr wss://sfu.matrix.org] server_name [::mxg::M jstr matrix.org]]]] \
        sticky_key [::mxg::M jstr bobmember1]]
    roomEvent $jid m.rtc.member $::mxg::BOB $c -sticky_ms $sticky
}
proc ::mxr::slot {jid open} {
    set c [expr {$open ? [::mxg::M jobj application [::mxg::M jobj type [::mxg::M jstr m.call]] \
        encryption [::mxg::M jobj type [::mxg::M jstr m.per_member]]] : [::mxg::M jobj]}]
    roomEvent $jid m.rtc.slot $::mxg::BOB $c -state_key m.call#ROOM
}

test matrixrtc-a-generation-b-member-counts-while-sticky-and-its-slot-open \
    {bob's sticky m.rtc.member counts only once the room's m.call#ROOM slot is open (with per-member encryption in an encrypted room), and stops counting when the slot closes or his stickiness runs out} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoinsB $::mxg::BOBJID
        set out [list [dict get [c groupcall status -jid $::mxg::BOBJID] count]]
        ::mxr::slot $::mxg::BOBJID 1
        lappend out [dict get [c groupcall status -jid $::mxg::BOBJID] count]
        ::mxr::slot $::mxg::BOBJID 0
        lappend out [dict get [c groupcall status -jid $::mxg::BOBJID] count]
        ::mxr::slot $::mxg::BOBJID 1
        ::mxr::bobJoinsB $::mxg::BOBJID 50
        after 80
        lappend out [dict get [c groupcall status -jid $::mxg::BOBJID] count]
    } -result {0 1 0 0}

test matrixrtc-joining-a-generation-b-call-writes-b-with-the-gateways-token \
    {bob in generation B: our membership is a sticky org.matrix.msc4143.rtc.member (member id, our device, bob's transport published), our delayed leave its leave form, the token is the gateway's <livekit-token/> for the room and our member id, and the SFU is bob's transport} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::slot $::mxg::BOBJID 1
        ::mxr::bobJoinsB $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        set mem [::mxr::sends org.matrix.msc4143.rtc.member]
        lassign [lindex $mem 0] to key sticky delay leave
        lassign [lindex $mem 1] to key sticky2 delay2 join
        set tok [lsearch -inline -index 1 $::mxr::Sends livekit-token]
        list [llength $mem] $sticky $delay [::mxg::M jval $leave member membership] \
            $sticky2 $delay2 [::mxg::M jval $join member membership] \
            [expr {[::mxg::M jval $join member device_id] eq [::mxg::devOf c]}] \
            [expr {[::mxg::M jval $join sticky_key] eq [::mxg::M jval $join member id]}] \
            [::mxg::M jval [lindex [::mxg::M jlist [::mxg::M jget $join transports published]] 0] url] \
            [expr {[lindex $tok 2] eq [::mxg::roomOfJid $::mxg::BOBJID]}] \
            [expr {[lindex $tok 3] eq [::mxg::M jval $join member id]}] \
            [llength $::mxr::http::Asked] [dict get [lindex $::mxr::ws::Conns 0] url]
    } -result {2 3600000 8000 leave 3600000 {} join 1 1 wss://sfu.matrix.org 1 1 0 wss://sfu.matrix.org/rtc?access_token=JWT-B&protocol=17}

test matrixrtc-a-ring-sealed-in-megolm-rings-too \
    {in the encrypted DM a ring that comes inside Megolm (matrix.tcl opens it) rings as one in the clear does} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        # The room key first (its Olm sender's keys asked), then the ring.
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::pump
        ::mxg::peer::sayContent BOBPHONEAA $room org.matrix.msc4075.rtc.notification \
            [::mxg::M jobj notification_type [::mxg::M jstr ring] lifetime [::mxg::M jint 30000] \
                sender_ts [::mxg::M jint [clock milliseconds]]] $g
        ::mxg::pump
        list [llength [::mxr::ev <Invited>]] [lmap r [::mxg::rows c $::mxg::BOBJID] { dict getdef [dict get $r invite] kind "" }]
    } -result {1 call}

# A legacy m.call.* call and a MatrixRTC call crossing in one DM (plain,
# so our legacy events are the gateway's <event/>s, ::mxg::Events).
# ENCRYPTED 1 where a MatrixRTC call of ours is to go.
proc ::mxr::plainDm {{encrypted 0}} {
    ::mxg::up c
    ::mxg::newRoom $::mxg::BOBJID 1 $encrypted [dict create $::mxg::ME join $::mxg::BOB join]
}
proc ::mxr::sdp {} {
    return "v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:bob1\r\na=ice-pwd:bobpwdbobpwdbobpwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:actpass\r\na=mid:0\r\na=sendrecv\r\n"
}
# (Inside Megolm in an encrypted DM, both ways.)
proc ::mxr::legacyInvite {room {id legacy1}} {
    set invite [::mxg::M jobj call_id [::mxg::M jstr $id] party_id [::mxg::M jstr BOBPARTY] \
        version [::mxg::M jstr 1] lifetime [::mxg::M jint 60000] \
        offer [::mxg::M jobj type [::mxg::M jstr offer] sdp [::mxg::M jstr [::mxr::sdp]]]]
    if {[dict get $::mxg::Rooms $room encrypted]} {
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::peer::sayContent BOBPHONEAA $room m.call.invite $invite $g
    } else {
        ::mxg::fromBob $room m.call.invite $invite
    }
    ::mxg::pump
}
# Our legacy events of TYPE: {call_id reason}.
proc ::mxr::legacySent {type} {
    set out {}
    foreach e $::mxg::Events {
        if {[lindex $e 0] eq "message" && [lindex $e 3] eq $type} { lappend out [lindex $e 5] }
    }
    foreach r [::mxg::peer::read BOBPHONEAA] { if {[lindex $r 0] eq $type} { lappend out [lindex $r 1] } }
    lmap x $out { list [::mxg::M jval $x call_id] [::mxg::M jval $x reason] }
}
proc ::mxr::crossed {} {
    lmap e [::mxr::ev <Warning>] { if {[dict getdef $e -code ""] ne "call-crossed"} continue; dict get $e -jid }
}

# Element Call sends its media in the clear in a room without encryption,
# and we never do: neither side would hear the other but as noise.
test matrixrtc-a-room-without-encryption-has-no-call-for-us \
    {join and start in a room or DM the gateway says is not encrypted are refused with <Warning> -code room-unencrypted and <Left> (a start with <StartFailed> too), and nothing is sent into the room; once it is encrypted the join goes} \
    {*}$::mxr::env -body {
        set room [::mxr::plainDm]
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        c groupcall start -chat $::mxg::BOBJID
        ::mxg::pump
        set out [list [lmap e [::mxr::ev <Warning>] { list [dict get $e -kind] [dict get $e -code] }] \
            [llength [::mxr::ev <Left>]] [llength [::mxr::ev <StartFailed>]] [llength $::mxr::Sends] \
            [c groupcall in_call -jid $::mxg::BOBJID]]
        dict set ::mxg::Rooms $room encrypted 1
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        lappend out [llength [::mxr::ev <Warning>]] [c groupcall in_call -jid $::mxg::BOBJID]
    } -result {{{matrixrtc room-unencrypted} {matrixrtc room-unencrypted}} 2 1 0 0 2 1}

# The peer left the encrypted chat and opened another: one address, two rooms.
foreach {mxr_name mxr_known} {known 1 by-its-lines-only 0} {
    test matrixrtc-a-chat-that-is-another-room-now-without-encryption-$mxr_name \
        {a DM that was encrypted is a new room without encryption: join and start are refused room-unencrypted and nothing of the call is written, by the room's row or by the chat's encrypted lines alone; a room that turns encrypted takes the call} \
        {*}$::mxr::env -body [string map [list @KNOWN@ $mxr_known] {
            set old [::mxr::plainDm 1]
            c message send -chat $::mxg::BOBJID -body hello
            ::mxg::pump
            set enc [c matrix ChatWasEncrypted $::mxg::BOBJID]
            if {!@KNOWN@} {
                # As a start finds it that has the lines and no row.
                c.matrix.rows Del room/$old
                c.matrix.chatrooms SealedSeen $::mxg::BOBJID
            }
            dict unset ::mxg::Rooms $old
            set new [::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join]]
            foreach verb {{join -jid} {start -chat}} {
                c groupcall {*}$verb $::mxg::BOBJID
                ::mxg::pump
            }
            set out [list $enc [lmap e [::mxr::ev <Warning>] { dict get $e -code }] [llength $::mxr::Sends] \
                [c groupcall in_call -jid $::mxg::BOBJID]]
            dict set ::mxg::Rooms $new encrypted 1
            c groupcall join -jid $::mxg::BOBJID
            ::mxg::pump
            lappend out [c groupcall in_call -jid $::mxg::BOBJID]
        }] -result {1 {room-unencrypted room-unencrypted} 0 0 1}
}

test matrixrtc-a-call-asked-before-the-room-join-waits-for-it \
    {a call asked in a room the gateway has us not in yet: nothing is written; once the join is through, an encrypted room's call goes, one without encryption is refused room-unencrypted, and with no join at all it fails after ROOM_WAIT_MS} \
    {*}$::mxr::env -body {
        ::mxg::up c
        set was [list $::tacky::xmpp::client::matrixrtc::ROOM_WAIT_MS $::tacky::xmpp::client::matrixrtc::ROOM_ASK_MS]
        set ::tacky::xmpp::client::matrixrtc::ROOM_ASK_MS 20
        set out {}
        foreach {name encrypted} {sealed 1 clear 0 none ""} {
            set ::tacky::xmpp::client::matrixrtc::ROOM_WAIT_MS [expr {$name eq "none" ? 60 : 15000}]
            set room "!$name%matrix.org@[jid domain $::mxg::BOBJID]"
            set ::mxr::Sends {}
            c groupcall join -jid $room
            ::mxg::pump
            set early [llength $::mxr::Sends]
            if {$encrypted ne ""} { ::mxg::newRoom $room 0 $encrypted [dict create $::mxg::ME join $::mxg::BOB join] }
            after 100
            ::mxg::pump; after 30; ::mxg::pump
            lappend out [list $early [expr {[llength $::mxr::Sends] > 0}] [c groupcall in_call -jid $room] \
                [lmap e [::mxr::ev <Warning>] { list [dict getdef $e -code ""] [dict get $e -reason] }]]
        }
        lassign $was ::tacky::xmpp::client::matrixrtc::ROOM_WAIT_MS ::tacky::xmpp::client::matrixrtc::ROOM_ASK_MS
        set out
    } -result {{0 1 1 {}} {0 0 0 {{room-unencrypted {the room is not encrypted, and no call of ours goes without encryption}}}} {0 0 0 {{room-unencrypted {the room is not encrypted, and no call of ours goes without encryption}} {{} {we are not in the room}}}}}

test matrixrtc-a-call-to-someone-with-no-chat-begins-it-encrypted \
    {groupcall start to a Matrix user we have no chat with: the chat is begun with encryption before the membership or the ring is written; with matrix_encrypt_dms off the call is refused room-unencrypted and nothing is written; a join there makes no chat} \
    {*}$::mxr::env -body {
        ::mxg::up c
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        set out [list [dict size $::mxg::Rooms] [lmap e [::mxr::ev <Warning>] { dict get $e -reason }]]
        [c cget -owner] setting set -key matrix_encrypt_dms -value 0
        c groupcall start -chat $::mxg::BOBJID
        ::mxg::pump
        lappend out [dict size $::mxg::Rooms] [llength $::mxr::Sends] [dict get [lindex [::mxr::ev <Warning>] end] -code]
        [c cget -owner] setting set -key matrix_encrypt_dms -value 1
        c groupcall start -chat $::mxg::BOBJID
        ::mxg::pump
        lappend out [lmap {i r} $::mxg::Rooms { dict get $r encrypted }] [expr {[llength $::mxr::Sends] > 0}] \
            [c groupcall in_call -jid $::mxg::BOBJID]
    } -result {0 {{there is no such chat}} 0 0 room-unencrypted 1 1 1}

test matrixrtc-leaving-while-the-room-is-asked-joins-nothing \
    {a leave before the gateway said whether the room is encrypted: its answer joins nothing and warns of nothing} \
    {*}$::mxr::env -body {
        ::mxr::plainDm
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID
        c groupcall leave -jid $::mxg::BOBJID
        ::mxg::pump
        list [llength [::mxr::ev <Warning>]] [llength $::mxr::Sends] [c groupcall in_call -jid $::mxg::BOBJID]
    } -result {0 0 0}

test matrixrtc-crossing-a-legacy-invite-first-keeps-ringing-and-declines-the-ring \
    {the first call rings: bob's legacy m.call.invite rings the call module; his MatrixRTC ring in the same DM after it does not ring (no <Invited>), is declined with MSC4310 (its row declined) and told as a <Warning> -code call-crossed; the legacy call rings on} \
    {*}$::mxr::env -body {
        set room [::mxr::plainDm]
        ::mxr::legacyInvite $room
        ::mxr::bobJoins $::mxg::BOBJID
        set ring [::mxr::bobRings $::mxg::BOBJID]
        ::mxg::pump
        set d [lindex [::mxr::sends org.matrix.msc4310.rtc.decline] 0 4]
        list [lmap e [calls_events] { lrange $e 0 2 }] [llength [::mxr::ev <Invited>]] \
            [expr {[::mxg::M jval $d m.relates_to event_id] eq $ring}] \
            [lmap r [::mxg::rows c $::mxg::BOBJID] { if {[dict get $r invite] eq ""} continue; dict get $r invite_state }] \
            [::mxr::crossed] [::mxr::legacySent m.call.hangup]
    } -result {{{<Incoming> -sid legacy1}} 0 1 declined bob%matrix.org@mx.example {}}

test matrixrtc-crossing-a-ring-first-turns-the-legacy-invite-away-busy \
    {the first call rings: bob's MatrixRTC ring rings groupcall; his legacy m.call.invite in the same DM after it never rings the call module and is answered m.call.hangup user_busy, told as a <Warning> -code call-crossed; the ring rings on} \
    {*}$::mxr::env -body {
        set room [::mxr::plainDm 1]
        c matrix RoomInfo $::mxg::BOBJID list
        ::mxg::pump
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobRings $::mxg::BOBJID
        ::mxr::legacyInvite $room
        list [llength [::mxr::ev <Invited>]] [lmap e [calls_events] { lrange $e 0 2 }] \
            [::mxr::legacySent m.call.hangup] [::mxr::crossed] \
            [lmap r [::mxg::rows c $::mxg::BOBJID] { if {[dict get $r invite] eq ""} continue; dict get $r invite_state }]
    } -result {1 {} {{legacy1 user_busy}} bob%matrix.org@mx.example {{}}}

test matrixrtc-crossing-a-ring-first-in-a-dm-without-encryption-leaves-the-legacy-invite \
    {the same in a DM that is not encrypted, where his MatrixRTC call is none we can join: his legacy invite rings beside it and is not answered busy} \
    {*}$::mxr::env -body {
        set room [::mxr::plainDm]
        c matrix RoomInfo $::mxg::BOBJID list
        ::mxg::pump
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobRings $::mxg::BOBJID
        ::mxr::legacyInvite $room
        list [llength [::mxr::ev <Invited>]] [lmap e [calls_events] { lrange $e 0 2 }] \
            [::mxr::legacySent m.call.hangup] [::mxr::crossed] \
            [lmap r [::mxg::rows c $::mxg::BOBJID] { if {[dict get $r invite] eq ""} continue; dict get $r invite_state }]
    } -result {1 {{<Incoming> -sid legacy1}} {} {} {{}}}

test matrixrtc-crossing-our-call-first-turns-the-legacy-invite-away-busy \
    {the first call rings: while our MatrixRTC call in the DM is starting (our ring sent), bob's legacy m.call.invite is answered m.call.hangup user_busy and never rings; our call goes on} \
    {*}$::mxr::env -body {
        ::mxr::up
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        c groupcall start -chat $::mxg::BOBJID
        ::mxg::pump
        ::mxr::legacyInvite $room
        list [lmap e [calls_events] { lrange $e 0 2 }] [::mxr::legacySent m.call.hangup] [::mxr::crossed] \
            [c groupcall in_call -jid $::mxg::BOBJID]
    } -result {{} {{legacy1 user_busy}} bob%matrix.org@mx.example 1}

test matrixrtc-crossing-our-legacy-call-gives-way-to-the-peers-rtc-call \
    {our legacy call to bob unanswered when bob answers with a MatrixRTC call (Element X has no legacy calls): ours is hung up (m.call.hangup, <Ended>), no ring, and his MatrixRTC call is joined (its room state read, our membership sent), told as a <Warning> -code call-crossed} \
    {*}$::mxr::env -body {
        set room [::mxr::plainDm 1]
        set sid [c calls start -to $::mxg::BOBJID]
        ::mxg::pump
        mockmedia::drive localDescription [lindex [lindex [mockmedia::calls CreatePeer] end] 0] [::mxr::sdp] offer
        ::mxg::pump
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobRings $::mxg::BOBJID
        ::mxg::pump
        list [expr {[lindex [::mxr::legacySent m.call.hangup] 0 0] eq $sid}] \
            [lmap e [calls_events] { lindex $e 0 }] [llength [::mxr::ev <Invited>]] [::mxr::crossed] \
            [c groupcall in_call -jid $::mxg::BOBJID] [llength [::mxr::sends $::mxr::A]]
    } -result {1 {<Outgoing> <Ended>} 0 bob%matrix.org@mx.example 1 2}

test matrixrtc-crossing-our-legacy-call-stays-in-a-dm-without-encryption \
    {the same in a DM that is not encrypted, where no MatrixRTC call of ours goes: our legacy call is kept, his ring rings as any other and nothing is joined} \
    {*}$::mxr::env -body {
        set room [::mxr::plainDm]
        set sid [c calls start -to $::mxg::BOBJID]
        ::mxg::pump
        mockmedia::drive localDescription [lindex [lindex [mockmedia::calls CreatePeer] end] 0] [::mxr::sdp] offer
        ::mxg::pump
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobRings $::mxg::BOBJID
        ::mxg::pump
        list [expr {[lindex [::mxr::legacySent m.call.hangup] 0 0] eq $sid}] \
            [lmap e [calls_events] { lindex $e 0 }] [llength [::mxr::ev <Invited>]] [::mxr::crossed] \
            [c groupcall in_call -jid $::mxg::BOBJID] [llength [::mxr::sends $::mxr::A]]
    } -result {0 <Outgoing> 1 {} 0 0}

# The Fable review of r13, M12: a third member of a DM-shaped room ringing is
# not the peer answering our legacy call.
test matrixrtc-crossing-a-third-members-ring-does-not-take-our-legacy-call \
    {our legacy call to bob unanswered when carol, a third member of the DM's room, rings a MatrixRTC call: ours is not hung up, her call is not joined, her ring rings as any other} \
    {*}$::mxr::env -body {
        ::mxg::up c
        set room [::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join @carol:matrix.org join]]
        set sid [c calls start -to $::mxg::BOBJID]
        ::mxg::pump
        mockmedia::drive localDescription [lindex [lindex [mockmedia::calls CreatePeer] end] 0] [::mxr::sdp] offer
        ::mxg::pump
        set carol @carol:matrix.org
        set mc [::mxg::M jobj application [::mxg::M jstr m.call] call_id [::mxg::M jstr ""] \
            scope [::mxg::M jstr m.room] device_id [::mxg::M jstr CAROLDEV] \
            membershipID [::mxg::M jstr "$carol:CAROLDEV"] \
            created_ts [::mxg::M jint [expr {[clock milliseconds] - 1000}]] expires [::mxg::M jint 14400000] \
            focus_active [::mxg::M jobj type [::mxg::M jstr livekit] focus_selection [::mxg::M jstr oldest_membership]] \
            foci_preferred [::mxg::M jarr [::mxg::M jobj type [::mxg::M jstr livekit] \
                livekit_service_url [::mxg::M jstr https://rtc.matrix.org/livekit/jwt] \
                livekit_alias [::mxg::M jstr [::mxg::roomOfJid $::mxg::BOBJID]]]] \
            m.call.intent [::mxg::M jstr audio]]
        ::mxr::roomEvent $::mxg::BOBJID $::mxr::A $carol $mc -state_key "_$carol\_CAROLDEV"
        ::mxr::roomEvent $::mxg::BOBJID org.matrix.msc4075.rtc.notification $carol \
            [::mxg::M jobj notification_type [::mxg::M jstr ring] lifetime [::mxg::M jint 30000] \
                sender_ts [::mxg::M jint [clock milliseconds]] call_intent [::mxg::M jstr audio] \
                m.mentions [::mxg::M jobj user_ids [::mxg::M jarr [::mxg::M jstr $::mxg::ME]]]]
        ::mxg::pump
        list [::mxr::legacySent m.call.hangup] [lmap e [calls_events] { lindex $e 0 }] \
            [llength [::mxr::ev <Invited>]] [c groupcall in_call -jid $::mxg::BOBJID] [llength [::mxr::sends $::mxr::A]]
    } -result {{} <Outgoing> 1 0 0}

test matrixrtc-a-ring-answered-on-another-device-of-ours-stops-here \
    {bob rings, then our own membership from another device of ours appears in the call: the ring's row reads elsewhere (never missed) and the DM is no longer busy with it} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobRings $::mxg::BOBJID
        set before [list [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r invite_state }] [c matrixrtc Busy $::mxg::BOBJID]]
        set dev OTHERDEV9
        set mc [::mxg::M jobj application [::mxg::M jstr m.call] call_id [::mxg::M jstr ""] \
            scope [::mxg::M jstr m.room] device_id [::mxg::M jstr $dev] membershipID [::mxg::M jstr "$::mxg::ME:$dev"] \
            created_ts [::mxg::M jint [clock milliseconds]] expires [::mxg::M jint 14400000] \
            foci_preferred [::mxg::M jarr [::mxg::M jobj type [::mxg::M jstr livekit] \
                livekit_service_url [::mxg::M jstr https://rtc.matrix.org/livekit/jwt]]]]
        ::mxr::roomEvent $::mxg::BOBJID $::mxr::A $::mxg::ME $mc -state_key "_$::mxg::ME\_$dev"
        list $before [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r invite_state }] [c matrixrtc Busy $::mxg::BOBJID]
    } -result {{{{}} 1} elsewhere 0}

test matrixrtc-old-generation-b-events-are-dropped \
    {generation B events whose stickiness ended over an hour ago are dropped as the next one comes; at most EV_MAX are kept, the oldest received going first} \
    {*}$::mxr::env -body {
        ::mxr::up
        set M ::tacky::xmpp::matrix
        set now [clock milliseconds]
        set mk {apply {{M i recv} {
            set c [${M}::jobj slot_id [${M}::jstr m.call#ROOM] member [${M}::jobj user_id [${M}::jstr @x$i:x] \
                device_id [${M}::jstr D] id [${M}::jstr m$i] membership [${M}::jstr join]] sticky_key [${M}::jstr m$i]]
            dict create type m.rtc.member id \$e$i room "" sender @x$i:x ts $recv state_key "" \
                sticky_ms 3600000 recv $recv content $c
        }}}
        foreach i {1 2 3} { c matrixrtc TakeEvent $::mxg::BOBJID [{*}$mk $M $i [expr {$now - 3 * 3600000}]] state }
        c matrixrtc TakeEvent $::mxg::BOBJID [{*}$mk $M 4 $now] state
        set a [dict size [dict get [set [c matrixrtc info vars Ev]] $::mxg::BOBJID]]
        set ::tacky::xmpp::client::matrixrtc::EV_MAX 2
        foreach i {5 6} { c matrixrtc TakeEvent $::mxg::BOBJID [{*}$mk $M $i [expr {$now + $i}]] state }
        set ::tacky::xmpp::client::matrixrtc::EV_MAX 1024
        lappend a [lsort [dict keys [dict get [set [c matrixrtc info vars Ev]] $::mxg::BOBJID]]]
    } -result {1 {B|@x5:x|m5 B|@x6:x|m6}}

test matrixrtc-a-call-key-sent-again-before-the-join-is-held-once \
    {a live member's key for one index sent five times before our JoinResponse is held once, the last one} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        set M ::tacky::xmpp::matrix
        foreach n {1 2 3 4 5} {
            set k [${M}::jobj index [${M}::jint 0] key [${M}::jstr [${M}::b64 [string repeat [format %c [expr {64 + $n}]] 32]]]]
            c matrixrtc OnKey $::mxg::BOB BOBPHONEAA [${M}::jobj room_id [${M}::jstr $room] media_key $k \
                member [${M}::jobj claimed_device_id [${M}::jstr BOBPHONEAA]] device_id [${M}::jstr BOBPHONEAA]]
        }
        set p [dict get [set [c matrixrtc info vars Sess]] $::mxg::BOBJID pending_keys]
        list [llength $p] [lindex $p end]
    } -result [list 3 [string repeat E 32]]

test matrixrtc-a-call-key-before-our-token-is-held \
    {a live member's key that comes while our token is still asked (the session joining: our membership out, no SFU yet) is held for the JoinResponse, not dropped as one for a call we are not in} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        set ::tacky::xmpp::client::matrixrtc::HttpPost [list apply {{url body private net cmd} {
            lappend ::mxr::http::Asked [list $url $body $private $net]
        }}]
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        set M ::tacky::xmpp::matrix
        set k [${M}::jobj index [${M}::jint 0] key [${M}::jstr [${M}::b64 [string repeat Q 32]]]]
        c matrixrtc OnKey $::mxg::BOB BOBPHONEAA [${M}::jobj room_id [${M}::jstr $room] media_key $k \
            member [${M}::jobj claimed_device_id [${M}::jstr BOBPHONEAA]]]
        set s [dict get [set [c matrixrtc info vars Sess]] $::mxg::BOBJID]
        list [dict get $s state] [llength $::mxr::http::Asked] [llength [dict get $s pending_keys]] \
            [lindex [dict get $s pending_keys] end]
    } -result [list joining 1 3 [string repeat Q 32]]

test matrixrtc-a-pending-ring-is-missed-when-its-lifetime-runs-out \
    {a ring's row still pending past its lifetime and the clock slack reads missed} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::RING_SLACK_MS 0
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobRings $::mxg::BOBJID 60
        set before [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r invite_state }]
        after 120
        ::mxg::pump
        set ::tacky::xmpp::client::matrixrtc::RING_SLACK_MS 20000
        list $before [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r invite_state }]
    } -result {{{}} missed}

test matrixrtc-joining-from-the-ring-row-settles-it \
    {groupcall join with the chat and the ring row's timestamp joins the Matrix call (no Muji room is entered) and the row reads joined once we are in} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxr::bobRings $::mxg::BOBJID
        set row [lindex [lmap r [::mxg::rows c $::mxg::BOBJID] { if {[dict get $r invite] eq ""} continue; set r }] 0]
        c groupcall join -chat $::mxg::BOBJID -message_id [row_id_of c $::mxg::BOBJID [dict get $row timestamp]]
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me identity x ice_servers {} participants {}]
        list [llength [::mxr::sends $::mxr::A]] [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r invite_state }] \
            [c groupcall in_call -jid $::mxg::BOBJID]
    } -result {2 joined 1}

test matrixrtc-the-jwt-request-is-public-json-with-no-redirect \
    {the JWT service's POST goes as application/json under a 10 s deadline and a 16 KiB bound, redirects refused, public addresses only unless private focus is allowed} \
    -body {
        set got {}
        rename ::tacky::http::start ::mxr::httpStartOrig
        proc ::tacky::http::start {h spec} { lappend ::mxr::spec $spec; error stop }
        set ::mxr::spec {}
        set ::mxr::done {}
        set net {proxy "" cafile "" overrides {}}
        ::tacky::xmpp::client::matrixrtc::HttpPostReal https://rtc.example.org/sfu/get {{}} 0 $net {lappend ::mxr::done}
        ::tacky::xmpp::client::matrixrtc::HttpPostReal https://rtc.example.org/sfu/get {{}} 1 $net {lappend ::mxr::done}
        update
        rename ::tacky::http::start {}
        rename ::mxr::httpStartOrig ::tacky::http::start
        set a [lindex $::mxr::spec 0]
        list [dict get $a method] [dict get $a type] [dict get $a timeout_ms] [dict get $a max_bytes] \
            [{*}[dict get $a redirect_allowed] https://elsewhere] [dict getdef $a public 0] \
            [dict getdef [lindex $::mxr::spec 1] public 0] [lmap d $::mxr::done { dict get $d error }]
    } -result {POST application/json 10000 16384 false 1 0 {stop stop}}

test matrixrtc-without-sockets-the-jwt-request-is-the-pages \
    {a host whose transfer backend is not builtin (the browser worker's memory) has the POST made by its transfer as the account, the same JSON, deadline and bound; an answer from another URL (a redirect the page followed), a body over the bound and a failure come back as errors, the status and body as they are otherwise} \
    -body {
        namespace eval ::mxr::owner {}
        proc ::mxr::owner::cmd {sub args} {
            lappend ::mxr::owner::asked $args
            return t1
        }
        set ::mxr::owner::asked {}
        set ::mxr::done {}
        set net {proxy "" cafile "" overrides {}}
        set url https://rtc.example.org/sfu/get
        ::tacky::xmpp::client::matrixrtc::HttpPostHost ::mxr::owner::cmd juliet@capulet.lit $url {{}} 0 $net {lappend ::mxr::done}
        set a [lindex $::mxr::owner::asked 0]
        set cb [dict get [lrange $a 1 end] -command]
        {*}$cb t1 [dict create status ok code 200 body {{"jwt":"J"}} url $url]
        {*}$cb t1 [dict create status ok code 200 body {} url https://elsewhere.example/x]
        {*}$cb t1 [dict create status ok code 200 body [string repeat x 16385]]
        {*}$cb t1 [dict create status error code 0 error timeout]
        list [lindex $a 0] [dict get [lrange $a 1 end] -method] [dict get [lrange $a 1 end] -type] \
            [dict get [lrange $a 1 end] -timeout] [dict get [lrange $a 1 end] -max-bytes] \
            [dict get [lrange $a 1 end] -acc] [dict exists [lrange $a 1 end] -public] \
            [lmap d $::mxr::done { list [dict get $d status] [dict getdef $d error ""] [dict get $d body] }]
    } -result {request POST application/json 10000 16384 juliet@capulet.lit 0 {{200 {} {{"jwt":"J"}}} {0 {redirect refused: https://elsewhere.example/x} {}} {0 {too large} {}} {0 timeout {}}}}

# ---- the integration gaps (lane K) ----------------------------------------------------

# Wait for the call's next tick (TICK_MS) to have run.
proc ::mxr::tick {} {
    after [expr {$::tacky::xmpp::client::matrixrtc::TICK_MS + 100}] {set ::mxr::ticked 1}
    vwait ::mxr::ticked
    ::mxg::pump
}

# A track of PSID subscribed (MID its m-line, KIND audio or video): with
# ANNOUNCE (and PSID bob's, PA_bob) the SFU's ParticipantUpdate lists it
# first with its source (a camera's or a microphone's), as LiveKit does
# before it sends the offer; a screen is watched by choice (SCREEN_OPT_IN),
# and a track whose source is not named yet is held until it is.
proc ::mxr::subTrack {psid mid kind {announce 1}} {
    lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
    if {$announce && $psid eq "PA_bob"} {
        dict lappend ::mxr::Named $psid [dict create sid TR_$mid kind $kind \
            source [expr {$kind eq "video" ? 1 : 2}] muted 0]
        ::mxr::sfu [dict create type ParticipantUpdate participants [list [dict create sid $psid \
            identity "$::mxg::BOB:BOBPHONEAA" tracks [dict get $::mxr::Named $psid]]]]
    }
    ::mxr::sfu [dict create type SubscriberOffer sdp "v=0\r\nm=$kind 9 x 0\r\na=mid:$mid\r\na=msid:$psid|TR_$mid TR_$mid\r\n"]
    ::tacky::media::emit $sub track track tr$mid kind $kind mid $mid
    ::mxg::pump
}

proc ::mxr::bobsKey {index fill} {
    set k [::mxg::M jobj index [::mxg::M jint $index] key [::mxg::M jstr [::mxg::M b64 [string repeat $fill 32]]]]
    ::mxg::peer::olm BOBPHONEAA [::mxg::devOf c] io.element.call.encryption_keys \
        [::mxg::M jobj room_id [::mxg::M jstr [::mxg::roomOfJid $::mxg::BOBJID]] media_key $k \
            member [::mxg::M jobj claimed_device_id [::mxg::M jstr BOBPHONEAA]]]
    ::mxg::pump
}
proc ::mxr::bobsSet {} {
    lmap c [::mxr::lk::calls cryptor set_key] {
        if {[lindex $c 1] ne "$::mxg::BOB:BOBPHONEAA"} continue
        list [lindex $c 2] [string index [lindex $c 3] 0]
    }
}
proc ::mxr::bobNow {} {
    set p [lindex [dict get [lindex [::mxr::ev <State>] end] -participants] 0]
    list [dict getdef $p stream ""] [dict getdef $p encrypted ""] [dict getdef $p video_muted ""]
}

test matrixrtc-a-camera-turned-on-after-the-join-is-video \
    {bob joined with sound alone: his row's video is false till he has a camera's track, and stays true while that is muted; a shared screen makes none} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set mic [dict create sid TR_a kind audio source 2 muted 0]
        lmap tracks [list [list $mic] [list $mic [dict create sid TR_s kind video source 3 muted 0]] \
                [list $mic [dict create sid TR_v kind video source 1 muted 0]] \
                [list $mic [dict create sid TR_v kind video source 1 muted 1]]] {
            ::mxr::sfu [dict create type ParticipantUpdate participants [list [dict create sid PA_bob \
                identity "$::mxg::BOB:BOBPHONEAA" tracks $tracks]]]
            ::mxg::pump
            set p [lindex [dict get [lindex [::mxr::ev <State>] end] -participants] 0]
            list [dict get $p video] [dict get $p video_muted]
        }
    } -result {{0 0} {0 0} {1 0} {1 1}}

test matrixrtc-a-member-out-for-a-moment-is-heard-again \
    {bob's membership ends and comes back while he stays at the SFU: his key (and one that came meanwhile) is set again, his tracks are his to the cryptor again, his picture and mute shown; nobody sends any of it anew} \
    {*}$::mxr::env -body {
        ::mxr::joined
        ::mxr::bobsKey 0 K
        ::mxr::subTrack PA_bob 3 audio
        ::mxr::subTrack PA_bob 4 video
        set was [::mxr::bobNow]
        ::mxr::bobLeaves $::mxg::BOBJID
        ::mxr::bobsKey 1 L
        set out [list [::mxr::bobsSet] [llength [::mxr::lk::calls cryptor bind_track]]]
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxg::pump
        lappend out [::mxr::bobsSet] [lmap c [::mxr::lk::calls cryptor bind_track] { lindex $c 1 }] \
            [expr {[::mxr::bobNow] eq $was}] [lindex $was 1]
    } -result {{{0 K}} 2 {{0 K} {0 K} {1 L}} {tr3 tr4 tr3 tr4} 1 1}

test matrixrtc-a-members-keys-are-kept-for-a-while-only \
    {bob back after GONE_KEYS_MS: his tracks are his again, his old key is not set, and the key he sends just before he is back is} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::GONE_KEYS_MS 30
        ::mxr::joined
        ::mxr::bobsKey 0 K
        ::mxr::subTrack PA_bob 3 audio
        ::mxr::bobLeaves $::mxg::BOBJID
        after 60
        ::mxr::bobsKey 1 L
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxg::pump
        set ::tacky::xmpp::client::matrixrtc::GONE_KEYS_MS 60000
        list [::mxr::bobsSet] [lmap c [::mxr::lk::calls cryptor bind_track] { lindex $c 1 }] [lindex [::mxr::bobNow] 1]
    } -result {{{0 K} {1 L}} {tr3 tr3} 1}

test matrixrtc-a-key-before-its-senders-membership-is-held \
    {a key of a device not in the call: set once its membership comes, not after EARLY_KEY_MS, and at most EARLY_KEYS of them are held, the oldest going first} \
    {*}$::mxr::env -body {
        set was [list $::tacky::xmpp::client::matrixrtc::EARLY_KEY_MS $::tacky::xmpp::client::matrixrtc::EARLY_KEYS]
        ::mxr::joined
        set out {}
        foreach {ms max} {60000 64 30 64 60000 2} {
            set ::tacky::xmpp::client::matrixrtc::EARLY_KEY_MS $ms
            set ::tacky::xmpp::client::matrixrtc::EARLY_KEYS $max
            set ::tacky::xmpp::client::matrixrtc::GONE_KEYS_MS 0
            ::mxr::bobLeaves $::mxg::BOBJID
            set n [llength [::mxr::bobsSet]]
            foreach {i k} {1 L 2 M 3 N} { ::mxr::bobsKey $i $k }
            set early [expr {[llength [::mxr::bobsSet]] - $n}]
            after 40
            ::mxr::bobJoins $::mxg::BOBJID
            ::mxg::pump
            lappend out [list $early [lrange [::mxr::bobsSet] $n end]]
        }
        set ::tacky::xmpp::client::matrixrtc::GONE_KEYS_MS 60000
        lassign $was ::tacky::xmpp::client::matrixrtc::EARLY_KEY_MS ::tacky::xmpp::client::matrixrtc::EARLY_KEYS
        set out
    } -result {{0 {{1 L} {2 M} {3 N}}} {0 {}} {0 {{2 M} {3 N}}}}

test matrixrtc-a-member-who-left-the-sfu-too-brings-new-tracks \
    {bob out of the room's call and off the SFU, then back: his key stands, his old tracks and picture do not} \
    {*}$::mxr::env -body {
        ::mxr::joined
        ::mxr::bobsKey 0 K
        ::mxr::subTrack PA_bob 4 video
        ::mxr::bobLeaves $::mxg::BOBJID
        ::mxr::sfu [dict create type ParticipantUpdate participants [list [dict create sid PA_bob \
            identity "$::mxg::BOB:BOBPHONEAA" state DISCONNECTED tracks {}]]]
        ::mxr::bobJoins $::mxg::BOBJID
        ::mxg::pump
        list [::mxr::bobsSet] [lmap c [::mxr::lk::calls cryptor bind_track] { lindex $c 1 }] [lindex [::mxr::bobNow] 0]
    } -result {{{0 K} {0 K}} tr4 {}}

test matrixrtc-a-track-before-its-participant-is-held-then-played \
    {a subscribed track whose LiveKit participant the SFU has not named yet is held, not dropped, and bound to bob and played once the ParticipantUpdate names bob, a live member} \
    {*}$::mxr::env -body {
        ::mxr::joined
        ::mxr::subTrack PA_bob2 7 audio
        set out [list [llength [::mxr::lk::calls cryptor bind_track]] [::mxr::played]]
        ::mxr::sfu [dict create type ParticipantUpdate participants [list [dict create sid PA_bob2 identity "$::mxg::BOB:BOBPHONEAA" \
            tracks [list [dict create sid TR_7 kind audio source 2 muted 0]]]]]
        lappend out [lmap c [::mxr::lk::calls cryptor bind_track] { lrange $c 1 end }] [::mxr::played]
    } -result [list 0 0 [list [list tr7 "$::mxg::BOB:BOBPHONEAA"]] 1]

test matrixrtc-a-held-track-of-nobody-is-dropped-when-its-time-is-up \
    {a held track whose participant is no live member when HOLD_MS ran out is dropped, and is not played when the SFU names its participant later} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set ::tacky::xmpp::client::matrixrtc::HOLD_MS 0
        ::mxr::subTrack PA_x 8 audio
        ::mxr::tick
        ::mxr::sfu [dict create type ParticipantUpdate participants [list [dict create sid PA_x identity "$::mxg::BOB:BOBPHONEAA"]]]
        list [llength [::mxr::lk::calls cryptor bind_track]] [::mxr::played]
    } -result {0 0}

test matrixrtc-a-member-the-sfu-named-first-is-subscribed-once-their-membership-comes \
    {a LiveKit participant unsubscribed for having no membership is subscribed again when its Matrix membership arrives} \
    {*}$::mxr::env -body {
        ::mxr::joined
        ::mxr::sfu [dict create type ParticipantUpdate participants [list [dict create sid PA_l identity "$::mxg::BOB:BOBLAPTOPB" tracks [list [dict create sid TR_l1]]]]]
        ::mxr::bobJoins $::mxg::BOBJID 500 "" oldest_membership BOBLAPTOPB
        ::mxg::pump
        lmap c [::mxr::lk::calls session subscribe] { lrange $c 1 end }
    } -result {{TR_l1 0} {TR_l1 1}}

test matrixrtc-our-cryptors-undecryptable-report-sends-our-key-again \
    {in transform mode the cryptor's undecryptable event for bob is his frames gone bad (decryptionFailed): our current key goes to his device over Olm again, once in RESEND_MS; his next key makes them ok, and so does a frame of his that opens under the key we have} \
    {*}$::mxr::env -body {
        ::mxr::joined
        proc keys {} {
            llength [lmap g $::mxg::peer::Got { if {[lindex $g 1] ne "io.element.call.encryption_keys"} continue; set g }]
        }
        set out [keys]
        set ::mxr::lk::CrEvents [list [dict create type undecryptable participant "$::mxg::BOB:BOBPHONEAA" index 0]]
        ::mxr::tick
        lappend out [keys] [dict get [::tacky::media::e2ee::status [c matrixrtc E2eeId $::mxg::BOBJID]] "$::mxg::BOB:BOBPHONEAA"]
        set ::mxr::lk::CrEvents [list [dict create type undecryptable participant "$::mxg::BOB:BOBPHONEAA" index 1]]
        ::mxr::tick
        lappend out [keys]
        set k [::mxg::M jobj index [::mxg::M jint 1] key [::mxg::M jstr [::mxg::M b64 [string repeat B 32]]]]
        ::mxg::peer::olm BOBPHONEAA [::mxg::devOf c] io.element.call.encryption_keys \
            [::mxg::M jobj room_id [::mxg::M jstr [::mxg::roomOfJid $::mxg::BOBJID]] media_key $k \
                member [::mxg::M jobj claimed_device_id [::mxg::M jstr BOBPHONEAA]]]
        ::mxg::pump
        lappend out [dict get [::tacky::media::e2ee::status [c matrixrtc E2eeId $::mxg::BOBJID]] "$::mxg::BOB:BOBPHONEAA"]
        foreach is {undecryptable decryptable} {
            set ::mxr::lk::CrEvents [list [dict create type $is participant "$::mxg::BOB:BOBPHONEAA" index 1]]
            ::mxr::tick
            lappend out [dict get [::tacky::media::e2ee::status [c matrixrtc E2eeId $::mxg::BOBJID]] "$::mxg::BOB:BOBPHONEAA"]
        }
        set out
    } -result {1 2 decryptionFailed 2 ok decryptionFailed ok}

test matrixrtc-a-bound-track-without-its-key-is-missing-key \
    {in transform mode a track of bob's bound while no key of his has come is missingKey once KEY_WAIT_MS ran out, and our key goes to him again} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set ::tacky::xmpp::client::matrixrtc::KEY_WAIT_MS 0
        ::mxr::subTrack PA_bob 9 video
        ::mxr::tick
        list [dict get [::tacky::media::e2ee::status [c matrixrtc E2eeId $::mxg::BOBJID]] "$::mxg::BOB:BOBPHONEAA"] \
            [llength [lmap g $::mxg::peer::Got { if {[lindex $g 1] ne "io.element.call.encryption_keys"} continue; set g }]]
    } -result {missingKey 2}

test matrixrtc-the-pcs-prefer-vp8-and-opus \
    {both pcs of a MatrixRTC call are given VP8 first for video and Opus first for audio (design section 9, risk 4)} \
    {*}$::mxr::env -body {
        ::mxr::joined
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        string map [list $sub SUB $pub PUB] [mockmedia::calls SetCodecPreference]
    } -result {{SUB -kind video -codecs vp8} {SUB -kind audio -codecs opus} {PUB -kind video -codecs vp8} {PUB -kind audio -codecs opus}}

test matrixrtc-the-sfu-and-the-jwt-service-take-the-accounts-trust \
    {the SFU's WebSocket and the JWT POST carry the account's PEM anchors (-tls-ca) and its accepted certificates (-tls-overrides), and no proxy when it has none} \
    {*}$::mxr::env -body {
        c configure -tls-ca {/tmp/anchor.pem /tmp/other.pem} -tls-overrides {{host sfu.example.org sha256 AB}}
        ::mxr::joined
        set opts [dict get [lindex $::mxr::ws::Conns 0] opts]
        list [dict getdef $opts -cafile ""] [dict getdef $opts -overrides ""] [dict exists $opts -proxy] \
            [lindex $::mxr::http::Asked 0 3]
    } -result {/tmp/anchor.pem {{host sfu.example.org sha256 AB}} 0 {proxy {} cafile /tmp/anchor.pem overrides {{host sfu.example.org sha256 AB}}}}

test matrixrtc-with-a-proxy-nothing-goes-around-it \
    {an account behind a proxy (Tor, I2P or SOCKS5) refuses the call before any dial (calls cannot follow a proxy); its route reaches the WebSocket and the JWT POST (proxy, never public-only, which would dial around it); a route arriving during a call leaves it} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set route {host 127.0.0.1 port 9050 username a password b}
        c configure -proxy $route
        set out [list [expr {[dict get [c matrixrtc Net] proxy] eq $route}]]
        c groupcall LeaveAll "the account's connections now go through a proxy"
        ::mxg::pump
        lappend out [c groupcall in_call -jid $::mxg::BOBJID]
        set n [llength $::mxr::ws::Conns]
        lappend out [catch {c groupcall join -jid $::mxg::BOBJID} msg] [string match *proxy* $msg] \
            [expr {[llength $::mxr::ws::Conns] == $n}]
        rename ::tacky::http::start ::mxr::httpStartOrig
        proc ::tacky::http::start {h spec} { lappend ::mxr::spec $spec; error stop }
        set ::mxr::spec {}
        try {
            ::tacky::xmpp::client::matrixrtc::HttpPostReal https://rtc.example.org/sfu/get {{}} 0 \
                [c matrixrtc Net] {lappend ::mxr::done}
        } finally {
            rename ::tacky::http::start {}
            rename ::mxr::httpStartOrig ::tacky::http::start
        }
        set a [lindex $::mxr::spec 0]
        c matrixrtc WsConnect wss://sfu.example.org/rtc list list
        lappend out [expr {[dict getdef $a proxy ""] eq $route}] [dict getdef $a public 0] \
            [expr {[dict getdef [dict get [lindex $::mxr::ws::Conns end] opts] -proxy ""] eq $route}]
    } -result {1 0 1 1 1 1 0 1}


test matrixrtc-answering-a-call-gives-up-one-being-started \
    {a one-to-one call answered while a Matrix chat's call is being started (the gateway not heard yet): the call is left, its answers dial no SFU and write no membership (issue #164)} \
    {*}$::mxr::env -body {
        ::mxr::up
        c conn feed [j message -from peer@example.com/phone -to [c cget -jid] -type chat {
            j propose -ns urn:xmpp:jingle-message:0 -id one-to-one {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
            }
        }]
        ::mxg::pump
        c groupcall start -chat $::mxg::BOBJID
        c calls accept -sid one-to-one
        ::mxg::pump
        list [c groupcall in_call -jid $::mxg::BOBJID] [llength $::mxr::ws::Conns] \
            [::mxr::sends org.matrix.msc3401.call.member] [llength [mockmedia::calls CreatePeer]] \
            [lmap e [::mxr::ev <Left>] { dict get $e -reason }]
    } -result {0 0 {} 0 {{another call was answered}}}


# ---- our media, the SFU legs, the participants' streams -------------------------

test matrixrtc-our-mic-and-camera-go-on-the-publisher \
    {at the JoinResponse of a video call our microphone (the preferred devices) and camera (the preferred camera) are attached to the publisher's two sendonly tracks, as a 1:1 call's are, and the camera's self-view is the state's preview; the subscriber carries nothing of ours} \
    {*}$::mxr::env -body {
        ::mxr::joined 1
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        set out [list [lmap c [mockmedia::calls AddTrack] { lrange $c 0 1 }] \
            [lmap c [mockmedia::calls AttachAudio] { lrange $c 0 1 }] \
            [lmap c [mockmedia::calls AttachVideoSender] { lrange $c 0 1 }] \
            [mockmedia::calls SetVideoEnabled] \
            [lmap c [::mxr::lk::calls session add_track] { lrange $c 1 end }]]
        ::mxg::pump
        set st [lindex [c groupcall get -jid $::mxg::BOBJID] 0]
        lappend out [string match /tmp/tv-mock*.sock [dict getdef [dict get $st preview] name ""]]
        string map [list $sub SUB $pub PUB] $out
    } -result {{{PUB audio} {PUB video}} {{PUB audio}} {{PUB video}} {} {{-cid audio -kind audio -source microphone} {-cid video -kind video -source camera -muted 0}} 1}

test matrixrtc-a-camera-turned-off-before-the-call-came-up-starts-off \
    {set_video -on 0 while joining: the camera is attached and at once disabled, and its track published muted} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID -video 1
        ::mxg::pump
        c groupcall set_video -jid $::mxg::BOBJID -on 0
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
            ice_servers {} participants {}]
        ::mxg::pump
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        string map [list $pub PUB] [list [mockmedia::calls SetVideoEnabled] \
            [lindex [::mxr::lk::calls session add_track] end end]]
    } -result {{{PUB -on 0}} 1}

test matrixrtc-set-video-mutes-the-camera-and-tells-the-sfu \
    {set_video turns the publisher's camera off and on and, once the SFU published our video track, mutes and unmutes that track at the SFU} \
    {*}$::mxr::env -body {
        ::mxr::joined 1
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        ::mxr::sfu [dict create type TrackPublished cid video track [dict create sid TR_v kind video]]
        c groupcall set_video -jid $::mxg::BOBJID -on 0
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        ::mxg::pump
        string map [list $pub PUB] [list [mockmedia::calls SetVideoEnabled] \
            [lmap c [::mxr::lk::calls session mute] { lrange $c 1 end }]]
    } -result {{{PUB -on 0} {PUB -on 1}} {{TR_v 1} {TR_v 0}}}

test matrixrtc-the-pcs-are-named-sfu-legs-and-take-livekits-ice-servers-as-urls \
    {each pc says which SFU leg it is (-sfu publisher|subscriber), and the JoinResponse's RTCIceServer dicts reach createPeer as stun:/turn: URLs, a TURN server's credentials percent-encoded into each of its URLs; another scheme is left out} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
            ice_servers [list \
                [dict create urls {turn:turn.example.org:3478?transport=udp turns:turn.example.org:443?transport=tcp} \
                    username "1700000000:u/1" credential "p+w=="] \
                [dict create urls {stun:stun.example.org:3478 https://x.example.org} username "" credential ""]] \
            participants {}]
        ::mxg::pump
        lmap c [mockmedia::calls CreatePeer] {
            list [dict get [lrange $c 1 end] -sfu] [dict get [lrange $c 1 end] -ice-servers]
        }
    } -result {{subscriber {turn:1700000000%3Au%2F1:p%2Bw%3D%3D@turn.example.org:3478?transport=udp turns:1700000000%3Au%2F1:p%2Bw%3D%3D@turn.example.org:443?transport=tcp stun:stun.example.org:3478}} {publisher {turn:1700000000%3Au%2F1:p%2Bw%3D%3D@turn.example.org:3478?transport=udp turns:1700000000%3Au%2F1:p%2Bw%3D%3D@turn.example.org:443?transport=tcp stun:stun.example.org:3478}}}

test matrixrtc-an-ice-url-past-its-bound-is-left-out \
    {a JoinResponse's ICE URL longer than 1024 bytes once built is left out (libdatachannel parses each with a std::regex whose recursion grows with it); the others stay} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
            ice_servers [list \
                [dict create urls [list "turn:[string repeat a 1100].example.org:3478"] username u credential c] \
                [dict create urls {stun:stun.example.org:3478} username "" credential ""]] \
            participants {}]
        ::mxg::pump
        lmap c [mockmedia::calls CreatePeer] { dict get [lrange $c 1 end] -ice-servers }
    } -result {stun:stun.example.org:3478 stun:stun.example.org:3478}

test matrixrtc-relay-only-makes-the-sfus-pcs-relay-only \
    {under ice_relay_only the SFU's pcs are made relay-only over the JoinResponse's TURN services alone, and neither our offer's candidates nor a trickled one tell the SFU a host or server-reflexive address} \
    {*}$::mxr::env -body {
        [c cget -owner] setting set -key ice_relay_only -value 1
        try {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
            ice_servers [list \
                [dict create urls {turn:turn.example.org:3478?transport=udp} username u credential c] \
                [dict create urls {stun:stun.example.org:3478} username "" credential ""]] \
            participants {}]
        ::mxg::pump
        set out [lmap c [mockmedia::calls CreatePeer] {
            list [dict get [lrange $c 1 end] -relay-only] [dict get [lrange $c 1 end] -ice-servers]
        }]
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        mockmedia::drive localDescription $pub "v=0\r\na=candidate:1 1 udp 1 192.168.1.2 5000 typ host\r\na=candidate:2 1 udp 1 203.0.113.9 6000 typ relay raddr 198.51.100.1 rport 7\r\n" offer
        mockmedia::drive iceCandidate $pub "candidate:3 1 udp 1 198.51.100.1 9 typ srflx raddr 192.168.1.2 rport 9" audio
        mockmedia::drive iceCandidate $pub "candidate:4 1 udp 1 203.0.113.9 6001 typ relay raddr 198.51.100.1 rport 8" audio
        ::mxg::pump
        lappend out [lmap c [::mxr::lk::calls session offer] { lindex $c 1 }] \
            [lmap c [::mxr::lk::calls session trickle] { lindex $c 2 }]
        } finally {
            [c cget -owner] setting set -key ice_relay_only -value ""
        }
    } -result [list {1 turn:u:c@turn.example.org:3478?transport=udp} {1 turn:u:c@turn.example.org:3478?transport=udp} \
        [list "v=0\r\na=candidate:2 1 udp 1 203.0.113.9 6000 typ relay raddr 0.0.0.0 rport 0\r\n"] \
        {{{"candidate":"candidate:4 1 udp 1 203.0.113.9 6001 typ relay raddr 0.0.0.0 rport 0","sdpMid":"audio"}}}]

test matrixrtc-relay-only-with-no-turn-service-does-not-dial-direct \
    {under ice_relay_only a JoinResponse naming no TURN service makes no pc: the call warns relay-unavailable and leaves} \
    {*}$::mxr::env -body {
        [c cget -owner] setting set -key ice_relay_only -value 1
        try {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
            ice_servers [list [dict create urls {stun:stun.example.org:3478} username "" credential ""]] \
            participants {}]
        ::mxg::pump
        list [llength [mockmedia::calls CreatePeer]] [lmap e [::mxr::ev <Warning>] { dict getdef $e -code "" }] \
            [c groupcall in_call -jid $::mxg::BOBJID]
        } finally {
            [c cget -owner] setting set -key ice_relay_only -value ""
        }
    } -result {0 relay-unavailable 0}

test matrixrtc-the-sfu-does-not-choose-our-key-ring \
    {an SFU naming us after a member (its JoinResponse's identity bob's) does not make bob's keys ours: our keys are filed under the identity we derive, bob's under his, and frames go out under ours alone} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID -video 0
        ::mxg::pump
        set dev [::mxg::devOf c]
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::BOB:BOBPHONEAA" \
            ice_servers {} participants {}]
        ::mxg::pump
        set k [::mxg::M jobj index [::mxg::M jint 2] key [::mxg::M jstr [::mxg::M b64 [string repeat B 32]]]]
        ::mxg::peer::olm BOBPHONEAA $dev io.element.call.encryption_keys [::mxg::M jobj room_id [::mxg::M jstr $room] \
            media_key $k keys [::mxg::M jarr $k] member [::mxg::M jobj claimed_device_id [::mxg::M jstr BOBPHONEAA]]]
        ::mxg::pump
        list [lmap c [::mxr::lk::calls cryptor set_key] {
            if {[lindex $c 3] ne [string repeat B 32]} continue
            lindex $c 1
        }] [llength [lmap c [::mxr::lk::calls cryptor set_key] { if {[lindex $c 1] ne ""} continue; set c }]] \
            [lmap c [::mxr::lk::calls cryptor use] { lindex $c 1 }]
    } -result [list "$::mxg::BOB:BOBPHONEAA" 1 0]

test matrixrtc-a-participants-video-is-their-stream-in-the-state \
    {a live member's subscribed video track, once played, names its frame channel as that participant's stream in the state, and the stream goes when they leave} \
    {*}$::mxr::env -body {
        ::mxr::joined
        ::mxr::subTrack PA_bob 5 video
        ::mxg::pump
        set st [lindex [c groupcall get -jid $::mxg::BOBJID] 0]
        set out [list [string match /tmp/tv-mock*.sock [dict get [lindex [dict get $st participants] 0] stream]]]
        ::mxr::bobLeaves $::mxg::BOBJID
        ::mxg::pump
        lappend out [dict size [dict get [set [c matrixrtc info vars Sess]] $::mxg::BOBJID streams]]
    } -result {1 0}

# ---- the grid's follow-ups (since 1.3.0) ------------------------------------------

proc ::mxr::waitLevels {} {
    after [expr {$::tacky::xmpp::client::matrixrtc::LEVEL_MS + 100}] {set ::mxr::lw 1}
    vwait ::mxr::lw
    ::mxg::pump
}
proc ::mxr::speakers {args} {
    ::mxr::sfu [dict create type Speakers speakers [lmap {sid level active} $args {
        dict create sid $sid level $level active $active
    }]]
}

test matrixrtc-the-sfus-speakers-are-audio-levels \
    {LiveKit's speaker updates (per mille) are groupcall <AudioLevels> at most once in LEVEL_MS: ours by our SFU sid, a live member's by theirs, a silent one left out; the same again says nothing} \
    {*}$::mxr::env -body {
        ::mxr::joined
        ::mxr::speakers PA_bob 500 1 PA_me 250 1
        ::mxr::speakers PA_bob 512 1
        ::mxr::waitLevels
        set out [list [::mxr::ev <AudioLevels>]]
        ::mxr::speakers PA_bob 0 0
        ::mxr::waitLevels
        ::mxr::speakers PA_me 250 1
        ::mxr::waitLevels
        lappend out [lrange [::mxr::ev <AudioLevels>] 1 end]
    } -result [list [list [list -jid $::mxg::BOBJID -kind matrixrtc -self 0.25 \
        -levels [list [list nick $::mxg::BOB jid $::mxg::BOBJID level 0.51]]]] \
        [list [list -jid $::mxg::BOBJID -kind matrixrtc -self 0.25 -levels {}]]]

test matrixrtc-a-participants-muted-tracks-are-their-mute-in-the-state \
    {the SFU's ParticipantUpdate says which of a participant's tracks are muted: their row's audio_muted and video_muted, as it changes} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set p [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA" state ACTIVE]
        set out {}
        foreach {a v} {1 0 0 1} {
            ::mxr::sfu [dict create type ParticipantUpdate participants [list [dict replace $p tracks [list \
                [dict create sid TR_a kind audio muted $a] [dict create sid TR_v kind video muted $v]]]]]
            ::mxg::pump
            set row [lindex [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] participants] 0]
            lappend out [dict filter $row key *_muted]
        }
        set out
    } -result {{audio_muted 1 video_muted 0} {audio_muted 0 video_muted 1}}

test matrixrtc-without-video-channels-a-track-id-is-the-stream \
    {on a backend with no video channel (the page's) a live member's subscribed video track is their stream by its own id} \
    {*}$::mxr::env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS videoChannel 0]
        ::tacky::media open mock
        ::mxr::joined
        ::mxr::subTrack PA_bob 5 video
        ::mxg::pump
        dict get [lindex [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] participants] 0] stream
    } -result tr5

test matrixrtc-on-the-page-a-reported-track-is-the-participants-stream \
    {on the remote backend the page reports the subscriber's tracks (calls media_track, by the pc's sid): bob's video, bound to bob, is his stream by the page's track id} \
    {*}$::mxr::env -body {
        set ::mxr::FrameCap 0
        ::tacky::media open remote -frame-e2ee cryptor -sfu-caps {multiReceive recvonlyOffer sendonly}
        ::mxr::joined
        ::mxr::sfu [dict create type ParticipantUpdate participants [list [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA" \
            tracks [list [dict create sid TR_5 kind video source 1 muted 0]]]]]
        ::mxr::sfu [dict create type SubscriberOffer sdp "v=0\r\nm=video 9 x 0\r\na=mid:5\r\na=msid:PA_bob|TR_5 TR_5\r\n"]
        c calls media_track -sid "$::mxg::BOBJID#sub" -track pg-5 -kind video -mid 5
        ::mxg::pump
        list [dict get [lindex [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] participants] 0] stream] \
            [lmap e [::mxg::events calls <MediaFrameCryptor>] { dict get $e -participant }]
    } -match glob -result [list pg-5 "*$::mxg::BOB:BOBPHONEAA*"]

test matrixrtc-the-camera-on-in-an-audio-call-is-added \
    {set_video -on 1 in a call joined without video, on a backend that renegotiates: a sendonly video track on the publisher with our camera and the publisher's new offer; the track is announced to the SFU, unmuted, and the state's video and camera are on only once that offer carries the video} \
    {*}$::mxr::env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        ::mxr::joined
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        set before [llength [mockmedia::calls SetLocalDescription]]
        set tracks [llength [::mxr::lk::calls session add_track]]
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        ::mxg::pump
        set st [lindex [c groupcall get -jid $::mxg::BOBJID] 0]
        set out [string map [list $pub PUB] [list [lmap c [mockmedia::calls AddTrack] { lrange $c 0 1 }] \
            [lindex [mockmedia::calls AddTrack] end end] \
            [lmap c [mockmedia::calls AttachVideoSender] { lindex $c 0 }] \
            [lrange [mockmedia::calls SetLocalDescription] $before end] \
            [llength [lrange [::mxr::lk::calls session add_track] $tracks end]] \
            [dict get $st video] [dict get $st camera]]]
        # The backend's offer with the camera in it.
        mockmedia::drive localDescription $pub "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=sendonly\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=sendonly\r\n" offer
        ::mxg::pump
        set st [lindex [c groupcall get -jid $::mxg::BOBJID] 0]
        lappend out [lmap c [lrange [::mxr::lk::calls session add_track] $tracks end] { lrange $c 1 end }] \
            [dict get $st video] [dict get $st camera] [llength [::mxr::lk::calls session offer]]
    } -result {{{PUB audio} {PUB video}} sendonly PUB {{PUB -sdp {} -type offer}} 0 0 0 {{-cid video -kind video -source camera -muted 0}} 1 1 1}

test matrixrtc-a-camera-turned-off-while-being-added-comes-up-muted \
    {set_video -on 0 after -on 1 while the backend adds the camera: once the offer carries it, the track is announced muted and the camera disabled; the state's video on, camera off} \
    {*}$::mxr::env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        ::mxr::joined
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        c groupcall set_video -jid $::mxg::BOBJID -on 0
        c groupcall set_video -jid $::mxg::BOBJID -on 0
        mockmedia::drive localDescription $pub "v=0\r\nm=audio 9 X 111\r\nm=video 9 X 96\r\na=sendonly\r\n" offer
        ::mxg::pump
        set st [lindex [c groupcall get -jid $::mxg::BOBJID] 0]
        string map [list $pub PUB] [list [lrange [lindex [::mxr::lk::calls session add_track] end] 1 end] \
            [mockmedia::calls SetVideoEnabled] [dict get $st video] [dict get $st camera] \
            [llength [mockmedia::calls AddTrack]]]
    } -result {{-cid video -kind video -source camera -muted 1} {{PUB -on 0}} 1 0 2}

test matrixrtc-a-camera-the-backend-could-not-add-stays-off \
    {the backend reporting a failure while it adds the camera (the page's media_failed: getUserMedia refused), or an offer with no video line that sends: nothing announced to the SFU, the camera off, a <Warning>; the camera may be asked for again} \
    {*}$::mxr::env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        ::mxr::joined
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        set tracks [llength [::mxr::lk::calls session add_track]]
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        ::tacky::media::emit $pub error reason "Permission denied"
        ::mxg::pump
        set st [lindex [c groupcall get -jid $::mxg::BOBJID] 0]
        set out [list [llength [lrange [::mxr::lk::calls session add_track] $tracks end]] \
            [dict get $st video] [dict get $st camera] [lmap e [::mxr::ev <Warning>] { dict get $e -reason }]]
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        mockmedia::drive localDescription $pub "v=0\r\nm=audio 9 X 111\r\nm=video 0 X 96\r\n" offer
        ::mxg::pump
        set st [lindex [c groupcall get -jid $::mxg::BOBJID] 0]
        lappend out [llength [lrange [::mxr::lk::calls session add_track] $tracks end]] \
            [dict get $st camera] [llength [::mxr::ev <Warning>]] \
            [llength [lmap c [mockmedia::calls AddTrack] { if {[lindex $c 1] ne "video"} continue; set c }]]
    } -result {0 0 0 {{the camera could not be added to the call: Permission denied}} 0 0 2 2}

test matrixrtc-the-sdp-video-lines-that-send {SdpVideoSends counts the m=video lines that are not rejected, inactive or recvonly; Firefox's bundled one, port 0 with a=bundle-only, sends} -body {
    list [::mxr::P SdpVideoSends "v=0\r\nm=audio 9 X 111\r\nm=video 9 X 96\r\na=sendonly\r\n"] \
        [::mxr::P SdpVideoSends "m=video 0 X 96\r\nm=video 9 X 96\r\na=inactive\r\nm=video 9 X 96\r\na=recvonly\r\n"] \
        [::mxr::P SdpVideoSends "m=video 9 X 96\nm=audio 9 X 111\nm=video 9 X 97\n"] \
        [::mxr::P SdpVideoSends ""] \
        [::mxr::P SdpVideoSends "v=0\r\na=group:BUNDLE 0 1\r\nm=audio 9 X 111\r\na=mid:0\r\nm=video 0 X 96\r\na=bundle-only\r\na=mid:1\r\na=msid:- camera\r\na=sendonly\r\n" camera]
} -result {1 0 2 0 1}

test matrixrtc-set-mute-silences-the-mic-and-tells-the-sfu \
    {set_mute takes the publisher's capture gain to zero (and back) and, once the SFU published our audio track, mutes and unmutes that track at the SFU; the state's muted follows; the same value again does nothing; nothing outside a call} \
    {*}$::mxr::env -body {
        ::mxr::joined
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        ::mxr::sfu [dict create type TrackPublished cid audio track [dict create sid TR_a kind audio]]
        set vols [llength [mockmedia::calls SetAudioVolume]]
        c groupcall set_mute -jid $::mxg::BOBJID -enabled 1
        ::mxg::pump
        set m1 [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] muted]
        c groupcall set_mute -jid $::mxg::BOBJID -enabled 1
        c groupcall set_mute -jid $::mxg::BOBJID -enabled 0
        ::mxg::pump
        set m0 [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] muted]
        c groupcall set_mute -jid other%example.org@matrix.example.org -enabled 1
        string map [list $pub PUB] [list \
            [lmap c [lrange [mockmedia::calls SetAudioVolume] $vols end] { lrange $c 0 4 }] \
            [lmap c [::mxr::lk::calls session mute] { lrange $c 1 end }] $m1 $m0 \
            [dict get [lindex [::mxr::ev <State>] end] -muted]]
    } -result {{{PUB -kind capture -volume 0.0} {PUB -kind capture -volume 1.0}} {{TR_a 1} {TR_a 0}} 1 0 0}

test matrixrtc-the-microphones-volume-reaches-the-call \
    {audio set_volume capture in a call: our publisher has it at once, 0 too; muted, a new volume opens nothing and is the unmute's} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set jid $::mxg::BOBJID
        tacky_own_client c
        set vols [llength [mockmedia::calls SetAudioVolume]]
        foreach v {0.5 0 1.0} { ::tacky audio set_volume -kind capture -volume $v }
        c groupcall set_mute -jid $jid -enabled 1
        ::tacky audio set_volume -kind capture -volume 0.7
        c groupcall set_mute -jid $jid -enabled 0
        set pub [c matrixrtc Pc $jid pub]
        lmap e [lrange [mockmedia::calls SetAudioVolume] $vols end] {
            list [expr {[lindex $e 0] eq $pub}] [expr {double([dict get [lrange $e 1 end] -volume])}]
        }
    } -cleanup [string cat {tacky_own_client_gone;} [dict get $::mxr::env -cleanup]] \
    -result {{1 0.5} {1 0.0} {1 1.0} {1 0.0} {1 0.7}}

test matrixrtc-muted-while-joining-the-mic-starts-muted \
    {set_mute -enabled 1 before the JoinResponse: the microphone's track is announced muted and the capture gain is zero from the start} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        c groupcall set_mute -jid $::mxg::BOBJID -enabled 1
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
            ice_servers {} participants {}]
        ::mxg::pump
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        string map [list $pub PUB] [list [lrange [lindex [::mxr::lk::calls session add_track] 0] 1 end] \
            [lmap c [mockmedia::calls SetAudioVolume] { lrange $c 0 4 }] \
            [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] muted]]
    } -result {{-cid audio -kind audio -source microphone -muted 1} {{PUB -kind capture -volume 0.0}} 1}

test matrixrtc-the-camera-on-where-the-backend-cannot-renegotiate-warns \
    {set_video -on 1 in an audio call on a backend that does not renegotiate a pc that is up: a <Warning>, no video track, the camera off} \
    {*}$::mxr::env -body {
        ::mxr::joined
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        ::mxg::pump
        list [lmap c [mockmedia::calls AddTrack] { lindex $c 1 }] \
            [lmap e [::mxr::ev <Warning>] { dict get $e -reason }] \
            [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] camera]
    } -result {audio {{this device's media cannot add the camera to a call under way}} 0}

test matrixrtc-the-host-app-that-renegotiates-adds-no-camera-or-screen \
    {on the host app's backend `renegotiate` (opened with -renegotiate 1) is the app's own offers alone: set_video -on 1 in an audio call warns and set_screen_share is an error, no track added} \
    {*}$::mxr::env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        ::mxr::joined
        rename ::tacky::media::backend ::tacky::media::MxrBackendOrig
        proc ::tacky::media::backend {} { return host }
        try {
            c groupcall set_video -jid $::mxg::BOBJID -on 1
            ::mxg::pump
            list [lmap c [mockmedia::calls AddTrack] { lindex $c 1 }] \
                [lmap e [::mxr::ev <Warning>] { dict get $e -reason }] \
                [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] camera] \
                [catch {c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1} err] $err
        } finally {
            rename ::tacky::media::backend {}
            rename ::tacky::media::MxrBackendOrig ::tacky::media::backend
        }
    } -result {audio {{this device's media cannot add the camera to a call under way}} 0 1 {set_screen_share: this device's media cannot add a screen to a call under way}}

# ---- MSC4310 decline -----------------------------------------------------------------

proc ::mxr::decline {jid sender ring} {
    ::mxr::roomEvent $jid org.matrix.msc4310.rtc.decline $sender \
        [::mxg::M jobj m.relates_to [::mxg::M jobj rel_type [::mxg::M jstr m.reference] event_id [::mxg::M jstr $ring]]]
}

test matrixrtc-declining-a-ring-sends-msc4310s-decline-of-it \
    {groupcall decline of bob's ring row reads declined and sends one org.matrix.msc4310.rtc.decline to the chat, a timeline event (no state key, stickiness or delay) whose m.relates_to is an m.reference to the ring's event} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        set evid [::mxr::bobRings $::mxg::BOBJID]
        set row [lindex [lmap r [::mxg::rows c $::mxg::BOBJID] { if {[dict get $r invite] eq ""} continue; set r }] 0]
        c groupcall decline -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID [dict get $row timestamp]]
        ::mxg::pump
        set d [::mxr::sends org.matrix.msc4310.rtc.decline]
        lassign [lindex $d 0] to key sticky delay content
        list [llength $d] $to $key $sticky $delay [::mxg::M jval $content m.relates_to rel_type] \
            [expr {[::mxg::M jval $content m.relates_to event_id] eq $evid}] \
            [lmap r [::mxg::rows c $::mxg::BOBJID] { dict get $r invite_state }]
    } -result {1 bob%matrix.org@mx.example {} {} {} m.reference 1 declined}

test matrixrtc-bobs-decline-of-our-ring-ends-our-dm-call \
    {bob's decline of the ring we sent in the DM ends our call: our membership left, <Left> -reason declined, the ended <State> reason declined, and the chat's call row declined, outgoing; a decline of another event before it changes nothing} \
    {*}$::mxr::env -body {
        ::mxr::up
        c groupcall start -chat $::mxg::BOBJID
        ::mxg::pump
        set ring [dict get $::mxr::LastEv org.matrix.msc4075.rtc.notification]
        ::mxr::decline $::mxg::BOBJID $::mxg::BOB {$other}
        set before [list [c groupcall in_call -jid $::mxg::BOBJID] [llength [::mxr::ev <Left>]]]
        ::mxr::decline $::mxg::BOBJID $::mxg::BOB $ring
        ::mxg::pump
        set ended [lindex [lmap e [::mxr::ev <State>] { if {[dict get $e -phase] ne "ended"} continue; set e }] end]
        set calls [lmap r [::mxg::rows c $::mxg::BOBJID] { if {[dict get $r call] eq ""} continue; dict get $r call }]
        list $before [c groupcall in_call -jid $::mxg::BOBJID] [lmap e [::mxr::ev <Left>] { dict get $e -reason }] \
            [dict get $ended -reason] [lmap c $calls { list [dict get $c state] [dict get $c direction] }] \
            [::mxg::M jkeys [lindex [::mxr::sends $::mxr::A] end end]]
    } -result {{1 0} 0 declined declined {{declined out}} {}}

test matrixrtc-a-decline-in-a-room-marks-that-member-only \
    {in a room, a member's decline of the ring we sent marks them in the state's declined and the call goes on; someone in the call declining is not marked} \
    {*}$::mxr::env -body {
        ::mxr::up
        set room !grp%matrix.org@mx.example
        ::mxg::newRoom $room 0 1 [dict create $::mxg::ME join $::mxg::BOB join @carol:matrix.org join]
        c groupcall start -chat $room
        ::mxg::pump
        set ring [dict get $::mxr::LastEv org.matrix.msc4075.rtc.notification]
        ::mxr::decline $room @carol:matrix.org $ring
        ::mxg::pump
        set st [lindex [c groupcall get -jid $room] 0]
        list [c groupcall in_call -jid $room] [dict get $st declined] [llength [::mxr::ev <Left>]]
    } -result {1 carol%matrix.org@mx.example 0}

# ---- the gateway's wire as matrix-rtc-0.md has it --------------------------------------

test matrixrtc-an-older-clients-state-key-without-the-underscore-counts \
    {a generation A membership under an older client's state key <mxid>_<device> (which the gateway's owner check forwards) is a live member, as one under _<mxid>_<device>; <mxid> alone (the memberships list) and someone else's key are not} \
    -body {
        set c [::mxg::M jobj application [::mxg::M jstr m.call] call_id [::mxg::M jstr ""] device_id [::mxg::M jstr DEV]]
        set now [expr {1000 + 60000}]
        list [dict get [::mxr::P MemberOfA [::mxr::evA @bob:matrix.org @bob:matrix.org_DEV $c] $now] live] \
            [dict get [::mxr::P MemberOfA [::mxr::evA @bob:matrix.org _@bob:matrix.org_DEV $c] $now] live] \
            [::mxr::P MemberOfA [::mxr::evA @bob:matrix.org @bob:matrix.org $c] $now] \
            [::mxr::P OwnerOk [::mxr::evA @bob:matrix.org @bob:matrix.org_DEV $c]] \
            [::mxr::P OwnerOk [::mxr::evA @mallory:evil.example @bob:matrix.org_DEV $c]]
    } -result {1 1 {} 1 0}

test matrixrtc-a-gateway-without-sticky-events-gets-generation-a \
    {under the gateway's format sticky with nobody in the call, a gateway that answers a sticky send feature-not-implemented (1.3.0) has our delayed leave and membership written as generation A on its generation A focus, and the call goes on} \
    {*}$::mxr::env -body {
        set ::mxr::Format sticky
        dict set ::mxr::Refuse org.matrix.msc4143.rtc.member {feature-not-implemented ""}
        ::mxr::up
        c groupcall start -chat $::mxg::BOBJID
        ::mxg::pump
        set a [::mxr::sends $::mxr::A]
        list [llength [::mxr::sends org.matrix.msc4143.rtc.member]] [llength $a] [lindex $a 0 3] \
            [c groupcall in_call -jid $::mxg::BOBJID] [llength [::mxr::ev <Warning>]]
    } -result {1 2 8000 1 0}

test matrixrtc-a-gateways-limit-is-named-in-the-warning \
    {a membership refused resource-constraint with <limit name='state'/> fails the join with a warning naming the limit, as the gateway's limit names say it} \
    {*}$::mxr::env -body {
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        dict set ::mxr::Refuse $::mxr::A {resource-constraint {limit -name state}}
        c groupcall join -jid $::mxg::BOBJID
        ::mxg::pump
        lmap e [::mxr::ev <Warning>] { dict get $e -reason }
    } -result {{the gateway refused our membership (the gateway's limit on call updates was reached; try again in a minute)}}

# ---- screen sharing (since 1.3.0) ------------------------------------------------------

proc ::mxr::screenEv {} {
    lmap e [::mxr::ev <ScreenShare>] { list [dict get $e -nick] [dict get $e -enabled] [dict get $e -self] }
}

test matrixrtc-sharing-the-screen-adds-a-screen-share-track-and-stopping-takes-it-off \
    {set_screen_share -enabled 1 in a call on a backend that renegotiates (the page's kind): a sendonly video track `screen` on the publisher on the screen device, announced to the SFU as TrackSource screen_share, the frames bound to the call's E2EE, the publisher's new offer, <ScreenShare> for us and the state's screen on; -enabled 0 mutes its published track at the SFU and takes the track off the pc, <ScreenShare> off} \
    {*}$::mxr::env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        ::mxr::joined
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        set before [llength [mockmedia::calls SetLocalDescription]]
        c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1
        ::mxg::pump
        set out [list [lindex [mockmedia::calls AddTrack] end] [lindex [mockmedia::calls AttachVideoSender] end] \
            [lrange [lindex [::mxr::lk::calls session add_track] end] 1 end] \
            [lrange [mockmedia::calls SetLocalDescription] $before end] \
            [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] screen] [::mxr::screenEv]]
        ::mxr::sfu [dict create type TrackPublished cid screen track [dict create sid TR_myscreen]]
        c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 0
        ::mxg::pump
        lappend out [lrange [lindex [::mxr::lk::calls session mute] end] 1 end] [mockmedia::calls RemoveTrack] \
            [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] screen] [lindex [::mxr::screenEv] end]
        string map [list $pub PUB] $out
    } -result {{PUB screen -kind video -direction sendonly} {PUB screen -device-id screen} {-cid screen -name screen -kind video -source screen_share -muted 0} {{PUB -sdp {} -type offer}} 1 {{@juliet:capulet.lit 1 1}} {TR_myscreen 1} {{PUB screen}} 0 {@juliet:capulet.lit 0 1}}

# A frame hook that will not take on a sender added mid-call (the camera,
# the screen): that track alone stays out (since 1.3.0-rc7, track-only):
# never offered nor announced, its line taken off the publisher, a
# <Warning> -code e2ee-track naming it; the call goes on.
foreach {mxcase mxverb} {camera {c groupcall set_video -jid $::mxg::BOBJID -on 1}
        screen {catch {c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1}}} {
    test matrixrtc-a-$mxcase-whose-frame-transform-fails-stays-out-and-the-call-goes-on \
        "the $mxcase added to a call under way whose send-side frame transform is refused: <Warning> -code e2ee-track -track $mxcase, no <Left>, no new offer of the publisher, no track announced to the SFU, the track taken off the pc, still in the call" \
        {*}$::mxr::env -body [string map [list @VERB@ $mxverb] {
            mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
            ::tacky::media open mock
            ::mxr::joined
            set offers [llength [mockmedia::calls SetLocalDescription]]
            set tracks [llength [::mxr::lk::calls session add_track]]
            set saved [list [info args ::tacky::media::e2ee::bind] [info body ::tacky::media::e2ee::bind]]
            proc ::tacky::media::e2ee::bind {args} { error "setFrameTransform: sender not found" }
            try {
                @VERB@
                ::mxg::pump
            } finally {
                proc ::tacky::media::e2ee::bind {*}$saved
            }
            list [lmap e [::mxr::ev <Warning>] { list [dict get $e -code] [dict get $e -track] }] [llength [::mxr::ev <Left>]] \
                [expr {[llength [mockmedia::calls SetLocalDescription]] - $offers}] \
                [expr {[llength [::mxr::lk::calls session add_track]] - $tracks}] \
                [lmap c [mockmedia::calls RemoveTrack] { lindex $c 1 }] [c groupcall in_call -jid $::mxg::BOBJID]
        }] -result [list [list [list e2ee-track $mxcase]] 0 0 0 [expr {$mxcase eq "camera" ? "video" : "screen"}] 1]
}

test matrixrtc-sharing-the-screen-with-its-sound-adds-a-screen-share-audio-track \
    {set_screen_share -enabled 1 -audio 1 (since 1.3.0-rc1) on the page's kind of backend: the screen's addTrack asks for its sound too, a second track announced to the SFU as cid screen_audio, TrackSource screen_share_audio, before the one new offer; -enabled 0 mutes both published tracks at the SFU and takes the screen off the pc once; -audio that is no boolean is an error} \
    {*}$::mxr::env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        ::mxr::joined
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        set before [llength [mockmedia::calls SetLocalDescription]]
        set bad [catch {c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1 -audio maybe} err]
        c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1 -audio 1
        ::mxg::pump
        set out [list $bad $err [lindex [mockmedia::calls AddTrack] end] \
            [lmap c [lrange [::mxr::lk::calls session add_track] end-1 end] { lrange $c 1 end }] \
            [llength [lrange [mockmedia::calls SetLocalDescription] $before end]]]
        ::mxr::sfu [dict create type TrackPublished cid screen track [dict create sid TR_myscreen]]
        ::mxr::sfu [dict create type TrackPublished cid screen_audio track [dict create sid TR_mysound]]
        c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 0
        ::mxg::pump
        lappend out [lmap c [lrange [::mxr::lk::calls session mute] end-1 end] { lrange $c 1 end }] [mockmedia::calls RemoveTrack]
        string map [list $pub PUB] $out
    } -result {1 {set_screen_share: -audio is 0 or 1} {PUB screen -kind video -direction sendonly -audio 1} {{-cid screen -name screen -kind video -source screen_share -muted 0} {-cid screen_audio -name screen_audio -kind audio -source screen_share_audio -muted 0}} 1 {{TR_myscreen 1} {TR_mysound 1}} {{PUB screen}}}

test matrixrtc-sharing-the-screen-where-the-backend-cannot-renegotiate-is-refused \
    {set_screen_share on a backend that does not renegotiate a pc that is up (the host app's) is an error and adds nothing; on a Muji call or outside a call it is an error too} \
    {*}$::mxr::env -body {
        ::mxr::joined
        list [catch {c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1} err] $err \
            [lmap c [mockmedia::calls AddTrack] { lindex $c 1 }] \
            [catch {c groupcall set_screen_share -jid room@conference.capulet.lit -enabled 1}] \
            [catch {c groupcall set_screen_share -jid carol%matrix.org@mx.example -enabled 1}]
    } -result {1 {set_screen_share: this device's media cannot add a screen to a call under way} audio 1 1}

test matrixrtc-on-webrtc-the-screen-takes-the-publishers-one-video-sender \
    {on the webrtc backend (one video sender per pc) the screen goes on a call joined without the camera: its track on the screen device; stopping mutes it at the SFU and lets the screen go for the camera's device, the track kept; sharing again reuses it; the camera cannot be added while the sender is the screen's, and a call with the camera cannot share} \
    {*}$::mxr::env -body {
        ::tacky::media register webrtc ::mockmedia::Op
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1 screenCapture 1]
        ::tacky::media open webrtc
        ::mxr::joined
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1
        ::mxg::pump
        ::mxr::sfu [dict create type TrackPublished cid screen track [dict create sid TR_myscreen]]
        c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 0
        c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1
        ::mxg::pump
        set out [list [lmap c [mockmedia::calls AddTrack] { lindex $c 1 }] \
            [lmap c [mockmedia::calls SetVideoEnabled] { lrange $c 1 end }] \
            [lmap c [mockmedia::calls SetVideoDevice] { lrange $c 1 end }] \
            [lmap c [::mxr::lk::calls session mute] { lrange $c 1 end }] [mockmedia::calls RemoveTrack]]
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        lappend out [lindex [lmap e [::mxr::ev <Warning>] { dict get $e -reason }] end] \
            [lmap c [mockmedia::calls AddTrack] { lindex $c 1 }]
        ::mxr::reset
        mockmedia::reset
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1 screenCapture 1]
        ::tacky::media open webrtc
        c groupcall leave -jid $::mxg::BOBJID
        ::mxg::pump
        c groupcall join -jid $::mxg::BOBJID -video 1
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me identity x ice_servers {} participants {}]
        lappend out [catch {c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1} err] $err
        ::tacky::media open mock
        set out
    } -result {{audio screen} {{-on 0} {-on 1}} {{-id {}} {-id screen}} {{TR_myscreen 1} {TR_myscreen 0}} {} {this device's media sends one video at a time: the shared screen holds it} {audio screen} 1 {set_screen_share: this device's media sends one video per call, the camera's}}

test matrixrtc-on-webrtc-a-share-always-ends \
    {on the webrtc backend a share ends by set_video off as by set_screen_share off (issue #139), and while the SFU's socket is being resumed too: muted, the sender off the screen's device, <ScreenShare> 0} \
    {*}$::mxr::env -body {
        ::tacky::media register webrtc ::mockmedia::Op
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1 screenCapture 1]
        ::tacky::media open webrtc
        ::mxr::joined
        set out {}
        foreach end {{set_video -on 0} {set_screen_share -enabled 0}} {
            c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1
            ::mxg::pump
            set n [llength [mockmedia::calls SetVideoDevice]]
            set m [llength [mockmedia::calls SetVideoEnabled]]
            if {[lindex $end 0] eq "set_screen_share"} {
                set conn [lindex $::mxr::ws::Conns end]
                {*}[dict get [dict get $conn opts] -event] [dict get $conn handle] [dict create type close code 1006 reason gone]
            }
            c groupcall [lindex $end 0] -jid $::mxg::BOBJID {*}[lrange $end 1 end]
            ::mxg::pump
            lappend out [list [lmap x [lrange [mockmedia::calls SetVideoEnabled] $m end] { lrange $x 1 end }] \
                [lmap x [lrange [mockmedia::calls SetVideoDevice] $n end] { lrange $x 1 end }] \
                [dict get [lindex [::mxr::ev <ScreenShare>] end] -enabled]]
        }
        ::tacky::media open mock
        set out
    } -result {{{{-on 0}} {{-id {}}} 0} {{{-on 0}} {{-id {}}} 0}}

test matrixrtc-on-webrtc-a-screen-that-ends-ends-the-share \
    {on the webrtc backend a shared screen that ends by itself, or never starts, ends the share: the sender muted and off the screen's device, <Warning>, <ScreenShare> 0, the state's screen off; another device lost, or a camera's error with nothing shared, does not} \
    {*}$::mxr::env -body {
        ::tacky::media register webrtc ::mockmedia::Op
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1 screenCapture 1]
        ::tacky::media open webrtc
        ::mxr::joined
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        set out {}
        foreach ev {{deviceLost kind camera id screen reason stopped}
                    {error op setVideoDevice reason "no portal" fatal 0}} {
            c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1
            ::mxg::pump
            ::tacky::media::emit $pub deviceLost kind capture id mic1 reason gone
            set on [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] screen]
            set n [llength [mockmedia::calls SetVideoDevice]]
            ::tacky::media::emit $pub {*}$ev
            ::mxg::pump
            lappend out [list $on [lmap x [lrange [mockmedia::calls SetVideoDevice] $n end] { lrange $x 1 end }] \
                [lrange [lindex [mockmedia::calls SetVideoEnabled] end] 1 end] \
                [dict get [lindex [::mxr::ev <ScreenShare>] end] -enabled] \
                [dict get [lindex [::mxr::ev <Warning>] end] -reason] \
                [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] screen]]
        }
        set n [llength [::mxr::ev <Warning>]]
        ::tacky::media::emit $pub error op setVideoDevice reason "no camera could be opened" fatal 0
        ::mxg::pump
        lappend out [expr {[llength [::mxr::ev <Warning>]] - $n}]
        ::tacky::media open mock
        set out
    } -result {{1 {{-id {}}} {-on 0} 0 {screen sharing ended: stopped} 0} {1 {{-id {}}} {-on 0} 0 {screen sharing ended: no portal} 0} 0}

test matrixrtc-a-share-the-sfu-takes-down-is-over-and-can-be-made-again \
    {the SFU taking our shared screen down (on webrtc, and on the page's kind) ends the share: the sender off the screen, <Warning>, <ScreenShare> 0, what waits for a permission dropped; sharing again announces it anew, on webrtc's one sender with a new line once published; one refused (TrackRefused) is announced again too, and one published after its share ended is muted} \
    {*}$::mxr::env -body {
        set out {}
        foreach backend {webrtc mock} {
            ::tacky::media register webrtc ::mockmedia::Op
            mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1 screenCapture 1]
            ::tacky::media open $backend
            ::mxr::joined
            # The join's offer answered, as an SFU does.
            ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 0 mids {}]
            set jid $::mxg::BOBJID
            set adds {{} { llength [lsearch -all -index 2 [::mxr::lk::calls session add_track] screen] }}
            c groupcall set_screen_share -jid $jid -enabled 1
            ::mxr::sfu [dict create type TrackPublished cid screen track [dict create sid TR_s1 muted 0]]
            ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 1 mids {}]
            set n [apply $adds]
            ::mxr::sfu [dict create type TrackUnpublished cid screen sid TR_s1]
            set r [list [dict get [lindex [::mxr::ev <ScreenShare>] end] -enabled] \
                [dict get [lindex [::mxr::ev <Warning>] end] -reason] \
                [dict get [lindex [c groupcall get -jid $jid] 0] screen] \
                [lrange [lindex [mockmedia::calls SetVideoDevice] end] 1 end] \
                [lindex [::mxr::lk::calls session drop_track] end-1 end] [expr {[apply $adds] - $n}]]
            c groupcall set_screen_share -jid $jid -enabled 1
            lappend r [expr {[apply $adds] - $n}] [llength [mockmedia::calls RepublishTrack]]
            ::mxr::sfu [dict create type TrackPublished cid screen track [dict create sid TR_s2 muted 0]]
            lappend r [lmap x [mockmedia::calls RepublishTrack] { lindex $x 1 }] [llength [::mxr::ev <Left>]]
            # Refused, then shared again.
            set n [apply $adds]
            c groupcall set_screen_share -jid $jid -enabled 0
            ::mxr::sfu [dict create type TrackUnpublished cid screen sid TR_s2]
            c groupcall set_screen_share -jid $jid -enabled 1
            ::mxr::sfu [dict create type TrackRefused cid screen reason LIMIT_EXCEEDED]
            lappend r [dict get [lindex [c groupcall get -jid $jid] 0] screen]
            c groupcall set_screen_share -jid $jid -enabled 1
            lappend r [expr {[apply $adds] - $n}]
            c groupcall set_screen_share -jid $jid -enabled 0
            ::mxr::sfu [dict create type TrackPublished cid screen track [dict create sid TR_s3 muted 0]]
            lappend r [lrange [lindex [::mxr::lk::calls session mute] end] 1 end]
            lappend out $r
            c groupcall leave -jid $jid
            ::mxg::pump
            ::mxr::reset
            mockmedia::reset
        }
        ::tacky::media open mock
        set out
    } -result {{0 {screen sharing ended: the call's server took it down} 0 {-id {}} screen 0 1 0 screen 0 0 2 {TR_s3 1}} {0 {screen sharing ended: the call's server took it down} 0 {} screen 0 1 0 {} 1 0 2 {TR_s3 1}}}

# The publisher's offers, one at a time (PubOffer): on a backend in this
# process, whose offers are made when asked.
proc ::mxr::webrtcMock {args} {
    ::tacky::media register webrtc ::mockmedia::Op
    ::mockmedia::capabilities [dict replace $::mockmedia::DEFAULT_CAPS renegotiate 1 screenCapture 1 {*}$args]
    ::tacky::media open webrtc
}
proc ::mxr::offers {} { llength [::mockmedia::calls SetLocalDescription] }
set ::mxr::SDP_AV "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=sendonly\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=sendonly\r\n"
set ::mxr::SDP_A "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=sendonly\r\n"

test matrixrtc-a-second-publisher-offer-waits-for-the-first-ones-answer \
    {on a backend in this process the publisher makes one offer at a time: the camera added while the join's offer is unanswered is offered only once the SFU answered, a second change meanwhile rides the same queued offer, and nothing more goes after its answer; an offer that came before the camera was added does not fail the camera} \
    {*}$::mxr::env -body {
        ::mxr::webrtcMock
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID -video 0
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
            ice_servers {} participants [list [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA"]]]
        ::mxg::pump
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        set out [::mxr::offers]
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        ::mxg::pump
        lappend out [::mxr::offers]
        # The join's offer, made before the camera: no video in it.
        mockmedia::drive localDescription $pub $::mxr::SDP_A offer
        ::mxg::pump
        lappend out [llength [::mxr::ev <Warning>]] [::mxr::offers]
        ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 0 mids {}]
        ::mxg::pump
        lappend out [::mxr::offers]
        # Two more changes while the camera's offer is out: one offer for both.
        mockmedia::drive localDescription $pub $::mxr::SDP_AV offer
        c matrixrtc PubOffer $::mxg::BOBJID
        c matrixrtc PubOffer $::mxg::BOBJID
        lappend out [::mxr::offers]
        ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 0 mids {}]
        ::mxg::pump
        lappend out [::mxr::offers]
        ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 0 mids {}]
        ::mxg::pump
        set st [lindex [c groupcall get -jid $::mxg::BOBJID] 0]
        lappend out [::mxr::offers] [dict get $st camera] [llength [mockmedia::calls SetRemoteDescription]]
        ::tacky::media open mock
        set out
    } -result {1 1 0 1 2 2 3 3 1 3}

test matrixrtc-an-offer-unanswered-when-the-sfu-socket-went-is-made-again \
    {an offer of the publisher still unanswered when the SFU's socket dropped is made again once the session is resumed, so the camera it carried goes out; with nothing unanswered the resume makes no offer} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::RESUME_DELAYS_MS {30 60 120}
        ::mxr::webrtcMock
        ::mxr::joined
        ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 0 mids {}]
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        set out {}
        ::mxr::ws::event [dict create type close code 1006 reason gone]
        ::mxr::wait 150
        ::mxr::sfu [dict create type Reconnected]
        ::mxg::pump
        lappend out [::mxr::offers]
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        ::mxg::pump
        mockmedia::drive localDescription $pub $::mxr::SDP_AV offer
        lappend out [::mxr::offers]
        ::mxr::ws::event [dict create type close code 1006 reason gone]
        ::mxr::wait 150
        ::mxr::sfu [dict create type Reconnected]
        ::mxg::pump
        lappend out [::mxr::offers] [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] phase]
        ::tacky::media open mock
        set out
    } -result {1 2 3 live}

# The SFU restarts the subscriber's ICE on a resume; the publisher's is ours.
test matrixrtc-a-resumed-session-restarts-the-publishers-ice \
    {each resume makes one offer of the publisher under new ICE credentials, an offer unanswered or not, and the next offer is an ordinary one again} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::RESUME_DELAYS_MS {30 60 120}
        ::mxr::webrtcMock restartIce 1
        ::mxr::joined
        ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 0 mids {}]
        set out {}
        foreach answered {1 0} {
            ::mxr::ws::event [dict create type close code 1006 reason gone]
            ::mxr::wait 150
            ::mxr::sfu [dict create type Reconnected]
            ::mxg::pump
            if {$answered} { ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 0 mids {}] }
        }
        ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 0 mids {}]
        c matrixrtc PubOffer $::mxg::BOBJID
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        set out [lmap o [mockmedia::calls SetLocalDescription] {
            if {[lindex $o 0] ne $pub} continue
            dict getdef [lrange $o 1 end] -ice-restart 0
        }]
        ::tacky::media open mock
        set out
    } -result {0 1 1 0}

foreach {mxr_name mxr_states mxr_new} {
    lost {disconnected} 1  back {disconnected connected} 0  never-gone {connected} 0
} {
    test matrixrtc-a-publisher-not-back-after-a-resume-joins-anew-$mxr_name \
        {our pc still not connected PUB_BACK_MS after the resume: the SFU is joined again with a new token, once; one that came back, or never went, stays} \
        {*}$::mxr::env -body [string map [list @STATES@ $mxr_states] {
            set ::tacky::xmpp::client::matrixrtc::RESUME_DELAYS_MS {30 60 120}
            set ::tacky::xmpp::client::matrixrtc::PUB_BACK_MS 200
            set tick $::tacky::xmpp::client::matrixrtc::TICK_MS
            set ::tacky::xmpp::client::matrixrtc::TICK_MS 50
            ::mxr::webrtcMock restartIce 1
            ::mxr::joined
            set pub [lindex [mockmedia::calls CreatePeer] 1 0]
            foreach st {@STATES@} { ::tacky::media::emit $pub connectionState state $st }
            set asked [llength $::mxr::http::Asked]
            ::mxr::ws::event [dict create type close code 1006 reason gone]
            ::mxr::wait 100
            ::mxr::sfu [dict create type Reconnected]
            ::mxr::wait 100
            set early [expr {[llength $::mxr::http::Asked] - $asked}]
            ::mxr::wait 500
            set out [list $early [expr {[llength $::mxr::http::Asked] - $asked}] [llength [::mxr::ev <Left>]]]
            unset ::tacky::xmpp::client::matrixrtc::PUB_BACK_MS
            set ::tacky::xmpp::client::matrixrtc::TICK_MS $tick
            ::tacky::media open mock
            set out
        }] -result [list 0 $mxr_new 0]
}

test matrixrtc-an-answer-that-never-comes-does-not-hold-the-next-offer-for-good \
    {an SFU that leaves the publisher's offer unanswered holds the queued one for PUB_WAIT_MS, then it goes (the tick); and the answer to an offer another has replaced, named by the id the SFU repeats, is not applied} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::PUB_WAIT_MS 200
        set ::mxr::lk::OfferId 0
        ::mxr::webrtcMock
        ::mxr::joined
        ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 0 mids {}]
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        c matrixrtc PubOffer $::mxg::BOBJID
        mockmedia::drive localDescription $pub $::mxr::SDP_A offer
        c matrixrtc PubOffer $::mxg::BOBJID
        set out [::mxr::offers]
        ::mxr::tick
        lappend out [::mxr::offers]
        mockmedia::drive localDescription $pub $::mxr::SDP_A offer
        set n [llength [mockmedia::calls SetRemoteDescription]]
        # The late answer to the first, then the second's.
        ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 1 mids {}]
        ::mxg::pump
        lappend out [expr {[llength [mockmedia::calls SetRemoteDescription]] - $n}]
        ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 2 mids {}]
        ::mxg::pump
        lappend out [expr {[llength [mockmedia::calls SetRemoteDescription]] - $n}]
        ::tacky::media open mock
        set out
    } -result {2 3 0 1}

# Camera and screen at the same time (issue #101): a backend in this
# process with a screen track of its own (the capability screenTrack,
# tacky-media ABI 1.10) shares as the page does, beside the camera.
proc ::mxr::since {op n} { lmap c [lrange [mockmedia::calls $op] $n end] { lrange $c 1 end } }
proc ::mxr::answered {} {
    ::mxr::sfu [dict create type PublisherAnswer sdp v=0 id 0 mids {}]
    ::mxg::pump
}
set ::mxr::SDP_AVV "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=sendonly\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=sendonly\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=sendonly\r\n"

# (issue #166) A backend in this process lets the camera go while it is off.
test matrixrtc-the-camera-off-is-let-go \
    {in a call on a backend in this process the camera off empties the self-view, on asks for the camera again, the one preferred by then; a camera that does not open is a <Warning>, our camera off, muted at the SFU, the call going on; a preview said late, with the camera off, is not taken} \
    {*}$::mxr::env -body {
        ::mxr::webrtcMock
        ::mxr::joined 1
        ::mxr::answered
        set jid $::mxg::BOBJID
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        ::mxr::sfu [dict create type TrackPublished cid video track [dict create sid TR_cam muted 0]]
        ::mxg::pump
        set row { lindex [c groupcall get -jid $jid] 0 }
        set d [llength [mockmedia::calls SetVideoDevice]]
        set e [llength [mockmedia::calls SetVideoEnabled]]
        set out [list [dict exists [dict get [eval $row] preview] name]]
        c groupcall set_video -jid $jid -on 0
        ::tacky::media::emit $pub videoChannel track video direction preview mid video \
            channel {kind stream name /tmp/late.sock}
        lappend out [dict get [eval $row] preview]
        c groupcall set_video -jid $jid -on 1
        lappend out [::mxr::since SetVideoDevice $d] [::mxr::since SetVideoEnabled $e]
        c groupcall set_video -jid $jid -on 0
        [c cget -owner] setting set -key video_camera -value cam2
        c groupcall set_video -jid $jid -on 1
        lappend out [::mxr::since SetVideoDevice $d]
        ::tacky::media::emit $pub error op setVideoDevice reason "no camera could be opened" fatal 0
        ::mxg::pump
        set st [eval $row]
        lappend out [dict get $st camera] [dict get $st phase] [lrange [lindex [::mxr::lk::calls session mute] end] 1 end] \
            [llength [::mxr::ev <Warning>]] [llength [::mxr::ev <Left>]]
        ::tacky::media open mock
        set out
    } -result {1 {} {} {{-on 0} {-on 1}} {{-id cam2}} 0 live {TR_cam 1} 1 0}

test matrixrtc-joined-with-the-camera-off-opens-none \
    {the camera turned off while the call is being joined: a backend in this process is told so before the camera's sender is attached, so it opens no device} \
    {*}$::mxr::env -body {
        ::mxr::webrtcMock
        ::mxr::up
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID -video 1
        c groupcall set_video -jid $::mxg::BOBJID -on 0
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
            ice_servers {} participants [list [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA"]]]
        ::mxg::pump
        set out [lmap x $::mockmedia::Log {
            if {[lindex $x 0] ni {SetVideoEnabled AttachVideoSender}} continue
            list [lindex $x 0] {*}[lrange $x 2 end]
        }]
        ::tacky::media open mock
        set out
    } -result {{SetVideoEnabled -on 0} {AttachVideoSender video -device-id {}} {SetVideoEnabled -on 0}}

test matrixrtc-with-a-screen-track-the-screen-is-shared-beside-the-camera \
    {on a backend in this process that declares screenTrack, set_screen_share in a call with the camera on adds the screen's own sendonly track (addTrack -source screen) on the screen device, bound to the call's E2EE, announced as screen_share, in one new offer, the camera's sender untouched; the camera off and on leaves the share, and the share's end mutes it at the SFU, takes the track off and offers again, the camera still on} \
    {*}$::mxr::env -body {
        ::mxr::webrtcMock screenTrack 1
        ::mxr::joined 1
        ::mxr::answered
        set jid $::mxg::BOBJID
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        set n [::mxr::offers]
        set d [llength [mockmedia::calls SetVideoDevice]]
        set e [llength [mockmedia::calls SetVideoEnabled]]
        c groupcall set_screen_share -jid $jid -enabled 1
        ::mxg::pump
        set st [lindex [c groupcall get -jid $jid] 0]
        set out [list [lrange [lindex [mockmedia::calls AddTrack] end] 1 end] \
            [lrange [lindex [mockmedia::calls AttachVideoSender] end] 1 end] \
            [lrange [lindex [::mxr::lk::calls session add_track] end] 1 end] \
            [expr {[::mxr::offers] - $n}] [dict get $st screen] [dict get $st camera] \
            [::mxr::since SetVideoDevice $d] [::mxr::since SetVideoEnabled $e] [lindex [::mxr::screenEv] end]]
        mockmedia::drive localDescription $pub $::mxr::SDP_AVV offer
        ::mxr::sfu [dict create type TrackPublished cid screen track [dict create sid TR_myscreen muted 0]]
        ::mxr::answered
        # The camera off, then on: the share goes on.
        c groupcall set_video -jid $jid -on 0
        c groupcall set_video -jid $jid -on 1
        ::mxg::pump
        set st [lindex [c groupcall get -jid $jid] 0]
        lappend out [::mxr::since SetVideoEnabled $e] [dict get $st screen] [dict get $st camera] \
            [llength [mockmedia::calls RemoveTrack]] [expr {[::mxr::offers] - $n}]
        c groupcall set_screen_share -jid $jid -enabled 0
        ::mxg::pump
        set st [lindex [c groupcall get -jid $jid] 0]
        lappend out [lrange [lindex [::mxr::lk::calls session mute] end] 1 end] \
            [lmap x [mockmedia::calls RemoveTrack] { lindex $x 1 }] [expr {[::mxr::offers] - $n}] \
            [dict get $st screen] [dict get $st camera] [::mxr::since SetVideoDevice $d] \
            [lindex [::mxr::screenEv] end] [llength [::mxr::ev <Left>]]
        ::tacky::media open mock
        set out
    } -result {{screen -kind video -direction sendonly -source screen} {screen -device-id screen} {-cid screen -name screen -kind video -source screen_share -muted 0} 1 1 1 {} {} {@juliet:capulet.lit 1 1} {{-on 0} {-on 1}} 1 1 0 1 {TR_myscreen 1} screen 2 0 1 {} {@juliet:capulet.lit 0 1} 0}

test matrixrtc-with-a-screen-track-the-camera-is-added-while-the-screen-is-shared \
    {with a screen track of its own the screen is shared in a call joined without the camera, and the camera turned on meanwhile is added beside it (no warning that the screen holds the sender): on once the publisher's offer sends two video lines; the share's end then leaves the camera on, and sharing again adds a new track} \
    {*}$::mxr::env -body {
        ::mxr::webrtcMock screenTrack 1
        ::mxr::joined
        ::mxr::answered
        set jid $::mxg::BOBJID
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        c groupcall set_screen_share -jid $jid -enabled 1
        mockmedia::drive localDescription $pub $::mxr::SDP_AV offer
        ::mxr::sfu [dict create type TrackPublished cid screen track [dict create sid TR_s1 muted 0]]
        ::mxr::answered
        set w [llength [::mxr::ev <Warning>]]
        c groupcall set_video -jid $jid -on 1
        ::mxg::pump
        set st [lindex [c groupcall get -jid $jid] 0]
        set out [list [lmap x [mockmedia::calls AddTrack] { lindex $x 1 }] [dict get $st camera] [dict get $st screen]]
        # The offer with the screen's line and the camera's.
        mockmedia::drive localDescription $pub $::mxr::SDP_AVV offer
        ::mxr::answered
        set st [lindex [c groupcall get -jid $jid] 0]
        lappend out [dict get $st camera] [dict get $st video] [dict get $st screen] \
            [expr {[llength [::mxr::ev <Warning>]] - $w}] \
            [lrange [lindex [::mxr::lk::calls session add_track] end] 1 4]
        c groupcall set_screen_share -jid $jid -enabled 0
        ::mxg::pump
        mockmedia::drive localDescription $pub $::mxr::SDP_AV offer
        ::mxr::answered
        set st [lindex [c groupcall get -jid $jid] 0]
        lappend out [dict get $st camera] [dict get $st screen]
        c groupcall set_screen_share -jid $jid -enabled 1
        ::mxg::pump
        lappend out [lmap x [mockmedia::calls AddTrack] { lindex $x 1 }] \
            [lmap x [mockmedia::calls RemoveTrack] { lindex $x 1 }] \
            [llength [lsearch -all -index 2 [::mxr::lk::calls session add_track] screen]] [llength [::mxr::ev <Left>]]
        ::tacky::media open mock
        set out
    } -result {{audio screen video} 0 1 1 1 1 0 {-cid video -kind video} 1 0 {audio screen video screen} screen 2 0}

# The publisher's SDP as the backends write it: audio, then one sendonly
# video line per msid track id named.
proc ::mxr::sdpOf {args} {
    set sdp "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=sendonly\r\n"
    foreach id $args { append sdp "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=msid:tacky $id\r\na=sendonly\r\n" }
    return $sdp
}
proc ::mxr::camState {} {
    set st [lindex [c groupcall get -jid $::mxg::BOBJID] 0]
    list [dict get $st camera] [dict get $st video] [dict get $st screen]
}

test matrixrtc-a-screen-shared-after-the-cameras-offer-was-asked-does-not-fail-the-camera \
    {set_video on, then set_screen_share on before the camera's offer came back (review M1): that offer has the camera's line alone, and the screen shared by now is not counted against it; the camera is on, announced, no warning, and the screen's offer follows the answer. On the page's kind of backend the same, and its offer of the screen alone, made before the camera was there, does not fail the camera either} \
    {*}$::mxr::env -body {
        set out {}
        foreach kind {webrtc page} {
            if {$kind eq "webrtc"} {
                ::mxr::webrtcMock screenTrack 1
            } else {
                mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
                ::tacky::media open mock
            }
            ::mxr::joined
            ::mxr::answered
            set jid $::mxg::BOBJID
            set pub [lindex [mockmedia::calls CreatePeer] 1 0]
            set w [llength [::mxr::ev <Warning>]]
            set n [::mxr::offers]
            c groupcall set_video -jid $jid -on 1
            c groupcall set_screen_share -jid $jid -enabled 1
            # The camera's offer, asked before the screen was there.
            mockmedia::drive localDescription $pub [::mxr::sdpOf [expr {$kind eq "webrtc" ? "video" : "c4m3ra"}]] offer
            ::mxg::pump
            set r [list [::mxr::camState] [expr {[llength [::mxr::ev <Warning>]] - $w}] \
                [lrange [lindex [::mxr::lk::calls session add_track] end] 1 4] [llength [mockmedia::calls RemoveTrack]]]
            ::mxr::answered
            lappend r [expr {[::mxr::offers] - $n}]
            lappend out $r
            c groupcall leave -jid $jid
            ::mxg::pump
            ::mxr::reset
            mockmedia::reset
        }
        # The page, the other way round: its screen's own offer comes while
        # the camera is being added, then the camera's.
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        ::mxr::joined
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        mockmedia::drive localDescription $pub [::mxr::sdpOf screen] offer
        ::mxg::pump
        lappend out [list [::mxr::camState] [llength [::mxr::ev <Warning>]]]
        mockmedia::drive localDescription $pub [::mxr::sdpOf screen c4m3ra] offer
        ::mxg::pump
        lappend out [list [::mxr::camState] [llength [::mxr::ev <Warning>]]]
        # A later offer with the screen alone is the camera not added.
        c groupcall set_video -jid $::mxg::BOBJID -on 0
        ::tacky::media open mock
        set out
    } -result {{{1 1 1} 0 {-cid video -kind video} 0 2} {{1 1 1} 0 {-cid video -kind video} 0 2} {{0 0 1} 0} {{1 1 1} 0}}

test matrixrtc-a-camera-that-was-not-added-is-let-go-and-can-be-tried-again \
    {a camera the backend could not add (it says so while adding, or its offer has no camera line) is off in the state with a <Warning> and what was added is released: the track taken off the pc, on a backend in this process with a new offer for the line it had made; the next set_video adds it afresh and it comes up; with a screen shared meanwhile an offer of the screen's line alone is still the camera not added. The same on the page's kind of backend, without an offer of ours} \
    {*}$::mxr::env -body {
        set out {}
        foreach kind {webrtc page} {
            if {$kind eq "webrtc"} {
                ::mxr::webrtcMock screenTrack 1
            } else {
                mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
                ::tacky::media open mock
            }
            ::mxr::joined
            ::mxr::answered
            set jid $::mxg::BOBJID
            set pub [lindex [mockmedia::calls CreatePeer] 1 0]
            set n [::mxr::offers]
            c groupcall set_video -jid $jid -on 1
            ::tacky::media::emit $pub error op attachVideoSender reason "no camera could be opened" fatal 0
            ::mxg::pump
            set r [list [::mxr::camState] [dict get [lindex [::mxr::ev <Warning>] end] -reason] \
                [lmap x [mockmedia::calls RemoveTrack] { lindex $x 1 }]]
            # The offer asked with the camera, then the one that takes its line off.
            mockmedia::drive localDescription $pub [::mxr::sdpOf video] offer
            ::mxr::answered
            mockmedia::drive localDescription $pub [::mxr::sdpOf] offer
            ::mxr::answered
            lappend r [expr {[::mxr::offers] - $n}] [::mxr::camState]
            # Tried again: added afresh, and on.
            c groupcall set_video -jid $jid -on 1
            mockmedia::drive localDescription $pub [::mxr::sdpOf video] offer
            ::mxr::answered
            lappend r [llength [lmap x [mockmedia::calls AddTrack] { if {[lindex $x 1] ne "video"} continue; set x }]] \
                [::mxr::camState]
            lappend out $r
            c groupcall leave -jid $jid
            ::mxg::pump
            ::mxr::reset
            mockmedia::reset
        }
        # A screen shared and offered, then the camera not in a later offer.
        ::mxr::webrtcMock screenTrack 1
        ::mxr::joined
        ::mxr::answered
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1
        mockmedia::drive localDescription $pub [::mxr::sdpOf screen] offer
        ::mxr::answered
        c groupcall set_video -jid $::mxg::BOBJID -on 1
        mockmedia::drive localDescription $pub [::mxr::sdpOf screen] offer
        ::mxg::pump
        lappend out [list [::mxr::camState] [lmap x [mockmedia::calls RemoveTrack] { lindex $x 1 }] \
            [c groupcall in_call -jid $::mxg::BOBJID]]
        ::tacky::media open mock
        set out
    } -result {{{0 0 0} {the camera could not be added to the call: no camera could be opened} video 2 {0 0 0} 2 {1 1 0}} {{0 0 0} {the camera could not be added to the call: no camera could be opened} video 1 {0 0 0} 2 {1 1 0}} {{0 0 1} video 1}}

proc ::mxr::lostOp {op args} {
    set r [::mockmedia::Op $op {*}$args]
    if {$op eq "AttachVideoSender" && [lindex $args 1] eq "screen" && $::mxr::LoseScreen} {
        ::tacky::media::emit [lindex $args 0] deviceLost kind camera id screen reason "screen capture is not available: no portal"
    }
    return $r
}

test matrixrtc-with-a-screen-track-a-screen-that-ends-leaves-the-camera-and-the-call \
    {with a screen track of its own a shared screen that ends by itself ends the share alone: a <Warning>, <ScreenShare> 0, the track taken off, a new offer, the camera's sender never touched and still on; one that cannot be captured at all (the backend says so while it is attached) never starts, the same way; a share ended while the SFU's socket is being resumed is offered once the session is back; and the screen's self-view is the state's screen_preview, the camera's stays preview} \
    {*}$::mxr::env -body {
        set ::tacky::xmpp::client::matrixrtc::RESUME_DELAYS_MS {30 60 120}
        set ::mxr::LoseScreen 0
        ::tacky::media register webrtc ::mxr::lostOp
        ::mockmedia::capabilities [dict replace $::mockmedia::DEFAULT_CAPS renegotiate 1 screenCapture 1 screenTrack 1]
        ::tacky::media open webrtc
        ::mxr::joined 1
        ::mxr::answered
        set jid $::mxg::BOBJID
        set pub [lindex [mockmedia::calls CreatePeer] 1 0]
        set e [llength [mockmedia::calls SetVideoEnabled]]
        set d [llength [mockmedia::calls SetVideoDevice]]
        ::tacky::media::emit $pub videoChannel track video direction preview mid video channel {kind stream name /tmp/cam}
        c groupcall set_screen_share -jid $jid -enabled 1
        ::tacky::media::emit $pub videoChannel track screen direction preview mid video channel {kind stream name /tmp/scr}
        ::mxg::pump
        set st [lindex [c groupcall get -jid $jid] 0]
        set out [list [dict get $st preview] [dict get $st screen_preview]]
        ::mxr::answered
        set n [::mxr::offers]
        ::tacky::media::emit $pub deviceLost kind camera id screen reason "the screen share was stopped"
        ::mxg::pump
        set st [lindex [c groupcall get -jid $jid] 0]
        lappend out [dict get $st screen] [dict get $st camera] [dict exists $st screen_preview] [dict get $st preview] \
            [dict get [lindex [::mxr::ev <Warning>] end] -reason] [lindex [::mxr::screenEv] end] \
            [lmap x [mockmedia::calls RemoveTrack] { lindex $x 1 }] [expr {[::mxr::offers] - $n}]
        ::mxr::answered
        # One that cannot be captured.
        set ::mxr::LoseScreen 1
        set n [::mxr::offers]
        set a [llength [::mxr::lk::calls session add_track]]
        c groupcall set_screen_share -jid $jid -enabled 1
        ::mxg::pump
        set st [lindex [c groupcall get -jid $jid] 0]
        lappend out [dict get $st screen] [dict get $st camera] [dict get [lindex [::mxr::ev <Warning>] end] -reason] \
            [lmap x [mockmedia::calls RemoveTrack] { lindex $x 1 }] \
            [expr {[llength [::mxr::lk::calls session add_track]] - $a}] [expr {[::mxr::offers] - $n}]
        ::mxr::answered
        # Ended while the socket is down: offered when the session is back.
        set ::mxr::LoseScreen 0
        c groupcall set_screen_share -jid $jid -enabled 1
        ::mxg::pump
        ::mxr::answered
        set n [::mxr::offers]
        ::mxr::ws::event [dict create type close code 1006 reason gone]
        c groupcall set_screen_share -jid $jid -enabled 0
        ::mxg::pump
        lappend out [lindex [::mxr::screenEv] end] [expr {[::mxr::offers] - $n}]
        ::mxr::wait 150
        ::mxr::sfu [dict create type Reconnected]
        ::mxg::pump
        lappend out [expr {[::mxr::offers] - $n}] [::mxr::since SetVideoEnabled $e] [::mxr::since SetVideoDevice $d] \
            [llength [::mxr::ev <Left>]] [c groupcall in_call -jid $jid]
        ::tacky::media register webrtc ::mockmedia::Op
        ::tacky::media open mock
        set out
    } -result {{name /tmp/cam} {name /tmp/scr} 0 1 0 {name /tmp/cam} {screen sharing ended: the screen share was stopped} {@juliet:capulet.lit 0 1} screen 1 0 1 {screen sharing ended: screen capture is not available: no portal} {screen screen} 0 1 {@juliet:capulet.lit 0 1} 0 1 {} {} 0 1}

test matrixrtc-a-participants-shared-screen-is-their-screen-in-the-state-once-watched \
    {bob's screen-share track (TrackSource SCREEN_SHARE in the SFU's ParticipantUpdate) is groupcall <ScreenShare> for bob and unsubscribed at the SFU (watched by choice since 1.3.0-rc11); its video, come before the SFU had the unsubscription, is not played; watch_stream subscribes it and plays it as his participant's screen in the state (not his stream), <StreamWatch> 1 with it; the track gone from his next update is <ScreenShare> off, <StreamWatch> 0 and the screen empty} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set bob [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA" \
            tracks [list [dict create sid TR_7 kind video source 3 muted 0]]]
        ::mxr::sfu [dict create type ParticipantUpdate participants [list $bob]]
        ::mxr::subTrack PA_bob 7 video 0
        ::mxg::pump
        set p [lindex [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] participants] 0]
        set out [list [::mxr::screenEv] [dict get $p screen] [dict get $p watching] [dict get $p occupant_id] \
            [lmap c [::mxr::lk::calls session subscribe] { lrange $c 1 end }]]
        c groupcall watch_stream -jid $::mxg::BOBJID -occupant_id [dict get $p occupant_id]
        ::mxg::pump
        set p [lindex [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] participants] 0]
        lappend out [lrange [lindex [::mxr::lk::calls session subscribe] end] 1 end] \
            [string match /tmp/tv-mock*.sock [dict get $p screen]] [dict get $p stream] [dict get $p watching] \
            [lmap e [::mxr::ev <StreamWatch>] { list [dict get $e -nick] [dict get $e -watching] [dict get $e -kind] [dict get $e -occupant_id] }]
        dict set bob tracks {}
        ::mxr::sfu [dict create type ParticipantUpdate participants [list $bob]]
        ::mxg::pump
        set p [lindex [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] participants] 0]
        lappend out [lindex [::mxr::screenEv] end] [dict get $p screen] \
            [lmap e [lrange [::mxr::ev <StreamWatch>] end end] { dict get $e -watching }]
    } -result {{{@bob:matrix.org 1 0}} {} 0 @bob:matrix.org|BOBPHONEAA {{TR_7 0}} {TR_7 1} 1 {} 1 {{@bob:matrix.org 1 matrixrtc @bob:matrix.org|BOBPHONEAA}} {@bob:matrix.org 0 0} {} 0}

test matrixrtc-a-full-rejoin-says-our-screen-share-ended \
    {the SFU's Leave RECONNECT (a full rejoin, new pcs) while we share our screen tells <ScreenShare> for us off, since the new publisher carries no screen, and the state's screen reads 0} \
    {*}$::mxr::env -body {
        mockmedia::capabilities [dict replace $mockmedia::DEFAULT_CAPS renegotiate 1]
        ::tacky::media open mock
        ::mxr::joined
        c groupcall set_screen_share -jid $::mxg::BOBJID -enabled 1
        ::mxg::pump
        ::mxr::sfu [dict create type Leave action RECONNECT]
        ::mxg::pump
        list [::mxr::screenEv] [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] screen]
    } -result {{{@juliet:capulet.lit 1 1} {@juliet:capulet.lit 0 1}} 0}

# ---- every connection of a multi_sfu call (since 1.3.0-rc11) ----------------

# The SFU's next frame on connection I (0 the call's own, 1 bob's SFU in
# subsUp): one event, ARGS its fields; and that connection's LiveKit
# session.
proc ::mxr::sfuAt {i args} {
    set ::mxr::lk::Feed [list $args]
    set c [lindex $::mxr::ws::Conns $i]
    {*}[dict get [dict get $c opts] -event] [dict get $c handle] [dict create type binary data FRAME]
    ::mxg::pump
}
proc ::mxr::lkAt {i} {
    set s [dict get [set [c matrixrtc info vars Sess]] $::mxg::BOBJID]
    if {$i == 0} { return [dict get $s lk] }
    dict get [lindex [dict values [dict get $s subs]] [expr {$i - 1}]] lk
}
# The subscriptions asked of session LK: {sids on} each.
proc ::mxr::subsOf {lk} {
    lmap c [::mxr::lk::calls session subscribe] { if {[lindex $c 0] ne $lk} continue; lrange $c 1 end }
}
proc ::mxr::levels {} {
    lmap e [::mxr::ev <AudioLevels>] { lmap l [dict get $e -levels] { list [dict get $l nick] [dict get $l level] } }
}
proc ::mxr::row {} {
    lindex [dict get [lindex [c groupcall get -jid $::mxg::BOBJID] 0] participants] 0
}

test matrixrtc-multi-sfu-a-speaker-at-bobs-sfu-is-an-audio-level \
    {bob speaking at his SFU (its speaker update, by his sid there) is his <AudioLevels> level as one at the call's own SFU is; that connection given up, his level goes with it} \
    {*}$::mxr::env -body {
        ::mxr::subsUp
        ::mxr::sfuAt 1 type Speakers speakers [list [dict create sid PA_bob2 level 600 active 1]]
        ::mxr::waitLevels
        set out [::mxr::levels]
        set ::tacky::xmpp::client::matrixrtc::RESUME_BUDGET_MS 100
        ::mxr::ws::event [dict create type close code 1006 reason "" clean 0]
        ::mxr::waitLevels
        lappend out {*}[lrange [::mxr::levels] 1 end]
    } -result [list [list [list $::mxg::BOB 0.60]] {}]

test matrixrtc-multi-sfu-bobs-screen-at-his-sfu-is-watched-by-choice \
    {bob shares his screen at his SFU: <ScreenShare> for him, its tracks unsubscribed at that SFU (not ours), its video not played; his subscriber-only presence at our SFU (no tracks) changes nothing of it; watch_stream subscribes it at his SFU and plays it from that connection's pc as his row's screen, <StreamWatch> 1; that connection given up ends the share and the watch} \
    {*}$::mxr::env -body {
        ::mxr::subsUp
        set sublk [::mxr::lkAt 1]
        set mainlk [::mxr::lkAt 0]
        set pc [dict get [c matrixrtc SubPcs $::mxg::BOBJID] https://sfu.bob.example/livekit/jwt]
        set bob [dict create sid PA_bob2 identity "$::mxg::BOB:BOBPHONEAA" tracks [list \
            [dict create sid TR_3 kind audio source 2 muted 0] [dict create sid TR_8 kind video source 3 muted 0]]]
        ::mxr::sfuAt 1 type ParticipantUpdate participants [list $bob]
        ::mxr::sfuAt 1 type SubscriberOffer sdp "v=0\r\nm=video 9 x 0\r\na=mid:8\r\na=msid:PA_bob2|TR_8 TR_8\r\n"
        ::tacky::media::emit $pc track track tr8 kind video mid 8
        ::mxg::pump
        ::mxr::sfuAt 0 type ParticipantUpdate participants [list [dict create sid PA_bobm identity "$::mxg::BOB:BOBPHONEAA"]]
        set r [::mxr::row]
        set out [list [::mxr::screenEv] [::mxr::subsOf $sublk] [::mxr::subsOf $mainlk] \
            [dict get $r screen] [dict get $r watching] [dict get $r leg]]
        c groupcall watch_stream -jid $::mxg::BOBJID -occupant_id [dict get $r occupant_id]
        ::mxg::pump
        set r [::mxr::row]
        lappend out [lindex [::mxr::subsOf $sublk] end] [::mxr::subsOf $mainlk] \
            [llength [lmap c [mockmedia::calls AttachVideoReceiver] { if {[lindex $c 0] ne $pc} continue; set c }]] \
            [expr {[dict get $r screen] ne ""}] [dict get $r watching] \
            [lmap e [::mxr::ev <StreamWatch>] { dict get $e -watching }]
        set ::tacky::xmpp::client::matrixrtc::RESUME_BUDGET_MS 100
        ::mxr::ws::event [dict create type close code 1006 reason "" clean 0]
        set r [::mxr::row]
        lappend out [lindex [::mxr::screenEv] end] [lmap e [::mxr::ev <StreamWatch>] { dict get $e -watching }] \
            [dict get $r screen] [dict get $r watching]
    } -result [list [list [list $::mxg::BOB 1 0]] {{TR_8 0}} {} {} 0 active \
        {TR_8 1} {} 1 1 1 1 [list $::mxg::BOB 0 0] {1 0} {} 0]

test matrixrtc-multi-sfu-deafen-and-listen-reach-bobs-sfu \
    {groupcall set_deafen in a MatrixRTC call unsubscribes bob's audio at his SFU, mutes our microphone and says deafened; the undeafen subscribes it again and unmutes; a microphone muted before the deafen stays muted after; set_listen by his row's occupant_id turns his sound off and on at his SFU alone and lists him in listen_off; nothing of it is asked of our own SFU} \
    {*}$::mxr::env -body {
        ::mxr::subsUp
        set sublk [::mxr::lkAt 1]
        set mainlk [::mxr::lkAt 0]
        set occ [dict get [::mxr::row] occupant_id]
        set st {apply {{} { lindex [c groupcall get -jid $::mxg::BOBJID] 0 }}}
        c groupcall set_deafen -jid $::mxg::BOBJID -enabled 1
        set s [{*}$st]
        set out [list [::mxr::subsOf $sublk] [dict get $s deafened] [dict get $s muted]]
        c groupcall set_deafen -jid $::mxg::BOBJID -enabled 0
        set s [{*}$st]
        lappend out [lindex [::mxr::subsOf $sublk] end] [dict get $s deafened] [dict get $s muted]
        c groupcall set_mute -jid $::mxg::BOBJID -enabled 1
        c groupcall set_deafen -jid $::mxg::BOBJID -enabled 1
        c groupcall set_deafen -jid $::mxg::BOBJID -enabled 0
        lappend out [dict get [{*}$st] muted]
        c groupcall set_listen -jid $::mxg::BOBJID -occupant_id $occ -enabled 0
        lappend out [lindex [::mxr::subsOf $sublk] end] [dict get [{*}$st] listen_off]
        c groupcall set_listen -jid $::mxg::BOBJID -occupant_id $occ -enabled 1
        lappend out [lindex [::mxr::subsOf $sublk] end] [dict get [{*}$st] listen_off] [::mxr::subsOf $mainlk]
    } -result [list {{TR_3 0}} 1 1 {TR_3 1} 0 0 1 {TR_3 0} [list "$::mxg::BOB|BOBPHONEAA"] {TR_3 1} {} {}]

test matrixrtc-groupcall-deafen-listen-and-watch-errors \
    {set_deafen and set_listen outside a MatrixRTC call we are in are errors, set_listen of an occupant id that is no member too; on a Muji call (no MatrixRTC, no voice channel) set_deafen, set_listen and watch_stream are errors} \
    {*}$::mxr::env -body {
        ::mxr::up
        set out [list [catch {c groupcall set_deafen -jid $::mxg::BOBJID -enabled 1} e] $e]
        ::mxr::bobJoins $::mxg::BOBJID
        c groupcall join -jid $::mxg::BOBJID -video 0
        ::mxg::pump
        ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
            ice_servers {} participants [list [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA"]]]
        ::mxg::pump
        lappend out [catch {c groupcall set_listen -jid $::mxg::BOBJID -occupant_id nobody|X -enabled 0} e] $e
        foreach v {set_deafen set_listen watch_stream} {
            lappend out [catch {c groupcall $v -jid room@conference.example.org -occupant_id x -enabled 1} e] $e
        }
        set out
    } -result [list 1 "set_deafen: not in a call in $::mxg::BOBJID" 1 "set_listen: no participant nobody|X in $::mxg::BOBJID" \
        1 {set_deafen: a MatrixRTC or MUX voice call only} 1 {set_listen: a MatrixRTC or MUX voice call only} \
        1 {watch_stream: a MatrixRTC or MUX voice call only; a Muji call shows every shared screen}]

test matrixrtc-a-screen-watched-before-its-track-came-plays-when-it-comes \
    {bob's screen announced (ParticipantUpdate) with no track of it come yet (the SFU had our unsubscription first): watch_stream subscribes it, and the track that then comes plays as his screen, <StreamWatch> 1; unwatched, <StreamWatch> 0 and it is unsubscribed again} \
    {*}$::mxr::env -body {
        ::mxr::joined
        set bob [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA" \
            tracks [list [dict create sid TR_7 kind video source 3 muted 0]]]
        ::mxr::sfu [dict create type ParticipantUpdate participants [list $bob]]
        set occ [dict get [::mxr::row] occupant_id]
        c groupcall watch_stream -jid $::mxg::BOBJID -occupant_id $occ
        ::mxr::subTrack PA_bob 7 video 0
        ::mxg::pump
        set out [list [expr {[dict get [::mxr::row] screen] ne ""}] [dict get [::mxr::row] watching] \
            [lmap e [::mxr::ev <StreamWatch>] { dict get $e -watching }]]
        c groupcall watch_stream -jid $::mxg::BOBJID -occupant_id $occ -enabled 0
        ::mxg::pump
        lappend out [lmap e [::mxr::ev <StreamWatch>] { dict get $e -watching }] \
            [lrange [lindex [::mxr::lk::calls session subscribe] end] 1 end] [dict get [::mxr::row] screen]
    } -result {1 1 1 {1 0} {TR_7 0} {}}

# At the call's own SFU and at another one's subscriber.
foreach {mxr_name mxr_setup mxr_offer} {
    own { ::mxr::joined; set sub [lindex [mockmedia::calls CreatePeer] 0 0] }
        { ::mxr::sfu [dict create type SubscriberOffer sdp "v=0 sub"] }
    another { ::mxr::subsUp; set sub [dict get [c matrixrtc SubPcs $::mxg::BOBJID] https://sfu.bob.example/livekit/jwt] }
        { ::mxr::sfuAt 1 type SubscriberOffer sdp "v=0 sub" }
} {
    test matrixrtc-an-answer-that-never-comes-withholds-no-later-one-$mxr_name \
        {an offer of the SFU the pc never answers, more offers following in less than PubWaitMs each: their answers go again once the first is that old; the pc's error for it lets the very next answer go, and of two offers with one refused no answer goes for the wrong one} \
        {*}$::mxr::env -body [string map [list @SETUP@ $mxr_setup @OFFER@ $mxr_offer] {
            @SETUP@
            set ::tacky::xmpp::client::matrixrtc::PUB_WAIT_MS 200
            @OFFER@
            foreach a {a2 a3 a4 a5} {
                ::mxr::wait 120
                @OFFER@
                mockmedia::drive localDescription $sub $a answer; ::mxg::pump
            }
            set out [list [lmap a [::mxr::lk::calls session answer] { lindex $a end }]]
            set ::tacky::xmpp::client::matrixrtc::PUB_WAIT_MS 60000
            foreach s {o e o b1 o o b2 e o b3} {
                switch -- $s {
                    o { @OFFER@ }
                    e { ::tacky::media::emit $sub error op setRemoteDescription reason bad fatal 0 sdpType offer
                        ::tacky::media::emit $sub error op setLocalDescription reason "no remote offer to answer" fatal 0
                        ::mxg::pump }
                    default { mockmedia::drive localDescription $sub $s answer; ::mxg::pump }
                }
            }
            lappend out [lmap a [lrange [::mxr::lk::calls session answer] [llength [lindex $out 0]] end] { lindex $a end }]
        }] -result {{a3 a4 a5} {b1 b3}}
}

test matrixrtc-multi-sfu-a-video-channel-at-bobs-sfu-is-named-by-that-pcs-offer \
    {a frame channel on the subscriber pc at bob's SFU for a track not played yet (a screen not watched: the backend's channel came first) is bob's, named by that pc's offer (its mid), not the call's own pc's: his screen's stream once watched} \
    {*}$::mxr::env -body {
        ::mxr::subsUp
        set pc [dict get [c matrixrtc SubPcs $::mxg::BOBJID] https://sfu.bob.example/livekit/jwt]
        set bob [dict create sid PA_bob2 identity "$::mxg::BOB:BOBPHONEAA" tracks [list \
            [dict create sid TR_3 kind audio source 2 muted 0] [dict create sid TR_8 kind video source 3 muted 0]]]
        ::mxr::sfuAt 1 type ParticipantUpdate participants [list $bob]
        ::mxr::sfuAt 1 type SubscriberOffer sdp "v=0\r\nm=video 9 x 0\r\na=mid:8\r\na=msid:PA_bob2|TR_8 TR_8\r\n"
        ::tacky::media::emit $pc videoChannel track native-8 direction incoming mid 8 channel {name /tmp/tv-bob8.sock}
        ::mxg::pump
        c groupcall watch_stream -jid $::mxg::BOBJID -occupant_id [dict get [::mxr::row] occupant_id]
        ::mxg::pump
        list [dict get [::mxr::row] screen] [lmap e [::mxr::ev <StreamWatch>] { list [dict get $e -watching] [dict get $e -stream] }]
    } -result {/tmp/tv-bob8.sock {{1 /tmp/tv-bob8.sock}}}

test matrixrtc-a-screen-on-the-cameras-reused-track-takes-its-channel \
    {bob's camera played (his stream), then unpublished and his screen shared and watched on the same subscriber transceiver, reported as the same track: that track's channel is his screen now (the one the backend made for the track where it says no new one, as webrtc does), and no longer his stream} \
    {*}$::mxr::env -body {
        ::mxr::joined
        ::mxr::subTrack PA_bob 5 video
        set chan [dict get [::mxr::row] stream]
        ::mxr::sfu [dict create type ParticipantUpdate participants [list [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA" \
            tracks [list [dict create sid TR_9 kind video source 3 muted 0]]]]]
        c groupcall watch_stream -jid $::mxg::BOBJID -occupant_id [dict get [::mxr::row] occupant_id]
        lassign [lmap c [mockmedia::calls CreatePeer] { lindex $c 0 }] sub pub
        ::mxr::sfu [dict create type SubscriberOffer sdp "v=0\r\nm=video 9 x 0\r\na=mid:5\r\na=msid:PA_bob|TR_9 TR_9\r\n"]
        ::tacky::media::emit $sub track track tr5 kind video mid 5
        ::mxg::pump
        set r [::mxr::row]
        list [expr {$chan ne ""}] [expr {[dict get $r screen] ne ""}] [dict get $r stream] \
            [lmap e [::mxr::ev <StreamWatch>] { expr {[dict get $e -stream] eq [dict get $r screen]} }]
    } -result {1 1 {} 1}

# ---- a member whose identity changed (#207) ------------------------------------------

# Bob's devices signed by new cross-signing keys, as his node has them; his
# master key.
proc ::mxr::bobSigns {} {
    set xs [::mxg::M xsign_new]
    set pub [::mxg::M xsign_public $xs $::mxg::BOB]
    dict set ::mxg::Xsign $::mxg::BOB [dict create master [dict get $pub master] self [dict get $pub self]]
    dict for {dev t} [dict get $::mxg::Devices $::mxg::BOB] {
        dict set ::mxg::Devices $::mxg::BOB $dev [::mxg::M sign_device_keys $xs $::mxg::BOB $t]
    }
    ::mxg::devicesChanged
    ::mxg::pump
    return [dict get [::mxg::M xsign_keys $xs] master]
}
# Of whose devices call keys reached, in order.
proc ::mxr::keyed {} {
    lmap g $::mxg::peer::Got { if {[lindex $g 1] ne "io.element.call.encryption_keys"} continue; lindex $g 0 }
}
proc ::mxr::inCall {} {
    ::mxr::bobJoins $::mxg::BOBJID
    c groupcall join -jid $::mxg::BOBJID
    ::mxg::pump
    ::mxr::sfu [dict create type Joined sid PA_me identity "$::mxg::ME:[::mxg::devOf c]" \
        ice_servers {} participants [list [dict create sid PA_bob identity "$::mxg::BOB:BOBPHONEAA"]]]
    ::mxg::pump
}

test matrixrtc-no-key-to-a-member-whose-identity-changed \
    {bob was verified under another master key than he has: in the call his device gets no media key of ours; once the new one is accepted it does} \
    {*}$::mxr::env -body {
        ::mxr::up
        set master [::mxr::bobSigns]
        c message send -chat $::mxg::BOBJID -body "one"
        ::mxg::pump
        c matrix Put xsign_verified/$::mxg::BOB [dict create master OLDMASTERKEY signed "" ts 5]
        ::mxr::inCall
        set out [list [::mxr::keyed]]
        c matrix accept_identity -mxid $::mxg::BOB -master_key $master
        ::mxg::pump
        lappend out [::mxr::keyed]
    } -result {{} BOBPHONEAA}

test matrixrtc-an-identity-that-changes-in-the-call-makes-a-new-key \
    {bob, verified, is in the call and has our key; his identity changes: a new key is made, which he does not get; an unverified member whose identity changes keeps his} \
    {*}$::mxr::env -body {
        ::mxr::up
        set master [::mxr::bobSigns]
        c message send -chat $::mxg::BOBJID -body "one"
        ::mxg::pump
        ::mxr::inCall
        set out [list [::mxr::keyed]]
        set master [::mxr::bobSigns]
        lappend out [::mxr::keyed] $::mxr::lk::Started
        c matrix Put xsign_verified/$::mxg::BOB [dict create master $master signed "" ts [clock microseconds]]
        ::mxr::bobSigns
        lappend out [::mxr::keyed] $::mxr::lk::Started
    } -result {BOBPHONEAA BOBPHONEAA 1 BOBPHONEAA 2}
