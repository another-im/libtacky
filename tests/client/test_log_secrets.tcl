# No secret reaches a log at any level: a debug-level run of a sign-in and
# of a call setup, with every record both handed to an embedder's -logproc
# (as the record itself) and written to the log file (as the line), holds
# no password, no ICE pwd, no TURN credential and no room or account
# password a stanza carried. jlog's log_redact / log_redact_node do it
# before any sink (tacky/xmpp/modules/jlog.tcl).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc
package require tacky::fakepeer

# The secrets the runs below carry, each distinct enough to grep for.
set SECRETS {
    Sign1nPassw0rd TurnPa55wordX IcePwdSecretXyz12 PeerIcePwdQrs789
    RoomPassw0rdQ NewAccountPassw0rd RegFormPassw0rd BookmarkPassw0rd
}

# Every record at debug level goes to the -logproc stand-in and, through
# jlog's own fileWriter, to a log file; returns the file's path.
proc capture_logs {} {
    set ::_records {}
    set ::_logfile [file join [temporaryDirectory] log-secrets.log]
    file delete -force $::_logfile
    set ::_savedLevel [jlog cget -defaultlevel]
    jlog configure -defaultlevel debug -logproc {apply {{opts} {
        lappend ::_records $opts
        jlog fileWriter $::_logfile $opts
    }}}
}

proc release_logs {} {
    jlog configure -defaultlevel $::_savedLevel -logproc ""
    file delete -force $::_logfile
}

# The secrets found in what the sinks got, with where: "" when none.
proc leaked {} {
    set file ""
    catch {set fd [open $::_logfile r]; set file [read $fd]; close $fd}
    set out {}
    foreach s $::SECRETS {
        if {[string first $s $::_records] >= 0} { lappend out [list logproc $s] }
        if {[string first $s $file] >= 0} { lappend out [list file $s] }
    }
    return $out
}

proc until {script {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { return 0 }
        set ::_tick_[incr ::_tickn] 0
        after 20 [list set ::_tick_$::_tickn 1]
        vwait ::_tick_$::_tickn
    }
    return 1
}

test log-secrets-sign-in {a debug-level sign-in, and the password-bearing stanzas of an account (registration, password change, a room join, a bookmark, a private form field), leave no password in the -logproc records or the log file} \
    -setup {
        capture_logs
        fakepeer create ::peer -username me -password Sign1nPassw0rd -domain 127.0.0.1
        set ::_tready {}
        conn c -host 127.0.0.1 -port [peer port] \
            -username me -password Sign1nPassw0rd -resource desk \
            -connect-timeout 5000 -allow-plain 1 \
            -onready {apply {{resumed} {lappend ::_tready $resumed}}} \
            -onstanza {apply {{stanza} {}}}
    } -body {
        c connect
        until {[llength $::_tready] > 0}
        # XEP-0077 password change and an in-band registration form.
        c write [j iq -type set -to 127.0.0.1 -id cp1 {
            j query -ns jabber:iq:register {
                j username -body me
                j password -body NewAccountPassw0rd
            }
        }]
        c write [j iq -type set -to 127.0.0.1 -id reg1 {
            j query -ns jabber:iq:register {
                j x -ns jabber:x:data -type submit {
                    j field -var password -type text-private {
                        j value -body RegFormPassw0rd
                    }
                    j field -var muc#roomconfig_roomsecret {
                        j value -body RegFormPassw0rd
                    }
                }
            }
        }]
        # A MUC join with the room's password, and a bookmark holding one.
        c write [j presence -to room@muc.127.0.0.1/me {
            j x -ns http://jabber.org/protocol/muc {
                j password -body RoomPassw0rdQ
            }
        }]
        c write [j iq -type set -id bm1 {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j publish -node urn:xmpp:bookmarks:1 {
                    j item -id room@muc.127.0.0.1 {
                        j conference -ns urn:xmpp:bookmarks:1 -name Room {
                            j nick -body me
                            j password -body BookmarkPassw0rd
                        }
                    }
                }
            }
        }]
        # The extdisco answer, as it comes in.
        peer send iq -type result -id ed1 {
            j services -ns urn:xmpp:extdisco:2 {
                j service -type turn -host turn.example -port 3478 \
                    -username u -password TurnPa55wordX
            }
        }
        peer wait stanza
        until {[string first ed1 $::_records] >= 0} 2000
        list [lindex $::_tready 0] [expr {[llength $::_records] > 0}] \
            [expr {[string first "stanza in" $::_records] >= 0}] [leaked]
    } -cleanup {
        catch {c destroy}
        catch {peer destroy}
        release_logs
    } -result {0 1 1 {}}

set media_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password Sign1nPassw0rd -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {mockrtc::reset; capture_logs} \
    -extra-cleanup {release_logs}]

mockrtc::install

set OFFER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abcd\r\na=ice-pwd:IcePwdSecretXyz12\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\n"

test log-secrets-call-setup {a debug-level call setup, the stanzas both ways logged as the connection logs them, leaves no ICE pwd and no TURN credential in the -logproc records or the log file} \
    {*}$media_env -body {
        set peerJid peer@example.com/phone
        set sid [c.calls start -to peer@example.com]
        set in {}
        lappend in [calls_jmi_in proceed $sid $peerJid]
        c.conn feed [lindex $in end]
        set id [xsearch [calls_last_written] -get @id]
        lappend in [j iq -type result -from test.example.com \
            -to user@test.example.com -id $id {
            j services -ns urn:xmpp:extdisco:2 {
                j service -type turn -transport udp -host turn.example.com -port 3478 \
                    -username u -password TurnPa55wordX
            }
        }]
        c.conn feed [lindex $in end]
        set pc [dict get [dict get [calls_state] $sid] pc]
        mockrtc::fire $pc localDescription sdp $::OFFER sdpType offer
        mockrtc::fire $pc iceCandidate \
            candidate "candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host" mid ""
        lappend in [j iq -type set -from $peerJid -to user@test.example.com -id sa1 {
            j jingle -ns urn:xmpp:jingle:1 -action session-accept -sid $sid -responder $peerJid {
                j content -creator initiator -name audio {
                    j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                        j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                    }
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 \
                        -ufrag wxyz -pwd PeerIcePwdQrs789 {
                        j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 \
                            -hash sha-256 -setup active -body CC:DD
                    }
                }
            }
        }]
        c.conn feed [lindex $in end]
        mockrtc::fire $pc connectionState state connected
        # The connection's own debug line for each stanza (connection.tcl
        # writeStanza / OnEvent), which the mock conn does not write.
        foreach s [c.conn get_written] { jlog debug "stanza out" -stanza $s }
        foreach s $in { jlog debug "stanza in" -stanza $s }
        # What the backend was handed carries them, so the run did see them.
        list [expr {[string first TurnPa55wordX [mockrtc::calls create-peer]] >= 0}] \
            [expr {[string first IcePwdSecretXyz12 [c.conn get_written]] >= 0}] \
            [expr {[string first "SDP offer" $::_records] >= 0}] [leaked]
    } -result {1 1 1 {}}

test log-secrets-text-forms {log_redact blanks a secret option, an SDP ice-pwd, a JSON or dict password, a TURN URL's userinfo; the rest of the line is kept} -body {
    list \
        [log_redact {join -jid r@m -password RoomPassw0rdQ -nick me}] \
        [log_redact "a=ice-ufrag:abcd\na=ice-pwd:IcePwdSecretXyz12"] \
        [log_redact {{"password": "TurnPa55wordX"}}] \
        [log_redact {servers turn:u:TurnPa55wordX@turn.example:3478}] \
        [log_redact {the password was refused}]
} -result [list {join -jid r@m -password <redacted> -nick me} "a=ice-ufrag:***\na=ice-pwd:***" \
    {{"password": "***"}} {servers turn:***@turn.example:3478} {the password was refused}]


# The TG5B review of 1.2.14, L3: a transfer's "redirect refused: URL" error,
# logged as a reason, shows the target's scheme and host only.
test log-secrets-refused-redirect {log_redact shows a refused redirect's URL as its scheme and host, its userinfo and path gone; the rest of the line is kept} -body {
    list \
        [log_redact {PUT status=error code=0 (redirect refused: https://u:pw@cdn.example.net:8443/s/SignedT0ken?sig=abc)}] \
        [log_redact {not fetching: redirect refused: HTTP://evil.example}] \
        [log_redact {redirect refused: nothing}]
} -result [list {PUT status=error code=0 (redirect refused: https://cdn.example.net:8443/…)} \
    {not fetching: redirect refused: http://evil.example} {redirect refused: nothing}]

# The capabilities the XML console hides (console.tcl's SECRET_ELEMENTS and
# SECRET_ATTRS, one rule set) are blanked in a stanza dump by the same
# rules: a built MUX preview's <token/>, which carries no namespace of its
# own, included (audit 2026-12-07 B5).
test log-secrets-the-consoles-capabilities {log_redact_node blanks an upload PUT URL, XEP-0445's preauth token, XEP-0488's token and revoke, a MUX token (built, inheriting the namespace), XEP-0448's key and iv and an ICE pwd; the names around them kept} -body {
    set out {}
    foreach {xml secret keep} {
        "<slot xmlns='urn:xmpp:http:upload:0'><put url='https://up.example/SIGNEDPUT'/><get url='https://up.example/get'/></slot>" SIGNEDPUT up.example/get
        "<slot xmlns='urn:xmpp:http:upload'><put>https://up.example/SIGNEDPUT</put><get>https://up.example/get</get></slot>" SIGNEDPUT up.example/get
        "<preauth xmlns='urn:xmpp:pars:0' token='PARSTOKEN'/>" PARSTOKEN urn:xmpp:pars:0
        "<x xmlns='urn:xmpp:muc-token-invite:0' jid='room@muc.example'><token>INVITETOKEN</token></x>" INVITETOKEN room@muc.example
        "<revoke xmlns='urn:xmpp:muc-token-invite:0'>REVOKETOKEN</revoke>" REVOKETOKEN revoke
        "<join xmlns='https://ns.another.im/mux/0'><token>MUXTOKEN</token></join>" MUXTOKEN join
        "<encrypted xmlns='urn:xmpp:esfs:0' cipher='c'><key>FILEKEY</key><iv>FILEIV</iv></encrypted>" FILEKEY cipher
        "<transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='uf' pwd='ICEPWD'/>" ICEPWD uf
    } {
        set node [lindex [dict get [tacky::core::xml::parse "<w xmlns='jabber:client'>$xml</w>"] children] 0]
        set x [tacky::core::xml::write [log_redact_node $node]]
        lappend out [list [string match *$secret* $x] [string match *$keep* $x]]
    }
    set built [dict create tag preview ns https://ns.another.im/mux/0 attrs {} body {} tail {} \
        children [list [dict create tag token ns {} attrs {} body BUILTTOKEN tail {} children {}]]]
    lappend out [string match *BUILTTOKEN* [tacky::core::xml::write [log_redact_node $built]]]
} -result {{0 1} {0 1} {0 1} {0 1} {0 1} {0 1} {0 1} {0 1} 0}
