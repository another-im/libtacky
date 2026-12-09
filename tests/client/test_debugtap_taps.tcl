# The debug tap (modules/debugtap.tcl): a front end's XML console on one
# account's stream or on a registration's pre-auth stream. A tap asks the conn
# for its -ondebugstanza hook, turns what the conn reports into debugtap
# <Stanza> events, and lets the console write raw stanzas out.
#
# The registration path runs the real bareconn over the recording session
# (mock_session.tcl), so a stanza written through the tap is the one the
# session is handed. The account path runs over mock_conn, which keeps the hook
# and lets the test play the conn reporting a stanza.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mocksession

set acc juliet@capulet.lit

set reg_common [tacky_env -capture-emit 1 -extra-setup {
    mocksession::install
    jlog configure -logproc {apply {{opts} {}}}
    tacky register connect -host example.com
} -extra-cleanup {
    catch {tacky register cancel}
    jlog configure -logproc {}
    mocksession::uninstall
}]

set acc_common [tacky_env -mock conn -capture-emit 1 -account $acc]

# The debugtap <Stanza> events captured so far, as {tap dir tag} triples.
proc tapped {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "debugtap" || [lindex $e 1] ne "<Stanza>"} continue
        set d [lrange $e 2 end]
        lappend out [list [dict get $d -tap] [dict get $d -dir] [dict get [dict get $d -stanza] tag]]
    }
    return $out
}

# The registration's stream: the bareconn its session installed as `conn`.
proc regconn {} { return [tacky register session -token ""].conn }

# -- the registration stream -------------------------------------------------

test debugtap-register-session-is-the-live-one {register session hands out the token's session object, whose conn is the pre-auth stream} \
    {*}$reg_common -body {
        set s [tacky register session -token ""]
        list [expr {[info commands $s] ne ""}] [$s conn connState]
    } -result {1 connecting}

test debugtap-register-session-unknown-token {register session on a token with no registration is refused} \
    {*}$reg_common -body {
        tacky register session -token nope
    } -returnCodes error -result {No registration session for token "nope"}

test debugtap-on-needs-a-stream {a tap naming neither an account nor a registration token is refused, and takes no tap id} \
    {*}$reg_common -body {
        list [catch {tacky debugtap on} err] $err [tacky debugtap on -token ""]
    } -result {1 {debugtap on needs -acc or -token} 1}

test debugtap-write-to-an-unknown-tap-is-refused {a write naming a tap that is not open fails with the reason, not a Tcl internal} \
    {*}$reg_common -body {
        list [catch {tacky debugtap write -tap 99 -stanza <presence/>} err] $err
    } -result {1 {debugtap write: no such tap: 99}}

test debugtap-on-a-registration-hooks-its-stream {a tap on a registration token sets the bareconn's -ondebugstanza} \
    {*}$reg_common -body {
        set before [[regconn] cget -ondebugstanza]
        tacky debugtap on -token ""
        list $before [expr {[[regconn] cget -ondebugstanza] ne ""}]
    } -result {{} 1}

test debugtap-write-goes-out-and-is-reported {a stanza written through the tap reaches the session and comes back as an out <Stanza>} \
    {*}$reg_common -body {
        set id [tacky debugtap on -token ""]
        tacky debugtap write -tap $id -stanza [j iq -type get -id console-1 {j ping -ns urn:xmpp:ping}]
        set h [mocksession::last]
        list [xsearch [lindex [mocksession::sent $h] end] -get @id] [tapped]
    } -result [list console-1 [list [list 1 out iq]]]

test debugtap-write-takes-xml-text {a stanza given as XML text, as a JSON host sends it, is parsed and goes out like a node} \
    {*}$reg_common -body {
        set id [tacky debugtap on -token ""]
        tacky debugtap write -tap $id \
            -stanza "  <iq type='get' id='console-2'><ping xmlns='urn:xmpp:ping'/></iq>"
        set h [mocksession::last]
        set sent [lindex [mocksession::sent $h] end]
        list [xsearch $sent -get @id] [xsearch $sent ping -get ns] [tapped]
    } -result [list console-2 urn:xmpp:ping [list [list 1 out iq]]]

test debugtap-write-answers-a-request-once-the-stanza-went-out {a write sent as a request (with -command and -onerror, as the JSON wire sends one with a token) answers 1 after the stanza reached the session, and a refusal answers with the reason} \
    {*}$reg_common -body {
        set id [tacky debugtap on -token ""]
        set h [mocksession::last]
        tacky debugtap write -tap $id -stanza "<iq type='get' id='console-3'><ping xmlns='urn:xmpp:ping'/></iq>" \
            -command {set ::dtw ok} -onerror {set ::dtw err}
        set went [xsearch [lindex [mocksession::sent $h] end] -get @id]
        tacky debugtap write -tap $id -stanza "<iq/><iq/>" -command {set ::dtw ok} -onerror {set ::dtw err}
        set answers {}
        foreach e $::_emitted {
            if {[lindex $e 0] ne "callback"} continue
            set r [dict get [lrange $e 2 end] -result]
            lappend answers [lindex $e 1] [expr {[lindex $e 1] eq "<Error>" ? [string match "debugtap write: not a stanza: *" $r] : $r}]
        }
        list $went $answers
    } -result {console-3 {<Result> 1 <Error> 1}}

test debugtap-write-refuses-text-that-is-no-stanza {XML text that does not parse is refused with the reason and nothing is sent} \
    {*}$reg_common -body {
        set id [tacky debugtap on -token ""]
        set h [mocksession::last]
        set before [llength [mocksession::sent $h]]
        set r [catch {tacky debugtap write -tap $id -stanza "<iq type='get'><ping></iq>"} err]
        list $r [string match "debugtap write: not a stanza: *" $err] \
            [expr {[llength [mocksession::sent $h]] - $before}] [tapped]
    } -result {1 1 0 {}}

test debugtap-inbound-stanza-is-reported {a stanza the session delivers is an in <Stanza> to every tap on the stream, and the registration query it draws an out one} \
    {*}$reg_common -body {
        set t1 [tacky debugtap on -token ""]
        set t2 [tacky debugtap on -token ""]
        mocksession::event [mocksession::last] [list type stanza h 0 \
            node [j features {j register -ns http://jabber.org/features/iq-register}]]
        tapped
    } -result {{1 in features} {2 in features} {1 out iq} {2 out iq}}

test debugtap-off-last-tap-unhooks {the last tap going off clears the hook; a second tap going off first leaves it in place} \
    {*}$reg_common -body {
        set t1 [tacky debugtap on -token ""]
        set t2 [tacky debugtap on -token ""]
        set conn [regconn]
        tacky debugtap off -tap $t1
        set mid [expr {[$conn cget -ondebugstanza] ne ""}]
        tacky debugtap off -tap $t2
        set after [$conn cget -ondebugstanza]
        mocksession::event [mocksession::last] [list type stanza h 0 node [j features]]
        list $mid $after [tapped]
    } -result {1 {} {}}

test debugtap-off-leaves-the-other-tap-reporting {a stanza after one of two taps went off is reported to the remaining one only} \
    {*}$reg_common -body {
        set t1 [tacky debugtap on -token ""]
        set t2 [tacky debugtap on -token ""]
        tacky debugtap off -tap $t1
        mocksession::event [mocksession::last] [list type stanza h 0 node [j features]]
        tapped
    } -result {{2 in features}}

test debugtap-off-unknown-tap-is-a-no-op {turning off a tap that does not exist changes nothing} \
    {*}$reg_common -body {
        set t1 [tacky debugtap on -token ""]
        tacky debugtap off -tap 99
        tacky debugtap off -tap $t1
        tacky debugtap off -tap $t1
        [regconn] cget -ondebugstanza
    } -result {}

# -- an account's stream -----------------------------------------------------

test debugtap-account-tap-reports-both-directions {a tap on an account turns what its conn reports into <Stanza> events carrying the stanza} \
    {*}$acc_common -body {
        set id [tacky debugtap on -acc $acc]
        set hook [[tacky client $acc].conn cget -ondebugstanza]
        {*}$hook in [j message -from romeo@montague.lit -id m1 {j body -body hi}]
        {*}$hook out [j presence]
        set first [lindex $::_emitted [lsearch -index 0 $::_emitted debugtap]]
        list [tapped] [xsearch [dict get [lrange $first 2 end] -stanza] -get @id]
    } -result [list [list [list 1 in message] [list 1 out presence]] m1]

# A front end's XML console is a debug view a host may well keep: an
# aesgcm:// URL's key (XEP-0454) does not reach it any more than it reaches
# the log, in either direction; the rest of the stanza does.
test debugtap-stanza-carries-no-aesgcm-key {a stanza with an aesgcm:// URL reaches the tap with its fragment redacted and everything else as it was} \
    {*}$acc_common -body {
        set frag [string repeat 0a 12][string repeat 1b 32]
        set id [tacky debugtap on -acc $acc]
        set hook [[tacky client $acc].conn cget -ondebugstanza]
        {*}$hook in [j message -from romeo@montague.lit -id m1 {
            j body -body "aesgcm://up.example/a.png#$frag"
        }]
        {*}$hook out [j message -to romeo@montague.lit -id m2 {
            j x -ns jabber:x:oob { j url -body "aesgcm://up.example/b.png#$frag" }
            j url-data -ns http://jabber.org/protocol/url-data -target "aesgcm://up.example/b.png#$frag"
        }]
        set stanzas [lmap e $::_emitted {
            if {[lindex $e 0] ne "debugtap"} continue
            dict get [lrange $e 2 end] -stanza
        }]
        set xml [lmap s $stanzas {::tacky::core::xml::write $s}]
        list [tapped] [regexp $frag $stanzas] \
            [xsearch [lindex $stanzas 0] body -get body] \
            [xsearch [lindex $stanzas 1] x url -get body] \
            [xsearch [lindex $stanzas 1] url-data -get @target] \
            [xsearch [lindex $stanzas 1] -get @id]
    } -result [list [list [list 1 in message] [list 1 out message]] 0 \
        aesgcm://up.example/a.png#<redacted> aesgcm://up.example/b.png#<redacted> \
        aesgcm://up.example/b.png#<redacted> m2]

# The tap blanks what the log blanks (jlog RedactXml): a XEP-0077 password,
# a <secret/>, a form's private field; the rest of the stanza is kept.
test debugtap-stanza-carries-no-password-or-secret {a password change, a secret and a form's password field reach the tap blanked, their ids and usernames as they were} \
    {*}$acc_common -body {
        set id [tacky debugtap on -acc $acc]
        set hook [[tacky client $acc].conn cget -ondebugstanza]
        {*}$hook out [j iq -ns jabber:client -type set -id pw1 {
            j query -ns jabber:iq:register {
                j username -body juliet
                j password -body hunter2
            }
        }]
        {*}$hook in [j message -ns jabber:client -id s1 { j secret -ns urn:example -body s3cr3t }]
        {*}$hook out [j iq -ns jabber:client -type set -id f1 {
            j query -ns jabber:iq:register {
                j x -ns jabber:x:data -type submit {
                    j field -var password { j value -body hunter3 }
                    j field -var username { j value -body juliet }
                }
            }
        }]
        set stanzas [lmap e $::_emitted {
            if {[lindex $e 0] ne "debugtap"} continue
            dict get [lrange $e 2 end] -stanza
        }]
        list [regexp {hunter|s3cr3t} $stanzas] \
            [xsearch [lindex $stanzas 0] query password -get body] \
            [xsearch [lindex $stanzas 0] query username -get body] \
            [xsearch [lindex $stanzas 1] secret -get body] \
            [lmap f [xsearch [lindex $stanzas 2] query x field] {xsearch $f value -get body}] \
            [lmap s $stanzas {xsearch $s -get @id}]
    } -result {0 {[redacted]} juliet {[redacted]} {{[redacted]} juliet} {pw1 s1 f1}}

test debugtap-account-report-after-off-is-dropped {a report that arrives after the account's last tap went off raises nothing} \
    {*}$acc_common -body {
        set id [tacky debugtap on -acc $acc]
        set hook [[tacky client $acc].conn cget -ondebugstanza]
        tacky debugtap off -tap $id
        # A conn that had already taken the hook before it was cleared.
        {*}$hook in [j presence]
        list [[tacky client $acc].conn cget -ondebugstanza] [tapped]
    } -result {{} {}}
