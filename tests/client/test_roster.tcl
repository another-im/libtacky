# Unit tests for roster subscription management (RFC 6121 §3)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set roster_common [tacky_env -mock conn \
    -account user@example.com \
    -bound-jid user@example.com/res1 \
    -extra-setup {$::_client.conn clear}]

# -- Outgoing: subscribe ------------------------------------------------------

test roster-subscribe-sends-stanza {subscribe sends correct presence stanza} \
    {*}$roster_common \
    -body {
        tacky roster subscribe -acc user@example.com -jid alice@example.com
        set sent [lindex [$_client.conn get_written] 0]
        list [xsearch $sent -get @type] [xsearch $sent -get @to]
    } -result {subscribe alice@example.com}

# -- Outgoing: approve --------------------------------------------------------

test roster-approve-sends-stanza {approve sends correct presence stanza} \
    {*}$roster_common \
    -body {
        tacky roster approve -acc user@example.com -jid alice@example.com
        set sent [lindex [$_client.conn get_written] 0]
        list [xsearch $sent -get @type] [xsearch $sent -get @to]
    } -result {subscribed alice@example.com}

# -- Outgoing: unsubscribe ----------------------------------------------------

test roster-unsubscribe-sends-stanza {unsubscribe sends correct presence stanza} \
    {*}$roster_common \
    -body {
        tacky roster unsubscribe -acc user@example.com -jid alice@example.com
        set sent [lindex [$_client.conn get_written] 0]
        list [xsearch $sent -get @type] [xsearch $sent -get @to]
    } -result {unsubscribe alice@example.com}

# -- Outgoing: deny -----------------------------------------------------------

test roster-deny-sends-stanza {deny sends correct presence stanza} \
    {*}$roster_common \
    -body {
        tacky roster deny -acc user@example.com -jid alice@example.com
        set sent [lindex [$_client.conn get_written] 0]
        list [xsearch $sent -get @type] [xsearch $sent -get @to]
    } -result {unsubscribed alice@example.com}

# -- Outgoing: add (convenience) ----------------------------------------------

test roster-add-sends-item-and-subscribe {add sends roster item IQ + subscribe presence} \
    {*}$roster_common \
    -body {
        tacky roster add -acc user@example.com -jid alice@example.com -name Alice
        set written [$_client.conn get_written]
        # First stanza: IQ set with roster item
        set iq [lindex $written 0]
        set iqType [xsearch $iq -get @type]
        set itemJid [xsearch $iq query item -get @jid]
        # Second stanza: presence subscribe
        set pres [lindex $written 1]
        set presType [xsearch $pres -get @type]
        set presTo [xsearch $pres -get @to]
        list $iqType $itemJid $presType $presTo
    } -result {set alice@example.com subscribe alice@example.com}

# -- Incoming: subscribe emits event ------------------------------------------

test roster-incoming-subscribe-emits {incoming subscribe emits roster <Subscribe>} \
    {*}$roster_common \
    -body {
        set _got {}
        tacky listen roster <Subscribe> -type subscribe {apply {{ev} {
            set ::_got $ev
        }}}
        $_client.conn feed [j presence -type subscribe -from bob@example.com/res]
        list [dict get $_got -jid] [dict get $_got -type]
    } -result {bob@example.com subscribe}

test roster-incoming-subscribe-repeat-said-once {the same subscribe again is the same question: one <Subscribe>, and a new one after deny or with other words} \
    {*}$roster_common \
    -body {
        set ::_got {}
        tacky listen roster <Subscribe> -type subscribe {apply {{ev} {
            lappend ::_got [dict get $ev -jid] [dict get $ev -status]
        }}}
        for {set i 0} {$i < 3} {incr i} {
            $_client.conn feed [j presence -type subscribe -from bob@example.com/res]
        }
        $_client.conn feed [j presence -type subscribe -from bob@example.com/res { j status -body "it's Bob" }]
        $_client roster deny -jid bob@example.com
        $_client.conn feed [j presence -type subscribe -from bob@example.com/res { j status -body "it's Bob" }]
        $_client.conn feed [j presence -type subscribe -from carol@example.com/res]
        set ::_got
    } -result {bob@example.com {} bob@example.com {it's Bob} bob@example.com {it's Bob} carol@example.com {}}

# S27 (the audit of 2026-10-08): the subscribes remembered for the repeat rule
# are pruned past AskedMax: entries whose window has passed go first, and a
# flood inside the window keeps only its newest half.
test roster-asked-memory-is-pruned {the remembered subscribes stay at most AskedMax, expired ones dropped first} \
    {*}$roster_common \
    -body {
        set saved $::tacky_roster::AskedMax
        set ::tacky_roster::AskedMax 8
        try {
            set asked [lindex [$_client roster info vars AskedAt] 0]
            # Three whose window has passed.
            foreach who {old1 old2 old3} {
                $_client.conn feed [j presence -type subscribe -from $who@example.com]
                set ${asked}($who@example.com) [list {{} {}} 0]
            }
            for {set i 0} {$i < 6} {incr i} {
                $_client.conn feed [j presence -type subscribe -from new$i@example.com]
            }
            set afterExpiry [lsort [array names $asked]]
            for {set i 6} {$i < 20} {incr i} {
                $_client.conn feed [j presence -type subscribe -from new$i@example.com]
            }
            list [expr {"old1@example.com" in $afterExpiry}] [llength $afterExpiry] \
                [expr {[array size $asked] <= 8}] [info exists ${asked}(new19@example.com)]
        } finally {
            set ::tacky_roster::AskedMax $saved
        }
    } -result {0 6 1 1}

# -- Incoming: subscribed emits event -----------------------------------------

test roster-incoming-subscribed-emits {incoming subscribed emits roster <Subscribe>} \
    {*}$roster_common \
    -body {
        set _got {}
        tacky listen roster <Subscribe> -type subscribed {apply {{ev} {
            set ::_got $ev
        }}}
        $_client.conn feed [j presence -type subscribed -from bob@example.com/res]
        list [dict get $_got -jid] [dict get $_got -type]
    } -result {bob@example.com subscribed}

# -- Incoming: unsubscribe emits event ----------------------------------------

test roster-incoming-unsubscribe-emits {incoming unsubscribe emits roster <Subscribe>} \
    {*}$roster_common \
    -body {
        set _got {}
        tacky listen roster <Subscribe> -type unsubscribe {apply {{ev} {
            set ::_got $ev
        }}}
        $_client.conn feed [j presence -type unsubscribe -from bob@example.com/res]
        list [dict get $_got -jid] [dict get $_got -type]
    } -result {bob@example.com unsubscribe}

# -- Incoming: unsubscribed emits event ---------------------------------------

test roster-incoming-unsubscribed-emits {incoming unsubscribed emits roster <Subscribe>} \
    {*}$roster_common \
    -body {
        set _got {}
        tacky listen roster <Subscribe> -type unsubscribed {apply {{ev} {
            set ::_got $ev
        }}}
        $_client.conn feed [j presence -type unsubscribed -from bob@example.com/res]
        list [dict get $_got -jid] [dict get $_got -type]
    } -result {bob@example.com unsubscribed}

# -- Incoming: subscription presence does not reach presencemod ----------------

test roster-subscription-not-tracked-as-availability {subscription presence is not tracked as availability} \
    {*}$roster_common \
    -body {
        $_client.conn feed [j presence -type subscribe -from bob@example.com/res]
        tacky presence is_online -acc user@example.com -jid bob@example.com
    } -result {0}

# -- XEP-0379: invitations and pre-authenticated subscription ------------------

proc roster_written_types {} {
    lmap st [$::_client.conn get_written] {
        list [dict get $st tag] [xsearch $st -get @type] [xsearch $st -get @to]
    }
}

test roster-invite-mints-a-token {invite returns an xmpp: URI carrying a token, which invites lists} \
    {*}$roster_common \
    -body {
        set uri [tacky roster invite -acc user@example.com]
        regexp {^xmpp:user@example\.com\?roster;preauth=([A-Za-z0-9_-]{20,})$} $uri -> token
        set listed [tacky roster invites -acc user@example.com]
        list [expr {[info exists token]}] [llength $listed] \
            [expr {[dict get [lindex $listed 0] token] eq $token}] [dict get [lindex $listed 0] reusable]
    } -result {1 1 1 0}

test roster-invite-tokens-do-not-come-from-rand {two tokens differ even when rand() repeats itself, because an invite token is what auto-approves a subscription} \
    {*}$roster_common \
    -body {
        rename ::tcl::mathfunc::rand ::roster_test_rand
        proc ::tcl::mathfunc::rand {} { return 0.5 }
        try {
            set a [tacky roster invite -acc user@example.com]
            set b [tacky roster invite -acc user@example.com]
        } finally {
            rename ::tcl::mathfunc::rand {}
            rename ::roster_test_rand ::tcl::mathfunc::rand
        }
        expr {$a ne $b}
    } -result 1

test roster-invited-subscribe-is-approved-without-asking {a subscribe carrying our token is approved, added and reciprocated, and the token is spent} \
    {*}$roster_common \
    -body {
        set uri [tacky roster invite -acc user@example.com]
        regexp {preauth=(.*)$} $uri -> token
        set ::ev ""
        tacky listen roster <Subscribe> {apply {{ev} { set ::ev $ev }}}
        $_client.conn clear
        $_client.conn feed [j presence -type subscribe -from bob@example.com/res {
            j nick -ns http://jabber.org/protocol/nick -body Bob
            j preauth -ns urn:xmpp:pars:0 -token $token
        }]
        update idletasks
        set types [roster_written_types]
        set item [lindex [$_client.conn get_written] 1]
        list $types [xsearch $item query item -get @name] \
            [dict get $::ev -preauth] [dict get $::ev -reason] [dict get $::ev -nick] [dict get $::ev -type] \
            [llength [tacky roster invites -acc user@example.com]]
    } -result {{{presence subscribed bob@example.com} {iq set {}} {presence subscribe bob@example.com}} Bob 1 token Bob subscribe 0}

test roster-unknown-token-is-just-a-request {a subscribe with a token we never issued is an ordinary request} \
    {*}$roster_common \
    -body {
        set ::ev ""
        tacky listen roster <Subscribe> {apply {{ev} { set ::ev $ev }}}
        $_client.conn feed [j presence -type subscribe -from eve@example.com/res {
            j status -body "Hi, it's Eve"
            j preauth -ns urn:xmpp:pars:0 -token nottheone
        }]
        update idletasks
        list [llength [$_client.conn get_written]] [dict get $::ev -preauth] [dict get $::ev -reason] \
            [dict get $::ev -status]
    } -result {0 0 {} {Hi, it's Eve}}

test roster-reusable-invite-survives-use {a reusable token stays after it is used} \
    {*}$roster_common \
    -body {
        set uri [tacky roster invite -acc user@example.com -reusable 1]
        regexp {preauth=(.*)$} $uri -> token
        $_client.conn feed [j presence -type subscribe -from bob@example.com/res {
            j preauth -ns urn:xmpp:pars:0 -token $token
        }]
        update idletasks
        set left [tacky roster invites -acc user@example.com]
        tacky roster revoke_invite -acc user@example.com -token $token
        list [llength $left] [dict get [lindex $left 0] reusable] [llength [tacky roster invites -acc user@example.com]]
    } -result {1 1 0}

test roster-accept-invite-sends-item-and-tokened-subscribe {accept_invite adds the inviter and subscribes with the token and our nick} \
    {*}$roster_common \
    -body {
        set who [tacky roster accept_invite -acc user@example.com \
            -uri "xmpp:alice@example.com?roster;preauth=T0k3n_-x;name=Alice%20A" -nick Me]
        set written [$_client.conn get_written]
        set iq [lindex $written 0]
        set pres [lindex $written 1]
        list $who [xsearch $iq query item -get @jid] [xsearch $iq query item -get @name] \
            [xsearch $pres -get @type] [xsearch $pres -get @to] \
            [xsearch $pres preauth -ns urn:xmpp:pars:0 -get @token] \
            [xsearch $pres nick -ns http://jabber.org/protocol/nick -get body]
    } -result {alice@example.com alice@example.com {Alice A} subscribe alice@example.com T0k3n_-x Me}

test roster-accept-invite-numeric-looking-name-verbatim {a name that reads as a number names the contact as written} \
    {*}$roster_common \
    -body {
        tacky roster accept_invite -acc user@example.com \
            -uri "xmpp:alice@example.com?roster;preauth=T0k3n" -name 007
        xsearch [lindex [$_client.conn get_written] 0] query item -get @name
    } -result 007

test roster-accept-invite-ibr-form-carries-the-token {the XEP-0445 ibr=y form of an invitation is accepted as any other: the subscribe carries <preauth xmlns='urn:xmpp:pars:0'/> with the token, and ibr goes nowhere} \
    {*}$roster_common \
    -body {
        set who [tacky roster accept_invite -acc user@example.com \
            -uri "xmpp:romeo@example.com?roster;preauth=Inv%2Bite;ibr=y"]
        set pres [lindex [$_client.conn get_written] 1]
        set raw [::tacky::core::xml::write $pres]
        list $who [xsearch $pres -get @type] [xsearch $pres -get @to] \
            [xsearch $pres preauth -ns urn:xmpp:pars:0 -get @token] [string match *ibr* $raw]
    } -result {romeo@example.com subscribe romeo@example.com Inv+ite 0}

test roster-accept-invite-rejects-junk {a URI that names no account is an error} \
    {*}$roster_common \
    -body {
        list [catch {tacky roster accept_invite -acc user@example.com -uri "https://example.com/x"} e1] \
             [catch {tacky roster accept_invite -acc user@example.com -uri "xmpp:example.com?roster"} e2]
    } -result {1 1}

test roster-subscribe-carries-nick-and-status {subscribe -nick -status puts both on the stanza} \
    {*}$roster_common \
    -body {
        tacky roster subscribe -acc user@example.com -jid alice@example.com -nick Me -status "It's me"
        set pres [lindex [$_client.conn get_written] end]
        list [xsearch $pres status -get body] [xsearch $pres nick -ns http://jabber.org/protocol/nick -get body] \
             [llength [xsearch $pres preauth]]
    } -result {{It's me} Me 0}

test roster-subscribe-carries-our-own-nick-by-default {XEP-0172 §4.1: with no -nick, a subscribe (subscribe, add, approve's ask back) carries our published nick; a -nick given still wins} \
    {*}$roster_common \
    -body {
        $_client nick Remember user@example.com Juliet
        tacky roster subscribe -acc user@example.com -jid alice@example.com
        set a [lindex [$_client.conn get_written] end]
        tacky roster add -acc user@example.com -jid bob@example.com -name Bob
        set b [lindex [$_client.conn get_written] end]
        $_client.conn feed [j presence -type subscribe -from carol@example.com/res]
        $_client.conn clear
        tacky roster approve -acc user@example.com -jid carol@example.com
        set c [lindex [$_client.conn get_written] end]
        tacky roster subscribe -acc user@example.com -jid dave@example.com -nick Jules
        set d [lindex [$_client.conn get_written] end]
        lmap p [list $a $b $c $d] {
            list [xsearch $p -get @type] [xsearch $p -get @to] \
                [xsearch $p nick -ns http://jabber.org/protocol/nick -get body]
        }
    } -result {{subscribe alice@example.com Juliet} {subscribe bob@example.com Juliet} {subscribe carol@example.com Juliet} {subscribe dave@example.com Jules}}

test roster-subscribe-nick-falls-back-to-the-vcard-and-is-left-out-without-one {with no published nick our vCard's NICKNAME is the subscribe's nick; with neither the subscribe has no <nick/>} \
    {*}$roster_common \
    -body {
        tacky roster subscribe -acc user@example.com -jid alice@example.com
        set none [lindex [$_client.conn get_written] end]
        set [$_client vcard info vars CachedVCard] [j vCard -ns vcard-temp { j NICKNAME -body Jules }]
        tacky roster subscribe -acc user@example.com -jid bob@example.com
        set vc [lindex [$_client.conn get_written] end]
        list [llength [xsearch $none nick]] \
            [xsearch $vc nick -ns http://jabber.org/protocol/nick -get body]
    } -result {0 Jules}

# -- RFC 3986 / RFC 5122: the URI is decoded strictly, never evaluated ---------

test roster-uri-decode-is-strict-percent-decoding {%XX is its byte and the bytes are UTF-8; + and backslashes are themselves} -body {
    list [::tacky::UriDecode caf%C3%A9] [::tacky::UriDecode a+b] \
        [::tacky::UriDecode {a\x41\n[exit]$x}] [::tacky::UriDecode %25%2B%3D]
} -result [list café a+b {a\x41\n[exit]$x} %+=]

test roster-uri-decode-refuses-malformed-percent {a % without two hex digits, or bytes that are not UTF-8, is an error, not a guess} -body {
    lmap s {%zz abc% %4 %FF %C3} {
        list [catch {::tacky::UriDecode $s} m] $m
    }
} -result {{1 {malformed percent-encoding in "%zz"}} {1 {malformed percent-encoding in "abc%"}} {1 {malformed percent-encoding in "%4"}} {1 {percent-encoding in "%FF" is not UTF-8}} {1 {percent-encoding in "%C3" is not UTF-8}}}

test roster-xmpp-uri-parts {an xmpp: URI splits into authority, path, query type, pairs at their first = and the fragment} -body {
    ::tacky::XmppUri {XMPP://me@example.com/bob%40example.org?roster;preauth=YWJj+/==;name=Bob%20B;flag#frag%21}
} -result {authority me@example.com jid bob@example.org action roster params {preauth YWJj+/== name {Bob B} flag {}} fragment frag!}

test roster-accept-invite-keeps-an-unescaped-equals-sign {a token's unescaped base64 = and + reach the subscribe as they were} \
    {*}$roster_common \
    -body {
        tacky roster accept_invite -acc user@example.com -uri "xmpp:alice@example.com?roster;preauth=ab+c/d==#x"
        set pres [lindex [$_client.conn get_written] 1]
        xsearch $pres preauth -ns urn:xmpp:pars:0 -get @token
    } -result {ab+c/d==}

test roster-accept-invite-refuses-other-query-types {a URI whose query type is not roster is no invitation, and nothing is sent} \
    {*}$roster_common \
    -body {
        list [catch {tacky roster accept_invite -acc user@example.com -uri "xmpp:alice@example.com?message;body=hi"} m] $m \
            [catch {tacky roster accept_invite -acc user@example.com -uri "xmpp:alice@example.com?roster;preauth=%zz"} m2] \
            [llength [$_client.conn get_written]]
    } -result {1 {not a roster invitation (query type is "message", not roster)} 1 0}

test roster-accept-invite-authority-form {xmpp://account/jid?roster... names the inviter in its path} \
    {*}$roster_common \
    -body {
        tacky roster accept_invite -acc user@example.com -uri "xmpp://user@example.com/Alice@Example.COM?roster;preauth=T"
    } -result alice@example.com

# -- XEP-0379: tokens expire, and the invitee approves the inviter back -----------

test roster-invite-carries-an-expiry {an invitation expires after -ttl, 7 days by default, never with 0} \
    {*}$roster_common \
    -body {
        set now [clock seconds]
        tacky roster invite -acc user@example.com
        tacky roster invite -acc user@example.com -ttl 0 -reusable 1
        set e [lmap i [tacky roster invites -acc user@example.com] { dict get $i expires }]
        list [expr {abs([lindex $e 0] - ($now + 604800)) < 5}] [lindex $e 1]
    } -result {1 0}

test roster-expired-token-is-just-a-request {a subscribe carrying a token past its expiry is an ordinary request, and the token is gone} \
    {*}$roster_common \
    -body {
        $_client roster SaveInvites [dict create OldTok [dict create reusable 0 expires [expr {[clock seconds] - 1}]]]
        set ::ev ""
        tacky listen roster <Subscribe> {apply {{ev} { set ::ev $ev }}}
        $_client.conn feed [j presence -type subscribe -from bob@example.com/res {
            j preauth -ns urn:xmpp:pars:0 -token OldTok
        }]
        update idletasks
        list [dict get $::ev -preauth] [llength [$_client.conn get_written]] \
            [llength [tacky roster invites -acc user@example.com]]
    } -result {0 0 0}

test roster-older-invite-store-still-reads {a token stored the old way (token -> reusable flag) is still ours, with no expiry} \
    {*}$roster_common \
    -body {
        $_client roster SaveInvites {OldStyle 1}
        tacky roster invites -acc user@example.com
    } -result {{token OldStyle reusable 1 expires 0}}

test roster-idn-contact-stored-by-alpha1-is-still-found \
    {a contact stored under its xn-- domain, as 0.9.9-alpha1 kept it, is still found by that JID} \
    {*}$roster_common \
    -body {
        [$_client roster S] commit [list [::tacky::core::storage::op_roster_put \
            [$_client roster A] user@xn--mnchen-3ya.de -name "" \
            -subscription both -ask "" -groups {} -approved 0]]
        list [tacky roster subscription -acc user@example.com -jid user@xn--mnchen-3ya.de] \
            [tacky roster subscription -acc user@example.com -jid User@XN--MNCHEN-3YA.DE]
    } -result {both both}

test roster-accept-invite-sends-no-pre-approval {with pre-approval offered, accepting an invitation still sends no subscribed ahead: the inviter's subscribe back is approved when it comes} \
    {*}$roster_common \
    -body {
        $_client.conn set_features {urn:xmpp:features:pre-approval}
        tacky roster accept_invite -acc user@example.com -uri "xmpp:alice@example.com?roster;preauth=T"
        roster_written_types
    } -result {{iq set {}} {presence subscribe alice@example.com}}

test roster-accept-invite-approves-the-inviters-request {without pre-approval, the inviter's subscribe back is approved on arrival, once, and a stranger's is not} \
    {*}$roster_common \
    -body {
        tacky roster accept_invite -acc user@example.com -uri "xmpp:alice@example.com?roster;preauth=T"
        set ::evs {}
        tacky listen roster <Subscribe> {apply {{ev} {
            lappend ::evs [list [dict get $ev -jid] [dict get $ev -preauth] [dict get $ev -reason]]
        }}}
        $_client.conn clear
        $_client.conn feed [j presence -type subscribe -from eve@example.com/x]
        $_client.conn feed [j presence -type subscribe -from alice@example.com/phone]
        $_client.conn feed [j presence -type subscribe -from alice@example.com/phone]
        update idletasks
        list [roster_written_types] $::evs
    } -result {{{presence subscribed alice@example.com}} {{eve@example.com 0 {}} {alice@example.com 1 expected} {alice@example.com 0 {}}}}

# -- XEP-0100: a subscribed transport's users ---------------------------------
#
# A gateway asks for its users' presence (a server storing its pushed
# contacts at none, with no pre-approval, leaves it to them): a subscribe
# from a user of a gateway in the roster at to or both is approved here,
# asked back when we have not asked already, and told with -preauth 1.

# The disco#info questions a transport user's subscribe asks of its
# domain (roster IfGateway), answered: a domain in $gateways says it is a
# gateway (XEP-0100), any other a plain server. Answered until none is
# left, since an answer can lead to the next.
proc roster_answer_disco {gateways} {
    set answered {}
    while 1 {
        set more 0
        foreach st [$::_client.conn get_written] {
            if {[dict get $st tag] ne "iq" || [xsearch $st query -ns http://jabber.org/protocol/disco#info -get tag] eq ""} continue
            set id [xsearch $st -get @id]
            if {$id in $answered} continue
            lappend answered $id
            set to [xsearch $st -get @to]
            set cat [expr {$to in $gateways ? "gateway" : "server"}]
            set typ [expr {$to in $gateways ? "telegram" : "im"}]
            $::_client.conn feed [j iq -type result -id $id -from $to {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category $cat -type $typ
                }
            }]
            update idletasks
            set more 1
        }
        if {!$more} break
    }
}

# What went out but the disco questions: the presences.
proc roster_written_presences {} {
    lmap st [lsearch -all -inline -index 1 [lmap st [$::_client.conn get_written] {
        list $st [dict get $st tag]
    }] presence] {
        set st [lindex $st 0]
        list [dict get $st tag] [xsearch $st -get @type] [xsearch $st -get @to]
    }
}

proc roster_tr_listen {} {
    set ::evs {}
    tacky listen roster <Subscribe> {apply {{ev} {
        lappend ::evs [list [dict get $ev -jid] [dict get $ev -type] [dict get $ev -preauth]]
    }}}
}

test roster-transport-user-subscribe-is-approved-and-asked-back \
    {a subscribe from a user of a gateway at both or to is approved and reciprocated, whether the user is a roster item at none or absent} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        $::_client roster StoreItem [j item -jid tr.example.org -subscription to]
        $::_client roster StoreItem [j item -jid 111@gw.example.org -subscription none]
        roster_tr_listen
        set ::reasons {}
        tacky listen roster <Subscribe> {apply {{ev} { lappend ::reasons [dict get $ev -reason] }}}
        $_client.conn clear
        $_client.conn feed [j presence -type subscribe -from 111@gw.example.org]
        $_client.conn feed [j presence -type subscribe -from 222@gw.example.org/bridge]
        $_client.conn feed [j presence -type subscribe -from 333@tr.example.org]
        update idletasks
        roster_answer_disco {gw.example.org tr.example.org}
        list [roster_written_presences] $::evs $::reasons
    } -result {{{presence subscribed 111@gw.example.org} {presence subscribe 111@gw.example.org} {presence subscribed 222@gw.example.org} {presence subscribe 222@gw.example.org} {presence subscribed 333@tr.example.org} {presence subscribe 333@tr.example.org}} {{111@gw.example.org subscribe 1} {222@gw.example.org subscribe 1} {333@tr.example.org subscribe 1}} {transport transport transport}}

test roster-transport-user-already-asked-is-not-asked-again \
    {a user we are subscribed to, or have a request out to, is only approved} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        $::_client roster StoreItem [j item -jid 1@gw.example.org -subscription to]
        $::_client roster StoreItem [j item -jid 2@gw.example.org -subscription none -ask subscribe]
        $::_client roster StoreItem [j item -jid 3@gw.example.org -subscription from]
        roster_tr_listen
        $_client.conn clear
        foreach u {1 2 3} { $_client.conn feed [j presence -type subscribe -from $u@gw.example.org] }
        update idletasks
        roster_answer_disco {gw.example.org}
        list [roster_written_presences] [lmap e $::evs { lindex $e 2 }]
    } -result {{{presence subscribed 1@gw.example.org} {presence subscribed 2@gw.example.org} {presence subscribed 3@gw.example.org} {presence subscribe 3@gw.example.org}} {1 1 1}}

test roster-transport-not-subscribed-is-a-request \
    {a gateway at from or none, a domain not in the roster, and the gateway itself leave the subscribe a question for the host} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid from.example.org -subscription from]
        $::_client roster StoreItem [j item -jid none.example.org -subscription none]
        roster_tr_listen
        $_client.conn clear
        $_client.conn feed [j presence -type subscribe -from 1@from.example.org]
        $_client.conn feed [j presence -type subscribe -from 2@none.example.org]
        $_client.conn feed [j presence -type subscribe -from 3@elsewhere.example.org]
        $_client.conn feed [j presence -type subscribe -from from.example.org]
        update idletasks
        list [llength [$_client.conn get_written]] $::evs
    } -result {0 {{1@from.example.org subscribe 0} {2@none.example.org subscribe 0} {3@elsewhere.example.org subscribe 0} {from.example.org subscribe 0}}}

test roster-transport-user-blocked-is-not-approved \
    {a transport's user the account blocks -- by bare JID or the gateway's domain -- is never approved here} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        $::_client roster StoreItem [j item -jid gw2.example.org -subscription both]
        $_client.conn feed [j iq -type set -id b1 {
            j block -ns urn:xmpp:blocking {
                j item -jid 9@gw.example.org
                j item -jid gw2.example.org
            }
        }]
        update idletasks
        roster_tr_listen
        $_client.conn clear
        $_client.conn feed [j presence -type subscribe -from 9@gw.example.org/x]
        $_client.conn feed [j presence -type subscribe -from 5@gw2.example.org]
        $_client.conn feed [j presence -type subscribe -from 8@gw.example.org]
        update idletasks
        roster_answer_disco {gw.example.org gw2.example.org}
        list [roster_written_presences] $::evs
    } -result {{{presence subscribed 8@gw.example.org} {presence subscribe 8@gw.example.org}} {{9@gw.example.org subscribe 0} {5@gw2.example.org subscribe 0} {8@gw.example.org subscribe 1}}}

test roster-transport-user-of-a-plain-server-is-a-request \
    {a subscribed domain that is no gateway (no disco identity of category gateway), or that does not answer, vouches for nobody: its users' subscribes are questions} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid plain.example.org -subscription both]
        $::_client roster StoreItem [j item -jid silent.example.org -subscription both]
        roster_tr_listen
        $_client.conn clear
        $_client.conn feed [j presence -type subscribe -from 1@plain.example.org]
        update idletasks
        roster_answer_disco {}
        $_client.conn feed [j presence -type subscribe -from 2@silent.example.org]
        update idletasks
        set iq [lindex [lsearch -all -inline -index 0 [roster_written_types] iq] end]
        # silent.example.org answers with an error.
        foreach st [$::_client.conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq "silent.example.org"} {
                $::_client.conn feed [j iq -type error -id [xsearch $st -get @id] -from silent.example.org {
                    j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
        }
        update idletasks
        list [roster_written_presences] $::evs
    } -result {{} {{1@plain.example.org subscribe 0} {2@silent.example.org subscribe 0}}}

test roster-transport-user-other-types-unchanged \
    {subscribed, unsubscribe and unsubscribed from a transport's user are told as before, and nothing is sent} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        roster_tr_listen
        $_client.conn clear
        foreach t {subscribed unsubscribe unsubscribed} {
            $_client.conn feed [j presence -type $t -from 4@gw.example.org]
        }
        update idletasks
        list [llength [$_client.conn get_written]] $::evs
    } -result {0 {{4@gw.example.org subscribed 0} {4@gw.example.org unsubscribe 0} {4@gw.example.org unsubscribed 0}}}

test roster-transport-user-helper {transportUser reads the gateway's subscription at the moment and wants a node} \
    {*}$roster_common \
    -body {
        set out {}
        foreach sub {none to both from} {
            $::_client roster StoreItem [j item -jid gw.example.org -subscription $sub]
            lappend out [$::_client roster transportUser 7@gw.example.org]
        }
        lappend out [$::_client roster transportUser gw.example.org]
    } -result {0 1 1 0 0}

# -- One action on each side (since 1.2.22, the user's report of 2026-11-18) ---
#
# Adding a contact asks for their presence and, where the server holds
# pre-approvals, approves theirs ahead; accepting a request also asks back;
# a request back from someone we asked first is answered without a question.

test roster-approve-asks-back {accepting a request also asks for their presence when we neither see them nor asked} \
    {*}$roster_common \
    -body {
        tacky roster approve -acc user@example.com -jid alice@example.com
        roster_written_types
    } -result {{presence subscribed alice@example.com} {presence subscribe alice@example.com}}

test roster-approve-reciprocate-0-only-grants {approve -reciprocate 0 lets them see us and asks nothing} \
    {*}$roster_common \
    -body {
        tacky roster approve -acc user@example.com -jid alice@example.com -reciprocate 0
        roster_written_types
    } -result {{presence subscribed alice@example.com}}

test roster-approve-does-not-ask-twice {approve asks nothing back of a contact we see or asked already} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid to@example.com -subscription to]
        $::_client roster StoreItem [j item -jid asked@example.com -subscription none -ask subscribe]
        $::_client roster StoreItem [j item -jid none@example.com -subscription none]
        foreach u {to asked none} { tacky roster approve -acc user@example.com -jid $u@example.com }
        roster_written_types
    } -result {{presence subscribed to@example.com} {presence subscribed asked@example.com} {presence subscribed none@example.com} {presence subscribe none@example.com}}

test roster-add-preapproves-where-offered {with urn:xmpp:features:pre-approval, add sends the item, a pre-approving subscribed, and the subscribe} \
    {*}$roster_common \
    -body {
        $_client.conn set_features {urn:xmpp:features:pre-approval}
        tacky roster add -acc user@example.com -jid alice@example.com -name Alice
        roster_written_types
    } -result {{iq set {}} {presence subscribed alice@example.com} {presence subscribe alice@example.com}}

test roster-add-no-preapproval-unoffered {without the stream feature add sends no subscribed ahead (RFC 6121 3.4.1)} \
    {*}$roster_common \
    -body {
        tacky roster add -acc user@example.com -jid alice@example.com
        roster_written_types
    } -result {{iq set {}} {presence subscribe alice@example.com}}

test roster-add-no-preapproval-for-services-and-granted {no pre-approval for a gateway's domain, a transport's user, or one at from or already approved} \
    {*}$roster_common \
    -body {
        $_client.conn set_features {urn:xmpp:features:pre-approval}
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        $::_client roster StoreItem [j item -jid from@example.com -subscription from]
        $::_client roster StoreItem [j item -jid appr@example.com -subscription none -approved true]
        $_client.conn clear
        foreach jid {gw2.example.org 5@gw.example.org from@example.com appr@example.com} {
            tacky roster add -acc user@example.com -jid $jid
        }
        lsearch -all -inline -index 1 [roster_written_types] subscribed
    } -result {}

test roster-asked-back-is-answered {a subscribe from someone we see, asked first or pre-approved is approved without a question, told with preauth 1 reason asked} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid to@example.com -subscription to]
        $::_client roster StoreItem [j item -jid asked@example.com -subscription none -ask subscribe]
        $::_client roster StoreItem [j item -jid appr@example.com -subscription none -approved true]
        set ::evs {}
        tacky listen roster <Subscribe> {apply {{ev} {
            lappend ::evs [list [dict get $ev -jid] [dict get $ev -preauth] [dict get $ev -reason]]
        }}}
        $_client.conn clear
        foreach u {to asked appr} { $_client.conn feed [j presence -type subscribe -from $u@example.com/x] }
        update idletasks
        list [roster_written_types] $::evs
    } -result {{{presence subscribed to@example.com} {presence subscribed asked@example.com} {presence subscribed appr@example.com}} {{to@example.com 1 asked} {asked@example.com 1 asked} {appr@example.com 1 asked}}}

test roster-asked-back-never-a-stranger-or-blocked {a stranger, an item at none or from, and a blocked contact we asked stay a question} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid none@example.com -subscription none]
        $::_client roster StoreItem [j item -jid from@example.com -subscription from]
        $::_client roster StoreItem [j item -jid blk@example.com -subscription to]
        $_client.conn feed [j iq -type set -id b1 {
            j block -ns urn:xmpp:blocking { j item -jid blk@example.com }
        }]
        update idletasks
        set ::evs {}
        tacky listen roster <Subscribe> {apply {{ev} {
            lappend ::evs [list [dict get $ev -jid] [dict get $ev -preauth]]
        }}}
        $_client.conn clear
        foreach u {eve none from blk} { $_client.conn feed [j presence -type subscribe -from $u@example.com/x] }
        update idletasks
        list [llength [lsearch -all -index 0 [roster_written_types] presence]] $::evs
    } -result {0 {{eve@example.com 0} {none@example.com 0} {from@example.com 0} {blk@example.com 0}}}

# -- Subscription notices (since 1.2.22, the user's ruling of 2026-11-18) -----
#
# A contact request and its answer are rows of the chat (notices), which
# date and preview it, so the chat stays in the list once answered.

proc roster_notices {jid} {
    set out {}
    foreach m [dict get [$::_client message messagestore get latest $jid] messages] {
        set c [dict get $m content]
        if {[string match subscription_* [dict get $c type]]} {
            lappend out [list [dict get $c type] [dict get $c body]]
        }
    }
    return $out
}

test roster-room-subscribe-is-no-request {a subscribe from a MUX room or channel we learnt is approved unasked, one from a room we are in left unanswered; neither is a contact request nor a notice, a stranger still is (lane SR)} \
    {*}$roster_common \
    -body {
        $::_client mux KeepChannel room@mux.example.com [dict create room room@mux.example.com kind text]
        $::_client mux KeepChannel room.dev@mux.example.com [dict create room room@mux.example.com kind text]
        set [$::_client.muc.stay info vars Stays](plain@conf.example.com) {}
        set ::evs {}
        tacky listen roster <Subscribe> {apply {{ev} {
            lappend ::evs [list [dict get $ev -jid] [dict get $ev -preauth] [dict get $ev -reason]]
        }}}
        $_client.conn clear
        foreach f {room@mux.example.com room.dev@mux.example.com/x plain@conf.example.com eve@example.com} {
            $_client.conn feed [j presence -type subscribe -from $f]
        }
        update idletasks
        list [roster_written_types] $::evs [roster_notices room@mux.example.com] [roster_notices plain@conf.example.com] \
            [llength [roster_notices eve@example.com]]
    } -result {{{presence subscribed room@mux.example.com} {presence subscribed room.dev@mux.example.com}} {{room@mux.example.com 1 room} {room.dev@mux.example.com 1 room} {plain@conf.example.com 1 room} {eve@example.com 0 {}}} {} {} 1}

test roster-request-is-a-notice-row {a request asked of the host is a row of the chat, with its line; the server's repeat at a login is not a second; accepting adds "Contact request accepted"} \
    {*}$roster_common \
    -body {
        $_client.conn feed [j presence -type subscribe -from bob@example.com/res { j status -body "it's Bob" }]
        # The server repeats the open request at the next login, past the
        # repeat window: the row stays one.
        array unset [$::_client roster info vars AskedAt]
        $_client.conn feed [j presence -type subscribe -from bob@example.com/res { j status -body "it's Bob" }]
        set before [roster_notices bob@example.com]
        tacky roster approve -acc user@example.com -jid bob@example.com
        list $before [roster_notices bob@example.com] \
            [dict get [$::_client chatlist EntryFor bob@example.com] last_message content type]
    } -result {{{subscription_request {Subscription request: it's Bob}}} {{subscription_request {Subscription request: it's Bob}} {subscription_approved {Contact request accepted}}} subscription_approved}

test roster-a-request-repeated-is-said-once-a-minute {the same request again within SubscribeRepeatMs is not told again; with another word it is, past the window it is, and after our answer it is} \
    {*}$roster_common \
    -body {
        set ::told 0
        tacky listen roster <Subscribe> {apply {{ev} { incr ::told }}}
        set ask {{text} { $::_client conn feed [j presence -type subscribe -from bob@example.com { j status -body $text }]; return $::told }}
        set at [$::_client roster info vars AskedAt]
        set out {}
        foreach {what text} {first hi again hi other hello again hello later hello} {
            if {$what eq "later"} { lset ${at}(bob@example.com) 1 [expr {[lindex [set ${at}(bob@example.com)] 1] - $::tacky_roster::SubscribeRepeatMs}] }
            lappend out [apply $ask $text]
        }
        # They answered one of ours: what they ask now is a question anew.
        $::_client conn feed [j presence -type unsubscribed -from bob@example.com]
        set before $::told
        lappend out [expr {[apply $ask hello] - $before}]
    } -result {1 1 2 2 3 1}

test roster-accepted-notice-once {their subscribed to our request is "Added to contacts", once; not after we accepted theirs; not for a stranger or a gateway's user} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid alice@example.com -subscription none -ask subscribe]
        $::_client roster StoreItem [j item -jid gw.example.org -subscription both]
        $_client.conn feed [j presence -type subscribed -from alice@example.com]
        $_client.conn feed [j presence -type subscribed -from alice@example.com]
        $_client.conn feed [j presence -type subscribed -from eve@example.com]
        $_client.conn feed [j presence -type subscribed -from 5@gw.example.org]
        # Bob asked, we accepted: his subscribed back says nothing more.
        $_client.conn feed [j presence -type subscribe -from bob@example.com]
        tacky roster approve -acc user@example.com -jid bob@example.com
        $::_client roster StoreItem [j item -jid bob@example.com -subscription from -ask subscribe]
        $_client.conn feed [j presence -type subscribed -from bob@example.com]
        list [roster_notices alice@example.com] [roster_notices eve@example.com] \
            [roster_notices 5@gw.example.org] [lmap n [roster_notices bob@example.com] { lindex $n 0 }]
    } -result {{{subscription_accepted {Added to contacts}}} {} {} {subscription_request subscription_approved}}

test roster-no-notice-for-unasked-or-one-way {a request answered unasked leaves no row; a grant with no request waiting says nothing} \
    {*}$roster_common \
    -body {
        $::_client roster StoreItem [j item -jid to@example.com -subscription to]
        $_client.conn feed [j presence -type subscribe -from to@example.com]
        tacky roster approve -acc user@example.com -jid carol@example.com -reciprocate 0
        list [roster_notices to@example.com] [roster_notices carol@example.com]
    } -result {{} {}}
