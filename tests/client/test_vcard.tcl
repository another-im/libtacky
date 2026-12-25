# Tests for tacky_vcard's name fields: what the profile screen publishes when
# a person agrees to be listed, and what a request card fetches about a
# stranger.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set vcard_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# The last vcard-temp iq written, or "".
proc last_vcard_iq {} {
    set found ""
    foreach iq [c.conn get_written] {
        if {[xsearch $iq vCard -ns vcard-temp] ne ""} { set found $iq }
    }
    return $found
}

proc own_vcard_result {iq children} {
    j iq -type result -id [xsearch $iq -get @id] {
        j vCard -ns vcard-temp {
            foreach c_ $children { j #as-is $c_ }
        }
    }
}

test vcard-get-before-fetch {get is empty and unfetched before the server answers} \
    {*}$vcard_common \
    -body { c vcard get } -result {fn {} given {} family {} nickname {} org {} orgunit {} title {} role {} bday {} desc {} tz {} pronouns {} street {} locality {} region {} postcode {} country {} email {} tel {} urls {} impp {} url {} source {} jid user@test.example.com fetched 0 updated 0 access {}}

test vcard-setname-fetches-then-publishes {set_name fetches the vCard first, then publishes FN, N and NICKNAME beside what was there} \
    {*}$vcard_common \
    -body {
        set ::done ""
        c.conn clear
        c vcard set_name -fn "Igor Žaikovski" -given Igor -family Žaikovski -nickname Igor \
            -command {apply {{f} { set ::done $f }}}
        set fetch [last_vcard_iq]
        set fetchType [xsearch $fetch -get @type]
        c.conn feed [own_vcard_result $fetch [list [j PHOTO { j TYPE -body image/png; j BINVAL -body abcd }]]]
        update idletasks
        set publish [last_vcard_iq]
        c.conn feed [j iq -type result -id [xsearch $publish -get @id]]
        update idletasks
        list $fetchType [xsearch $publish -get @type] \
            [lsort [lmap c_ [dict get [xsearch $publish vCard -get node] children] {dict get $c_ tag}]] \
            [xsearch $publish vCard FN -get body] [xsearch $publish vCard N GIVEN -get body] \
            [xsearch $publish vCard N FAMILY -get body] [xsearch $publish vCard PHOTO BINVAL -get body] \
            $::done [dict get [c vcard get] fn]
    } -result {get set {FN N NICKNAME PHOTO} {Igor Žaikovski} Igor Žaikovski abcd {fn {Igor Žaikovski} given Igor family Žaikovski nickname Igor} {Igor Žaikovski}}

test vcard-clearname-drops-the-name-and-keeps-the-photo {clear_name removes FN, N and NICKNAME only} \
    {*}$vcard_common \
    -body {
        c.conn clear
        c vcard set_name -fn X -given X -family Y -command {}
        set fetch [last_vcard_iq]
        c.conn feed [own_vcard_result $fetch [list [j PHOTO { j TYPE -body image/png; j BINVAL -body abcd }] [j FN -body Old] [j NICKNAME -body old]]]
        update idletasks
        c.conn feed [j iq -type result -id [xsearch [last_vcard_iq] -get @id]]
        update idletasks
        c.conn clear
        c vcard clear_name -command {}
        c.conn feed [own_vcard_result [last_vcard_iq] [list [j PHOTO { j TYPE -body image/png; j BINVAL -body abcd }] [j FN -body X] [j N { j GIVEN -body X; j FAMILY -body Y }]]]
        update idletasks
        set publish [last_vcard_iq]
        lsort [lmap c_ [dict get [xsearch $publish vCard -get node] children] {dict get $c_ tag}]
    } -result {PHOTO}

# The tester on 0.7.17: "You set an avatar, all fine, then you change the name
# -- the avatar is gone." ejabberd's mod_avatar writes a PEP avatar into our
# vcard-temp PHOTO behind our back, and empties the XEP-0084 metadata when a
# vcard-temp comes without one: a name change must start from the card the
# server holds now, not from the one this session read first.
foreach {name what call} {
    setname "set_name (the profile sheet's listed name)"
        {c vcard set_name -fn "Romeo M" -nickname Romeo -command {}}
    clearname "clear_name (the profile sheet unlisted)"
        {c vcard clear_name -command {}}
    setnick "set_nick (the account page's nickname, under nick set)"
        {c vcard set_nick -nick Romeo -command {}}
    setfields "set_fields"
        {c vcard set_fields -title Heir -command {}}
} {
    test vcard-$name-rereads-the-photo-the-server-wrote \
        "$what after the server wrote a PHOTO asks for the vCard again and keeps that PHOTO" \
        {*}$vcard_common \
        -body [string map [list @CALL@ $call] {
            # The session's first read: no photo yet.
            c.conn clear
            c vcard set_name -fn Old -command {}
            c.conn feed [own_vcard_result [last_vcard_iq] {}]
            update idletasks
            c.conn feed [j iq -type result -id [xsearch [last_vcard_iq] -get @id]]
            update idletasks
            # The avatar went to PEP and the server put it into the PHOTO;
            # now the name changes.
            c.conn clear
            @CALL@
            set fetch [last_vcard_iq]
            set fetchType [xsearch $fetch -get @type]
            c.conn feed [own_vcard_result $fetch [list [j FN -body Old] \
                [j PHOTO { j TYPE -body image/png; j BINVAL -body ZWZnaA== }]]]
            update idletasks
            set publish [last_vcard_iq]
            list $fetchType [xsearch $publish -get @type] \
                [xsearch $publish vCard PHOTO BINVAL -get body]
        }] -result {get set ZWZnaA==}
}

test vcard-setname-refused {a refused publish reaches -onerror and the cache forgets the claim} \
    {*}$vcard_common \
    -body {
        set ::err ""
        c.conn clear
        c vcard set_name -fn X -command {} -onerror {apply {{m} { set ::err $m }}}
        c.conn feed [own_vcard_result [last_vcard_iq] {}]
        update idletasks
        set publish [last_vcard_iq]
        c.conn feed [j iq -type error -id [xsearch $publish -get @id] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        list $::err [dict get [c vcard get] fetched]
    } -result {forbidden 0}

test vcard-fetch-another-jid {fetch asks the JID for its vCard and returns the name fields} \
    {*}$vcard_common \
    -body {
        set ::got ""
        c.conn clear
        c vcard fetch -jid zllsvemtjjqp@test.example.com/phone -command {apply {{f} { set ::got $f }}}
        set iq [last_vcard_iq]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from zllsvemtjjqp@test.example.com {
            j vCard -ns vcard-temp {
                j FN -body "Jaak-Kristjan Jõeorg"
                j N { j FAMILY -body Jõeorg; j GIVEN -body Jaak-Kristjan }
            }
        }]
        update idletasks
        list [xsearch $iq -get @to] [xsearch $iq -get @type] $::got
    } -result {zllsvemtjjqp@test.example.com get {fn {Jaak-Kristjan Jõeorg} given Jaak-Kristjan family Jõeorg nickname {} email {} tel {} url {} org {} orgunit {} title {} role {} bday {} desc {}}}

test vcard-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused publish is an error <MethodError> naming the method and the account, never silence} \
    {*}$vcard_common \
    -body {
        set ::got NONE
        c.conn clear
        set me [method_errors {
            c vcard set_name -fn X -command {apply {{r} { set ::got $r }}}
            c.conn feed [own_vcard_result [last_vcard_iq] {}]
            update idletasks
            set publish [last_vcard_iq]
            c.conn feed [j iq -type error -id [xsearch $publish -get @id] {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update idletasks
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [expr {[dict get $e -acc] ne ""}] [dict get $e -message]
    } -result {NONE 1 vcard set_name 1 forbidden}

test vcard-fetch-nothing-published {item-not-found is an empty name, not an error} \
    {*}$vcard_common \
    -body {
        set ::got ""
        set ::err ""
        c.conn clear
        c vcard fetch -jid nobody@test.example.com -command {apply {{f} { set ::got $f }}} \
            -onerror {apply {{m} { set ::err $m }}}
        set iq [last_vcard_iq]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from nobody@test.example.com {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        list $::got $::err
    } -result {{fn {} given {} family {} nickname {} email {} tel {} url {} org {} orgunit {} title {} role {} bday {} desc {}} {}}


# -- a fetch that fails is not an empty vCard ----------------------------------

proc vcard_fetch_error {iq condition} {
    j iq -type error -id [xsearch $iq -get @id] {
        j error -type wait {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }
    }
}

test vcard-setnick-after-a-failed-fetch-publishes-nothing {a fetch that timed out fails the nick change on -onerror instead of publishing a vCard holding only the nick} \
    {*}$vcard_common \
    -body {
        set ::res ""
        c.conn clear
        c vcard set_nick -nick Igor -command {apply {{r} { set ::res [list ok $r] }}} \
            -onerror {apply {{m} { set ::res [list error $m] }}}
        c.conn feed [vcard_fetch_error [last_vcard_iq] remote-server-timeout]
        update idletasks
        list [llength [lmap iq [c.conn get_written] {
                 if {[xsearch $iq -get @type] ne "set"} continue; set iq }]] \
             $::res [dict get [c vcard get] fetched]
    } -result {0 {error remote-server-timeout} 0}

test vcard-setname-after-a-failed-fetch-reaches-onerror {set_name's -onerror hears a failed fetch, and nothing is published} \
    {*}$vcard_common \
    -body {
        set ::err ""
        c.conn clear
        c vcard set_name -fn X -command {} -onerror {apply {{m} { set ::err $m }}}
        c.conn feed [vcard_fetch_error [last_vcard_iq] internal-server-error]
        update idletasks
        list $::err [xsearch [last_vcard_iq] -get @type]
    } -result {internal-server-error get}

test vcard-setphoto-after-item-not-found-publishes {item-not-found is a vCard that is not there yet, so the photo is published alone} \
    {*}$vcard_common \
    -body {
        c.conn clear
        c vcard set_photo -type image/png -data png
        c.conn feed [vcard_fetch_error [last_vcard_iq] item-not-found]
        update idletasks
        set publish [last_vcard_iq]
        list [xsearch $publish -get @type] \
            [lmap c_ [dict get [xsearch $publish vCard -get node] children] {dict get $c_ tag}]
    } -result {set PHOTO}

test vcard-refused-nick-publish-forgets-the-claim {a refused set_nick leaves no unpublished nick in the cache for the next change to carry} \
    {*}$vcard_common \
    -body {
        c.conn clear
        c vcard set_nick -nick New -command {apply {{r} {}}} -onerror {apply {{m} {}}}
        c.conn feed [own_vcard_result [last_vcard_iq] [list [j NICKNAME -body Old]]]
        update idletasks
        c.conn feed [j iq -type error -id [xsearch [last_vcard_iq] -get @id] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        list [c vcard nick] [dict get [c vcard get] fetched]
    } -result {{} 0}

# The server of the case below: every vcard-temp iq not yet answered, in the
# order written, over $::vc_held; a set of $::vc_refuse's nickname is refused.
proc vc_serve {} {
    set seen {}
    while 1 {
        set iqs [lmap iq [c.conn get_written] {
            if {[xsearch $iq vCard -ns vcard-temp] eq "" || [xsearch $iq -get @id] in $seen} continue
            set iq
        }]
        if {![llength $iqs]} return
        # All of them read before any is answered, as on a real link.
        foreach iq $iqs {
            lappend seen [xsearch $iq -get @id]
            if {[xsearch $iq -get @type] eq "get"} {
                lappend answers [own_vcard_result $iq $::vc_held]
            } elseif {[xsearch $iq vCard NICKNAME -get body] eq $::vc_refuse} {
                lappend answers [j iq -type error -id [xsearch $iq -get @id] {
                    j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            } else {
                set ::vc_held [dict get [xsearch $iq vCard -get node] children]
                lappend answers [j iq -type result -id [xsearch $iq -get @id]]
            }
        }
        foreach a $answers { c.conn feed $a }
        set answers {}
        update
    }
}

test vcard-changes-at-once-keep-each-other \
    {a picture, a nickname and a name asked for at once are all on the server's card at the end, and one refused between them costs the others nothing} \
    {*}$vcard_common \
    -body {
        set ::vc_held {}
        set ::vc_refuse Bad
        set ::got {}
        set ok {apply {{what r} { lappend ::got $what }}}
        c.conn clear
        c vcard set_photo -type image/png -data png -command [list {*}$ok photo]
        c vcard set_nick -nick Bad -command [list {*}$ok bad] -onerror [list {*}$ok refused]
        c vcard set_fields -org Montague -command [list {*}$ok org]
        c vcard set_nick -nick Romeo -command [list {*}$ok nick]
        vc_serve
        list $::got [lsort [lmap c_ $::vc_held {dict get $c_ tag}]]
    } -result {{photo refused org nick} {NICKNAME ORG PHOTO}}

test vcard-a-change-that-raises-frees-the-line \
    {a step that raises, before its read is out or with the card in hand, is answered on -onerror and the change behind it goes out} \
    {*}$vcard_common \
    -body {
        set ::vc_held {}
        set ::vc_refuse none
        set ::got {}
        set ok {apply {{what r} { lappend ::got $what $r }}}
        c.conn clear
        c vcard InLine {error early} [list {*}$ok failed]
        c vcard Change {error late} [list {*}$ok failed] ""
        c vcard set_nick -nick Romeo -command [list {*}$ok nick]
        vc_serve
        list $::got [xsearch [j x { foreach c_ $::vc_held { j #as-is $c_ } }] NICKNAME -get body]
    } -result {{failed early failed late nick {}} Romeo}

test vcard-photo-and-nick-changes-answer-a-wire-request-once \
    {set_nick, set_photo and clear_photo answer a token's one-argument -command or -onerror, as a host's request needs} \
    {*}$vcard_common \
    -body {
        set ::got {}
        set ok {apply {{r} { lappend ::got [list ok $r] }}}
        set err {apply {{m} { lappend ::got [list err $m] }}}
        c.conn clear
        c vcard set_nick -nick Igor -command $ok -onerror $err
        c.conn feed [vcard_fetch_error [last_vcard_iq] remote-server-timeout]
        update idletasks
        c vcard set_photo -type image/png -data png -command $ok -onerror $err
        c.conn feed [own_vcard_result [last_vcard_iq] {}]
        update idletasks
        c.conn feed [j iq -type result -id [xsearch [last_vcard_iq] -get @id]]
        update idletasks
        c vcard clear_photo -command $ok -onerror $err
        c.conn feed [j iq -type error -id [xsearch [last_vcard_iq] -get @id] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        set ::got
    } -result {{err remote-server-timeout} {ok {}} {err forbidden}}

# -- the other common fields (XEP-0054) --------------------------------------------

proc vc_card {} {
    list [j FN -body "Ann Example"] \
        [j EMAIL { j HOME; j INTERNET; j PREF; j USERID -body ann@home.example }] \
        [j EMAIL { j WORK; j INTERNET; j USERID -body ann@work.example }] \
        [j TEL { j CELL; j VOICE; j NUMBER -body "+372 555 0101" }] \
        [j ORG { j ORGNAME -body "Example Ltd"; j ORGUNIT -body Research }] \
        [j ADR { j HOME; j LOCALITY -body Tartu }] \
        [j URL -body https://ann.example] \
        [j X-CUSTOM -ns urn:example:ext -body keep] \
        [j PHOTO { j TYPE -body image/png; j BINVAL -body abcd }]
}

test vcard-get-reads-the-common-fields \
    {get answers email and tel as lists, and url, org and orgunit, off the fetched vCard} \
    {*}$vcard_common \
    -body {
        c.conn clear
        c vcard set_nick -nick x
        c.conn feed [own_vcard_result [last_vcard_iq] [vc_card]]
        update idletasks
        set f [c vcard get]
        list [dict get $f email] [dict get $f tel] [dict get $f url] \
            [dict get $f org] [dict get $f orgunit] [dict get $f title] [dict get $f fetched]
    } -result {{ann@home.example ann@work.example} {{+372 555 0101}} https://ann.example {Example Ltd} Research {} 1}

test vcard-fetch-another-jid-reads-the-common-fields \
    {fetch answers another JID's email, tel and org as get does} \
    {*}$vcard_common \
    -body {
        set ::got ""
        c vcard fetch -jid bob@example.com -command {apply {{f} { set ::got $f }}}
        set req [last_vcard_iq]
        c.conn feed [j iq -type result -from bob@example.com -id [xsearch $req -get @id] {
            j vCard -ns vcard-temp { foreach c_ [vc_card] { j #as-is $c_ } }
        }]
        update idletasks
        list [dict get $::got email] [dict get $::got org]
    } -result {{ann@home.example ann@work.example} {Example Ltd}}

test vcard-set-fields-replaces-what-is-given-and-keeps-the-rest \
    {set_fields replaces email, tel, org and title as given -- a kept address keeps its TYPE flags, a new one is INTERNET -- and leaves FN, ADR, URL, PHOTO and an unknown element as they were} \
    {*}$vcard_common \
    -body {
        set ::done ""
        c.conn clear
        c vcard set_fields -email {ann@work.example ann@new.example} -tel {} \
            -orgunit "" -title Engineer -command {apply {{f} { set ::done $f }}}
        c.conn feed [own_vcard_result [last_vcard_iq] [vc_card]]
        update idletasks
        set pub [last_vcard_iq]
        c.conn feed [j iq -type result -id [xsearch $pub -get @id]]
        update idletasks
        set v [xsearch $pub vCard -get node]
        set emails [xsearch $v EMAIL]
        list [xsearch $pub -get @type] \
            [lmap c_ [dict get $v children] { dict get $c_ tag }] \
            [lmap e $emails { lmap k [dict get $e children] { dict get $k tag } }] \
            [xsearch $v ORG ORGNAME -get body] [llength [xsearch $v ORG ORGUNIT]] \
            [xsearch $v TITLE -get body] [xsearch $v X-CUSTOM -get body] \
            [dict get $::done email] [dict get $::done title]
    } -result {set {FN EMAIL EMAIL ORG ADR URL X-CUSTOM PHOTO TITLE} {{WORK INTERNET USERID} {INTERNET USERID}} {Example Ltd} 0 Engineer keep {ann@work.example ann@new.example} Engineer}

test vcard-set-fields-refused-reaches-onerror \
    {a refused set_fields answers -onerror and the cache forgets the claim} \
    {*}$vcard_common \
    -body {
        set ::err ""
        c vcard set_fields -url https://x.example -onerror {apply {{m} { set ::err $m }}}
        c.conn feed [own_vcard_result [last_vcard_iq] [vc_card]]
        update idletasks
        c.conn feed [j iq -type error -id [xsearch [last_vcard_iq] -get @id] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        list $::err [dict get [c vcard get] fetched]
    } -result {forbidden 0}

test vcard-clearphoto-on-the-wire \
    {clear_photo publishes the whole vCard again without PHOTO, everything else in place} \
    {*}$vcard_common \
    -body {
        set ::st ""
        c.conn clear
        c vcard clear_photo -command {apply {{r} { set ::st ok }}}
        set fetch [last_vcard_iq]
        c.conn feed [own_vcard_result $fetch [vc_card]]
        update idletasks
        set pub [last_vcard_iq]
        c.conn feed [j iq -type result -id [xsearch $pub -get @id]]
        update idletasks
        list [xsearch $fetch -get @type] [xsearch $pub -get @type] \
            [lmap c_ [dict get [xsearch $pub vCard -get node] children] { dict get $c_ tag }] $::st
    } -result {get set {FN EMAIL EMAIL TEL ORG ADR URL X-CUSTOM} ok}
