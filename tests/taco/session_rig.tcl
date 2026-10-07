# session_rig.tcl - the rig the session suites (test_session_*.tcl) share:
# the Tcl session of lib/taco/session/ over mock_stream.tcl, one session
# at a time, with a scripted server that answers what an RFC 6120 sign-in
# writes (PLAIN <auth/> with <success/>, the bind iq with a JID, <enable/>
# with <enabled/>, <resume/> with <resumed/> or <failed/>), so a suite gets
# a ready stream in one call and then speaks the server's side itself.
#
#   rig::new ?-option value ...?   a fresh session configured with these
#                                  options over the defaults (example.test,
#                                  me/secret, resource desk, STARTTLS on
#                                  127.0.0.1:1); returns the handle
#   rig::connect                   connect, and play the server up to Ready
#   rig::open ?LINK? ?HEADER?      connect and open the stream only, up to
#                                  the server's header
#   rig::login ?FEATURES?          the pre-auth features, PLAIN, the restart,
#                                  and the post-auth FEATURES (bind and sm by
#                                  default)
#   rig::bind ?SID?                answer the bind and the <enable/>
#   rig::events / rig::notable / rig::states / rig::types
#                                  the events delivered since the last call
#                                  (notable leaves the log lines out)
#   rig::wire                      what the session wrote since the last call
#   rig::advance MS                move the clock; the session ticks
#   rig::el XML                    one element from the server
#   rig::st KEY                    a key of `status`
#   rig::h                         the live stream handle
#
# The server's answers come from rig::Serve, a mockstream onsend hook; its
# behaviour is in ::rig::Server (sid, resume answer, jid).
package provide tacky::sessionrig 0.1
package require taco
package require tacky::mockstream

namespace eval rig {
    variable S ""
    variable Events {}
    variable Server
    array set Server {}
    variable PostFeatures "<bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/><sm xmlns='urn:xmpp:sm:3'/>"
}

proc rig::new {args} {
    variable S
    variable Events
    variable Server
    if {$S ne "" && [::tacky::session::Exists $S]} { catch {tacky::session::destroy $S} }
    mockstream::install
    mockstream::clock virtual
    mockstream::orphans
    array unset Server
    array set Server {sid sid-1 resume resumed resume_h "" failed_h "" jid me@example.test/desk
                      enabled 1 auto 1}
    set Events {}
    set S [tacky::session::open -command ::rig::OnEvent]
    tacky::session::configure $S -domain example.test -host 127.0.0.1 -port 1 \
        -username me -password secret -resource desk {*}$args
    # The first tick reads the wall clock beside the monotonic one, as a
    # shell's first tick does.
    return $S
}

proc rig::OnEvent {h ev} {
    variable Events
    lappend Events $ev
}

# Deliver whatever the session queued (its events go out from the loop).
proc rig::drain {} {
    for {set i 0} {$i < 5} {incr i} { update }
}

proc rig::events {} {
    variable Events
    drain
    set e $Events
    set Events {}
    return $e
}

proc rig::notable {} {
    set out {}
    foreach e [events] {
        if {[dict get $e type] ni {log console}} { lappend out $e }
    }
    return $out
}

proc rig::types {} {
    return [lmap e [notable] { dict get $e type }]
}

proc rig::states {} {
    set out {}
    foreach e [events] {
        if {[dict get $e type] eq "state"} { lappend out [dict get $e state] }
    }
    return $out
}

proc rig::h {} {
    variable S
    return [::tacky::session::Get $S stream]
}

proc rig::wire {} {
    set h [h]
    set text [mockstream::orphans]
    foreach x [mockstream::handles] { append text [mockstream::wire $x] }
    return $text
}

proc rig::el {xml} { mockstream::element [h] $xml; drain }
proc rig::advance {ms} { mockstream::advance $ms; drain }
proc rig::st {key} { variable S; return [dict get [tacky::session::status $S] $key] }

proc rig::open {{link {}} {header {}}} {
    variable S
    tacky::session::connect $S
    set h [h]
    mockstream::onsend $h ::rig::Serve
    mockstream::opened $h $link
    mockstream::header $h $header
    drain
}

proc rig::login {{post ""}} {
    variable PostFeatures
    variable Server
    if {$post eq ""} { set post $PostFeatures }
    set Server(post) $post
    mockstream::features [h] "<mechanisms xmlns='urn:ietf:params:xml:ns:xmpp-sasl'><mechanism>PLAIN</mechanism></mechanisms>"
    drain
}

proc rig::connect {{post ""}} {
    open
    login $post
}

# The scripted server: answers each element the session writes.
proc rig::Serve {h node} {
    variable Server
    if {!$Server(auto)} return
    set tag [dict get $node tag]
    set ns [dict get $node ns]
    switch -- $tag {
        auth {
            after 0 [list ::rig::Reply $h "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>"]
            after 0 [list ::rig::Restart $h]
        }
        iq {
            set kids [dict get $node children]
            if {[llength $kids] && [dict get [lindex $kids 0] tag] eq "bind"} {
                set id [dict get $node attrs id]
                after 0 [list ::rig::Reply $h "<iq type='result' id='$id'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'><jid>$Server(jid)</jid></bind></iq>"]
            }
        }
        enable {
            if {$Server(enabled)} {
                after 0 [list ::rig::Reply $h "<enabled xmlns='urn:xmpp:sm:3' id='$Server(sid)' resume='true'/>"]
            } else {
                after 0 [list ::rig::Reply $h "<failed xmlns='urn:xmpp:sm:3'/>"]
            }
        }
        resume {
            set previd [dict get $node attrs previd]
            switch -- $Server(resume) {
                resumed {
                    set hh [expr {$Server(resume_h) eq "" ? 0 : $Server(resume_h)}]
                    after 0 [list ::rig::Reply $h "<resumed xmlns='urn:xmpp:sm:3' previd='$previd' h='$hh'/>"]
                }
                failed {
                    set a [expr {$Server(failed_h) eq "" ? "" : " h='$Server(failed_h)'"}]
                    after 0 [list ::rig::Reply $h "<failed xmlns='urn:xmpp:sm:3'$a/>"]
                }
                silent {}
            }
        }
    }
}

proc rig::Reply {h xml} {
    if {![mockstream::exists $h]} return
    mockstream::element $h $xml
}

proc rig::Restart {h} {
    variable Server
    if {![mockstream::exists $h]} return
    mockstream::header $h {id s2}
    mockstream::features $h $Server(post)
}

# A stanza dict as the host sends one.
proc rig::msg {id} {
    return [dict create tag message ns jabber:client attrs [dict create to you@example.test id $id] \
        body {} tail {} children [list [dict create tag body ns jabber:client attrs {} body $id tail {} children {}]]]
}

# The ids of the elements in `text` named `tag`.
proc rig::count {text pattern} {
    return [regexp -all -- $pattern $text]
}

# The sign-in these suites stand on: PLAIN and an RFC 6120 bind, the least
# of sasl.tcl and bind.tcl the session needs to reach Ready, put in their
# place so that what is tested here (stream management, liveness, the
# console, CSI, redirects, the header) does not ride on the sign-in's own
# rows, which test_session_sasl and the rest test over fakepeer.tcl.
if 1 {
    namespace eval ::tacky::session::sasl { namespace path ::tacky::session }
    proc ::tacky::session::sasl::Begin {S features} {
        foreach c [dict get $features children] {
            if {[dict get $c tag] ne "mechanisms"} continue
            set cfg [Get $S config]
            set payload [binary encode base64 [encoding convertto utf-8 \
                "\0[dict get $cfg -username]\0[dict get $cfg -password]"]]
            Dset $S auth sasl_mechanism PLAIN
            session::Send $S [dict create tag auth ns urn:ietf:params:xml:ns:xmpp-sasl \
                attrs {mechanism PLAIN} body $payload tail {} children {}]
            return 1
        }
        return 0
    }
    proc ::tacky::session::sasl::Handle {S node} {
        switch -- [dict get $node tag] {
            success { stream::Restart $S }
            failure {
                set c [dict get [lindex [dict get $node children] 0] tag]
                session::End $S auth "authentication failed: $c" $c
            }
        }
        return 1
    }
}
if 1 {
    namespace eval ::tacky::session::bind { namespace path ::tacky::session }
    proc ::tacky::session::bind::Begin {S features} {
        stream::Phase $S bind
        set res [dict get [Get $S config] -resource]
        set kids {}
        if {$res ne ""} {
            lappend kids [dict create tag resource ns urn:ietf:params:xml:ns:xmpp-bind attrs {} body $res tail {} children {}]
        }
        session::Send $S [dict create tag iq ns jabber:client attrs {type set id bind} body {} tail {} \
            children [list [dict create tag bind ns urn:ietf:params:xml:ns:xmpp-bind attrs {} body {} tail {} children $kids]]]
    }
    proc ::tacky::session::bind::Handle {S node} {
        if {[dict get $node tag] ne "iq" || [dict get $node attrs id] ne "bind"} { return 0 }
        if {[dict get $node attrs type] eq "error"} {
            set err [lindex [dict get $node children] end]
            set c [dict get [lindex [dict get $err children] 0] tag]
            session::End $S auth "resource binding failed: $c" $c
            return 1
        }
        set jid [dict get [lindex [dict get [lindex [dict get $node children] 0] children] 0] body]
        Set $S jid $jid
        sm::Begin $S
        return 1
    }
    proc ::tacky::session::bind::Features {S node} {}
}
namespace eval ::tacky::session::fast { namespace path ::tacky::session }
proc ::tacky::session::fast::Configure {S cfg} { return $cfg }
proc ::tacky::session::fast::Stored {S token} {}
