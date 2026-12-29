# Tests for the profile (XEP-0292 vCard4 over PEP with XEP-0054 vcard-temp,
# tacky_vcard and ::tacky::vcardmap): the specs' examples and the shapes
# Gajim and Movim write read into one profile, the mapping written and read
# back, unknown elements kept, the merge rules, `get` of another JID and of
# the cache, vCard4 events, `set` with its access model and its vcard-temp
# mirror, and the refusals.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set NS4 urn:ietf:params:xml:ns:vcard-4.0
set NODE4 urn:xmpp:vcard4
set NS_PS http://jabber.org/protocol/pubsub
set PEP_FEATURES {
    http://jabber.org/protocol/pubsub#publish
    http://jabber.org/protocol/pubsub#publish-options
}

set v4_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    foreach who {alice bob} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::v4_changed {}
    tacky listen vcard <Changed> {apply {{ev} { lappend ::v4_changed [dict get $ev -jid] }}}
}]

set ::v4_dir [file dirname [info script]]
proc v4_fixture {name} {
    set f [open [file join $::v4_dir fixtures vcard $name]]
    set xml [read $f]
    close $f
    ::tacky::core::xml::parse [string trim [regsub {<!--.*?-->} $xml ""]]
}

# The last iq written that $kind names (the first for info): temp-get, temp-set, v4-get, v4-pub,
# config, info.
proc v4_iq {kind} {
    set found ""
    foreach iq [c.conn get_written] {
        set t [xsearch $iq -get @type]
        switch -- $kind {
            temp-get { set hit [expr {$t eq "get" && [xsearch $iq vCard -ns vcard-temp] ne ""}] }
            temp-set { set hit [expr {$t eq "set" && [xsearch $iq vCard -ns vcard-temp] ne ""}] }
            v4-get   { set hit [expr {$t eq "get" && [xsearch $iq pubsub items -get @node] eq $::NODE4}] }
            v4-pub   { set hit [expr {[xsearch $iq pubsub publish -get @node] eq $::NODE4}] }
            config   { set hit [expr {[xsearch $iq pubsub configure -get @node] eq $::NODE4}] }
            info     { set hit [expr {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                                      && [xsearch $iq -get @to] eq "user@test.example.com"}] }
        }
        if {$hit} {
            # Our own disco#info is asked twice at <Ready>; pubsub.tcl's is the first.
            if {$kind eq "info"} { return $iq }
            set found $iq
        }
    }
    return $found
}

proc v4_answer {iq type {script {}}} {
    c.conn feed [uplevel 1 [list j iq -type $type -id [xsearch $iq -get @id] \
        -from [xsearch $iq -get @to] $script]]
    update
}

proc v4_error {iq condition} {
    c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
        j error -type cancel { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    update
}

# Our own PEP service's disco#info answer.
proc v4_own_info {pep {features {}}} {
    v4_answer [v4_iq info] result [list j query -ns http://jabber.org/protocol/disco#info [join [list \
        {j identity -category account -type registered} \
        [expr {$pep ? {j identity -category pubsub -type pep} : ""}] \
        {*}[lmap f [concat $::PEP_FEATURES $features] {list j feature -var $f}]] \n]]
}

# A <vcard/> item answer.
proc v4_items {iq card} {
    v4_answer $iq result [list j pubsub -ns $::NS_PS [list j items -node $::NODE4 \
        [expr {$card eq "" ? "" : [list j item -id current [list j #as-is $card]]}]]]
}

proc v4_push {from card} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::NODE4 { j item -id current { j #as-is $card } }
        }
    }
}

proc v4_pick {p keys} { lmap k $keys { dict get $p $k } }

# Bring our own cards in: the vcard-temp of <Ready> answered with $temp
# (its children's script), PEP up with $features, our item $card ("" none).
proc v4_own_up {temp card {features {}}} {
    v4_answer [v4_iq temp-get] result [list j vCard -ns vcard-temp $temp]
    v4_own_info 1 $features
    v4_items [v4_iq v4-get] $card
}

set FIELDS {fn given family nickname email tel urls impp org orgunit title role bday tz pronouns street locality region postcode country}

# -- the mapping -----------------------------------------------------------

test vcard4-the-namespace-is-advertised {our disco#info names urn:ietf:params:xml:ns:vcard-4.0 beside urn:xmpp:vcard4+notify (XEP-0292 7, interop C16)} \
    {*}$v4_common -body {
        set vars [xsearch [c caps BuildQueryNode] feature -gather @var]
        list [expr {"urn:ietf:params:xml:ns:vcard-4.0" in $vars}] \
            [expr {"urn:xmpp:vcard4+notify" in $vars}]
    } -result {1 1}

test vcard4-parse-the-xep-0292-example {XEP-0292's example reads into every profile field, the first adr its address, tel: URIs as numbers} \
    -body {
        set p [::tacky::vcardmap::parse4 [v4_fixture xep-0292-example.xml]]
        list {*}[v4_pick $p $::FIELDS] [string match "More information*https://stpeter.im/" [dict get $p desc]] [dict get $p url]
    } -result {{Peter Saint-Andre} Peter Saint-Andre stpeter {psaintan@cisco.com stpeter@jabber.org} {+1-303-308-3282 +1-303-308-3219 +1-720-256-6756 +1-303-555-1212} https://stpeter.im/ {xmpp:psaintan@cisco.com xmpp:stpeter@jabber.org} {XMPP Standards Foundation} {} {Executive Director} {Patron Saint} 1966-08-06 {} {} {1899 Wynkoop Street} Denver CO 80202 USA 1 https://stpeter.im/}

test vcard4-parse-the-xep-0054-example {XEP-0054's example reads into the same fields, empty NUMBERs dropped and JABBERID an xmpp: URI} \
    -body {
        set p [::tacky::vcardmap::parseTemp [v4_fixture xep-0054-example.xml]]
        list {*}[v4_pick $p $::FIELDS] [string match "More information*saint-andre.com/" [dict get $p desc]]
    } -result {{Peter Saint-Andre} Peter Saint-Andre stpeter stpeter@jabber.org {303-308-3282 303-555-1212} http://www.xmpp.org/xsf/people/stpeter.shtml xmpp:stpeter@jabber.org {XMPP Standards Foundation} {} {Executive Director} {Patron Saint} 1966-08-06 {} {} {1899 Wynkoop Street} Denver CO 80202 USA 1}

test vcard4-parse-gajim-and-movim-shapes {tel as text, tz as an IANA name, pronouns, bare adr parts, an email as a mailto: URI and a utc-offset all read} \
    -body {
        set card [::tacky::core::xml::parse {<vcard xmlns='urn:ietf:params:xml:ns:vcard-4.0'><fn><text>Ana Silva</text></fn><n><surname>Silva</surname><given>Ana</given></n><gender><sex>F</sex></gender><pronouns><text>she/her</text></pronouns><tel><parameters><type><text>home</text></type></parameters><text>+351 21 000 0000</text></tel><email><uri>mailto:ana@example.org</uri></email><tz><text>Europe/Lisbon</text></tz><adr><locality>Lisboa</locality><code>1000</code><country>Portugal</country></adr><bday><date>1990-02-03</date></bday><impp><uri>xmpp:ana@example.org</uri></impp><note><text>hi</text></note><work><title><text>x</text></title></work></vcard>}]
        set p [::tacky::vcardmap::parse4 $card]
        set q [::tacky::vcardmap::parse4 [::tacky::core::xml::parse {<vcard xmlns='urn:ietf:params:xml:ns:vcard-4.0'><tz><utc-offset>-0500</utc-offset></tz></vcard>}]]
        list {*}[v4_pick $p {fn given family pronouns tel email tz locality postcode country bday impp desc title}] [dict get $q tz]
    } -result {{Ana Silva} Ana Silva she/her {{+351 21 000 0000}} ana@example.org Europe/Lisbon Lisboa 1000 Portugal 1990-02-03 xmpp:ana@example.org hi {} -0500}

test vcard4-parse-numeric-looking-email-verbatim {an email written as text that reads as a number is read as written} \
    -body {
        dict get [::tacky::vcardmap::parse4 [::tacky::core::xml::parse {<vcard xmlns='urn:ietf:params:xml:ns:vcard-4.0'><email><text>0x10</text></email><email><text>007</text></email></vcard>}]] email
    } -result {0x10 007}

test vcard4-every-field-round-trips-through-vcard4 {a profile written to a new vCard4 card and read back is the profile} \
    -body {
        set changes {fn {Ana Silva} given Ana family Silva nickname ana email {a@x.org b@y.org}
            tel {+351-21-000 {+351 91 000}} urls {https://a.example/ https://b.example/} impp {xmpp:ana@x.org}
            org Acme orgunit Lab title Engineer role Lead bday 1990-02-03 desc "two\nlines"
            tz Europe/Lisbon pronouns she/her street {Rua 1} locality Lisboa region Lx postcode 1000 country Portugal}
        set card [::tacky::vcardmap::apply4 "" [::tacky::vcardmap::Changes $changes]]
        set back [::tacky::vcardmap::parse4 [::tacky::core::xml::parse [::tacky::core::xml::write $card]]]
        set diff {}
        foreach {k v} $changes { if {[dict get $back $k] ne $v} { lappend diff $k [dict get $back $k] } }
        list $diff [xsearch $card tel uri -get body] [xsearch [lindex [xsearch $card tel] 1] text -get body] \
            [xsearch $card tz text -get body] [xsearch $card bday date -get body] [dict get $card ns]
    } -result {{} tel:+351-21-000 {+351 91 000} Europe/Lisbon 1990-02-03 urn:ietf:params:xml:ns:vcard-4.0}

test vcard4-every-field-round-trips-through-vcard-temp {a public profile written to vcard-temp and read back is the profile, pronouns aside} \
    -body {
        set changes {fn {Ana Silva} given Ana family Silva nickname ana email {a@x.org b@y.org}
            tel {+351-21-000} urls {https://a.example/ https://b.example/} impp {xmpp:ana@x.org}
            org Acme orgunit Lab title Engineer role Lead bday 1990-02-03 desc "two\nlines"
            tz Europe/Lisbon street {Rua 1} locality Lisboa region Lx postcode 1000 country Portugal}
        set card [::tacky::vcardmap::applyTemp "" [::tacky::vcardmap::Changes $changes] public]
        set back [::tacky::vcardmap::parseTemp [::tacky::core::xml::parse [::tacky::core::xml::write $card]]]
        set diff {}
        foreach {k v} $changes { if {[dict get $back $k] ne $v} { lappend diff $k [dict get $back $k] } }
        list $diff [xsearch $card JABBERID -get body] [xsearch $card ADR CTRY -get body]
    } -result {{} ana@x.org Portugal}

test vcard4-an-edit-keeps-unknown-elements-and-parameters {editing the XEP-0292 example keeps photo, gender, lang, key, geo, the second adr and a kept email's parameters} \
    -body {
        set card [::tacky::vcardmap::apply4 [v4_fixture xep-0292-example.xml] \
            [::tacky::vcardmap::Changes {fn Peter email {stpeter@jabber.org new@x.org} locality Boulder}]]
        set tags [lmap c_ [dict get $card children] { dict get $c_ tag }]
        set home [lindex [xsearch $card email] 0]
        list [lsearch -all -inline -exact $tags adr] [expr {"photo" in $tags && "gender" in $tags && "lang" in $tags && "key" in $tags && "geo" in $tags}] \
            [xsearch $home parameters type text -get body] [xsearch $home text -get body] \
            [xsearch [lindex [xsearch $card email] 1] text -get body] \
            [xsearch [lindex [xsearch $card adr] 0] locality -get body] [xsearch [lindex [xsearch $card adr] 0] ext -get body] \
            [xsearch $card fn text -get body]
    } -result {{adr adr} 1 home stpeter@jabber.org new@x.org Boulder {Suite 600} Peter}

test vcard4-contacts-leaves-only-the-name-in-vcard-temp {applyTemp under contacts drops EMAIL, TEL, ADR, DESC and the rest, given or not, unknown elements (GEO, NOTE, X-...) included, and keeps FN, N, NICKNAME and PHOTO (a whitelist since the final audit of 2026-10-27, L11)} \
    -body {
        set temp [v4_fixture xep-0054-example.xml]
        dict lappend temp children [j PHOTO { j TYPE -body image/png; j BINVAL -body abcd }] [j X-CUSTOM -body gone] \
            [j GEO { j LAT -body 1; j LON -body 2 }] [j NOTE -body private]
        set card [::tacky::vcardmap::applyTemp $temp [::tacky::vcardmap::Changes {nickname psa email {e@x.org}}] contacts]
        lsort -unique [lmap c_ [dict get $card children] { dict get $c_ tag }]
    } -result {FN N NICKNAME PHOTO}

test vcard4-merge-rules {a vCard4 item wins whole, vcard-temp filling only the names it lacks; no item, vcard-temp is the profile; neither, no source} \
    -body {
        set v4 [::tacky::vcardmap::apply4 "" {fn {} email {v4@x.org}}]
        set temp [::tacky::vcardmap::applyTemp "" {fn Temp nickname tn email {temp@x.org} title Boss} public]
        set a [::tacky::vcardmap::merge $v4 $temp]
        set b [::tacky::vcardmap::merge "" $temp]
        set c_ [::tacky::vcardmap::merge "" ""]
        list [v4_pick $a {source fn nickname email title}] [v4_pick $b {source fn email title}] [dict get $c_ source]
    } -result {{vcard4 Temp tn v4@x.org {}} {vcardtemp Temp temp@x.org Boss} {}}

test vcard4-a-peers-text-is-cleaned-and-bounded {bidi overrides and controls leave a peer's fields, a list stops at 20 entries and duplicates go} \
    -body {
        set card [j vcard -ns $::NS4 {
            j fn { j text -body "A\u202eB\x01C" }
            foreach i {1 2 3} { j email { j text -body same@x.org } }
            foreach i [lseq 30] { j email { j text -body e$i@x.org } }
        }]
        set p [::tacky::vcardmap::parse4 $card]
        list [dict get $p fn] [llength [dict get $p email]] [lindex [dict get $p email] 0]
    } -result {{AB C} 20 same@x.org}

# -- get -------------------------------------------------------------------

test vcard4-get-asks-both-cards-and-merges {get -jid asks the bare JID's vCard4 node (one item) and its vcard-temp, stores them and tells <Changed>} \
    {*}$v4_common \
    -body {
        set ::got ""
        c vcard get -jid Alice@Example.com/phone -command {apply {{p} { set ::got $p }}}
        set g4 [v4_iq v4-get]
        set gt [v4_iq temp-get]
        v4_items $g4 [::tacky::vcardmap::apply4 "" {fn {Alice A.} email {a@x.org} tz Europe/Berlin}]
        v4_answer $gt result { j vCard -ns vcard-temp { j FN -body Old; j NICKNAME -body ali } }
        set cached [c vcard get -jid alice@example.com -cached 1]
        list [xsearch $g4 -get @to] [xsearch $g4 pubsub items -get @max_items] [xsearch $gt -get @to] \
            [v4_pick $::got {jid source fn nickname email tz fetched}] [expr {[dict get $::got updated] > 0}] \
            $::v4_changed [v4_pick $cached {fn fetched}]
    } -result {alice@example.com 1 alice@example.com {alice@example.com vcard4 {Alice A.} ali a@x.org Europe/Berlin 1} 1 alice@example.com {{Alice A.} 0}}

test vcard4-get-cached-sends-nothing {get -cached 1 answers the stored profile with nothing written} \
    {*}$v4_common \
    -body {
        c.conn clear
        set p [c vcard get -jid bob@example.com -cached 1]
        list [llength [c.conn get_written]] [v4_pick $p {source fn fetched updated}]
    } -result {0 {{} {} 0 0}}

test vcard4-get-forbidden-vcard4-falls-back-to-vcard-temp {a vCard4 node closed to us is no card: vcard-temp is the profile} \
    {*}$v4_common \
    -body {
        set ::got ""
        c vcard get -jid bob@example.com -command {apply {{p} { set ::got $p }}}
        v4_error [v4_iq v4-get] forbidden
        v4_answer [v4_iq temp-get] result { j vCard -ns vcard-temp { j FN -body Bob; j EMAIL { j USERID -body b@x.org } } }
        v4_pick $::got {source fn email fetched}
    } -result {vcardtemp Bob b@x.org 1}

test vcard4-get-failures-keep-what-was-stored {a timeout on both answers the stored profile, fetched 0, and announces nothing} \
    {*}$v4_common \
    -body {
        c vcard get -jid bob@example.com -command {apply {{p} {}}}
        v4_items [v4_iq v4-get] [::tacky::vcardmap::apply4 "" {fn Bob}]
        v4_error [v4_iq temp-get] item-not-found
        set ::v4_changed {}
        set ::got ""
        c vcard get -jid bob@example.com -command {apply {{p} { set ::got $p }}}
        v4_error [v4_iq v4-get] remote-server-timeout
        v4_error [v4_iq temp-get] remote-server-timeout
        list [v4_pick $::got {source fn fetched}] $::v4_changed
    } -result {{vcard4 Bob 0} {}}

test vcard4-get-a-card-gone-is-forgotten {an empty node on a later get drops the stored item and tells <Changed>} \
    {*}$v4_common \
    -body {
        c vcard get -jid bob@example.com -command {apply {{p} {}}}
        v4_items [v4_iq v4-get] [::tacky::vcardmap::apply4 "" {fn Bob}]
        v4_error [v4_iq temp-get] item-not-found
        set ::v4_changed {}
        c vcard get -jid bob@example.com -command {apply {{p} {}}}
        v4_items [v4_iq v4-get] ""
        v4_error [v4_iq temp-get] item-not-found
        list [dict get [c vcard get -jid bob@example.com -cached 1] source] $::v4_changed
    } -result {{} bob@example.com}

test vcard4-get-without-jid-holds-our-own {get with no JID answers our own cards as held, merged, with no request} \
    {*}$v4_common \
    -body {
        v4_own_up { j FN -body Me; j PHOTO { j BINVAL -body abcd } } [::tacky::vcardmap::apply4 "" {fn Me email {me@x.org} pronouns they/them}]
        c.conn clear
        set p [c vcard get]
        list [llength [c.conn get_written]] [v4_pick $p {jid source fn email pronouns fetched}]
    } -result {0 {user@test.example.com vcard4 Me me@x.org they/them 1}}

# -- events ----------------------------------------------------------------

test vcard4-notify-is-in-our-caps {urn:xmpp:vcard4+notify is a feature of ours} \
    {*}$v4_common \
    -body { expr {"urn:xmpp:vcard4+notify" in [set [c.caps info vars features]]} } -result 1

test vcard4-event-from-a-contact-is-stored {a contact's vCard4 event stores the card and tells <Changed>; a stranger's and a full JID's are dropped} \
    {*}$v4_common \
    -body {
        c.conn feed [v4_push stranger@example.com [::tacky::vcardmap::apply4 "" {fn Bank}]]
        c.conn feed [v4_push alice@example.com/phone [::tacky::vcardmap::apply4 "" {fn Phone}]]
        c.conn feed [v4_push alice@example.com [::tacky::vcardmap::apply4 "" {fn Alice tel {+1-555}}]]
        update
        list $::v4_changed [dict get [c vcard get -jid stranger@example.com -cached 1] fn] \
            [v4_pick [c vcard get -jid alice@example.com -cached 1] {fn tel source}]
    } -result {alice@example.com {} {Alice +1-555 vcard4}}

test vcard4-retraction-forgets-the-card {a retraction of the item leaves no vCard4 card} \
    {*}$v4_common \
    -body {
        c.conn feed [v4_push alice@example.com [::tacky::vcardmap::apply4 "" {fn Alice}]]
        c.conn feed [j message -from alice@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::NODE4 { j retract -id current }
            }
        }]
        update
        list $::v4_changed [dict get [c vcard get -jid alice@example.com -cached 1] source]
    } -result {{alice@example.com alice@example.com} {}}

test vcard4-photo-hash-moved-asks-vcard-temp-again {a contact's XEP-0153 hash that moves asks again for the vcard-temp we hold; the first one seen asks nothing} \
    {*}$v4_common \
    -body {
        c vcard get -jid bob@example.com -command {apply {{p} {}}}
        v4_error [v4_iq v4-get] item-not-found
        v4_answer [v4_iq temp-get] result { j vCard -ns vcard-temp { j FN -body Bob } }
        set ::v4_changed {}
        proc pres {h} { j presence -from bob@example.com/pc { j x -ns vcard-temp:x:update { j photo -body $h } } }
        c.conn clear
        c.conn feed [pres aaaa]
        update
        set first [v4_iq temp-get]
        c.conn feed [pres bbbb]
        update
        set again [v4_iq temp-get]
        v4_answer $again result { j vCard -ns vcard-temp { j FN -body {Bob B.} } }
        list $first [xsearch $again -get @to] $::v4_changed [dict get [c vcard get -jid bob@example.com -cached 1] fn]
    } -result {{} bob@example.com bob@example.com {Bob B.}}

# Interop #9 M31: aim cleared its nickname (an empty <NICKNAME/>, then an
# empty vCard4 item); the copy of its vcard-temp held here still had the
# nickname, the merge filled it back, and Contact info kept it.
test vcard4-event-leaving-a-name-empty-asks-the-held-vcard-temp-again {a contact's vCard4 event without a name field the vcard-temp copy we hold has asks that vcard-temp again, so a cleared name does not come back from it; one that has the names asks nothing} \
    {*}$v4_common \
    -body {
        c vcard get -jid alice@example.com -command {apply {{p} {}}}
        v4_items [v4_iq v4-get] [::tacky::vcardmap::apply4 "" {fn Alice nickname Kiwi}]
        v4_answer [v4_iq temp-get] result { j vCard -ns vcard-temp { j FN -body Alice; j NICKNAME -body Kiwi } }
        c.conn clear
        c.conn feed [v4_push alice@example.com [::tacky::vcardmap::apply4 "" {fn {Alice B.} nickname Kiwi}]]
        update
        set quiet [v4_iq temp-get]
        c.conn feed [v4_push alice@example.com [::tacky::vcardmap::apply4 "" {}]]
        update
        set before [v4_pick [c vcard get -jid alice@example.com -cached 1] {fn nickname}]
        set again [v4_iq temp-get]
        set ::v4_changed {}
        v4_answer $again result { j vCard -ns vcard-temp { j NICKNAME } }
        list $quiet [xsearch $again -get @to] $before $::v4_changed \
            [v4_pick [c vcard get -jid alice@example.com -cached 1] {fn nickname}]
    } -result {{} alice@example.com {Alice Kiwi} alice@example.com {{} {}}}

# -- set -------------------------------------------------------------------

test vcard4-set-publishes-vcard4-then-a-name-only-vcard-temp {set reads both cards, publishes the vCard4 item at access_model presence and writes vcard-temp with the name alone, PHOTO kept} \
    {*}$v4_common \
    -body {
        v4_own_up { j FN -body Old; j EMAIL { j USERID -body public@x.org }; j PHOTO { j BINVAL -body abcd } } ""
        set ::got ""
        c vcard set -fn {Ana Silva} -email {ana@x.org} -tz Europe/Lisbon -pronouns she/her \
            -command {apply {{p} { set ::got $p }}}
        set pub [v4_iq v4-pub]
        set card [lindex [xsearch $pub pubsub publish item vcard -ns $::NS4] 0]
        set opts {}
        foreach f [xsearch $pub pubsub publish-options x field] { lappend opts [xsearch $f -get @var] [xsearch $f value -get body] }
        v4_answer $pub result
        set tset [v4_iq temp-set]
        v4_answer $tset result
        list [xsearch $pub pubsub publish item -get @id] [dict get $opts pubsub#access_model] \
            [v4_pick [::tacky::vcardmap::parse4 $card] {fn email tz pronouns}] \
            [lsort [lmap c_ [dict get [xsearch $tset vCard -get node] children] { dict get $c_ tag }]] \
            [xsearch $tset vCard FN -get body] \
            [v4_pick $::got {source fn email pronouns access fetched}] \
            [lsort -unique $::v4_changed]
    } -result {current presence {{Ana Silva} ana@x.org Europe/Lisbon she/her} {FN PHOTO} {Ana Silva} {vcard4 {Ana Silva} ana@x.org she/her contacts 1} user@test.example.com}

test vcard4-set-public-mirrors-everything {set -access public publishes open and writes every mapped field to vcard-temp} \
    {*}$v4_common \
    -body {
        v4_own_up {} [::tacky::vcardmap::apply4 "" {fn Ana title Boss}]
        c vcard set -access public -email {ana@x.org} -locality Lisboa -command {apply {{p} { set ::got $p }}}
        set pub [v4_iq v4-pub]
        set opts {}
        foreach f [xsearch $pub pubsub publish-options x field] { lappend opts [xsearch $f -get @var] [xsearch $f value -get body] }
        v4_answer $pub result
        set tset [v4_iq temp-set]
        v4_answer $tset result
        list [dict get $opts pubsub#access_model] [xsearch $tset vCard FN -get body] [xsearch $tset vCard TITLE -get body] \
            [xsearch $tset vCard EMAIL USERID -get body] [xsearch $tset vCard ADR LOCALITY -get body] \
            [dict get $::got access] [dict get [c vcard get] access]
    } -result {open Ana Boss ana@x.org Lisboa public public}

test vcard4-set-keeps-the-last-access {a set with no -access keeps the access read off our node} \
    {*}$v4_common \
    -body {
        v4_own_up {} ""
        v4_answer [v4_iq config] result {
            j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                j configure -node urn:xmpp:vcard4 {
                    j x -ns jabber:x:data -type form {
                        j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#node_config }
                        j field -var pubsub#access_model -type list-single { j value -body open }
                    }
                }
            }
        }
        set before [dict get [c vcard get] access]
        c vcard set -fn X -command {apply {{p} {}}}
        set pub [v4_iq v4-pub]
        set opts {}
        foreach f [xsearch $pub pubsub publish-options x field] { lappend opts [xsearch $f -get @var] [xsearch $f value -get body] }
        list $before [dict get $opts pubsub#access_model]
    } -result {public open}

test vcard4-set-on-a-converting-server-writes-no-vcard-temp {where the server converts the profile into vcard-temp (Prosody's mod_vcard_legacy, XEP-0398 advertised) set reads vcard-temp again and, finding the name there, writes none} \
    {*}$v4_common \
    -body {
        v4_own_up {} "" urn:xmpp:pep-vcard-conversion:0
        set ::got ""
        c vcard set -fn Ana -command {apply {{p} { set ::got $p }}}
        v4_answer [v4_iq v4-pub] result
        v4_answer [v4_iq temp-get] result { j vCard -ns vcard-temp { j FN -body Ana } }
        list [v4_iq temp-set] [dict get $::got fn]
    } -result {{} Ana}

# Interop #9 C47: ejabberd and anotherim-server advertise XEP-0398 but
# convert the avatar alone; a vcard-temp-only reader (Kaidan) found no name.
test vcard4-set-on-an-avatar-only-converting-server-writes-the-name-to-vcard-temp {where the server advertises XEP-0398 but its vcard-temp lacks the name (ejabberd), set writes FN, N and NICKNAME there, the PHOTO it holds kept} \
    {*}$v4_common \
    -body {
        v4_own_up {} "" urn:xmpp:pep-vcard-conversion:0
        set ::got ""
        c vcard set -fn {Ana Lima} -given Ana -family Lima -nickname ana -email {a@x.org} \
            -command {apply {{p} { set ::got $p }}}
        v4_answer [v4_iq v4-pub] result
        v4_answer [v4_iq temp-get] result {
            j vCard -ns vcard-temp { j PHOTO { j TYPE -body image/png; j BINVAL -body iVBO } }
        }
        set tset [v4_iq temp-set]
        v4_answer $tset result
        list [xsearch $tset vCard FN -get body] [xsearch $tset vCard N GIVEN -get body] \
            [xsearch $tset vCard N FAMILY -get body] [xsearch $tset vCard NICKNAME -get body] \
            [xsearch $tset vCard PHOTO TYPE -get body] [llength [xsearch $tset vCard EMAIL]] \
            [dict get $::got fn]
    } -result {{Ana Lima} Ana Lima ana image/png 0 {Ana Lima}}

test vcard4-set-on-an-avatar-only-converting-server-writes-any-changed-name-field \
    {where the server advertises XEP-0398 but converts no name, a change of the nickname, the given or the family name alone, a nickname cleared too, reaches vcard-temp though its FN is the same (issue #123)} \
    {*}$v4_common \
    -body {
        set names {fn {Ana Lima} given Ana family Lima nickname ana}
        v4_own_up {} [::tacky::vcardmap::apply4 "" $names] urn:xmpp:pep-vcard-conversion:0
        lmap {field value} {nickname lissy given Anna family Lyma nickname {}} {
            c conn clear
            c vcard set -$field $value -command {apply {{p} {}}}
            v4_answer [v4_iq v4-pub] result
            # vcard-temp as it was before.
            v4_answer [v4_iq temp-get] result {
                j vCard -ns vcard-temp {
                    j FN -body [dict get $names fn]
                    j N { j FAMILY -body [dict get $names family]; j GIVEN -body [dict get $names given] }
                    j NICKNAME -body [dict get $names nickname]
                }
            }
            dict set names $field $value
            set tset [v4_iq temp-set]
            if {$tset eq ""} { set tset [j iq { j vCard }] } else { v4_answer $tset result }
            v4_pick [::tacky::vcardmap::parseTemp [xsearch $tset vCard -get node]] {fn given family nickname}
        }
    } -result {{{Ana Lima} Ana Lima lissy} {{Ana Lima} Anna Lima lissy} {{Ana Lima} Anna Lyma lissy} {{Ana Lima} Anna Lyma {}}}

test vcard4-set-on-a-converting-server-takes-two-given-names-as-converted \
    {an item with two <given/>s, which Prosody's mod_vcard_legacy converts to the first alone, counts as converted: writing vcard-temp there would replace the item with a narrower one} \
    {*}$v4_common \
    -body {
        v4_own_up {} [j vcard -ns $::NS4 {
            j fn { j text -body {Ana Rosa Lima} }
            j n { j surname -body Lima; j given -body Ana; j given -body Rosa }
        }] urn:xmpp:pep-vcard-conversion:0
        set ::got ""
        c vcard set -title Boss -command {apply {{p} { set ::got $p }}}
        v4_answer [v4_iq v4-pub] result
        v4_answer [v4_iq temp-get] result {
            j vCard -ns vcard-temp {
                j FN -body {Ana Rosa Lima}
                j N { j FAMILY -body Lima; j GIVEN -body Ana }
            }
        }
        list [v4_iq temp-set] [dict get $::got given]
    } -result {{} {Ana Rosa}}

test vcard4-set-refused-reaches-onerror {a refused vCard4 publish reaches -onerror and writes nothing more} \
    {*}$v4_common \
    -body {
        v4_own_up {} ""
        set ::err ""
        c vcard set -fn Ana -command {apply {{p} { set ::err ok }}} -onerror {apply {{m} { set ::err $m }}}
        v4_error [v4_iq v4-pub] not-allowed
        list $::err [v4_iq temp-set] [dict get [c vcard get] source]
    } -result {not-allowed {} {}}

test vcard4-set-without-pep {with no PEP a contacts profile is refused and a public one is vcard-temp alone} \
    {*}$v4_common \
    -body {
        v4_answer [v4_iq temp-get] result { j vCard -ns vcard-temp }
        v4_own_info 0
        set ::err ""
        c vcard set -fn Ana -onerror {apply {{m} { set ::err $m }}} -command {apply {{p} {}}}
        update
        set ::got ""
        c vcard set -fn Ana -email {a@x.org} -access public -command {apply {{p} { set ::got $p }}}
        set tset [v4_iq temp-set]
        v4_answer $tset result
        list [string match "*no PEP*" $::err] [v4_iq v4-pub] [xsearch $tset vCard EMAIL USERID -get body] [v4_pick $::got {source email}]
    } -result {1 {} a@x.org {vcardtemp a@x.org}}

test vcard4-set-reads-our-item-before-writing {set before our item is known asks for it, and an item it cannot read (not item-not-found) publishes nothing} \
    {*}$v4_common \
    -body {
        v4_answer [v4_iq temp-get] result { j vCard -ns vcard-temp }
        set ::err ""
        c vcard set -fn Ana -onerror {apply {{m} { set ::err $m }}} -command {apply {{p} {}}}
        v4_error [v4_iq v4-get] remote-server-timeout
        list $::err [v4_iq v4-pub]
    } -result {remote-server-timeout {}}

# -- a server without vcard-temp (issue #153) --------------------------------

# How often $kind (v4_iq) was written.
proc v4_count {kind} {
    set n 0
    foreach iq [c.conn get_written] {
        switch -- $kind {
            temp-set { incr n [expr {[xsearch $iq -get @type] eq "set" && [xsearch $iq vCard -ns vcard-temp] ne ""}] }
            v4-pub   { incr n [expr {[xsearch $iq pubsub publish -get @node] eq $::NODE4}] }
        }
    }
    return $n
}

test vcard4-set-where-vcard-temp-is-not-offered {our vcard-temp refused service-unavailable or feature-not-implemented: set reads the vCard4 item, publishes it alone, mirrors nothing and answers the profile (issue #153)} \
    {*}$v4_common \
    -body {
        set out {}
        v4_error [v4_iq temp-get] service-unavailable
        v4_own_info 1
        v4_items [v4_iq v4-get] ""
        foreach condition {service-unavailable feature-not-implemented} access {contacts public} fn {Ana Bea} {
            c.conn clear
            set ::got ""
            c vcard set -fn $fn -access $access -command {apply {{p} { set ::got $p }}} -onerror {apply {{m} { set ::got [list error $m] }}}
            v4_error [v4_iq temp-get] $condition
            v4_answer [v4_iq v4-pub] result
            lappend out [v4_count v4-pub] [v4_count temp-set] [v4_pick $::got {fn source access}]
        }
        lappend out [v4_pick [c vcard get] {fn fetched}]
    } -result {1 0 {Ana vcard4 contacts} 1 0 {Bea vcard4 public} {Bea 1}}

test vcard4-get-own-where-vcard-temp-is-not-offered {get with our own address goes on to the vCard4 item when vcard-temp is refused as not offered (issue #153)} \
    {*}$v4_common \
    -body {
        v4_error [v4_iq temp-get] service-unavailable
        v4_own_info 1
        v4_items [v4_iq v4-get] ""
        c.conn clear
        set ::got ""
        c vcard get -jid user@test.example.com -command {apply {{p} { set ::got $p }}} -onerror {apply {{m} { set ::got [list error $m] }}}
        v4_error [v4_iq temp-get] service-unavailable
        v4_items [v4_iq v4-get] [j vcard -ns $::NS4 { j fn { j text -body Ana } }]
        v4_pick $::got {fn source fetched}
    } -result {Ana vcard4 1}

test vcard4-set-never-writes-over-an-unread-card {vcard-temp refused for another reason still stops set; and where vcard-temp is not offered, a vCard4 item that cannot be read, whatever the refusal, stops it too, also when an earlier refusal had passed for no item} \
    {*}$v4_common \
    -body {
        set out {}
        v4_error [v4_iq temp-get] service-unavailable
        v4_own_info 1
        v4_error [v4_iq v4-get] service-unavailable
        foreach {temp v4} {forbidden "" remote-server-timeout "" internal-server-error ""
                service-unavailable service-unavailable service-unavailable forbidden} {
            c.conn clear
            set ::err none
            c vcard set -fn Ana -command {apply {{p} { set ::err ok }}} -onerror {apply {{m} { set ::err $m }}}
            v4_error [v4_iq temp-get] $temp
            if {$v4 ne ""} { v4_error [v4_iq v4-get] $v4 }
            lappend out $::err [v4_count v4-pub] [v4_count temp-set]
        }
        set out
    } -result {forbidden 0 0 remote-server-timeout 0 0 internal-server-error 0 0 service-unavailable 0 0 forbidden 0 0}

test vcard4-older-writers-where-vcard-temp-is-not-offered {set_name, set_nick and set_fields write our vCard4 item, made when there is none, where vcard-temp is refused as not offered, at the read or only at the write; each answers as it always did (issue #153)} \
    {*}$v4_common \
    -body {
        v4_error [v4_iq temp-get] service-unavailable
        v4_own_info 1
        v4_items [v4_iq v4-get] ""
        set out {}
        foreach at {read write} {
            foreach call {{set_name -fn Ana -given Ana -family Bell} {set_nick -nick annie} {set_fields -email a@x.org -title Cook}} {
                c.conn clear
                set ::got none
                c vcard {*}$call -command {apply {{{v {}}} { set ::got $v }}} -onerror {apply {{m} { set ::got [list error $m] }}}
                if {$at eq "read"} {
                    v4_error [v4_iq temp-get] service-unavailable
                } else {
                    v4_error [v4_iq temp-get] item-not-found
                    v4_error [v4_iq temp-set] feature-not-implemented
                }
                v4_answer [v4_iq v4-pub] result
                if {[lindex $call 0] eq "set_fields"} { set ::got [v4_pick $::got {fn nickname email title}] }
                lappend out [v4_count v4-pub] $::got
            }
        }
        lappend out [v4_pick [c vcard get] {fn family nickname email title source}] [c vcard nick]
    } -result {1 {fn Ana given Ana family Bell nickname {}} 1 {} 1 {Ana annie a@x.org Cook} 1 {fn Ana given Ana family Bell nickname {}} 1 {} 1 {Ana annie a@x.org Cook} {Ana Bell annie a@x.org Cook vcard4} annie}

test vcard4-mirror-not-offered-is-no-failure {the avatar's vcard-temp copy, set or cleared, and the mirror of set refused as not offered answer as done; refused for another reason they are errors as before} \
    {*}$v4_common \
    -body {
        v4_own_up {} [j vcard -ns $::NS4 { j fn { j text -body Ana } }]
        set out {}
        foreach call {{set_photo -type image/png -data x} {clear_photo}} {
            foreach {get set} {service-unavailable "" item-not-found service-unavailable item-not-found forbidden forbidden ""} {
                c.conn clear
                set ::got none
                c vcard {*}$call -command {apply {{args} { set ::got ok }}} -onerror {apply {{m} { set ::got $m }}}
                v4_error [v4_iq temp-get] $get
                if {$set ne ""} { v4_error [v4_iq temp-set] $set }
                lappend out $::got
            }
        }
        foreach set {service-unavailable forbidden} {
            c.conn clear
            set ::got none
            c vcard set -fn Bea-$set -command {apply {{p} { set ::got [dict get $p fn] }}} -onerror {apply {{m} { set ::got $m }}}
            v4_error [v4_iq temp-get] item-not-found
            v4_answer [v4_iq v4-pub] result
            v4_error [v4_iq temp-set] $set
            lappend out $::got
        }
        set out
    } -result {ok ok forbidden forbidden ok ok forbidden forbidden Bea-service-unavailable forbidden}

test vcard4-set-where-no-profile-is-kept {neither vcard-temp nor PEP: set and get of our own address are errors that say so} \
    {*}$v4_common \
    -body {
        v4_error [v4_iq temp-get] service-unavailable
        v4_own_info 0
        lmap call {{set -fn Ana -access public} {get -jid user@test.example.com}} {
            c.conn clear
            set ::err none
            c vcard {*}$call -command {apply {{p} { set ::err ok }}} -onerror {apply {{m} { set ::err $m }}}
            v4_error [v4_iq temp-get] service-unavailable
            string match "*keeps no profile*" $::err
        }
    } -result {1 1}

# -- profile visibility (since 1.2.1) ----------------------------------------

# Answer every iq still open until none is: a node configuration form asked
# for a node in $missing is item-not-found, any other gets a form with
# pubsub#access_model; every set (configure, publish, vcard-temp) a result.
# Answers the configure sets as {node model ...} and the vCard4 publishes'
# access models.
proc vis_settle {missing} {
    set done {}
    set configured {}
    set v4models {}
    for {set round 0} {$round < 40} {incr round} {
        set open {}
        foreach iq [c.conn get_written] {
            if {[dict get $iq tag] ne "iq"} continue
            set id [xsearch $iq -get @id]
            if {$id in $done || [xsearch $iq -get @type] ni {get set}} continue
            lappend open $iq
        }
        if {![llength $open]} break
        foreach iq $open {
            lappend done [xsearch $iq -get @id]
            set node [xsearch $iq pubsub configure -get @node]
            if {$node ne "" && [xsearch $iq -get @type] eq "get"} {
                if {$node in $missing} { v4_error $iq item-not-found; continue }
                v4_answer $iq result [list j pubsub -ns http://jabber.org/protocol/pubsub#owner \
                    [list j configure -node $node {
                        j x -ns jabber:x:data -type form {
                            j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#node_config }
                            j field -var pubsub#access_model -type list-single { j value -body presence }
                        }
                    }]]
                continue
            }
            if {$node ne ""} {
                foreach f [xsearch $iq pubsub configure x field] {
                    if {[xsearch $f -get @var] eq "pubsub#access_model"} {
                        lappend configured $node [xsearch $f value -get body]
                    }
                }
            }
            if {[xsearch $iq pubsub publish -get @node] eq $::NODE4} {
                foreach f [xsearch $iq pubsub publish-options x field] {
                    if {[xsearch $f -get @var] eq "pubsub#access_model"} { lappend v4models [xsearch $f value -get body] }
                }
            }
            v4_answer $iq result
        }
    }
    list $configured $v4models
}

test vcard4-visibility-basic-opens-picture-and-nick {set_visibility basic configures the avatar's and the nick's nodes that exist to open, skips a missing one, publishes the vCard4 item at presence, answers, and is kept} \
    {*}$v4_common \
    -body {
        v4_own_up {} [::tacky::vcardmap::apply4 "" {fn Ana}]
        set before [c vcard visibility]
        set ::vis_got -
        c vcard set_visibility -level basic -command {apply {{r} { set ::vis_got $r }}}
        lassign [vis_settle urn:xmpp:avatar:data] configured v4models
        list $before $configured $v4models $::vis_got [c vcard visibility]
    } -result {contacts {urn:xmpp:avatar:metadata open http://jabber.org/protocol/nick open} presence {} basic}

test vcard4-visibility-publishes-carry-the-model {once chosen, an avatar and a nick publish carry the level's access model; contacts gives presence, public open on the vCard4 item too} \
    {*}$v4_common \
    -body {
        v4_own_up {} [::tacky::vcardmap::apply4 "" {fn Ana}]
        c vcard set_visibility -level contacts
        lassign [vis_settle {}] configured v4models
        c.conn clear
        c nick publish -nick Ana
        c avatar publish -acc user@test.example.com -data [string repeat x 100]
        set models {}
        foreach iq [c.conn get_written] {
            foreach f [xsearch $iq pubsub publish-options x field] {
                if {[xsearch $f -get @var] eq "pubsub#access_model"} {
                    lappend models [xsearch $iq pubsub publish -get @node] [xsearch $f value -get body]
                }
            }
        }
        c vcard set_visibility -level public
        lassign [vis_settle {}] configured2 v4models2
        list $configured $v4models $models $configured2 $v4models2 [c vcard visibility]
    } -result {{urn:xmpp:avatar:data presence urn:xmpp:avatar:metadata presence http://jabber.org/protocol/nick presence} presence {http://jabber.org/protocol/nick presence urn:xmpp:avatar:data presence} {urn:xmpp:avatar:data open urn:xmpp:avatar:metadata open http://jabber.org/protocol/nick open} open public}

test vcard4-visibility-of-a-node-that-stays-open-fails {a node whose configuration the server does not give for any other reason than that it is not there fails set_visibility, which says so and goes no further; visibility goes on answering the level that is so, and a later try that is taken moves it} \
    {*}$v4_common \
    -body {
        v4_own_up {} [::tacky::vcardmap::apply4 "" {fn Ana}]
        c vcard set_visibility -level public
        vis_settle {}
        c.conn clear
        set ::vis_got {}
        set call {c vcard set_visibility -level contacts -command {apply {{r} { lappend ::vis_got ok }}} \
            -onerror {apply {{m} { lappend ::vis_got [string match *urn:xmpp:avatar:data* $m] }}}}
        eval $call
        v4_error [lindex [c.conn get_written] end] internal-server-error
        set after [list $::vis_got [c vcard visibility] [llength [c.conn get_written]]]
        c.conn clear
        eval $call
        vis_settle {}
        list $after $::vis_got [c vcard visibility]
    } -result {{1 public 1} {1 ok} contacts}

test vcard4-visibility-broken-off-says-the-wider-level {from contacts to basic, the first node open and the next one refused: visibility says basic, for the picture may be open to everyone; asked back to contacts and taken, contacts} \
    {*}$v4_common \
    -body {
        v4_own_up {} [::tacky::vcardmap::apply4 "" {fn Ana}]
        set ::vis_got {}
        c vcard set_visibility -level basic -command {apply {{r} { lappend ::vis_got ok }}} \
            -onerror {apply {{m} { lappend ::vis_got failed }}}
        v4_error [lindex [c.conn get_written] end] internal-server-error
        lappend ::vis_got [c vcard visibility]
        c.conn clear
        c vcard set_visibility -level contacts
        vis_settle {}
        lappend ::vis_got [c vcard visibility]
    } -result {failed basic contacts}

test vcard4-visibility-refuses-a-bad-level {a level other than contacts, basic or public is refused before anything is sent} \
    {*}$v4_common \
    -body {
        c.conn clear
        list [catch {c vcard set_visibility -level friends} m] $m [llength [c.conn get_written]]
    } -result {1 {level must be contacts, basic or public, not "friends"} 0}

test vcard4-set-refuses-a-bad-access {an access other than contacts or public is refused before anything is sent} \
    {*}$v4_common \
    -body {
        c.conn clear
        list [catch {c vcard set -access friends -fn X} m] $m [llength [c.conn get_written]]
    } -result {1 {access must be contacts or public, not "friends"} 0}

test vcard4-set-name-carries-into-our-item {the older set_name updates our vCard4 item too when there is one} \
    {*}$v4_common \
    -body {
        v4_own_up {} [::tacky::vcardmap::apply4 "" {fn Old email {me@x.org}}]
        c.conn clear
        c vcard set_name -fn New -given N -family F -command {}
        # set_name reads the vcard-temp again before it writes (test_vcard.tcl).
        v4_answer [v4_iq temp-get] result {j vCard -ns vcard-temp}
        v4_answer [v4_iq temp-set] result
        set pub [v4_iq v4-pub]
        v4_pick [::tacky::vcardmap::parse4 [lindex [xsearch $pub pubsub publish item vcard -ns $::NS4] 0]] {fn given family email}
    } -result {New N F me@x.org}

# Every v4-pub iq written, in order.
proc v4_pubs {} {
    lmap iq [c.conn get_written] {
        if {[xsearch $iq pubsub publish -get @node] ne $::NODE4} continue
        set iq
    }
}

proc v4_card_of {pub} {
    lindex [xsearch $pub pubsub publish item vcard -ns $::NS4] 0
}

test vcard4-no-echo-of-a-card-the-server-converted {set_fields on a server that turns vcard-temp into our vCard4 item (Prosody's mod_vcard_legacy, its no-name shape announced before the answer) publishes nothing back; a later set_name publishes the current card once} \
    {*}$v4_common \
    -body {
        v4_own_up {} ""
        c.conn clear
        c vcard set_fields -email {ana@x.org} -title Boss -command {}
        v4_answer [v4_iq temp-get] result {j vCard -ns vcard-temp}
        set tset [v4_iq temp-set]
        c.conn feed [v4_push user@test.example.com [::tacky::core::xml::parse \
            "<vcard xmlns='$::NS4'><fn><text/></fn><n><surname/><given/></n><email><text>ana@x.org</text></email><title><text>Boss</text></title></vcard>"]]
        update
        v4_answer $tset result
        set echoes [llength [v4_pubs]]
        c vcard set_name -fn Ana -given Ana -family Silva -command {}
        v4_answer [v4_iq temp-get] result {j vCard -ns vcard-temp { j EMAIL { j INTERNET; j USERID -body ana@x.org }; j TITLE -body Boss }}
        v4_answer [v4_iq temp-set] result
        set pubs [v4_pubs]
        list $echoes [llength $pubs] \
            [v4_pick [::tacky::vcardmap::parse4 [v4_card_of [lindex $pubs end]]] {fn given family email title}]
    } -result {0 1 {Ana Ana Silva ana@x.org Boss}}

test vcard4-a-retried-publish-never-lands-after-a-newer-one {a mirror refused with precondition-not-met is configured and published again before the next change goes out, and that one is built on the card the first published: the newest card is the node's last item} \
    {*}$v4_common \
    -body {
        v4_own_up {} [::tacky::vcardmap::apply4 "" {fn Old}]
        c.conn clear
        c vcard set_fields -title Boss -command {}
        v4_answer [v4_iq temp-get] result {j vCard -ns vcard-temp { j FN -body Old }}
        v4_answer [v4_iq temp-set] result
        set first [v4_iq v4-pub]
        c vcard set_name -fn New -command {}
        v4_answer [v4_iq temp-get] result {j vCard -ns vcard-temp { j FN -body Old; j TITLE -body Boss }}
        v4_answer [v4_iq temp-set] result
        set before [llength [v4_pubs]]
        c.conn feed [j iq -type error -id [xsearch $first -get @id] -from user@test.example.com {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
            }
        }]
        update
        v4_answer [v4_iq config] result
        v4_answer [v4_iq config] result
        set retry [lindex [v4_pubs] end]
        set during [llength [v4_pubs]]
        v4_answer $retry result
        set pubs [v4_pubs]
        list $before $during [llength $pubs] \
            [v4_pick [::tacky::vcardmap::parse4 [v4_card_of $retry]] {fn title}] \
            [v4_pick [::tacky::vcardmap::parse4 [v4_card_of [lindex $pubs end]]] {fn title}]
    } -result {1 2 3 {Old Boss} {New Boss}}
