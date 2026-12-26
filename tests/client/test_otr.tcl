# tacky_otr (tacky/xmpp/encryption/otr/otr.tcl): OTR v3 secret chats between two
# clients, juliet (c) and romeo (d), each on a mock connection, with this
# file playing the servers in between: what one writes is stamped with its
# full JID and fed to the other. Every message is built by one real engine
# (tacky::xmpp::otr over tacky-crypto) and read by the other, and every row,
# event, chat-list entry and wire stanza asserted on is the one a user meets.
# protocols: otr
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::otrt {
    variable JBARE juliet@capulet.lit
    variable JFULL juliet@capulet.lit/balcony
    variable RBARE romeo@montague.lit
    variable RFULL romeo@montague.lit/garden
    # Every <message/> that crossed the wire, per sender, in order.
    variable Wire
}

set ::otrt::common [tacky_env -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony} \
    -extra-setup {
        tacky_client d -host montague.lit -port 5222 -username romeo -password pass -resource garden
        foreach {cl full} [list c $::otrt::JFULL d $::otrt::RFULL] {
            $cl conn configure -bound-jid $full
            $cl conn fire_ready 0
            $cl conn clear
        }
        # Contacts of each other: a stranger's query opens nothing (rule 2).
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] $::otrt::RBARE \
            -subscription both -name Romeo]]
        [d store] commit [list [::tacky::core::storage::op_roster_put [d account_id] $::otrt::JBARE \
            -subscription both -name Juliet]]
        array unset ::otrt::Wire
        array set ::otrt::Wire {c {} d {}}
        # The clients' owner, which the installation settings (otr_enabled,
        # notify_delay_ms) are read through, is this fixture's backend.
        if {[info commands ::tacky::backend] eq ""} { interp alias {} ::tacky::backend {} tacky }
        set ::_emitted {}
    } -extra-cleanup {
        catch {d destroy}
        catch {[c cget -owner] setting set -key otr_enabled -value ""}
        catch {[c cget -owner] setting set -key notify_delay_ms -value ""}
        catch {interp alias {} ::tacky::backend {}}
    }]

# The servers: every <message/> either client wrote goes to the other with
# the sender's full JID stamped on, until a round carries nothing.
proc ::otrt::pump {{rounds 40}} {
    variable Wire
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach {src dst} {c d d c} {
            set stanzas [$src conn get_written]
            $src conn clear
            foreach s $stanzas {
                if {[dict get $s tag] ne "message"} continue
                dict set s attrs from [$src cget -jid]
                lappend Wire($src) $s
                $dst conn feed $s
                set moved 1
            }
        }
        update
    }
}

proc ::otrt::events {acc module event} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne $module || [lindex $e 1] ne $event} continue
        set d [lrange $e 2 end]
        if {[dict exists $d -acc] && [dict get $d -acc] ne $acc} continue
        lappend out $d
    }
    return $out
}
proc ::otrt::last {acc module event} { lindex [events $acc $module $event] end }

# juliet asks, romeo accepts, the AKE runs.
proc ::otrt::ake {} {
    variable RFULL
    variable JFULL
    c otr start -jid $RFULL
    pump
    d otr accept -jid $JFULL
    pump
}

proc ::otrt::state {cl jid} { dict get [$cl otr state -jid $jid] state }

proc ::otrt::entry {cl jid} {
    foreach e [$cl chatlist get] {
        if {[dict get $e jid] eq $jid} { return $e }
    }
    return ""
}

proc ::otrt::bodies {cl chat} {
    lmap r [$cl message messagestore rows $chat] {dict get $r body}
}

# A wire stanza's XEP-0364 shape: {type to no-copy no-store
# no-permanent-store private eme body-is-otr}.
proc ::otrt::shape {s} {
    list [xsearch $s -get @type] [xsearch $s -get @to] \
        [expr {[xsearch $s no-copy -ns urn:xmpp:hints -get node] ne ""}] \
        [expr {[xsearch $s no-store -ns urn:xmpp:hints -get node] ne ""}] \
        [expr {[xsearch $s no-permanent-store -ns urn:xmpp:hints -get node] ne ""}] \
        [expr {[xsearch $s private -ns urn:xmpp:carbons:2 -get node] ne ""}] \
        [xsearch $s encryption -ns urn:xmpp:eme:0 -get @namespace] \
        [string equal -length 4 [xsearch $s body -get body] {?OTR}]
}

proc ::otrt::code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    return [dict get $opts -errorcode]
}

# A stanza as the server would deliver it to c.
proc ::otrt::chat {from body args} {
    j message -from $from -to $::otrt::JFULL -type chat -id m[clock microseconds] {
        j body -body $body
        foreach node $args { j #as-is $node }
    }
}

# ---- start, request, accept ----------------------------------------------

test otr-start-opens-the-entry-and-queries \
    {start: a kind secret row under the full JID, state awaiting, and ?OTRv3? to that device off the record} \
    {*}$::otrt::common -body {
        set jid [c otr start -jid $::otrt::RFULL]
        set e [::otrt::entry c $::otrt::RFULL]
        set w [c conn get_written]
        set st [::otrt::last $::otrt::JBARE otr <State>]
        list $jid [dict get $e kind] [dict get $e otr_state] [dict get $e otr_trust] [dict get $e peer] \
            [dict get $e resource] [dict get $e name] [dict get $e pm] [dict get $e groupchat] \
            [llength $w] [::otrt::shape [lindex $w 0]] [xsearch [lindex $w 0] body -get body] \
            [dict get $st -state]
    } -result {romeo@montague.lit/garden secret awaiting untrusted romeo@montague.lit garden Romeo 0 0 1 {chat romeo@montague.lit/garden 1 1 1 1 urn:xmpp:otr:0 1} ?OTRv3? awaiting}

test otr-a-query-is-a-request-never-answered-alone \
    {the peer's query opens a pending row and otr <Request> with the contact's name; nothing goes back until accept} \
    {*}$::otrt::common -body {
        c otr start -jid $::otrt::RFULL
        ::otrt::pump
        set req [::otrt::last $::otrt::RBARE otr <Request>]
        set e [::otrt::entry d $::otrt::JFULL]
        list [dict get $req -jid] [dict get $req -name] [dict get $e kind] [dict get $e otr_state] \
            [llength $::otrt::Wire(d)] [::otrt::state d $::otrt::JFULL] [::otrt::state c $::otrt::RFULL]
    } -result {juliet@capulet.lit/balcony Juliet secret pending 0 pending awaiting}

test otr-accept-runs-the-ake-to-encrypted-on-both-sides \
    {accept answers the held offer; both encrypted, each holding the other's fingerprint untrusted, one ssid} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set cs [c otr state -jid $::otrt::RFULL]
        set ds [d otr state -jid $::otrt::JFULL]
        list [dict get $cs state] [dict get $ds state] \
            [expr {[dict get $cs fingerprint] eq [d otr fingerprint]}] \
            [expr {[dict get $ds fingerprint] eq [c otr fingerprint]}] \
            [expr {[c otr fingerprint -jid $::otrt::RFULL] eq [d otr fingerprint]}] \
            [dict get $cs trust] [expr {[dict get $cs ssid] ne "" && [dict get $cs ssid] eq [dict get $ds ssid]}] \
            [lsort [list [dict get $cs ssid_bold] [dict get $ds ssid_bold]]] \
            [llength [dict get $cs emoji]] \
            [dict get [::otrt::entry c $::otrt::RFULL] otr_state] [dict get [::otrt::entry d $::otrt::JFULL] otr_state] \
            [dict get [lindex [[c store] otr_fingerprints [c account_id] $::otrt::RBARE] 0] trust]
    } -result {encrypted encrypted 1 1 1 untrusted 1 {first second} 7 encrypted encrypted untrusted}

test otr-decline-sends-nothing-and-drops-the-row \
    {decline: no stanza, the pending row removed (chatlist <Remove>), the asker stays awaiting} \
    {*}$::otrt::common -body {
        c otr start -jid $::otrt::RFULL
        ::otrt::pump
        set ::_emitted {}
        d otr decline -jid $::otrt::JFULL
        set w [d conn get_written]
        list [llength $w] [::otrt::entry d $::otrt::JFULL] \
            [dict get [::otrt::last $::otrt::RBARE chatlist <Remove>] -jid] \
            [::otrt::code {d otr accept -jid $::otrt::JFULL}]
    } -result {0 {} juliet@capulet.lit/balcony {OTR NO_REQUEST}}

test otr-start-on-a-pending-request-accepts-it \
    {start on a device that already asked us is accept} \
    {*}$::otrt::common -body {
        c otr start -jid $::otrt::RFULL
        ::otrt::pump
        d otr start -jid $::otrt::JFULL
        ::otrt::pump
        list [::otrt::state c $::otrt::RFULL] [::otrt::state d $::otrt::JFULL]
    } -result {encrypted encrypted}

test otr-start-with-a-bare-jid-picks-the-best-resource \
    {a bare JID: the online resource with the best show, then priority; none online is refused} \
    {*}$::otrt::common -body {
        set none [::otrt::code {c otr start -jid $::otrt::RBARE}]
        foreach {res show pri} {phone away 5 garden "" 1 tablet "" 0} {
            c conn feed [j presence -from $::otrt::RBARE/$res -to $::otrt::JFULL {
                if {$show ne ""} { j show -body $show }
                j priority -body $pri
            }]
        }
        update
        list $none [c otr resources -jid $::otrt::RBARE] [c otr start -jid $::otrt::RBARE]
    } -result {{OTR REFUSED offline} {romeo@montague.lit/garden romeo@montague.lit/tablet romeo@montague.lit/phone} romeo@montague.lit/garden}

test otr-start-refuses-what-cannot-have-a-secret-chat \
    {a room, ourselves, a stranger, and everything while otr_enabled is 0} \
    {*}$::otrt::common -body {
        set out {}
        lappend out [::otrt::code {c otr start -jid room@conference.capulet.lit?join}]
        lappend out [::otrt::code {c otr start -jid juliet@capulet.lit/other}]
        lappend out [::otrt::code {c otr start -jid nobody@else.example/x}]
        [c cget -owner] setting set -key otr_enabled -value 0
        lappend out [::otrt::code {c otr start -jid $::otrt::RFULL}]
    } -result {{OTR REFUSED muc} {OTR REFUSED self} {OTR REFUSED stranger} {OTR REFUSED disabled}}

# ---- messages ----------------------------------------------------------------

test otr-messages-both-ways-are-rows-of-the-secret-chat \
    {plaintext lands under the full JID with encryption otr; the wire carries OTR only; the ordinary chat is untouched} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ::otrt::Wire(c) {}
        set ts [c message send -chat $::otrt::RFULL -body "meet me at the balcony"]
        ::otrt::pump
        d message send -chat $::otrt::JFULL -body "at midnight ✓"
        ::otrt::pump
        set crow [lindex [c message messagestore rows $::otrt::RFULL] 0]
        set drow [lindex [d message messagestore rows $::otrt::JFULL] 0]
        set wire [lindex $::otrt::Wire(c) 0]
        list [string is entier -strict $ts] [::otrt::bodies c $::otrt::RFULL] [::otrt::bodies d $::otrt::JFULL] \
            [dict get $crow encryption] [dict get $crow from_jid] \
            [dict get $drow encryption] [dict get $drow from_jid] [dict get $drow from_resource] \
            [::otrt::shape $wire] [string match {*meet me*} [::tacky::core::xml::write $wire]] \
            [llength [c message messagestore rows $::otrt::RBARE]] \
            [llength [d message messagestore rows $::otrt::JBARE]]
    } -result {1 {{meet me at the balcony} {at midnight ✓}} {{meet me at the balcony} {at midnight ✓}} otr juliet@capulet.lit otr juliet@capulet.lit balcony {chat romeo@montague.lit/garden 1 1 1 1 urn:xmpp:otr:0 1} 0 0 0}

test otr-a-silent-send-carries-the-marker-beside-the-otr-body \
    {send -silent 1 in a secret chat puts <silent xmlns='https://ns.another.im/hints/0'/> beside the OTR body (hints-0.md), and both rows say silent} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ::otrt::Wire(c) {}
        c message send -chat $::otrt::RFULL -body "psst" -silent 1
        ::otrt::pump
        set wire [lindex $::otrt::Wire(c) 0]
        list [llength [xsearch $wire silent -ns https://ns.another.im/hints/0]] \
            [dict get [lindex [c message messagestore rows $::otrt::RFULL] 0] silent] \
            [dict get [lindex [d message messagestore rows $::otrt::JFULL] 0] silent]
    } -result {1 1 1}

test otr-the-chat-list-row-carries-its-own-last-message-and-unread \
    {the secret row's last message and unread count are its own; the contact's ordinary row has neither} \
    {*}$::otrt::common -body {
        ::otrt::ake
        d message send -chat $::otrt::JFULL -body "one"
        d message send -chat $::otrt::JFULL -body "two"
        ::otrt::pump
        set e [::otrt::entry c $::otrt::RFULL]
        set plain [::otrt::entry c $::otrt::RBARE]
        list [dict get $e unread] [dict get [dict get $e last_message] content body] \
            [dict get $plain unread] [dict exists $plain last_message] [dict get $plain kind]
    } -result {2 two 0 0 chat}

test otr-send-before-encrypted-stores-a-failed-row \
    {a send while awaiting stores the row failed (fail_reason otr) and sends nothing} \
    {*}$::otrt::common -body {
        c otr start -jid $::otrt::RFULL
        c conn clear
        set code [::otrt::code {c message send -chat $::otrt::RFULL -body "too soon"}]
        set row [lindex [c message messagestore rows $::otrt::RFULL] 0]
        list $code [dict get $row server_status] [dict get $row fail_reason] [dict get $row encryption] \
            [llength [c conn get_written]]
    } -result {{OTR NOT_ENCRYPTED} failed otr otr 0}

test otr-edit-and-retract-go-through-the-session \
    {a correction and a retraction reach the peer's row through OTR, their targets inside it: no <replace/> or <retract/> beside the body; both sides keep every form} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ts [c message send -chat $::otrt::RFULL -body "helo"]
        ::otrt::pump
        set ::otrt::Wire(c) {}
        c message edit -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts] -body "hello"
        ::otrt::pump
        set edited [::otrt::bodies d $::otrt::JFULL]
        set replace [xsearch [lindex $::otrt::Wire(c) 0] replace -ns urn:xmpp:message-correct:0 -get @id]
        set ::otrt::Wire(c) {}
        c message retract -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts]
        ::otrt::pump
        set retract [xsearch [lindex $::otrt::Wire(c) 0] retract -ns urn:xmpp:message-retract:1 -get @id]
        set row [lindex [d message messagestore rows $::otrt::JFULL] 0]
        set kept [lmap side {c d} jid [list $::otrt::RFULL $::otrt::JFULL] {
            set r [lindex [$side message messagestore rows $jid] 0]
            lmap v [$side message revisions -chat $jid -id [row_id_of $side $jid [dict get $r timestamp]]] {
                list [dict get $v kind] [dict get $v body]
            }
        }]
        list $edited $replace $retract [dict get $row retracted] [::otrt::bodies c $::otrt::RFULL] $kept
    } -result {hello {} {} 1 {{}} {{{original helo} {edit hello} {retract {}}} {{original helo} {edit hello} {retract {}}}}}

test otr-what-otr-cannot-carry-is-refused \
    {a file, an album, a reaction, a location, a forward in or out: {OTR REFUSED secret}, nothing sent} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ts [c message send -chat $::otrt::RFULL -body "x"]
        ::otrt::pump
        c message send -chat $::otrt::RBARE -body "plain"
        set plainTs [dict get [lindex [c message messagestore rows $::otrt::RBARE] 0] timestamp]
        c conn clear
        set out {}
        lappend out [::otrt::code {c message send_file -chat $::otrt::RFULL -url https://capulet.lit/a.png -name a.png -size 5 -mime image/png}]
        lappend out [::otrt::code {c message react -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts] -emoji 👍}]
        lappend out [::otrt::code {c message send_location -acc $::otrt::JBARE -jid $::otrt::RFULL -lat 45.4 -lon 10.9}]
        lappend out [::otrt::code {c message forward -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts] -to $::otrt::RBARE}]
        lappend out [::otrt::code {c message forward -chat $::otrt::RBARE -id [row_id_of c $::otrt::RBARE $plainTs] -to $::otrt::RFULL}]
        lappend out [llength [c conn get_written]]
    } -result {{OTR REFUSED secret} {OTR REFUSED secret} {OTR REFUSED secret} {OTR REFUSED secret} {OTR REFUSED secret} 0}

test otr-no-chat-state-marker-or-read-point-leaves \
    {chat_state and mark_displayed in a secret chat write nothing; the read point moves here only} \
    {*}$::otrt::common -body {
        ::otrt::ake
        d message send -chat $::otrt::JFULL -body "read me"
        ::otrt::pump
        c conn clear
        set ts [dict get [lindex [c message messagestore rows $::otrt::RFULL] 0] timestamp]
        c message chat_state -chat $::otrt::RFULL -state composing
        c message mark_displayed -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts]
        update
        list [llength [c conn get_written]] [dict get [c message own_read -chat $::otrt::RFULL] unread]
    } -result {0 0}

# Until the fix of RV26 M9 our own send in a secret chat left the read point
# where it was (HandleInsertion read only for an own send flagged as one).
test otr-our-reply-reads-what-was-above-it \
    {a message of ours in a secret chat moves the read point to it: the peer's message above is read} \
    {*}$::otrt::common -body {
        ::otrt::ake
        d message send -chat $::otrt::JFULL -body "read me"
        ::otrt::pump
        set before [dict get [c message own_read -chat $::otrt::RFULL] unread]
        set ts [c message send -chat $::otrt::RFULL -body "read it"]
        ::otrt::pump
        set own [c message own_read -chat $::otrt::RFULL]
        list $before [dict get $own unread] [expr {[dict get $own timestamp] == $ts}]
    } -result {1 0 1}

test otr-a-notification-says-secret-message \
    {notify <Notify> for a secret chat's message carries "Secret message", never the text} \
    {*}$::otrt::common -body {
        [c cget -owner] setting set -key notify_delay_ms -value 0
        ::otrt::ake
        set ::_emitted {}
        d message send -chat $::otrt::JFULL -body "the secret itself"
        ::otrt::pump
        after 50; update
        set n [::otrt::last $::otrt::JBARE notify <Notify>]
        list [dict get $n -jid] [dict get $n -body] [dict get $n -nick]
    } -result {romeo@montague.lit/garden {Secret message} Romeo}

test otr-search-never-finds-a-secret-chats-text \
    {message search over every chat and over the secret chat finds nothing of it, and still finds the ordinary chat} \
    {*}$::otrt::common -body {
        ::otrt::ake
        d message send -chat $::otrt::JFULL -body "zebracorn whisper"
        ::otrt::pump
        c message send -chat $::otrt::RBARE -body "zebracorn aloud"
        set all [c message messagestore search "" zebracorn]
        set secret [c message messagestore search $::otrt::RFULL zebracorn]
        list [llength $all] [dict get [lindex $all 0] content body] [llength $secret]
    } -result {1 {zebracorn aloud} 0}

# ---- SMP and trust -----------------------------------------------------------

test otr-smp-with-a-question-makes-trust-smp \
    {SMP: the peer is asked with the question, both succeed, both trust smp, the row and <State> say so} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ::_emitted {}
        c otr smp_start -jid $::otrt::RFULL -secret capulet -question "whose house?"
        ::otrt::pump
        set asked [lindex [::otrt::events $::otrt::RBARE otr <Smp>] end]
        d otr smp_respond -jid $::otrt::JFULL -secret capulet
        ::otrt::pump
        list [dict get $asked -phase] [dict get $asked -question] \
            [dict get [::otrt::last $::otrt::JBARE otr <Smp>] -phase] \
            [dict get [::otrt::last $::otrt::RBARE otr <Smp>] -phase] \
            [dict get [c otr state -jid $::otrt::RFULL] trust] [dict get [d otr state -jid $::otrt::JFULL] trust] \
            [dict get [::otrt::entry c $::otrt::RFULL] otr_trust] \
            [dict get [::otrt::last $::otrt::JBARE otr <State>] -trust]
    } -result {asked {whose house?} succeeded succeeded smp smp smp smp}

test otr-a-numeric-looking-question-and-fingerprint-stay-as-they-are \
    {an SMP question and a peer's fingerprint that read as numbers (1e5, digits and an E) reach the peer and the row as written, never as a number Tcl made of them} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ::_emitted {}
        c otr smp_start -jid $::otrt::RFULL -secret capulet -question 1e5
        ::otrt::pump
        set asked [lindex [::otrt::events $::otrt::RBARE otr <Smp>] end]
        set s [c otr Session $::otrt::RFULL]
        dict set ::tacky::xmpp::otr::S($s) their_fp [binary decode hex 0012345678901234567890123456789012345e67]
        c message send -chat $::otrt::RFULL -body "the number"
        set row [lindex [c message messagestore rows $::otrt::RFULL] end]
        list [dict get $asked -question] [dict get $row sender_fp]
    } -result {1e5 0012345678901234567890123456789012345E67}

test otr-smp-with-different-secrets-fails \
    {different secrets: failed on both sides, trust stays untrusted} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ::_emitted {}
        d otr smp_start -jid $::otrt::JFULL -secret verona
        ::otrt::pump
        c otr smp_respond -jid $::otrt::RFULL -secret mantua
        ::otrt::pump
        list [dict get [::otrt::last $::otrt::JBARE otr <Smp>] -phase] \
            [dict get [::otrt::last $::otrt::RBARE otr <Smp>] -phase] \
            [dict get [c otr state -jid $::otrt::RFULL] trust]
    } -result {failed failed untrusted}

test otr-smp-abort-and-errors \
    {an abort reaches the peer; respond with nothing asked and SMP before encryption are refused} \
    {*}$::otrt::common -body {
        set early [::otrt::code {c otr smp_start -jid $::otrt::RFULL -secret s}]
        ::otrt::ake
        set ::_emitted {}
        set none [::otrt::code {c otr smp_respond -jid $::otrt::RFULL -secret s}]
        c otr smp_start -jid $::otrt::RFULL -secret s
        ::otrt::pump
        d otr smp_abort -jid $::otrt::JFULL
        ::otrt::pump
        list $early $none [dict get [::otrt::last $::otrt::JBARE otr <Smp>] -phase]
    } -result {{OTR NO_CHAT} {OTR NO_SMP} aborted}

test otr-trust-ranks-smp-over-manual \
    {verify 1 writes manual over untrusted, leaves smp smp; verify 0 writes untrusted; no fingerprint yet is refused} \
    {*}$::otrt::common -body {
        c otr start -jid $::otrt::RFULL
        set early [::otrt::code {c otr verify -jid $::otrt::RFULL -value 1}]
        ::otrt::pump
        d otr accept -jid $::otrt::JFULL
        ::otrt::pump
        set fp [d otr fingerprint]
        set out [list $early [c otr verify -jid $::otrt::RFULL -fingerprint $fp -value 1]]
        c otr smp_start -jid $::otrt::RFULL -secret s
        ::otrt::pump
        d otr smp_respond -jid $::otrt::JFULL -secret s
        ::otrt::pump
        lappend out [dict get [c otr state -jid $::otrt::RFULL] trust] \
            [c otr verify -jid $::otrt::RFULL -fingerprint $fp -value 1] \
            [c otr verify -jid $::otrt::RFULL -fingerprint $fp -value 0]
    } -result {{OTR NO_FINGERPRINT} manual smp smp untrusted}

# ---- ending ------------------------------------------------------------------

test otr-end-finishes-both-sides \
    {end: TLV 1 to the peer, finished on both (by us / by peer), sending refused; a new start is a request the peer accepts again} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ::_emitted {}
        c otr end -jid $::otrt::RFULL
        ::otrt::pump
        set out [list [::otrt::state c $::otrt::RFULL] [::otrt::state d $::otrt::JFULL] \
            [dict get [::otrt::last $::otrt::JBARE otr <State>] -by] \
            [dict get [::otrt::last $::otrt::RBARE otr <State>] -by] \
            [::otrt::code {d message send -chat $::otrt::JFULL -body x}]]
        c otr start -jid $::otrt::RFULL
        ::otrt::pump
        lappend out [::otrt::state d $::otrt::JFULL]
        d otr accept -jid $::otrt::JFULL
        ::otrt::pump
        lappend out [::otrt::state c $::otrt::RFULL] [::otrt::state d $::otrt::JFULL]
    } -result {finished finished us peer {OTR NOT_ENCRYPTED} pending encrypted encrypted}

test otr-forget-wipes-the-chat \
    {forget: the session ended, every row and the row in the chat list gone, the fingerprint's trust kept} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c message send -chat $::otrt::RFULL -body "erase me"
        ::otrt::pump
        set ::_emitted {}
        c otr forget -jid $::otrt::RFULL
        ::otrt::pump
        list [llength [c message messagestore rows $::otrt::RFULL]] [::otrt::entry c $::otrt::RFULL] \
            [dict get [::otrt::last $::otrt::JBARE chatlist <Remove>] -jid] \
            [dict get [::otrt::last $::otrt::JBARE message <Cleared>] -jid] \
            [c otr isSecretChat $::otrt::RFULL] \
            [::otrt::state d $::otrt::JFULL] \
            [llength [[c store] otr_fingerprints [c account_id] $::otrt::RBARE]]
    } -result {0 {} romeo@montague.lit/garden romeo@montague.lit/garden 0 finished 1}

# ---- what is dropped -----------------------------------------------------------

test otr-a-strangers-query-opens-nothing \
    {an OTR query from someone with no subscription and no history: no secret chat, no request, no answer} \
    {*}$::otrt::common -body {
        set ::_emitted {}
        c conn feed [::otrt::chat stranger@else.example/x ?OTRv3?]
        update
        list [c otr isSecretChat stranger@else.example/x] [llength [::otrt::events $::otrt::JBARE otr <Request>]] \
            [llength [c conn get_written]]
    } -result {0 0 0}

test otr-a-data-message-from-an-unknown-device-is-the-notice \
    {a contact's OTR data message from a device we have no secret chat with opens no entry and is the ordinary chat's foreign-encryption notice} \
    {*}$::otrt::common -body {
        c conn feed [::otrt::chat $::otrt::RBARE/other "?OTR:AAMDcGxhaW4=."]
        update
        set row [lindex [c message messagestore rows $::otrt::RBARE] 0]
        list [c otr isSecretChat $::otrt::RBARE/other] [dict get $row encryption] [llength [c conn get_written]]
    } -result {0 unreadable:urn:xmpp:otr:0 0}

test otr-a-data-message-in-a-chat-with-no-session-is-answered \
    {a known secret chat whose session is gone (a restart): a data message is answered with OTR's error and raises otr <Error>, nothing stored} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c otr DropSession $::otrt::RFULL
        set ::_emitted {}
        d message send -chat $::otrt::JFULL -body "lost"
        ::otrt::pump
        list [llength [c message messagestore rows $::otrt::RFULL]] \
            [string match "?OTR Error:*" [xsearch [lindex $::otrt::Wire(c) end] body -get body]] \
            [llength [::otrt::events $::otrt::JBARE otr <Error>]] \
            [llength [::otrt::events $::otrt::RBARE otr <Error>]]
    } -result {0 1 1 1}

test otr-a-carbon-with-an-otr-body-is-dropped \
    {an OTR body in a carbon (another device's session) is claimed and goes nowhere} \
    {*}$::otrt::common -body {
        set inner [j message -from $::otrt::RFULL -to $::otrt::JBARE/phone -type chat -id x1 { j body -body ?OTRv3? }]
        c conn feed [j message -from $::otrt::JBARE -to $::otrt::JFULL {
            j received -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 { j #as-is $inner }
            }
        }]
        update
        list [c otr isSecretChat $::otrt::RFULL] [llength [c message messagestore rows $::otrt::RBARE]]
    } -result {0 0}

test otr-off-by-setting-is-the-foreign-encryption-notice \
    {otr_enabled 0: an OTR data message is the ordinary chat's foreign-encryption notice, as before; a query is text} \
    {*}$::otrt::common -body {
        [c cget -owner] setting set -key otr_enabled -value 0
        c conn feed [::otrt::chat $::otrt::RFULL "?OTR:AAMDcGxhaW4=." [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:otr:0 -name OTR]]
        update
        set row [lindex [c message messagestore rows $::otrt::RBARE] 0]
        list [c otr isSecretChat $::otrt::RFULL] [dict get $row encryption] [string match {*OTR*} [dict get $row body]]
    } -result {0 unreadable:urn:xmpp:otr:0 1}

test otr-an-archived-otr-body-is-dropped \
    {claimsArchived: an OTR body from the archive is the secret chat's, dropped; plain text is not; off by setting, nothing is} \
    {*}$::otrt::common -body {
        set n [::otrt::chat $::otrt::RFULL "?OTR:AAMDcGxhaW4=."]
        set plain [::otrt::chat $::otrt::RFULL "hello"]
        set out [list [c otr claimsArchived $n] [c otr claimsArchived $plain]]
        [c cget -owner] setting set -key otr_enabled -value 0
        lappend out [c otr claimsArchived $n]
    } -result {1 0 0}

test otr-a-whitespace-tag-is-a-request \
    {a contact's plaintext with the v3 whitespace tag: the message stays in the ordinary chat, and the device's request is pending} \
    {*}$::otrt::common -body {
        set tag "\x20\x09\x20\x20\x09\x09\x09\x09\x20\x09\x20\x09\x20\x09\x20\x20\x20\x20\x09\x09\x20\x20\x09\x09"
        c conn feed [::otrt::chat $::otrt::RFULL "hi there$tag"]
        update
        list [::otrt::state c $::otrt::RFULL] [llength [c message messagestore rows $::otrt::RBARE]] \
            [llength [c conn get_written]]
    } -result {pending 1 0}

# ---- this device's alone ---------------------------------------------------------

# The chat list's pins and unread marks go to the account's other devices
# through the sync store (chatpin/<chat>, unread/<chat>); a secret chat's
# stay here. A change from another device is played by writing the store's
# entry and handing it to the chat list as its watch would (FromStore).
proc ::otrt::synced {cl prefix} {
    lmap {k e} [[$cl sync tier open] own_list $prefix] { string range $k [string length $prefix] end }
}
proc ::otrt::remote {cl key value ts {del 0}} {
    $cl sync put tacky $key $value $ts 99 $del
    $cl chatlist FromStore $key [[$cl sync tier open] own_get $key] 1
}

test otr-secret-chats-are-kept-out-of-every-sync \
    {a secret chat's mute is not in the mute list, its pin not in the sync store} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c conn clear
        c chatsync Mute -jid $::otrt::RFULL -muted 1
        c chatlist pin -jid $::otrt::RFULL
        set written [::tacky::core::xml::write [j all {
            foreach s [c conn get_written] { j #as-is $s }
        }]]
        list [string match "*$::otrt::RFULL*" $written] [::otrt::synced c chatpin/] \
            [dict get [::otrt::entry c $::otrt::RFULL] pinned] [dict get [::otrt::entry c $::otrt::RFULL] muted]
    } -result {0 {} 1 1}

test otr-a-secret-chat-pin-moves-and-stays-here \
    {a secret chat's pin moves among the synced ones (chatlist move) and still stays out of the sync store, which keeps the synced pins alone} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c chatlist pin -jid $::otrt::RBARE
        c chatlist pin -jid $::otrt::RFULL
        set got [c chatlist move -jid $::otrt::RFULL -place 1]
        set synced [::otrt::synced c chatpin/]
        set after [c chatlist move -jid $::otrt::RBARE -place 1]
        list [expr {$got eq [list $::otrt::RFULL $::otrt::RBARE]}] \
            [expr {$synced eq [list $::otrt::RBARE]}] \
            [dict get [::otrt::entry c $::otrt::RFULL] pinned] [dict get [::otrt::entry c $::otrt::RBARE] pinned] \
            [expr {$after eq [list $::otrt::RBARE $::otrt::RFULL]}] \
            [expr {[::otrt::synced c chatpin/] eq [list $::otrt::RBARE]}]
    } -result {1 1 2 1 1 1}

test otr-a-move-of-a-secret-pin-alone-is-kept-here \
    {a move, pin or unpin that changes only where a secret chat's pin sits writes nothing to the sync store; a move of a synced pin past it writes that pin's weight} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set T [c sync tier open]
        c chatlist pin -jid $::otrt::RBARE
        set e [$T own_get chatpin/$::otrt::RBARE]
        c chatlist pin -jid $::otrt::RFULL
        c chatlist move -jid $::otrt::RFULL -place 1
        set kept [list [expr {[$T own_get chatpin/$::otrt::RBARE] eq $e}] \
            [expr {[c setting get -key chatlist_pinned] eq [list $::otrt::RFULL $::otrt::RBARE]}]]
        c chatlist unpin -jid $::otrt::RFULL
        lappend kept [expr {[$T own_get chatpin/$::otrt::RBARE] eq $e}] [::otrt::synced c chatpin/]
        # Two synced pins: moving one of them is a change of the store.
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] tybalt@capulet.lit \
            -subscription both -name Tybalt]]
        c chatlist pin -jid tybalt@capulet.lit
        set t [$T own_get chatpin/tybalt@capulet.lit]
        c chatlist move -jid tybalt@capulet.lit -place 1
        list $kept [expr {[dict get [$T own_get chatpin/tybalt@capulet.lit] ts] > [dict get $t ts]}] \
            [expr {[$T own_get chatpin/$::otrt::RBARE] eq $e}]
    } -result [list [list 1 1 1 $::otrt::RBARE] 1 1]

test otr-a-secret-pin-keeps-its-place-through-a-remote-list \
    {another device's pins keep each secret pin right after the pin before it here, at the head when none is left} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set F $::otrt::RFULL
        set B $::otrt::RBARE
        c setting set -key chatlist_pinned -value [list a@x.lit $F $B]
        set ts [expr {[clock microseconds] + 60000000}]
        foreach {jid w} [list $B 1024 a@x.lit 2048 b@x.lit 3072] {
            ::otrt::remote c chatpin/$jid "{\"weight\":$w}" [incr ts]
        }
        set after [c setting get -key chatlist_pinned]
        c chatlist move -jid $F -place 1
        ::otrt::remote c chatpin/b@x.lit {{"weight":100}} [incr ts]
        ::otrt::remote c chatpin/a@x.lit "" [incr ts] 1
        set head [c setting get -key chatlist_pinned]
        # Its neighbour gone from the store: the one before that holds.
        # (One merge brings the four entries.)
        c setting set -key chatlist_pinned -value [list a@x.lit b@x.lit $F]
        c sync put tacky chatpin/a@x.lit {{"weight":10}} [incr ts] 99
        c sync put tacky chatpin/c@x.lit {{"weight":20}} [incr ts] 99
        c sync put tacky chatpin/b@x.lit "" [incr ts] 99 1
        ::otrt::remote c chatpin/$B "" [incr ts] 1
        list [expr {$after eq [list $B a@x.lit $F b@x.lit]}] \
            [expr {$head eq [list $F b@x.lit $B]}] \
            [expr {[c setting get -key chatlist_pinned] eq [list a@x.lit $F c@x.lit]}]
    } -result {1 1 1}

test otr-a-secret-chat-mark-unread-stays-here \
    {a secret chat marked unread (chatlist mark_unread) shows it on its row, stays out of the sync store, keeps its mark through another device's marks, and loses it to a read here} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c conn clear
        c chatlist mark_unread -jid $::otrt::RFULL -on 1
        set marked [dict get [::otrt::entry c $::otrt::RFULL] marked_unread]
        set synced [::otrt::synced c unread/]
        ::otrt::remote c unread/a@x.lit {{"ts":5}} [expr {[clock microseconds] + 60000000}]
        set through [dict get [::otrt::entry c $::otrt::RFULL] marked_unread]
        # A row to read up to (1.3.0 names it by its id, no bare stamp).
        set mts [c message send -chat $::otrt::RFULL -body "read here"]
        c message mark_own_read -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $mts]
        list $marked $synced $through [dict get [::otrt::entry c $::otrt::RFULL] marked_unread] \
            [dict keys [c setting get -key chatlist_unread]] [::otrt::synced c unread/]
    } -result {1 {} 1 0 a@x.lit a@x.lit}

test otr-a-backup-leaves-every-trace-of-a-secret-chat-out \
    {the export's setting filter drops a secret chat's draft and takes it out of the pins, closed chats, mutes and pinned messages} \
    {*}$::otrt::common -body {
        set s [list $::otrt::RFULL]
        set u {x 1}
        list [::tacky_backup::WithoutSecret setting draft:$::otrt::RFULL [encoding convertto utf-8 hi] $s] \
            [::tacky_backup::WithoutSecret setting draft:$::otrt::RBARE ok $s] \
            [encoding convertfrom utf-8 [::tacky_backup::WithoutSecret setting chatlist_pinned \
                [encoding convertto utf-8 [list a@b $::otrt::RFULL c@d]] $s]] \
            [encoding convertfrom utf-8 [::tacky_backup::WithoutSecret setting chatsync_mutes \
                [encoding convertto utf-8 [dict create $::otrt::RFULL $u a@b $u]] $s]] \
            [::tacky_backup::WithoutSecret roster x [encoding convertto utf-8 y] $s]
    } -result {- ok {a@b c@d} {a@b {x 1}} y}

test otr-chats-survive-a-restart-in-plaintext \
    {the accepted secret chats are remembered; a new client lists them as plaintext with no session, and a send is refused} \
    {*}$::otrt::common -body {
        ::otrt::ake
        # A fresh module over the same store: what a restart builds.
        set fresh [tacky_otr %AUTO% -client c]
        set out [list [$fresh chats] [$fresh StateOf $::otrt::RFULL]]
        $fresh destroy
        set out
    } -result {romeo@montague.lit/garden plaintext}

test otr-a-key-the-store-cannot-read-is-never-replaced \
    {the store failing to read otr_key (locked, busy) refuses the call; no new long-term key is made over the stored one, which is the device's again once the store reads} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ours [c otr fingerprint]
        set fresh [tacky_otr %AUTO% -client c]
        set st [c store]
        rename $st ${st}_real
        proc $st {args} [string map [list @S@ ${st}_real] {
            if {[lindex $args 0] eq "otr_key"} { error "database is locked" }
            uplevel 1 [list @S@ {*}$args]
        }]
        set out [list [catch {$fresh fingerprint}]]
        rename $st ""
        rename ${st}_real $st
        lappend out [expr {[$fresh fingerprint] eq $ours}]
        $fresh destroy
        set out
    } -result {1 1}

# ---- a chat once had stays (AUDIT-2026-10-22 items 1 and 4) ----------------------

# The chats otr.tcl keeps across a restart.
proc ::otrt::saved {cl} {
    [$cl store] module_get_text [$cl account_id] otr chats
}

# The bodies a client wrote in clear (anything that is not OTR's).
proc ::otrt::clear_bodies {cl} {
    set out {}
    foreach s [$cl conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set b [xsearch $s body -get body]
        if {$b ne "" && ![string equal -length 4 $b {?OTR}]} { lappend out $b }
    }
    return $out
}

# What a restart leaves of a client's secret chats: every session gone,
# every saved entry as LoadChats makes it.
proc ::otrt::restart {cl} {
    foreach jid [$cl otr chats] { $cl otr DropSession $jid }
    $cl otr LoadChats
}

test otr-an-offer-of-nothing-leaves-a-chat-secret \
    {?OTRv2?, ?OTR? and a malformed ?OTR:AAMC on an ended and on a restarted chat: still a secret chat, still saved, and a send writes nothing in clear} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c otr end -jid $::otrt::RFULL
        ::otrt::pump
        set out {}
        foreach phase {ended restarted} {
            if {$phase eq "restarted"} { ::otrt::restart c }
            foreach b {?OTRv2? ?OTR? ?OTR:AAMCbroken.} {
                c conn clear
                c conn feed [::otrt::chat $::otrt::RFULL $b]
                update
                lappend out [c otr isSecretChat $::otrt::RFULL] [::otrt::state c $::otrt::RFULL]
            }
            c conn clear
            lappend out [::otrt::code {c message send -chat $::otrt::RFULL -body "in clear?"}] \
                [::otrt::clear_bodies c] [expr {$::otrt::RFULL in [::otrt::saved c]}]
        }
        set out
    } -result {1 finished 1 finished 1 finished {OTR NOT_ENCRYPTED} {} 1 1 plaintext 1 plaintext 1 plaintext {OTR NOT_ENCRYPTED} {} 1}

test otr-declining-a-request-on-a-known-chat-keeps-the-chat \
    {the peer asks again on a chat we had: pending, kept by another chat's save, and decline leaves it secret and finished, nothing sent} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c otr end -jid $::otrt::RFULL
        ::otrt::pump
        d otr start -jid $::otrt::JFULL
        ::otrt::pump
        set out [list [::otrt::state c $::otrt::RFULL]]
        # Another chat's save.
        c otr start -jid $::otrt::RBARE/phone
        lappend out [expr {$::otrt::RFULL in [::otrt::saved c]}]
        c conn clear
        c otr decline -jid $::otrt::RFULL
        lappend out [c otr isSecretChat $::otrt::RFULL] [::otrt::state c $::otrt::RFULL] \
            [expr {$::otrt::RFULL in [::otrt::saved c]}] [llength [c conn get_written]] \
            [dict get [::otrt::entry c $::otrt::RFULL] kind]
    } -result {pending 1 1 finished 1 0 secret}

test otr-a-chat-holding-secret-rows-never-takes-the-ordinary-path \
    {a full-JID chat with encryption otr rows that otr.tcl does not know: a send is {OTR REFUSED secret}, no row, nothing written} \
    {*}$::otrt::common -body {
        set jid romeo@montague.lit/lost
        c message messagestore store [list [dict create timestamp [clock microseconds] \
            chat_jid $jid from_jid $::otrt::RBARE from_resource lost body old \
            server_id "" own_id "" origin_id o1 reply_id "" reply_to "" raw_xml "" \
            server_status "" encryption otr sender_fp "" fail_reason ""]]
        c conn clear
        list [c otr isSecretChat $jid] [::otrt::code {c message send -chat $jid -body "hello"}] \
            [llength [c conn get_written]] [llength [c message messagestore rows $jid]]
    } -result {0 {OTR REFUSED secret} 0 1}

test otr-a-fragmented-commit-on-an-ended-chat-is-a-request \
    {a D-H Commit in fragments to an ended chat is held as a request, nothing answered; accept answers it with a D-H Key} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c otr end -jid $::otrt::RFULL
        ::otrt::pump
        set ::_emitted {}
        set k [::tacky::otr::dsa_generate]
        set m [::tacky::xmpp::otr::new -key $k -max 100]
        set frags [::tacky::xmpp::otr::start $m]
        c conn clear
        foreach f $frags { c conn feed [::otrt::chat $::otrt::RFULL $f] }
        update
        set out [list [expr {[llength $frags] > 1}] [string range [lindex $frags 0] 0 4] \
            [::otrt::state c $::otrt::RFULL] [dict get [::otrt::last $::otrt::JBARE otr <Request>] -jid] \
            [llength [c conn get_written]]]
        c otr accept -jid $::otrt::RFULL
        lappend out [string range [xsearch [lindex [c conn get_written] 0] body -get body] 0 8]
        ::tacky::xmpp::otr::close $m
        ::tacky::otr::dsa_free $k
        set out
    } -result {1 ?OTR| pending romeo@montague.lit/garden 0 ?OTR:AAMK}

test otr-only-the-engines-bodies-are-dropped-from-the-archive \
    {claimsArchived drops an encoded message, a fragment, an error and a query, and keeps a person's text that begins with ?OTR (AUDIT-2026-10-22 item 13)} \
    {*}$::otrt::common -body {
        lmap b {?OTR:AAMDcGxhaW4=. ?OTR|00000100|00000000,00001,00002,AAMD, {?OTR Error: lost} ?OTRv3? ?OTR? \
                "?OTR is what Pidgin speaks" "?OTRv is a typo" ?OTRish} {
            c otr claimsArchived [::otrt::chat $::otrt::RFULL $b]
        }
    } -result {1 1 1 1 1 0 0 0}

test otr-verify-marks-only-the-fingerprint-compared \
    {verify names the fingerprint compared: another one is refused and marks nothing; the current one, grouped or not, either case, is marked (AUDIT-2026-10-22 item 6)} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set fp [d otr fingerprint]
        # every hex digit moved one on, so no fingerprint maps onto itself
        set other [string map -nocase {0 1 1 2 2 3 3 4 4 5 5 6 6 7 7 8 8 9 9 a a b b c c d d e e f f 0} $fp]
        set out [list [::otrt::code {c otr verify -jid $::otrt::RFULL -fingerprint $other -value 1}] \
            [dict get [c otr state -jid $::otrt::RFULL] trust]]
        lappend out [c otr verify -jid $::otrt::RFULL -fingerprint [string tolower $fp] -value 1] \
            [c otr verify -jid $::otrt::RFULL -fingerprint [string map {" " ""} $fp] -value 0]
    } -result {{OTR FINGERPRINT_MISMATCH} untrusted manual untrusted}

# ---- a changed fingerprint (AUDIT-2026-10-22 item 5) -------------------------------

# A device with another key at romeo's full JID (whoever sits on the path):
# it runs a key exchange with c over the wire, as a re-key while encrypted.
# -> {session key}, the caller's to free.
proc ::otrt::mitm {{from ""}} {
    if {$from eq ""} { set from $::otrt::RFULL }
    set k [::tacky::otr::dsa_generate]
    set m [::tacky::xmpp::otr::new -key $k]
    set out [::tacky::xmpp::otr::start $m]
    for {set i 0} {$i < 10 && [llength $out]} {incr i} {
        c conn clear
        foreach b $out { c conn feed [::otrt::chat $from $b] }
        update
        set out {}
        foreach s [c conn get_written] {
            if {[dict get $s tag] ne "message"} continue
            lappend out {*}[dict get [::tacky::xmpp::otr::receive $m [xsearch $s body -get body]] send]
        }
    }
    c conn clear
    return [list $m $k]
}

test otr-a-changed-fingerprint-holds-the-chat-until-seen \
    {a re-key with another key: <State> fingerprint_changed, a send stored failed (otr_fingerprint_changed) and nothing written, an edit refused; verify of the new fingerprint releases it, and the row sent then carries the fingerprint it went to} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ts0 [c message send -chat $::otrt::RFULL -body "before"]
        ::otrt::pump
        set before [dict get [lindex [c message messagestore rows $::otrt::RFULL] 0] sender_fp]
        set ::_emitted {}
        lassign [::otrt::mitm] m k
        set newFp [c otr fingerprint -jid $::otrt::RFULL]
        set out [list [expr {$before eq [string map {" " ""} [d otr fingerprint]]}] \
            [dict get [::otrt::last $::otrt::JBARE otr <State>] -fingerprint_changed] \
            [dict get [c otr state -jid $::otrt::RFULL] fingerprint_changed] \
            [::otrt::state c $::otrt::RFULL] [expr {$newFp ne [d otr fingerprint]}]]
        lappend out [::otrt::code {c message send -chat $::otrt::RFULL -body "held"}]
        set row [lindex [c message messagestore rows $::otrt::RFULL] end]
        lappend out [dict get $row server_status] [dict get $row fail_reason] \
            [::otrt::code {c message edit -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts0] -body "x"}] \
            [llength [c conn get_written]]
        c otr verify -jid $::otrt::RFULL -fingerprint $newFp -value 0
        lappend out [dict get [::otrt::last $::otrt::JBARE otr <State>] -fingerprint_changed]
        c message send -chat $::otrt::RFULL -body "after"
        set row [lindex [c message messagestore rows $::otrt::RFULL] end]
        lappend out [dict get $row body] [expr {[dict get $row sender_fp] eq [string map {" " ""} $newFp]}] \
            [llength [c conn get_written]]
        ::tacky::xmpp::otr::close $m
        ::tacky::otr::dsa_free $k
        set out
    } -result {1 1 1 encrypted 1 {OTR FINGERPRINT_CHANGED} failed otr_fingerprint_changed {OTR FINGERPRINT_CHANGED} 0 0 after 1 1}

# The change is the store's word as well as the chat's: after a restart,
# or at another resource of the JID, the chat holds no fingerprint, and a
# key that is not trusted where another of the JID is holds the chat all
# the same (the audit of 2026-10-26 #18).
test otr-a-changed-fingerprint-holds-after-a-restart \
    {romeo's key verified, a restart, then another key at the same JID: fingerprint_changed and a send held, until the new one is seen} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c otr verify -jid $::otrt::RFULL -fingerprint [d otr fingerprint] -value 1
        ::otrt::restart c
        c otr start -jid $::otrt::RFULL
        lassign [::otrt::mitm] m k
        set out [list [::otrt::state c $::otrt::RFULL] \
            [dict get [c otr state -jid $::otrt::RFULL] fingerprint_changed] \
            [::otrt::code {c message send -chat $::otrt::RFULL -body "held"}]]
        c otr verify -jid $::otrt::RFULL -fingerprint [c otr fingerprint -jid $::otrt::RFULL] -value 0
        lappend out [dict get [c otr state -jid $::otrt::RFULL] fingerprint_changed]
        ::tacky::xmpp::otr::close $m
        ::tacky::otr::dsa_free $k
        set out
    } -result {encrypted 1 {OTR FINGERPRINT_CHANGED} 0}

test otr-a-changed-fingerprint-holds-after-a-restart-untrusted-too \
    {romeo's key never verified: after a restart another key at his JID still sets fingerprint_changed (the chat's last fingerprint is kept with the chat), and a hold set before a restart is still set after one} \
    {*}$::otrt::common -body {
        ::otrt::ake
        ::otrt::restart c
        c otr start -jid $::otrt::RFULL
        lassign [::otrt::mitm] m k
        set out [list [::otrt::state c $::otrt::RFULL] \
            [dict get [c otr state -jid $::otrt::RFULL] fingerprint_changed]]
        ::otrt::restart c
        lappend out [dict get [c otr state -jid $::otrt::RFULL] fingerprint_changed] \
            [::otrt::code {c message send -chat $::otrt::RFULL -body "held"}]
        ::tacky::xmpp::otr::close $m
        ::tacky::otr::dsa_free $k
        set out
    } -result {encrypted 1 1 {OTR FINGERPRINT_CHANGED}}

test otr-a-changed-fingerprint-holds-at-another-resource \
    {romeo's key verified at one resource; another key at another resource of his JID: fingerprint_changed there, the first resource's chat untouched} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c otr verify -jid $::otrt::RFULL -fingerprint [d otr fingerprint] -value 1
        set other $::otrt::RBARE/hall
        c otr start -jid $other
        lassign [::otrt::mitm $other] m k
        set out [list [::otrt::state c $other] \
            [dict get [c otr state -jid $other] fingerprint_changed] \
            [dict get [c otr state -jid $::otrt::RFULL] fingerprint_changed]]
        ::tacky::xmpp::otr::close $m
        ::tacky::otr::dsa_free $k
        set out
    } -result {encrypted 1 0}

test otr-a-replace-or-retract-beside-the-body-touches-nothing \
    {a <retract/> or <replace/> a server adds to the peer's next real message is ignored: the earlier row stays as it was and each new text is a row of its own (AUDIT-2026-10-22 item 7)} \
    {*}$::otrt::common -body {
        ::otrt::ake
        d message send -chat $::otrt::JFULL -body "no"
        ::otrt::pump
        set target [dict get [lindex [c message messagestore rows $::otrt::RFULL] 0] origin_id]
        set out [list [expr {$target ne ""}]]
        foreach {text extra} [list yes [j retract -ns urn:xmpp:message-retract:1 -id $target] \
                                   maybe [j replace -ns urn:xmpp:message-correct:0 -id $target]] {
            d message send -chat $::otrt::JFULL -body $text
            set body [xsearch [lindex [d conn get_written] 0] body -get body]
            d conn clear
            c conn feed [::otrt::chat $::otrt::RFULL $body $extra]
            update
        }
        lappend out [::otrt::bodies c $::otrt::RFULL] \
            [dict get [lindex [c message messagestore rows $::otrt::RFULL] 0] retracted]
    } -result {1 {no yes maybe} 0}

# ---- requests are bounded (AUDIT-2026-10-22 item 10) -------------------------------

proc ::otrt::pending {cl} {
    set out {}
    foreach j [$cl otr chats] {
        if {[::otrt::state $cl $j] eq "pending"} { lappend out $j }
    }
    return [lsort $out]
}

test otr-requests-are-capped-per-contact \
    {five devices of one contact asking: the three newest are requests, the two oldest dropped with their rows} \
    {*}$::otrt::common -body {
        set ::_emitted {}
        foreach r {a b c d e} {
            c conn feed [::otrt::chat $::otrt::RBARE/$r ?OTRv3?]
            update
        }
        list [::otrt::pending c] [lsort [lmap e [::otrt::events $::otrt::JBARE chatlist <Remove>] {dict get $e -jid}]] \
            [llength [c conn get_written]]
    } -result {{romeo@montague.lit/c romeo@montague.lit/d romeo@montague.lit/e} {romeo@montague.lit/a romeo@montague.lit/b} 0}

test otr-requests-are-capped-in-all \
    {thirty-three contacts asking: thirty-two requests, the oldest dropped} \
    {*}$::otrt::common -body {
        for {set i 0} {$i < 33} {incr i} {
            [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] n$i@verona.lit -subscription both]]
        }
        for {set i 0} {$i < 33} {incr i} {
            c conn feed [::otrt::chat n$i@verona.lit/x ?OTRv3?]
            update
        }
        set p [::otrt::pending c]
        list [llength $p] [expr {"n0@verona.lit/x" in $p}] [expr {"n32@verona.lit/x" in $p}]
    } -result {32 0 1}

test otr-requests-expire-and-a-known-chat-stays \
    {after ten minutes unanswered a first request is dropped, and a request on a chat we had leaves that chat as it was} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c otr end -jid $::otrt::RFULL
        ::otrt::pump
        d otr start -jid $::otrt::JFULL
        ::otrt::pump
        c conn feed [::otrt::chat $::otrt::RBARE/other ?OTRv3?]
        update
        set out [list [::otrt::pending c]]
        c otr ExpireRequests [expr {[clock milliseconds] + 599000}]
        lappend out [::otrt::pending c]
        c otr ExpireRequests [expr {[clock milliseconds] + 600001}]
        lappend out [::otrt::pending c] [c otr isSecretChat $::otrt::RBARE/other] \
            [c otr isSecretChat $::otrt::RFULL] [::otrt::state c $::otrt::RFULL]
    } -result {{romeo@montague.lit/garden romeo@montague.lit/other} {romeo@montague.lit/garden romeo@montague.lit/other} {} 0 1 finished}

# ---- sent once, never again on its own (AUDIT-2026-10-22 item 11) ------------------

# The <message/> stanzas a client wrote (a fresh stream's walk writes IQs).
proc ::otrt::messages {cl} {
    lmap s [$cl conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set s
    }
}

test otr-without-sm-a-row-is-settled-once-written \
    {on a stream without SM a secret row is confirmed as it is written, and a fresh stream's retry sends nothing again; a correction's id is never marked in flight} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ::_emitted {}
        set ts [c message send -chat $::otrt::RFULL -body "once"]
        set row [lindex [c message messagestore rows $::otrt::RFULL] 0]
        set out [list [dict get $row server_status] \
            [dict get [::otrt::last $::otrt::JBARE message <Confirmed>] -timestamp]]
        c conn clear
        c message OnReady
        c message RetryPending
        lappend out [llength [::otrt::messages c]]
        c conn clear
        c message edit -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts] -body "once more"
        set id [xsearch [lindex [::otrt::messages c] 0] -get @id]
        if {$id eq ""} { error "no correction went out" }
        lappend out [c message IsWired $id]
        expr {$out eq [list "" $ts 0 0]}
    } -result 1

test otr-a-row-sm-held-and-replayed-is-not-sent-again \
    {a row written with SM, replayed by the session onto a stream without it: the fresh stream after that settles it, nothing sent again} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c conn set_sm 1
        c message RefreshSmHolds
        set ts [c message send -chat $::otrt::RFULL -body "held"]
        set oid [dict get [lindex [c message messagestore rows $::otrt::RFULL] 0] own_id]
        set out [list [dict get [lindex [c message messagestore rows $::otrt::RFULL] 0] server_status] \
            [c message IsWired $oid]]
        c conn set_sm 0
        c message OnReady
        c message OnReady
        c conn clear
        c message RetryPending
        lappend out [c message IsWired $oid] [llength [::otrt::messages c]] \
            [dict get [lindex [c message messagestore rows $::otrt::RFULL] 0] server_status]
    } -result {pending 1 0 0 {}}

test otr-a-previous-runs-pending-row-fails \
    {a pending secret row from before this module was made is failed by a fresh stream's retry, never sent} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set old [expr {[clock microseconds] - 3600000000}]
        c message messagestore store [list [dict create timestamp $old chat_jid $::otrt::RFULL \
            from_jid $::otrt::JBARE from_resource balcony body "stale" server_id "" own_id $old \
            origin_id $old reply_id "" reply_to "" raw_xml "" server_status pending \
            encryption otr sender_fp "" fail_reason ""]]
        c conn clear
        c message RetryPending
        set row [lindex [c message messagestore rows $::otrt::RFULL] 0]
        list [llength [::otrt::messages c]] [dict get $row server_status] [dict get $row fail_reason]
    } -result {0 failed otr}

# ---- otr_enabled 0 (AUDIT-2026-10-22 item 12) --------------------------------------

test otr-turning-otr-off-ends-every-live-session \
    {otr_enabled 0: the encrypted session ends with TLV 1 (the peer finished), ours finished by us, and a send, an edit and SMP are refused with nothing written} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ts [c message send -chat $::otrt::RFULL -body "x"]
        ::otrt::pump
        [c cget -owner] setting set -key otr_enabled -value 0
        c otr OnSetting otr_enabled 0
        # The peer, a client of the same installation here, reads with it on.
        [c cget -owner] setting set -key otr_enabled -value ""
        ::otrt::pump
        [c cget -owner] setting set -key otr_enabled -value 0
        set out [list [::otrt::state c $::otrt::RFULL] [dict get [c otr state -jid $::otrt::RFULL] by] \
            [::otrt::state d $::otrt::JFULL] [dict get [d otr state -jid $::otrt::JFULL] by]]
        c conn clear
        lappend out [::otrt::code {c message send -chat $::otrt::RFULL -body "y"}] \
            [::otrt::code {c message edit -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts] -body "z"}] \
            [::otrt::code {c otr smp_start -jid $::otrt::RFULL -secret s}] \
            [llength [::otrt::messages c]]
    } -result {finished us finished peer {OTR REFUSED disabled} {OTR REFUSED disabled} {OTR REFUSED disabled} 0}

test otr-off-refuses-a-send-on-a-session-still-up \
    {with otr_enabled 0 a send in a chat whose session is still encrypted is refused, its row failed, nothing written; accept is refused too} \
    {*}$::otrt::common -body {
        ::otrt::ake
        c conn feed [::otrt::chat $::otrt::RBARE/other ?OTRv3?]
        update
        [c cget -owner] setting set -key otr_enabled -value 0
        c conn clear
        list [::otrt::code {c message send -chat $::otrt::RFULL -body "y"}] \
            [dict get [lindex [c message messagestore rows $::otrt::RFULL] end] server_status] \
            [::otrt::code {c otr accept -jid $::otrt::RBARE/other}] \
            [llength [::otrt::messages c]] [::otrt::state c $::otrt::RFULL]
    } -result {{OTR REFUSED disabled} failed {OTR REFUSED disabled} 0 encrypted}

# ---- off the record on the wire, whatever else the chat has (feat/otr-ready) ----

# Every OTR stanza of both sides: which of the privacy rules it breaks, ""
# when none. The rules: type chat to the peer's full JID, XEP-0334's
# no-copy, no-store and no-permanent-store, XEP-0280's <private/>,
# XEP-0380 naming OTR, hints/0's <no-push kind='otr'/>, an OTR body; and
# nothing that would ask for a receipt or a marker, a chat state, a
# <store/>, an OMEMO (or any other) <encrypted/>, a correction or
# retraction beside the body, or a body that is not the protocol's.
proc ::otrt::breaches {s} {
    set out {}
    lassign [shape $s] type to nocopy nostore noperm private eme otr
    if {$type ne "chat"} { lappend out type=$type }
    if {[jid resource $to] eq ""} { lappend out bare-to }
    foreach {flag name} [list $nocopy no-copy $nostore no-store $noperm no-permanent-store \
            $private private $otr otr-body] {
        if {!$flag} { lappend out no-$name }
    }
    if {$eme ne "urn:xmpp:otr:0"} { lappend out eme=$eme }
    if {[xsearch $s no-push -ns https://ns.another.im/hints/0 -get @kind] ne "otr"} { lappend out no-push }
    foreach {tag ns} {
        request urn:xmpp:receipts  received urn:xmpp:receipts
        markable urn:xmpp:chat-markers:0  displayed urn:xmpp:chat-markers:0
        active http://jabber.org/protocol/chatstates  composing http://jabber.org/protocol/chatstates
        store urn:xmpp:hints
        replace urn:xmpp:message-correct:0  retract urn:xmpp:message-retract:1
    } {
        if {[llength [xsearch $s $tag -ns $ns]]} { lappend out $tag }
    }
    foreach child [dict get $s children] {
        if {[dict get $child tag] eq "encrypted"} { lappend out encrypted }
    }
    return $out
}

# What a body of the protocol is: query, ake, data, error or other.
proc ::otrt::kind {body} {
    if {[string match {[?]OTRv*} $body]} { return query }
    if {[string match {[?]OTR Error:*} $body]} { return error }
    if {[string match {[?]OTR:AAMD*} $body]} { return data }
    if {[regexp {^\?OTR:AAM[CKRS]} $body]} { return ake }
    return other
}

test otr-every-stanza-is-off-the-record-on-the-wire \
    {with OMEMO on for the contact: the query, the AKE, data both ways, a correction, a retraction, SMP, an error and the end all carry every privacy hint, no-push included, and nothing that leaks or wraps them} \
    {*}$::otrt::common -body {
        catch {c omemo set_enabled -jid $::otrt::RBARE -value 1}
        catch {d omemo set_enabled -jid $::otrt::JBARE -value 1}
        ::otrt::ake
        set ts [c message send -chat $::otrt::RFULL -body "first"]
        ::otrt::pump
        d message send -chat $::otrt::JFULL -body "second"
        ::otrt::pump
        c message edit -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts] -body "first!"
        c message retract -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts]
        ::otrt::pump
        c otr smp_start -jid $::otrt::RFULL -secret s -question q
        ::otrt::pump
        d otr smp_respond -jid $::otrt::JFULL -secret s
        ::otrt::pump
        # c loses its session (a restart): d's next message is answered
        # with OTR's error.
        c otr DropSession $::otrt::RFULL
        d message send -chat $::otrt::JFULL -body "lost"
        ::otrt::pump
        c otr start -jid $::otrt::RFULL
        ::otrt::pump
        # d's chat is armed still: its session may take the query alone.
        catch {d otr accept -jid $::otrt::JFULL}
        ::otrt::pump
        d otr end -jid $::otrt::JFULL
        ::otrt::pump
        set bad {}
        set kinds {}
        foreach side {c d} {
            foreach s $::otrt::Wire($side) {
                set b [::otrt::breaches $s]
                if {[llength $b]} { lappend bad [list $side [::tacky::core::xml::write $s] $b] }
                set k [::otrt::kind [xsearch $s body -get body]]
                if {$k ni $kinds} { lappend kinds $k }
            }
        }
        list $bad [lsort $kinds] [expr {[llength $::otrt::Wire(c)] + [llength $::otrt::Wire(d)] > 20}]
    } -result {{} {ake data error query} 1}

test otr-an-incoming-receipt-or-marker-request-is-never-answered \
    {an OTR data message asking for a receipt and a marker (another client's habit): stored in the secret chat, and neither a receipt nor a marker nor a read point goes back} \
    {*}$::otrt::common -body {
        ::otrt::ake
        d message send -chat $::otrt::JFULL -body "receipt?"
        set body [xsearch [lindex [d conn get_written] 0] body -get body]
        d conn clear
        c conn feed [::otrt::chat $::otrt::RFULL $body \
            [j request -ns urn:xmpp:receipts] [j markable -ns urn:xmpp:chat-markers:0] \
            [j active -ns http://jabber.org/protocol/chatstates]]
        update
        set row [lindex [c message messagestore rows $::otrt::RFULL] 0]
        c message mark_displayed -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL [dict get $row timestamp]]
        update
        list [dict get $row body] [llength [c conn get_written]] \
            [llength [c message messagestore rows $::otrt::RBARE]]
    } -result {receipt? 0 0}

test otr-state-says-where-smp-stands \
    {otr state and <State> carry smp and smp_question: asked with the question on the asked side, running on the asking one, none once it is over} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set before [dict get [c otr state -jid $::otrt::RFULL] smp]
        set ::_emitted {}
        c otr smp_start -jid $::otrt::RFULL -secret s -question "whose balcony?"
        ::otrt::pump
        set cs [c otr state -jid $::otrt::RFULL]
        set ds [d otr state -jid $::otrt::JFULL]
        set ev [::otrt::last $::otrt::RBARE otr <State>]
        set entry [::otrt::entry d $::otrt::JFULL]
        d otr smp_respond -jid $::otrt::JFULL -secret s
        ::otrt::pump
        list $before [dict get $cs smp] [dict get $cs smp_question] \
            [dict get $ds smp] [dict get $ds smp_question] \
            [dict get $ev -smp] [dict get $ev -smp_question] \
            [dict get [c otr state -jid $::otrt::RFULL] smp] [dict get [d otr state -jid $::otrt::JFULL] smp] \
            [dict get [::otrt::last $::otrt::RBARE otr <State>] -smp] \
            [dict get $entry otr_fingerprint_changed]
    } -result {none running {} asked {whose balcony?} asked {whose balcony?} none none none 0}

# ---- urn:xmpp:otr:0 (XEP-0378) and the whitespace tag (otr-0.md) ------------------------------

# Whether a client's own caps carry FEAT.
proc ::otrt::advertises {cl feat} {
    expr {$feat in [set [lindex [$cl.caps info vars features] 0]]}
}

# romeo's device FULL comes online for juliet with d's caps: the presence,
# and every iq and message between the two (c's disco#info to it and its
# answer) until nothing moves.
proc ::otrt::online {full} {
    set p [d presence ownStanza]
    dict set p attrs from $full
    c conn feed $p
    for {set i 0} {$i < 40} {incr i} {
        update
        set moved 0
        foreach {src dst} {c d d c} {
            set stanzas [$src conn get_written]
            $src conn clear
            foreach s $stanzas {
                if {[dict get $s tag] ni {iq message}} continue
                set from [expr {$src eq "d" ? $full : [$src cget -jid]}]
                dict set s attrs from $from
                $dst conn feed $s
                set moved 1
            }
        }
        update
        if {!$moved} break
    }
}

test otr-advertises-only-xep-0378-while-enabled \
    {the account's caps carry XEP-0378's urn:xmpp:otr:0 and never https://ns.another.im/otr/0 (gone since 1.4.0); otr_enabled 0 withdraws it, back to 1 advertises it again} \
    {*}$::otrt::common -body {
        set both {{::otrt::advertises c urn:xmpp:otr:0} {::otrt::advertises c https://ns.another.im/otr/0}}
        set out [list [lmap t $both { {*}$t }]]
        [c cget -owner] setting set -key otr_enabled -value 0
        c otr OnSetting otr_enabled 0
        lappend out [lmap t $both { {*}$t }]
        [c cget -owner] setting set -key otr_enabled -value 1
        c otr OnSetting otr_enabled 1
        lappend out [lmap t $both { {*}$t }]
    } -result {{1 0} {0 0} {1 0}}

test otr-a-contact-announcing-otr-is-capable-and-start-asks-that-device \
    {romeo's garden announces XEP-0378's urn:xmpp:otr:0: his row is otr_capable (not otr_tagged), and a bare start asks garden over a device with a better priority that announces nothing} \
    {*}$::otrt::common -body {
        set before [dict get [::otrt::entry c $::otrt::RBARE] otr_capable]
        c conn feed [j presence -from $::otrt::RBARE/phone -to $::otrt::JFULL { j priority -body 9 }]
        ::otrt::online $::otrt::RFULL
        set e [::otrt::entry c $::otrt::RBARE]
        set ranked [c otr resources -jid $::otrt::RBARE]
        list $before [dict get $e otr_capable] [dict get $e otr_tagged] \
            [lindex $ranked 0] [c otr start -jid $::otrt::RBARE]
    } -result {0 1 0 romeo@montague.lit/phone romeo@montague.lit/garden}

proc ::otrt::log_capture {record} { lappend ::otrt::log [dict get $record -text] }

test otr-a-presence-from-the-bare-jid-is-no-device \
    {a presence from a bare JID (a room's own, a gateway's) is no device to speak to: it is not among the resources, whether a device offers OTR is answered 0 with nothing logged, and with a device beside it that announces OTR the answer is 1 and a bare start asks that device} \
    {*}$::otrt::common -body {
        set ::otrt::log {}
        set saved [list [jlog cget -logproc] [jlog cget -defaultlevel]]
        jlog configure -logproc ::otrt::log_capture -defaultlevel debug
        c conn feed [j presence -from $::otrt::RBARE -to $::otrt::JFULL { j priority -body 9 }]
        update
        set out [list [c ask of offersSecret $::otrt::RBARE] [c otr resources -jid $::otrt::RBARE]]
        ::otrt::online $::otrt::RFULL
        lappend out [c ask of offersSecret $::otrt::RBARE] [c otr resources -jid $::otrt::RBARE] \
            [c otr start -jid $::otrt::RBARE]
        jlog configure -logproc [lindex $saved 0] -defaultlevel [lindex $saved 1]
        lappend out [lsearch -all -inline $::otrt::log {ask: * did not answer *}]
    } -result {0 {} 1 romeo@montague.lit/garden romeo@montague.lit/garden {}}

test otr-a-contact-announcing-only-the-removed-otr-0-is-not-capable \
    {romeo's garden announces only https://ns.another.im/otr/0 (as a 1.3.10 device did before XEP-0378): since 1.4.0 that is not read, his row is not otr_capable, and a bare start asks the most available device, phone} \
    {*}$::otrt::common -body {
        d caps removeFeature urn:xmpp:otr:0
        d caps addFeature https://ns.another.im/otr/0
        set feats [set [lindex [d.caps info vars features] 0]]
        c conn feed [j presence -from $::otrt::RBARE/phone -to $::otrt::JFULL { j priority -body 9 }]
        ::otrt::online $::otrt::RFULL
        set e [::otrt::entry c $::otrt::RBARE]
        list [expr {"urn:xmpp:otr:0" in $feats}] [expr {"https://ns.another.im/otr/0" in $feats}] \
            [dict get $e otr_capable] [c otr start -jid $::otrt::RBARE]
    } -result {0 1 0 romeo@montague.lit/phone}

test otr-a-capable-contact-is-said-again-when-caps-change-it \
    {romeo's device turns OTR off and on again, back to caps juliet knows: the presence re-emits his row with otr_capable 1 though show and callable stay} \
    {*}$::otrt::common -body {
        ::otrt::online $::otrt::RFULL
        [c cget -owner] setting set -key otr_enabled -value 0
        d otr OnSetting otr_enabled 0
        ::otrt::online $::otrt::RFULL
        set off [dict get [::otrt::entry c $::otrt::RBARE] otr_capable]
        [c cget -owner] setting set -key otr_enabled -value ""
        d otr OnSetting otr_enabled 1
        set ::_emitted {}
        # Caps juliet resolved already: nothing to ask, callable stays 1.
        ::otrt::online $::otrt::RFULL
        set items [lmap e [::otrt::events $::otrt::JBARE chatlist <Item>] {
            if {[dict get $e -jid] ne $::otrt::RBARE} continue
            list [dict get $e -item otr_capable] [dict get $e -item callable]
        }]
        list $off $items
    } -result {0 {{1 1}}}

test otr-a-whitespace-tag-marks-the-contact-tagged-for-good \
    {a contact's v3 whitespace tag: the row is otr_tagged, the store keeps it, and a fresh module (a restart) still says so; a room's, a stranger's and a carbon's mark nobody} \
    {*}$::otrt::common -body {
        set tag "\x20\x09\x20\x20\x09\x09\x09\x09\x20\x09\x20\x09\x20\x09\x20\x20\x20\x20\x09\x09\x20\x20\x09\x09"
        set before [dict get [::otrt::entry c $::otrt::RBARE] otr_tagged]
        c conn feed [j message -from room@conference.capulet.lit/romeo -to $::otrt::JFULL -type groupchat -id g1 {
            j body -body "hi all$tag"
        }]
        c conn feed [::otrt::chat nobody@else.example/x "hi$tag"]
        update
        set none [[c store] module_get_text [c account_id] otr tagged]
        c conn feed [::otrt::chat $::otrt::RFULL "hi there$tag"]
        update
        set fresh [tacky_otr %AUTO% -client c]
        set out [list $before $none [dict get [::otrt::entry c $::otrt::RBARE] otr_tagged] \
            [[c store] module_get_text [c account_id] otr tagged] [$fresh tagged $::otrt::RBARE] \
            [$fresh tagged room@conference.capulet.lit] [$fresh tagged nobody@else.example]]
        $fresh destroy
        set out
    } -result {0 {} 1 romeo@montague.lit 1 0 0}

# The user, 2026-11-11 (two 0.8.1 desktops): a secret chat opened before its
# first message showed the contact's OMEMO history, day after day of
# "messages could not be decrypted": `message history` found nothing stored
# under the full JID and asked the server's archive for it (with = that
# device), whose results were filed in the secret chat. Off the record means
# no archive at all: the page is what this device stored, and no query
# leaves, whether the history asks with or without a cursor.
test otr-history-of-a-secret-chat-never-asks-the-archive \
    {message history on a secret chat with nothing stored, with and without a cursor: an empty page, no MAM query written, nothing filed under the full JID} \
    {*}$::otrt::common -body {
        c otr start -jid $::otrt::RFULL
        c conn clear
        set ::otrt::pages {}
        foreach opt [list {} [list -before [clock milliseconds]]] {
            c message history -chat $::otrt::RFULL -limit 50 {*}$opt \
                -command [list apply {{msgs} { lappend ::otrt::pages [llength $msgs] }}] \
                -onerror [list apply {{err} { lappend ::otrt::pages error:$err }}]
        }
        update
        set mam 0
        foreach s [c conn get_written] {
            if {[xsearch $s query -ns urn:xmpp:mam:2 -get node] ne ""} { incr mam }
        }
        list $::otrt::pages $mam [llength [c message messagestore rows $::otrt::RFULL]]
    } -result {{0 0} 0 0}

# The same report: neither side found the secret chat in a long list. A row
# with nothing said yet was dated 0 and sorted below every chat with a
# message; it is dated by its start (ours) and its request (theirs).
test otr-a-new-secret-chat-is-dated-by-its-start-and-its-request \
    {start: our awaiting row's last_activity is the start's stamp; the peer's pending row's is the request's} \
    {*}$::otrt::common -body {
        set t0 [clock microseconds]
        c otr start -jid $::otrt::RFULL
        ::otrt::pump
        set t1 [clock microseconds]
        set mine [dict get [::otrt::entry c $::otrt::RFULL] last_activity]
        set theirs [dict get [::otrt::entry d $::otrt::JFULL] last_activity]
        list [expr {$mine >= $t0 && $mine <= $t1}] [expr {$theirs >= $t0 && $theirs <= $t1}] \
            [dict get [::otrt::entry d $::otrt::JFULL] otr_state]
    } -result {1 1 pending}

# A device that never answers (secret chats off there, a request nobody
# accepts): after AWAIT_TTL_MS the wait is over, said in otr <Error>, the
# chat left with no session; a send then fails as on any chat with none.
test otr-a-start-nobody-answers-gives-up-with-an-error \
    {no answer within AWAIT_TTL_MS: otr <Error> "no answer from the device", then <State> plaintext; the row says plaintext} \
    {*}$::otrt::common -body {
        set was $::tacky::xmpp::client::otr::AWAIT_TTL_MS
        set ::tacky::xmpp::client::otr::AWAIT_TTL_MS 30
        try {
            c otr start -jid $::otrt::RFULL
        } finally {
            set ::tacky::xmpp::client::otr::AWAIT_TTL_MS $was
        }
        set before [::otrt::state c $::otrt::RFULL]
        after 120 {set ::otrt::tick 1}
        vwait ::otrt::tick
        set err [::otrt::last $::otrt::JBARE otr <Error>]
        set st [::otrt::last $::otrt::JBARE otr <State>]
        list $before [dict get $err -jid] [dict get $err -text] [dict get $st -state] \
            [::otrt::state c $::otrt::RFULL] [dict get [::otrt::entry c $::otrt::RFULL] otr_state]
    } -result {awaiting romeo@montague.lit/garden {no answer from the device} plaintext plaintext plaintext}

test otr-a-key-exchange-that-finishes-in-time-is-not-given-up \
    {an AKE done before AWAIT_TTL_MS: the timer that fires later leaves the encrypted session alone, no <Error>} \
    {*}$::otrt::common -body {
        # The AKE runs under the usual AWAIT_TTL_MS, however slow the
        # machine, and the wait timers it left are then fired by hand.
        ::otrt::ake
        set fired 0
        foreach id [tacky::clock after info] {
            set script [lindex [tacky::clock after info $id] 0]
            if {[string match *AwaitExpired* $script]} {
                after cancel $id
                uplevel #0 $script
                incr fired
            }
        }
        list $fired [::otrt::state c $::otrt::RFULL] [::otrt::state d $::otrt::JFULL] \
            [llength [::otrt::events $::otrt::JBARE otr <Error>]] [llength [::otrt::events $::otrt::RBARE otr <Error>]]
    } -result {2 encrypted encrypted 0 0}

# The device the query went to is gone: the server bounces it. Said at
# once, the wait over; a bounce of the ordinary chat's text is not ours.
test otr-a-bounced-query-ends-the-wait \
    {a <message type='error'/> from the awaited device echoing ?OTRv3?: otr <Error> "the device could not be reached", state plaintext; one echoing other text changes nothing} \
    {*}$::otrt::common -body {
        c otr start -jid $::otrt::RFULL
        c conn feed [j message -from $::otrt::RFULL -to $::otrt::JFULL -type error -id x1 {
            j body -body "hello there"
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        set other [list [::otrt::state c $::otrt::RFULL] [llength [::otrt::events $::otrt::JBARE otr <Error>]]]
        c conn feed [j message -from $::otrt::RFULL -to $::otrt::JFULL -type error -id x2 {
            j body -body "?OTRv3?"
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        set err [::otrt::last $::otrt::JBARE otr <Error>]
        list $other [dict get $err -text] [::otrt::state c $::otrt::RFULL]
    } -result {{awaiting 0} {the device could not be reached} plaintext}

# After the wait was given up, the peer's late accept is an offer again: a
# request here, never answered on its own (rule 2).
test otr-an-answer-after-giving-up-is-a-request \
    {romeo accepts after juliet gave up: juliet's chat turns pending (otr <Request>), and accepting it encrypts both} \
    {*}$::otrt::common -body {
        # Only juliet's start waits the short time: romeo's accept and
        # juliet's own accept below wait the usual AWAIT_TTL_MS, so a slow
        # key exchange under load never makes romeo give up too.
        set was $::tacky::xmpp::client::otr::AWAIT_TTL_MS
        set ::tacky::xmpp::client::otr::AWAIT_TTL_MS 30
        try {
            c otr start -jid $::otrt::RFULL
        } finally {
            set ::tacky::xmpp::client::otr::AWAIT_TTL_MS $was
        }
        ::otrt::pump
        after 120 {set ::otrt::tick 1}
        vwait ::otrt::tick
        set gaveUp [::otrt::state c $::otrt::RFULL]
        d otr accept -jid $::otrt::JFULL
        ::otrt::pump
        set asked [::otrt::state c $::otrt::RFULL]
        c otr accept -jid $::otrt::RFULL
        ::otrt::pump
        list $gaveUp $asked [::otrt::state c $::otrt::RFULL] [::otrt::state d $::otrt::JFULL]
    } -result {plaintext pending encrypted encrypted}

# The user's ruling, 2026-11-11: a secret chat holds OTR's rows and nothing
# else. A row of another encryption for its full JID is not stored; rows a
# 0.8.1 store filed there from the archive leave its page, preview and
# counts for the archive table (never deleted), when the chat's history is
# read and when the module starts.
proc ::otrt::foreign {ts body} {
    c message messagestore store [list [dict create \
        timestamp $ts chat_jid $::otrt::RFULL from_jid $::otrt::RFULL body $body \
        encryption omemo server_id sid$ts own_id "" origin_id o$ts]]
}

test otr-a-secret-chat-stores-no-row-of-another-encryption \
    {an OMEMO row for a secret chat's full JID is not stored; an OTR one is} \
    {*}$::otrt::common -body {
        c otr start -jid $::otrt::RFULL
        ::otrt::foreign 1000 "omemo from the archive"
        c message messagestore store [list [dict create \
            timestamp 2000 chat_jid $::otrt::RFULL from_jid $::otrt::RFULL body "otr text" \
            encryption otr server_id "" own_id "" origin_id x2000]]
        ::otrt::bodies c $::otrt::RFULL
    } -result {{otr text}}

test otr-rows-a-0.8.1-store-filed-leave-the-secret-chat-on-history \
    {rows filed under the full JID before it was a secret chat: history shows none, the row has no preview, the archive table keeps them} \
    {*}$::otrt::common -body {
        ::otrt::foreign 1000 "omemo one"
        ::otrt::foreign 2000 "omemo two"
        c otr start -jid $::otrt::RFULL
        set ::otrt::page ""
        c message history -chat $::otrt::RFULL -limit 50 \
            -command [list apply {{msgs} { set ::otrt::page $msgs }}]
        update
        set e [::otrt::entry c $::otrt::RFULL]
        list [llength $::otrt::page] [llength [::otrt::bodies c $::otrt::RFULL]] \
            [dict exists $e last_message] \
            [lmap r [c message messagestore archived $::otrt::RFULL] {dict get $r body}]
    } -result {0 0 0 {{omemo one} {omemo two}}}

test otr-rows-a-0.8.1-store-filed-leave-the-secret-chat-at-start \
    {a fresh otr module (a restart) moves a known secret chat's non-OTR rows to the archive table once the store is up} \
    {*}$::otrt::common -body {
        ::otrt::foreign 1000 "omemo one"
        c otr start -jid $::otrt::RFULL
        set before [llength [::otrt::bodies c $::otrt::RFULL]]
        set fresh [tacky_otr %AUTO% -client c]
        update
        set out [list $before [llength [::otrt::bodies c $::otrt::RFULL]] \
            [llength [c message messagestore archived $::otrt::RFULL]]]
        $fresh destroy
        set out
    } -result {1 0 1}

test otr-a-secret-chat-s-words-are-not-forwarded-into-another-network \
    {a forward out of a secret chat into a chat that another module carries (an encrypted Matrix one) is refused as any other, and that module is handed nothing} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set ts [c message send -chat $::otrt::RFULL -body "x"]
        ::otrt::pump
        mock_rename ::tacky_message_writers of of.real
        mock_proc ::tacky_message_writers of {chat} { if {[string match *matrix* $chat]} { string cat matrix } }
        try {
            ::otrt::code {c message forward -chat $::otrt::RFULL -id [row_id_of c $::otrt::RFULL $ts] -to bob@matrix.example}
        } finally {
            mock_rename ::tacky_message_writers of {}
            mock_rename ::tacky_message_writers of.real of
        }
    } -result {OTR REFUSED secret}

test otr-no-file-is-put-up-ahead-for-a-secret-chat \
    {upload_file for a secret chat: {OTR REFUSED secret}, nothing put up} \
    {*}$::otrt::common -body {
        ::otrt::ake
        set path [file join [temporaryDirectory] otr-ahead.txt]
        set f [open $path w]; puts $f x; close $f
        c conn clear
        set ::ups {}
        mock_rename ::tacky_file upload upload.real
        mock_proc ::tacky_file upload {args} { lappend ::ups $args }
        try {
            list [::otrt::code [list c message upload_file -chat $::otrt::RFULL -path $path -id -2 -command list -onerror list]] \
                [llength $::ups] [llength [c conn get_written]]
        } finally {
            mock_rename ::tacky_file upload {}
            mock_rename ::tacky_file upload.real upload
            file delete $path
        }
    } -result {{OTR REFUSED secret} 0 0}
