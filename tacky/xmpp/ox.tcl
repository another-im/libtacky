# tacky::xmpp::ox -- the two OpenPGP forms of XMPP clients, with
# no XMPP session, no client and no store: XEP-0374 (OpenPGP for XMPP
# Instant Messaging, Gajim and Profanity) and XEP-0027 (the older "Current
# Jabber OpenPGP Usage", Dino). Keys and bytes in, nodes and dicts out: the
# client's ox module calls it with the account's key, a gateway with
# the key it holds.
# Keys are binary transferable OpenPGP keys (tacky::openpgp's).
#
# XEP-0374:
#   ox::signcrypt TOS PAYLOAD KEYS SECRET ?DIGESTVAR?
#       -> the <openpgp xmlns='urn:xmpp:openpgp:0'/> node of a <signcrypt/>
#          naming the bare JIDs TOS, with <time/> now and an <rpad/>, its
#          <payload/> the nodes PAYLOAD (an element of no namespace is
#          jabber:client's), encrypted to KEYS (the sender's own included
#          by the caller) and signed with SECRET; SEIPDv1 (-format v1),
#          since the other XEP-0374 clients are GnuPG's and read no SEIPDv2;
#          DIGESTVAR is set to what `digest` below will be
#   ox::opencrypt EL SECRET VERIFY ?AT?
#       -> {to {JID ...} time T payload {NODE ...} signer FPR digest D}: EL (an
#          <openpgp/> node) opened with SECRET, the signature checked against
#          the keys VERIFY (signer "" when none of them verified it), the
#          <time/> within TIME_WINDOW of AT (unix seconds, "" for now), the
#          payload's children but those of UNSAFE_NS, jabber:client's in
#          the stanza's namespace (""). D, 32 hex digits, is of the text that
#          was signed: the same for one envelope however it is written or
#          encrypted anew. Errors {OX MALFORMED} (not base64,
#          no <signcrypt/>, no <to/>, no <time/>, no <payload/>), {OX
#          DECRYPT}, {OX STALE} (the time out of the window)
#   ox::payload BODY ?URL?         -> the payload of a chat message: <body/>,
#          and a jabber:x:oob <x/> with URL (a file, as Gajim and Dino send
#          one: the url as the body when BODY is "")
#   ox::content PAYLOAD            -> {text T urls {URL ...}}: what an opened
#          payload says (the body; a body that is a file's url is no text)
#   ox::stamp ?UNIX?               -> a XEP-0082 DateTime, UTC
#   ox::scantime S                 -> unix seconds of a XEP-0082 DateTime
#          (offset and fraction allowed), "" when it does not parse
#
# XEP-0027:
#   ox::legacy_encrypt TEXT KEYS SECRET
#       -> the <x xmlns='jabber:x:encrypted'/> node: TEXT encrypted to KEYS,
#          signed with SECRET (SEIPDv1), ASCII armor without its header and
#          footer lines
#   ox::legacy_decrypt EL SECRET   -> {text T urls {URL ...}}: EL opened;
#          a text that is only the https url of a <name>.pgp is Dino's file
#          (urls, text ""). Error {OX DECRYPT}. XEP-0027 signs nothing a
#          client checks (Dino does not), so no signer is read.
#   ox::file_encrypt DATA KEYS SECRET -> the OpenPGP message of a file as
#          Dino sends one in such a chat (uploaded as <name>.pgp)
#   ox::file_decrypt DATA SECRET   -> the file's bytes; error {OX DECRYPT}
#   ox::legacy_body ARMOR / ox::legacy_armor BODY  the armor and the
#          element's text, both ways
#
# Variables: NS, NS_LEGACY, TIME_WINDOW, SIGNCRYPT_MAX, UNSAFE_NS,
# FALLBACK_BODY (the notice body beside either form).

package require tacky::xmpp
package require tacky::core
package require tacky::crypto
package require tacky::openpgp

namespace eval ::tacky::xmpp::ox {
    variable NS urn:xmpp:openpgp:0
    variable NS_LEGACY jabber:x:encrypted
    # XEP-0374: a <time/> further than this from now (or from the
    # archive's stamp) is refused, a replay's defence (seconds).
    variable TIME_WINDOW 86400
    # The largest signcrypt (or XEP-0027 text) opened.
    variable SIGNCRYPT_MAX 1048576
    variable FALLBACK_BODY "Encrypted message (OpenPGP)"
    # Payload children never taken from inside an <openpgp/>.
    variable UNSAFE_NS {urn:xmpp:openpgp:0 https://ns.another.im/mail/0 urn:xmpp:delay urn:xmpp:sid:0
        urn:xmpp:carbons:2 urn:xmpp:forward:0 urn:xmpp:mam:2 eu.siacs.conversations.axolotl
        urn:xmpp:omemo:2 urn:xmpp:eme:0 urn:xmpp:hints http://jabber.org/protocol/muc#user
        https://ns.another.im/hints/0 https://ns.another.im/silent/0 urn:xmpp:occupant-id:0
        http://jabber.org/protocol/address}
}

proc ::tacky::xmpp::ox::Fail {name text} {
    return -code error -errorcode [list OX $name] $text
}

proc ::tacky::xmpp::ox::stamp {{t ""}} {
    if {$t eq ""} { set t [tacky::clock seconds] }
    clock format $t -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC
}

proc ::tacky::xmpp::ox::scantime {s} {
    if {[catch {clock scan $s -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC} t]
            && [catch {clock scan [regsub {\.[0-9]+} $s ""] -format "%Y-%m-%dT%H:%M:%S%z"} t]
            && [catch {clock scan [regsub {\.[0-9]+} [regsub {([+-][0-9]{2}):([0-9]{2})$} $s {\1\2}] ""] \
                    -format "%Y-%m-%dT%H:%M:%S%z"} t]} {
        return ""
    }
    return $t
}

# XEP-0374 3.1: random padding, letters and digits, 0 to 200 of them.
proc ::tacky::xmpp::ox::Rpad {} {
    binary scan [::tacky::crypto::random 1] cu n
    set n [expr {$n % 201}]
    # A draw of 0 is no padding (tacky::crypto::random takes 1 byte at least).
    if {$n == 0} { return "" }
    set out ""
    set a ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789
    foreach b [split [::tacky::crypto::random $n] ""] {
        binary scan $b cu v
        append out [string index $a [expr {$v % 62}]]
    }
    return $out
}

# The <signcrypt/> naming TOS around PAYLOAD (nodes), as XML text: what is
# signed and encrypted. An element of no namespace is jabber:client's
# (XEP-0374 3.1's <body xmlns='jabber:client'/>).
proc ::tacky::xmpp::ox::SigncryptXml {tos payload} {
    set kids {}
    foreach n $payload {
        if {[dict getdef $n ns ""] eq ""} { dict set n ns jabber:client }
        lappend kids $n
    }
    ::tacky::core::xml::write [j signcrypt -ns $::tacky::xmpp::ox::NS {
        foreach t $tos { j to -jid $t }
        j time -stamp [::tacky::xmpp::ox::stamp]
        j rpad -body [::tacky::xmpp::ox::Rpad]
        j payload { foreach n $kids { j #as-is $n } }
    }]
}

proc ::tacky::xmpp::ox::Digest {bytes} {
    string range [binary encode hex [::tacky::crypto::digest sha-256 $bytes]] 0 31
}

proc ::tacky::xmpp::ox::signcrypt {tos payload keys secret {digestVar ""}} {
    set plain [encoding convertto utf-8 [SigncryptXml $tos $payload]]
    if {$digestVar ne ""} {
        upvar 1 $digestVar digest
        set digest [Digest $plain]
    }
    set ct [::tacky::openpgp encrypt $plain \
        -to $keys -sign $secret -format v1]
    j openpgp -ns $::tacky::xmpp::ox::NS -body [binary encode base64 $ct]
}

proc ::tacky::xmpp::ox::opencrypt {el secret verify {at ""}} {
    variable NS
    variable SIGNCRYPT_MAX
    variable TIME_WINDOW
    variable UNSAFE_NS
    # What is sealed is at most SIGNCRYPT_MAX: the rest is not looked at.
    if {[string length [dict get $el body]] > 2 * $SIGNCRYPT_MAX} { Fail MALFORMED "the message is too large" }
    if {[catch {binary decode base64 -strict [regsub -all {\s} [dict get $el body] ""]} ct] || $ct eq ""} {
        Fail MALFORMED "the <openpgp/> is not base64"
    }
    if {[catch {::tacky::openpgp decrypt $ct -key $secret -max $SIGNCRYPT_MAX -verify $verify} d]} {
        Fail DECRYPT "the message could not be decrypted"
    }
    set signer ""
    if {[dict get $d valid]} {
        set by [string toupper [dict get $d signed_by]]
        foreach k $verify {
            if {![catch {::tacky::openpgp fingerprint $k} f] && [string toupper $f] eq $by} {
                set signer $by
            }
        }
    }
    if {[catch {encoding convertfrom -profile strict utf-8 [dict get $d plain]} xml]
            || [catch {::tacky::core::xml::parse $xml} sc]
            || [dict get $sc tag] ne "signcrypt" || [dict getdef $sc ns ""] ne $NS} {
        Fail MALFORMED "no <signcrypt/> inside"
    }
    set tos {}
    foreach t [xsearch $sc to -gather node] {
        if {[catch {jid norm [jid bare [xsearch $t -get @jid]]} b] || $b eq ""} {
            Fail MALFORMED "a <to/> that is no JID"
        }
        lappend tos $b
    }
    if {![llength $tos]} { Fail MALFORMED "no <to/>" }
    set time [scantime [xsearch $sc time -get @stamp]]
    if {$time eq ""} { Fail MALFORMED "no <time/>" }
    if {$at eq ""} { set at [tacky::clock seconds] }
    if {abs($time - $at) > $TIME_WINDOW} {
        Fail STALE "the message's time is not its stanza's"
    }
    set payload {}
    set pl [lindex [xsearch $sc payload] 0]
    if {$pl eq ""} { Fail MALFORMED "no <payload/>" }
    foreach n [dict get $pl children] {
        set ns [dict getdef $n ns ""]
        if {$ns in $UNSAFE_NS} continue
        # An element written without a namespace inherits the signcrypt's;
        # jabber:client's is the stanza's own.
        if {$ns eq "jabber:client"} { set n [Plain $n] }
        lappend payload $n
    }
    dict create to $tos time $time payload $payload signer $signer digest [Digest [dict get $d plain]]
}

# A node of the payload in the stanza's namespace ("" as a stanza's children
# are), with its children of that namespace likewise.
proc ::tacky::xmpp::ox::Plain {n} {
    set ns [dict getdef $n ns ""]
    dict set n ns ""
    dict set n children [lmap c [dict get $n children] {
        if {[dict getdef $c ns ""] eq $ns} { Plain $c } else { set c }
    }]
    return $n
}

proc ::tacky::xmpp::ox::payload {body {url ""}} {
    set out [list [j body -body [if {$url ne "" && $body eq ""} {set url} else {set body}]]]
    if {$url ne ""} { lappend out [j x -ns jabber:x:oob { j url -body $url }] }
    return $out
}

proc ::tacky::xmpp::ox::content {payload} {
    set text ""
    set urls {}
    foreach n $payload {
        if {[dict get $n tag] eq "body" && [dict getdef $n ns ""] eq ""} { set text [dict get $n body] }
        if {[dict get $n tag] eq "x" && [dict getdef $n ns ""] eq "jabber:x:oob"} {
            set u [xsearch $n url -get body]
            if {$u ne ""} { lappend urls $u }
        }
    }
    if {$text in $urls} { set text "" }
    dict create text $text urls $urls
}

# ---- XEP-0027

proc ::tacky::xmpp::ox::legacy_body {armor} {
    set lines [split [string trim $armor] \n]
    set lines [lrange $lines 1 end-1]
    # The armor headers end at the first empty line.
    set i [lsearch -exact $lines ""]
    if {$i >= 0} { set lines [lrange $lines [expr {$i + 1}] end] }
    join $lines \n
}

proc ::tacky::xmpp::ox::legacy_armor {body} {
    return "-----BEGIN PGP MESSAGE-----\n\n[string trim $body]\n-----END PGP MESSAGE-----\n"
}

proc ::tacky::xmpp::ox::legacy_encrypt {text keys secret} {
    set a [::tacky::openpgp armor [::tacky::openpgp encrypt \
        [encoding convertto utf-8 $text] -to $keys -sign $secret -format v1]]
    j x -ns $::tacky::xmpp::ox::NS_LEGACY -body [legacy_body $a]
}

proc ::tacky::xmpp::ox::legacy_decrypt {el secret} {
    variable SIGNCRYPT_MAX
    if {[catch {::tacky::openpgp dearmor [legacy_armor [dict get $el body]]} ct]
            || [catch {::tacky::openpgp decrypt $ct -key $secret -max $SIGNCRYPT_MAX} d]
            || [catch {encoding convertfrom -profile strict utf-8 [dict get $d plain]} text]} {
        Fail DECRYPT "the message could not be decrypted"
    }
    # Dino's file in a legacy chat: the url of an OpenPGP message.
    set t [string trim $text]
    if {[regexp -nocase {^https://\S+\.pgp$} $t]} {
        return [dict create text "" urls [list $t]]
    }
    dict create text $text urls {}
}

proc ::tacky::xmpp::ox::file_encrypt {data keys secret} {
    ::tacky::openpgp encrypt $data -to $keys -sign $secret -format v1
}

proc ::tacky::xmpp::ox::file_decrypt {data secret} {
    if {[catch {::tacky::openpgp decrypt $data -key $secret} d]} {
        Fail DECRYPT "the file could not be decrypted"
    }
    dict get $d plain
}

namespace eval ::tacky::xmpp::ox {
    namespace export {[a-z]*}
    namespace ensemble create
}
package provide tacky::xmpp::ox 0.1
