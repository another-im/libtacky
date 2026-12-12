# Tests for tacky_search: XEP-0030 discovery of the domain's services and
# XEP-0055 Jabber Search against one of them.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set search_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res]

# The iq this module sent to $to carrying a $ns query, or "".
proc search_iq_to {to ns} {
    set found ""
    foreach iq [c.conn get_written] {
        if {[xsearch $iq -get @to] eq $to && [xsearch $iq query -ns $ns] ne ""} {
            set found $iq
        }
    }
    return $found
}

proc items_result {iq items} {
    j iq -type result -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
        j query -ns http://jabber.org/protocol/disco#items {
            foreach {ij name} $items { j item -jid $ij -name $name }
        }
    }
}

proc info_result {iq category type name features} {
    j iq -type result -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category $category -type $type -name $name
            foreach f $features { j feature -var $f }
        }
    }
}

# Walk the whole discovery: the domain's items, then each item's info.
proc discover_rig {} {
    set iq [search_iq_to test.example.com http://jabber.org/protocol/disco#items]
    c.conn feed [items_result $iq {vjud.test.example.com "" sip.test.example.com Telephone muc.test.example.com Rooms}]
    update idletasks
    c.conn feed [info_result [search_iq_to vjud.test.example.com http://jabber.org/protocol/disco#info] \
        directory user "vCard User Search" {jabber:iq:search http://jabber.org/protocol/disco#info}]
    update idletasks
    c.conn feed [info_result [search_iq_to sip.test.example.com http://jabber.org/protocol/disco#info] \
        gateway sip Telephone {http://jabber.org/protocol/commands http://jabber.org/protocol/disco#items}]
    update idletasks
    c.conn feed [info_result [search_iq_to muc.test.example.com http://jabber.org/protocol/disco#info] \
        conference text Rooms {http://jabber.org/protocol/muc}]
    update idletasks
}

test search-ready-asks-the-domain-for-its-items {<Ready> sends disco#items to the domain} \
    {*}$search_common \
    -body {
        set iq [search_iq_to test.example.com http://jabber.org/protocol/disco#items]
        list [xsearch $iq -get @type] [xsearch $iq -get @to]
    } -result {get test.example.com}

test search-items-refused-ends-the-walk {a domain that refuses its items leaves no services, and the walk is over: a refresh asks again} \
    {*}$search_common \
    -body {
        set iq [search_iq_to test.example.com http://jabber.org/protocol/disco#items]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from test.example.com {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        set after [c search services]
        c.conn clear
        c search services -refresh 1
        list $after [xsearch [search_iq_to test.example.com http://jabber.org/protocol/disco#items] -get @type]
    } -result {{} get}

test search-services-empty-before-discovery {services is empty until the domain has answered} \
    {*}$search_common \
    -body { c search services } -result {}

test search-services-after-discovery {every item is asked disco#info and kept with identity and features} \
    {*}$search_common \
    -body {
        set ::svc_events {}
        tacky listen search <Services> {apply {{ev} { lappend ::svc_events [llength [dict get $ev -services]] }}}
        discover_rig
        set out {}
        foreach s [c search services] {
            lappend out [list [dict get $s jid] [dict get $s category] [dict get $s type] [dict get $s name]]
        }
        list $out $::svc_events [dict get [lindex [c search services] 0] features]
    } -result {{{vjud.test.example.com directory user {vCard User Search}} {sip.test.example.com gateway sip Telephone} {muc.test.example.com conference text Rooms}} 3 {http://jabber.org/protocol/disco#info jabber:iq:search}}

test search-form-parses-a-data-form {form asks the service and hands back the XEP-0004 form} \
    {*}$search_common \
    -body {
        set ::got ""
        c search form -service vjud.test.example.com -command {apply {{f} { set ::got $f }}}
        set iq [search_iq_to vjud.test.example.com jabber:iq:search]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from vjud.test.example.com {
            j query -ns jabber:iq:search {
                j instructions -body "Search"
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden { j value -body jabber:iq:search }
                    j field -var fn -type text-single -label "Full Name"
                    j field -var last -type text-single -label "Family Name"
                }
            }
        }]
        update idletasks
        list [xsearch $iq -get @type] [lmap f [dict get $::got fields] {dict get $f var}]
    } -result {get {FORM_TYPE fn last}}

test search-form-legacy-fields {a service without data forms still yields a form} \
    {*}$search_common \
    -body {
        set ::got ""
        c search form -service users.test.example.com -command {apply {{f} { set ::got $f }}}
        set iq [search_iq_to users.test.example.com jabber:iq:search]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from users.test.example.com {
            j query -ns jabber:iq:search {
                j instructions -body "Fill in one or more fields"
                j first
                j last
                j nick
                j email
            }
        }]
        update idletasks
        list [dict get $::got instructions] [lmap f [dict get $::got fields] {dict get $f var}]
    } -result {{Fill in one or more fields} {first last nick email}}

test search-form-error-goes-to-onerror {a refused form is the error text, not a form} \
    {*}$search_common \
    -body {
        set ::err ""
        c search form -service vjud.test.example.com -command {apply {{f} { error "should not be called" }}} \
            -onerror {apply {{m} { set ::err $m }}}
        set iq [search_iq_to vjud.test.example.com jabber:iq:search]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from vjud.test.example.com {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        set ::err
    } -result {The directory did not answer (service-unavailable)}

test search-submit-sends-only-filled-fields-and-reads-rows {submit is a submit form with FORM_TYPE, and rows carry jid and fields} \
    {*}$search_common \
    -body {
        set ::rows ""
        c.conn clear
        c search submit -service vjud.test.example.com -values {fn "Igor Žaikovski" last ""} \
            -command {apply {{r} { set ::rows $r }}}
        set iq [lindex [c.conn get_written] end]
        set sent [xsearch $iq query x field -gather @var]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from vjud.test.example.com {
            j query -ns jabber:iq:search {
                j x -ns jabber:x:data -type result {
                    j reported {
                        j field -var jid -type jid-single -label "Jabber ID"
                        j field -var fn -type text-single -label "Full Name"
                    }
                    j item {
                        j field -var jid { j value -body yv4whjp5zo4j@test.example.com }
                        j field -var fn { j value -body "Igor Žaikovski" }
                    }
                }
            }
        }]
        update idletasks
        list [xsearch $iq -get @type] [xsearch $iq query x -get @type] $sent \
            [dict get $::rows reported] [dict get [lindex [dict get $::rows rows] 0] jid] \
            [dict get [lindex [dict get $::rows rows] 0] fields]
    } -result {set submit {FORM_TYPE fn} {{jid {Jabber ID}} {fn {Full Name}}} yv4whjp5zo4j@test.example.com {jid yv4whjp5zo4j@test.example.com fn {Igor Žaikovski}}}

test search-submit-with-the-fetched-form {submit -form fills the form it was given and keeps the hidden field} \
    {*}$search_common \
    -body {
        set form [::tacky::forms::parse [j x -ns jabber:x:data -type form {
            j field -var FORM_TYPE -type hidden { j value -body jabber:iq:search }
            j field -var fn -type text-single -label "Full Name"
            j field -var last -type text-single -label "Family Name"
        }]]
        c.conn clear
        c search submit -service vjud.test.example.com -form $form -values {last Jõeorg} -command {}
        set iq [lindex [c.conn get_written] end]
        set out {}
        xsearch $iq query x field -script f {
            lappend out [xsearch $f -get @var] [xsearch $f value -get body]
        }
        set out
    } -result {FORM_TYPE jabber:iq:search last Jõeorg}

test search-submit-legacy-rows {legacy <item jid> rows come back with their fields} \
    {*}$search_common \
    -body {
        set ::rows ""
        c.conn clear
        c search submit -service users.test.example.com -values {last Jõeorg} \
            -command {apply {{r} { set ::rows $r }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from users.test.example.com {
            j query -ns jabber:iq:search {
                j item -jid zllsvemtjjqp@test.example.com {
                    j first -body Jaak-Kristjan
                    j last -body Jõeorg
                }
            }
        }]
        update idletasks
        list [llength [dict get $::rows rows]] [dict get [lindex [dict get $::rows rows] 0] jid] \
            [dict get [lindex [dict get $::rows rows] 0] fields] [dict get $::rows reported]
    } -result {1 zllsvemtjjqp@test.example.com {first Jaak-Kristjan last Jõeorg} {{first first} {last last}}}

test search-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused search is an error <MethodError> naming the method and the account, never silence} \
    {*}$search_common \
    -body {
        set ::got NONE
        c.conn clear
        set me [method_errors {
            c search submit -service vjud.test.example.com -values {fn x} -command {apply {{r} { set ::got $r }}}
            set iq [lindex [c.conn get_written] end]
            c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from vjud.test.example.com {
                j error -type modify {
                    j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Too many matches"
                }
            }]
            update idletasks
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] [dict get $e -message]
    } -result {NONE 1 search submit user@test.example.com {Too many matches}}

test search-submit-error {a refused search reaches -onerror with the server's text} \
    {*}$search_common \
    -body {
        set ::err ""
        c.conn clear
        c search submit -service vjud.test.example.com -values {fn x} -command {} \
            -onerror {apply {{m} { set ::err $m }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from vjud.test.example.com {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Too many matches"
            }
        }]
        update idletasks
        set ::err
    } -result {Too many matches}


# -- every identity, the gateway kinds, the walk in parallel -----------------

# A disco#info answer with several identities.
proc info_result_multi {iq identities features} {
    j iq -type result -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
        j query -ns http://jabber.org/protocol/disco#info {
            foreach {category type name} $identities {
                if {$name ne ""} {
                    j identity -category $category -type $type -name $name
                } else {
                    j identity -category $category -type $type
                }
            }
            foreach f $features { j feature -var $f }
        }
    }
}

# The disco#info iqs written to $to since the conn was cleared.
proc search_info_iqs_to {to} {
    lmap iq [c.conn get_written] {
        if {[xsearch $iq -get @to] ne $to || [xsearch $iq query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        set iq
    }
}

test search-keeps-every-identity {identities is every disco#info identity in order; the gateway one names the service} \
    {*}$search_common \
    -body {
        set iq [search_iq_to test.example.com http://jabber.org/protocol/disco#items]
        c.conn feed [items_result $iq {irc.test.example.com "" sip.test.example.com "" muc.test.example.com Rooms}]
        update idletasks
        c.conn feed [info_result_multi [search_iq_to irc.test.example.com http://jabber.org/protocol/disco#info] \
            {conference text "IRC channels" gateway irc IRC pubsub service ""} \
            {http://jabber.org/protocol/commands http://jabber.org/protocol/muc}]
        c.conn feed [info_result [search_iq_to sip.test.example.com http://jabber.org/protocol/disco#info] \
            gateway sip Telephone {urn:xmpp:jingle:1}]
        c.conn feed [info_result_multi [search_iq_to muc.test.example.com http://jabber.org/protocol/disco#info] \
            {conference text Rooms pubsub service ""} {http://jabber.org/protocol/muc}]
        update idletasks
        lmap s [c search services] {
            list [dict get $s jid] [dict get $s category] [dict get $s type] [dict get $s name] [dict get $s identities]
        }
    } -result {{irc.test.example.com gateway irc IRC {{category conference type text name {IRC channels}} {category gateway type irc name IRC} {category pubsub type service name {}}}} {sip.test.example.com gateway sip Telephone {{category gateway type sip name Telephone}}} {muc.test.example.com conference text Rooms {{category conference type text name Rooms} {category pubsub type service name {}}}}}

test search-asks-eight-at-a-time-and-keeps-the-order {disco#info goes out eight at a time; answers out of order keep the server's order; a silent item drops out at its timeout without holding the rest} \
    {*}$search_common \
    -body {
        set ::svc_events {}
        tacky listen search <Services> {apply {{ev} { lappend ::svc_events [lmap s [dict get $ev -services] {dict get $s jid}] }}}
        c iq configure -default-timeout 200
        set iq [search_iq_to test.example.com http://jabber.org/protocol/disco#items]
        c.conn clear
        set items {}
        foreach n {1 2 3 4 5 6 7 8 9 10} { lappend items s$n.test.example.com "" }
        c.conn feed [items_result $iq $items]
        update idletasks
        set out [list [llength [lmap iq [c.conn get_written] {
            if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] eq ""} continue
            set iq
        }]]]
        # s2 answers first: one more goes out (s9), the walk is not over.
        c.conn feed [info_result [lindex [search_info_iqs_to s2.test.example.com] 0] directory user S2 {}]
        update idletasks
        lappend out [llength [search_info_iqs_to s9.test.example.com]] [llength $::svc_events]
        # The others answer out of order; s3 stays silent; s10 goes out and answers.
        foreach n {4 1 5 8 6 7 9} {
            c.conn feed [info_result [lindex [search_info_iqs_to s$n.test.example.com] 0] directory user S$n {}]
            update idletasks
        }
        c.conn feed [info_result [lindex [search_info_iqs_to s10.test.example.com] 0] directory user S10 {}]
        update idletasks
        lappend out [llength $::svc_events]
        # s3's timeout ends the walk without it.
        set ::search_tick 0
        after 400 {set ::search_tick 1}
        vwait ::search_tick
        lappend out $::svc_events
    } -result {8 1 0 0 {{s1.test.example.com s2.test.example.com s4.test.example.com s5.test.example.com s6.test.example.com s7.test.example.com s8.test.example.com s9.test.example.com s10.test.example.com}}}

# -- gateway resolve -----------------------------------------------------------

# A discovery with the gateways named in $kinds and vjud.
proc discover_gateways {kinds} {
    set iq [search_iq_to test.example.com http://jabber.org/protocol/disco#items]
    set items {vjud.test.example.com ""}
    foreach k $kinds { lappend items $k.test.example.com "" }
    c.conn feed [items_result $iq $items]
    update idletasks
    c.conn feed [info_result [search_iq_to vjud.test.example.com http://jabber.org/protocol/disco#info] \
        directory user "vCard User Search" {jabber:iq:search}]
    foreach k $kinds {
        c.conn feed [info_result [search_iq_to $k.test.example.com http://jabber.org/protocol/disco#info] \
            gateway $k [string totitle $k] {}]
    }
    update idletasks
}

test resolve-names-what-it-is {a plain JID is XMPP; a phone number and nonsense (an @user:server id among it) are not addresses, gateway or none} \
    {*}$search_common \
    -body {
        discover_gateways {irc}
        set out {}
        foreach a [list "+372 5550-0001" "(372) 555 00002" \
                       Bob@Example.org \
                       "+37255500003@irc.test.example.com" "not an address" "alice@example.org/phone" @alice:example.org] {
            set r [c gateway resolve -address $a]
            lappend out [list [dict get $r kind] [dict get $r jid] [dict get $r gateway] [dict get $r label] [dict get $r ok] [dict get $r error]]
        }
        set out
    } -result [list \
        {unknown {} {} {+372 5550-0001} 0 not-an-address} \
        {unknown {} {} {(372) 555 00002} 0 not-an-address} \
        {xmpp bob@example.org {} bob@example.org 1 {}} \
        {xmpp +37255500003@irc.test.example.com {} +37255500003@irc.test.example.com 1 {}} \
        {unknown {} {} {not an address} 0 not-an-address} \
        {unknown {} {} alice@example.org/phone 0 not-an-address} \
        {unknown {} {} @alice:example.org 0 not-an-address}]

test resolve-without-gateways {no gateway: a number is not an address, a JID is still XMPP} \
    {*}$search_common \
    -body {
        discover_gateways {}
        set out {}
        foreach a {+37255500001 bob@example.org} {
            set r [c gateway resolve -address $a]
            lappend out [list [dict get $r kind] [dict get $r jid] [dict get $r ok] [dict get $r error]]
        }
        set out
    } -result {{unknown {} 0 not-an-address} {xmpp bob@example.org 1 {}}}

test resolve-touches-nothing {resolving writes no stanza: the roster is the client's move} \
    {*}$search_common \
    -body {
        discover_gateways {irc}
        c.conn clear
        foreach a {+37255500001 bob@example.org} {
            c gateway resolve -address $a
        }
        llength [c.conn get_written]
    } -result 0

# The wire form: a host asks the backend, not the client, and the backend hands it
# to the account's client (it used to answer with snit's "delegates method to
# undefined component": the Qt client, 2026-09-28).
set resolve_acc user@test.example.com
set resolve_tacky_common [tacky_env -mock conn -account $resolve_acc]

test resolve-by-the-wire-reaches-the-account {tacky gateway resolve -acc A is the account's resolve} \
    {*}$resolve_tacky_common \
    -body {
        set r [tacky gateway resolve -acc $resolve_acc -address Bob@Example.org]
        list [dict get $r kind] [dict get $r jid] [dict get $r ok]
    } -result {xmpp bob@example.org 1}

test resolve-by-the-wire-through-the-callback {the same with -command, the way tackyd-json calls} \
    {*}$resolve_tacky_common \
    -body {
        set ::got ""
        tacky gateway resolve -acc $resolve_acc -address bob@example.org -command {apply {{r} { set ::got $r }}}
        list [dict get $::got kind] [dict get $::got jid]
    } -result {xmpp bob@example.org}

test resolve-through-the-callback {-command gets the dict, the way a host's request does} \
    {*}$search_common \
    -body {
        discover_gateways {irc}
        set ::got ""
        c gateway resolve -address Bob@Example.org -command {apply {{r} { set ::got $r }}}
        list [dict get $::got kind] [dict get $::got jid]
    } -result {xmpp bob@example.org}

# -- XEP-0055 without data forms goes back without one; multi-valued fields ----

test search-legacy-form-is-submitted-as-legacy-fields {the form made from legacy fields is marked legacy, and submitting it sends plain <first/> <last/> elements, no data form} \
    {*}$search_common \
    -body {
        set ::got ""
        c search form -service users.test.example.com -command {apply {{f} { set ::got $f }}}
        set iq [search_iq_to users.test.example.com jabber:iq:search]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from users.test.example.com {
            j query -ns jabber:iq:search { j first; j last; j nick; j email }
        }]
        update idletasks
        c.conn clear
        c search submit -service users.test.example.com -form $::got -values {last Jõeorg nick ""} -command {}
        set iq [lindex [c.conn get_written] end]
        list [dict get $::got legacy] [lmap ch [dict get [xsearch $iq query -get node] children] { list [dict get $ch tag] [dict get $ch body] }] \
            [llength [xsearch $iq query x]]
    } -result {1 {{last Jõeorg}} 0}

test search-result-keeps-every-value {a multi-valued result field keeps every value: one per line in fields, the list in values} \
    {*}$search_common \
    -body {
        set ::rows ""
        c.conn clear
        c search submit -service vjud.test.example.com -values {fn Ann} -command {apply {{r} { set ::rows $r }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from vjud.test.example.com {
            j query -ns jabber:iq:search {
                j x -ns jabber:x:data -type result {
                    j reported { j field -var jid -type jid-single; j field -var email -type text-multi }
                    j item {
                        j field -var jid { j value -body ann@test.example.com }
                        j field -var email { j value -body a@x.example; j value -body b@y.example }
                    }
                }
            }
        }]
        update idletasks
        set row [lindex [dict get $::rows rows] 0]
        list [dict get $row fields email] [dict get $row values email] [dict get $row values jid]
    } -result [list "a@x.example\nb@y.example" {a@x.example b@y.example} ann@test.example.com]

# -- XEP-0100 jabber:iq:gateway ------------------------------------------------------

test gateway-prompt-reads-desc-and-prompt {gateway prompt asks jabber:iq:gateway and hands back the desc and the prompt} \
    {*}$search_common \
    -body {
        set ::got ""
        c.conn clear
        c gateway prompt -jid icq.test.example.com -command {apply {{r} { set ::got $r }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from icq.test.example.com {
            j query -ns jabber:iq:gateway {
                j desc -body "Enter the user's ICQ number"
                j prompt -body "ICQ number"
            }
        }]
        update idletasks
        list [xsearch $iq -get @type] [xsearch $iq -get @to] $::got
    } -result {get icq.test.example.com {desc {Enter the user's ICQ number} prompt {ICQ number}}}

test gateway-translate-answers-the-jid {gateway translate sends the input in <prompt/> and answers the gateway's <jid/>, or an older gateway's <prompt/>} \
    {*}$search_common \
    -body {
        set out {}
        foreach el {jid prompt} {
            set ::got ""
            c.conn clear
            c gateway translate -jid icq.test.example.com -address " 12345 " -command {apply {{r} { set ::got $r }}}
            set iq [lindex [c.conn get_written] end]
            c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from icq.test.example.com \
                [list j query -ns jabber:iq:gateway [list j $el -body 12345@ICQ.test.example.com]]]
            update idletasks
            lappend out [list [xsearch $iq -get @type] [xsearch $iq query prompt -get body] $::got]
        }
        set out
    } -result {{set 12345 12345@icq.test.example.com} {set 12345 12345@icq.test.example.com}}

test gateway-translate-refuses-a-foreign-jid {an answer naming a JID outside the gateway's domain is refused, not handed on} \
    {*}$search_common \
    -body {
        set ::got NONE
        set ::err ""
        c.conn clear
        c gateway translate -jid icq.test.example.com -address 12345 \
            -command {apply {{r} { set ::got $r }}} -onerror {apply {{m} { set ::err $m }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from icq.test.example.com {
            j query -ns jabber:iq:gateway { j jid -body support@evil.example }
        }]
        update idletasks
        list $::got $::err
    } -result {NONE {The gateway answered an address that is not its own}}

test gateway-translate-error-goes-to-onerror {a gateway that refuses reaches -onerror with its text} \
    {*}$search_common \
    -body {
        set ::err ""
        c.conn clear
        c gateway translate -jid icq.test.example.com -address x \
            -command {apply {{r} {}}} -onerror {apply {{m} { set ::err $m }}}
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from icq.test.example.com {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        set ::err
    } -result {The gateway could not translate the address (service-unavailable)}

# -- listing oneself in a people directory -------------------------------------------
# XEP-0077 towards a directory whose disco#info has jabber:iq:register,
# else the deprecated https://ns.another.im/directory/0.

# Answer the listing's disco#info ask of people.test.example.com with FEATURES.
proc listing_info {features} {
    set iq [search_iq_to people.test.example.com http://jabber.org/protocol/disco#info]
    c.conn feed [info_result $iq directory user People $features]
    update idletasks
}
set ::old_directory {jabber:iq:search jabber:x:data https://ns.another.im/directory/0}
set ::register_directory {jabber:iq:search jabber:x:data jabber:iq:register https://ns.another.im/directory/0}
# {var {values}} of the fields of a submitted form in IQ's jabber:iq:register query.
proc register_fields {iq} {
    set x [xsearch $iq query -ns jabber:iq:register x -ns jabber:x:data -get node]
    list [xsearch $x -get @type] [lmap f [xsearch $x field] {
        list [xsearch $f -get @var] [xsearch $f value -gather body]
    }]
}

test search-listing-sends-the-filled-fields {towards a directory without jabber:iq:register, listing is an iq set of <listing/> with only the fields given, and answers {}} \
    {*}$search_common \
    -body {
        set ::listed none
        c.conn clear
        c search listing -service people.test.example.com -name "Riho Moisaar" -phone " " \
            -code 38001011234 -command {apply {{r} { set ::listed $r }}}
        listing_info $::old_directory
        set iq [lindex [c.conn get_written] end]
        set el [xsearch $iq listing -ns https://ns.another.im/directory/0 -get node]
        set sent [lmap ch [dict get $el children] {list [dict get $ch tag] [dict get $ch body]}]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from people.test.example.com]
        update idletasks
        list [xsearch $iq -get @type] [xsearch $iq -get @to] $sent $::listed
    } -result {set people.test.example.com {{name {Riho Moisaar}} {code 38001011234}} {}}

test search-listing-refused-goes-to-onerror {a refused listing reaches -onerror with the service's text} \
    {*}$search_common \
    -body {
        set ::err ""
        c.conn clear
        c search listing -service people.test.example.com -code 38001011234 -command {} \
            -onerror {apply {{m} { set ::err $m }}}
        listing_info $::old_directory
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from people.test.example.com {
            j error -type cancel {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "This personal code is listed by another account"
            }
        }]
        update idletasks
        set ::err
    } -result {This personal code is listed by another account}

test search-unlist-sends-unlist {towards a directory without jabber:iq:register, unlist is an iq set of an empty <unlist/>, and answers {}} \
    {*}$search_common \
    -body {
        set ::unlisted none
        c.conn clear
        c search unlist -service people.test.example.com -command {apply {{r} { set ::unlisted $r }}}
        listing_info $::old_directory
        set iq [lindex [c.conn get_written] end]
        set el [xsearch $iq unlist -ns https://ns.another.im/directory/0 -get node]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from people.test.example.com]
        update idletasks
        list [xsearch $iq -get @type] [dict get $el children] $::unlisted
    } -result {set {} {}}

test search-listing-registers-where-the-directory-takes-xep-0077 \
    {towards a directory whose disco#info has jabber:iq:register, listing is a submitted jabber:iq:register form (FORM_TYPE and only the fields given), no <listing/>, and answers {}} \
    {*}$search_common \
    -body {
        set ::listed none
        c.conn clear
        c search listing -service people.test.example.com -name "Riho Moisaar" -phone " " \
            -code 38001011234 -command {apply {{r} { set ::listed $r }}}
        set asked [xsearch [search_iq_to people.test.example.com http://jabber.org/protocol/disco#info] -get @type]
        listing_info $::register_directory
        set iq [lindex [c.conn get_written] end]
        set old [xsearch $iq listing -ns https://ns.another.im/directory/0 -get node]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from people.test.example.com]
        update idletasks
        list $asked [xsearch $iq -get @type] [xsearch $iq -get @to] [register_fields $iq] $old $::listed
    } -result {get set people.test.example.com {submit {{FORM_TYPE jabber:iq:register} {name {{Riho Moisaar}}} {code 38001011234}}} {} {}}

test search-unlist-removes-the-registration-where-the-directory-takes-xep-0077 \
    {towards a directory whose disco#info has jabber:iq:register, unlist is XEP-0077's <remove/> alone, and answers {}} \
    {*}$search_common \
    -body {
        set ::unlisted none
        c.conn clear
        c search unlist -service people.test.example.com -command {apply {{r} { set ::unlisted $r }}}
        listing_info $::register_directory
        set iq [lindex [c.conn get_written] end]
        set q [xsearch $iq query -ns jabber:iq:register -get node]
        c.conn feed [j iq -type result -id [xsearch $iq -get @id] -from people.test.example.com]
        update idletasks
        list [xsearch $iq -get @type] [lmap ch [dict get $q children] {dict get $ch tag}] $::unlisted
    } -result {set remove {}}

test search-listing-refused-by-registration-goes-to-onerror \
    {a refused XEP-0077 listing reaches -onerror with the service's text} \
    {*}$search_common \
    -body {
        set ::err ""
        c.conn clear
        c search listing -service people.test.example.com -phone abc -command {} \
            -onerror {apply {{m} { set ::err $m }}}
        listing_info $::register_directory
        set iq [lindex [c.conn get_written] end]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from people.test.example.com {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Not a phone number"
            }
        }]
        update idletasks
        list [expr {[xsearch $iq query -ns jabber:iq:register -get node] ne ""}] $::err
    } -result {1 {Not a phone number}}

test search-unlist-never-registers-with-the-own-server \
    {a service that is the account's own server (whose disco#info has jabber:iq:register for accounts) is not asked and gets directory/0's <unlist/>, never a <remove/> that would cancel the account} \
    {*}$search_common \
    -body {
        c.conn clear
        c search unlist -service test.example.com -command {}
        c search unlist -service someone@people.test.example.com -command {}
        set sent [lmap iq [c.conn get_written] {
            list [xsearch $iq -get @to] [expr {[xsearch $iq query -ns jabber:iq:register] ne ""}] \
                [expr {[xsearch $iq unlist -ns https://ns.another.im/directory/0] ne ""}] \
                [expr {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""}]
        }]
    } -result {{test.example.com 0 1 0} {someone@people.test.example.com 0 1 0}}

test search-listing-falls-back-when-disco-fails \
    {a directory that does not answer disco#info gets directory/0's <listing/>} \
    {*}$search_common \
    -body {
        c.conn clear
        c search listing -service people.test.example.com -name Riho -command {}
        set iq [search_iq_to people.test.example.com http://jabber.org/protocol/disco#info]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from people.test.example.com {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        set last [lindex [c.conn get_written] end]
        list [expr {[xsearch $last listing -ns https://ns.another.im/directory/0] ne ""}] \
            [expr {[xsearch $last query -ns jabber:iq:register] ne ""}]
    } -result {1 0}

test search-listing-asks-the-directory-once-a-session \
    {the directory's disco#info is asked once; the next listing and unlist go straight out by the same path} \
    {*}$search_common \
    -body {
        c.conn clear
        c search listing -service people.test.example.com -name Riho -command {}
        listing_info $::register_directory
        c.conn clear
        c search listing -service people.test.example.com -name Riho -command {}
        c search unlist -service people.test.example.com -command {}
        lmap iq [c.conn get_written] {
            expr {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne "" ? "disco"
                : [xsearch $iq query -ns jabber:iq:register] ne "" ? "register" : "other"}
        }
    } -result {register register}
