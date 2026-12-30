# Tests for XEP-0483 HTTP Online Meetings (meetings.tcl, with message.tcl
# Classify): the server's meeting types, a meeting asked for and answered
# (the XEP's own requests, results and errors), an invitation sent with its
# fallbacks, one received and told, the answers both ways and who may give
# them, and what is advertised.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc romeo@montague.tld
set NS_MEET urn:xmpp:http:online-meetings:0
set NS_CI urn:xmpp:call-invites:0
set URL https://meet.jit.si/OpenStandardsMuchGreatness
set DESC {Meeting room for Open Standards discussion}

set mt_common [tacky_env -mock conn -account $acc -extra-setup {
    $::_client conn configure -bound-jid romeo@montague.tld/garden
    $::_client conn fire_ready 0
    $::_client roster StoreItem [j item -jid juliet@capulet.example -subscription both]
    $::_client omemo set_enabled -jid juliet@capulet.example -value 0
    $::_client conn clear
    set ::mt_events {}
    foreach ev {Invited Answered Retracted} {
        tacky listen -tag mt$ev meetings <$ev> [list apply {{name ev} {
            lappend ::mt_events [list $name {*}[dict remove $ev -acc]]
        }} $ev]
    }
}]

proc mt_written {tag} {
    lmap s [$::_client conn get_written] { if {[dict get $s tag] ne $tag} continue; set s }
}
proc mt_call {args} {
    set ::mt_got ""
    tacky meetings {*}$args -acc $::acc \
        -command {apply {{r} { set ::mt_got [list ok $r] }}} \
        -onerror {apply {{e} { set ::mt_got [list error $e] }}}
}
# Answer the last IQ written with the XEP example's text $xml (its from,
# to and id put right).
proc mt_answer {xml} {
    set iq [lindex [mt_written iq] end]
    regsub {id='[^']*'} $xml "id='[xsearch $iq -get @id]'" xml
    set wrap [::tacky::core::xml::parse "<stream xmlns='jabber:client'>$xml</stream>"]
    $::_client conn feed [lindex [dict get $wrap children] 0]
    update
}

# The XEP's example 2, the server's disco#info.
set ::mtDisco {<iq from='montague.tld' to='romeo@montague.tld/garden' id='disco_01' type='result'>
  <query xmlns='http://jabber.org/protocol/disco#info'>
    <identity category='server' type='im' name='Openfire Server'/>
    <feature var='urn:xmpp:http:online-meetings:initiate:0'/>
    <feature var='urn:xmpp:http:online-meetings#jitsi'/>
    <feature var='urn:xmpp:http:online-meetings#galene'/>
  </query>
</iq>}

# The XEP's HTTPS result.
set ::mtResult {<iq from='montague.tld' to='romeo@montague.tld/garden' id='initiate_03' type='result'>
  <query xmlns='urn:xmpp:http:online-meetings:0'>
    <initiate type='jitsi'>
      <url>https://meet.jit.si/OpenStandardsMuchGreatness</url>
      <desc>Meeting room for Open Standards discussion</desc>
    </initiate>
    <invite xmlns='urn:xmpp:call-invites:0'>
      <external uri='https://meet.jit.si/OpenStandardsMuchGreatness' />
      <meeting xmlns='urn:xmpp:http:online-meetings:0' type='jitsi' desc='Meeting room for Open Standards discussion' />
    </invite>
  </query>
</iq>}

# The XEP's quota error.
set ::mtQuota {<iq from='montague.tld' to='romeo@montague.tld/garden' id='initiate_01' type='error'>
  <query xmlns='urn:xmpp:http:online-meetings:0' type='jitsi'/>
  <error type='wait'>
    <resource-constraint xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>
    <text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>Quota reached. You can only request 5 meetings a day</text>
    <retry xmlns='urn:xmpp:http:online-meetings:0' stamp='2017-12-03T23:42:05Z'/>
  </error>
</iq>}

# The last IQ written to $to whose query is of $ns, answered with $xml
# (its id, from and to put right).
proc mt_answer_to {to ns xml} {
    set iq ""
    foreach w [mt_written iq] {
        if {[xsearch $w -get @to] eq $to && [xsearch $w query -ns $ns] ne ""} { set iq $w }
    }
    if {$iq eq ""} { error "no IQ to $to of $ns" }
    regsub {id='[^']*'} $xml "id='[xsearch $iq -get @id]'" xml
    regsub {from='[^']*'} $xml "from='$to'" xml
    set wrap [::tacky::core::xml::parse "<stream xmlns='jabber:client'>$xml</stream>"]
    $::_client conn feed [lindex [dict get $wrap children] 0]
    update
}
set ::mtNoItems {<iq from='montague.tld' to='romeo@montague.tld/garden' id='x' type='result'>
  <query xmlns='http://jabber.org/protocol/disco#items'/>
</iq>}
proc mt_items {jids} {
    set xml "<iq from='montague.tld' to='romeo@montague.tld/garden' id='x' type='result'><query xmlns='http://jabber.org/protocol/disco#items'>"
    foreach j $jids { append xml "<item jid='$j'/>" }
    append xml "<item jid='montague.tld' node='http://jabber.org/protocol/commands'/></query></iq>"
}
proc mt_info {features} {
    set xml "<iq from='x' to='romeo@montague.tld/garden' id='x' type='result'><query xmlns='http://jabber.org/protocol/disco#info'><identity category='component' type='generic'/>"
    foreach f $features { append xml "<feature var='$f'/>" }
    append xml "</query></iq>"
}
proc mt_info_asks {} {
    lmap w [mt_written iq] {
        if {[xsearch $w query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        xsearch $w -get @to
    }
}

test meetings-services-are-the-servers-meeting-types \
    {services asks the server's disco#info and disco#items and answers the types it offers to initiate (the XEP's jitsi and galene); a server listing no items has only its own} \
    {*}$mt_common -body {
        mt_call services
        set tos [lmap w [mt_written iq] { xsearch $w -get @to }]
        mt_answer_to montague.tld http://jabber.org/protocol/disco#info $::mtDisco
        set before $::mt_got
        mt_answer_to montague.tld http://jabber.org/protocol/disco#items $::mtNoItems
        list $tos $before $::mt_got
    } -result {{montague.tld montague.tld} {} {ok {jitsi galene}}}

test meetings-providers-are-walked-from-the-servers-items \
    {providers walks the server's disco#items (no node item, the server itself once): each item asked its disco#info, one offering initiation listed with its types after the server; services answers every type once, and create without -to asks the provider of its type} \
    {*}$mt_common -body {
        mt_call providers
        mt_answer_to montague.tld http://jabber.org/protocol/disco#info $::mtDisco
        mt_answer_to montague.tld http://jabber.org/protocol/disco#items \
            [mt_items {conference.montague.tld meet.montague.tld montague.tld}]
        set asked [lsort [lrange [mt_info_asks] 1 end]]
        mt_answer_to conference.montague.tld http://jabber.org/protocol/disco#info \
            [mt_info http://jabber.org/protocol/muc]
        mt_answer_to meet.montague.tld http://jabber.org/protocol/disco#info \
            [mt_info {urn:xmpp:http:online-meetings:initiate:0 urn:xmpp:http:online-meetings#bbb urn:xmpp:http:online-meetings#jitsi}]
        set providers $::mt_got
        $::_client conn clear
        mt_call create -type bbb
        set bbb [xsearch [lindex [mt_written iq] end] -get @to]
        mt_call create -type jitsi
        set jitsi [xsearch [lindex [mt_written iq] end] -get @to]
        mt_call create -type jitsi -to other.example
        list $asked $providers $bbb $jitsi [xsearch [lindex [mt_written iq] end] -get @to]
    } -result {{conference.montague.tld meet.montague.tld} {ok {{jid montague.tld types {jitsi galene}} {jid meet.montague.tld types {bbb jitsi}}}} meet.montague.tld montague.tld other.example}

test meetings-a-walk-over-known-items-ends-once \
    {items whose disco#info is known already are answered within the walk, the last one ending it: the answer comes, and no background error} \
    {*}$mt_common -body {
        set seen {}
        set ::mt_bg {}
        set was [interp bgerror {}]
        interp bgerror {} {apply {{m o} { lappend ::mt_bg $m }}}
        try {
            foreach round {1 2} {
                $::_client conn clear
                mt_call providers
                mt_answer_to montague.tld http://jabber.org/protocol/disco#info $::mtDisco
                mt_answer_to montague.tld http://jabber.org/protocol/disco#items \
                    [mt_items {conference.montague.tld meet.montague.tld}]
                if {$round == 1} {
                    foreach j {conference meet} {
                        mt_answer_to $j.montague.tld http://jabber.org/protocol/disco#info \
                            [mt_info {urn:xmpp:http:online-meetings:initiate:0 urn:xmpp:http:online-meetings#bbb}]
                    }
                }
                lappend seen [lmap p [lindex $::mt_got 1] { dict get $p jid }]
            }
            update
        } finally { interp bgerror {} $was }
        list $seen $::mt_bg [lsearch -inline [mt_info_asks] meet*]
    } -result {{{montague.tld conference.montague.tld meet.montague.tld} {montague.tld conference.montague.tld meet.montague.tld}} {} {}}

test meetings-the-walk-is-bounded \
    {a server listing 80 items has only the first 50 asked} \
    {*}$mt_common -body {
        mt_call services
        mt_answer_to montague.tld http://jabber.org/protocol/disco#info $::mtDisco
        set jids {}
        for {set i 0} {$i < 80} {incr i} { lappend jids s$i.montague.tld }
        mt_answer_to montague.tld http://jabber.org/protocol/disco#items [mt_items $jids]
        foreach j [lrange $jids 0 49] {
            catch {mt_answer_to $j http://jabber.org/protocol/disco#info [mt_info {}]}
        }
        list [llength [lrange [mt_info_asks] 1 end]] [lsort -unique [lmap j [lrange [mt_info_asks] 1 end] { expr {[lsearch $jids $j] < 50} }]] $::mt_got
    } -result {50 1 {ok {jitsi galene}}}

test meetings-a-provider-that-fails-is-left-out \
    {an item answering its disco#info with an error is left out, the server refusing its items has only itself, and a server refusing its disco#info fails the walk} \
    {*}$mt_common -body {
        mt_call services
        mt_answer_to montague.tld http://jabber.org/protocol/disco#info $::mtDisco
        mt_answer_to montague.tld http://jabber.org/protocol/disco#items \
            {<iq from='montague.tld' to='romeo@montague.tld/garden' id='x' type='error'><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>}
        set a $::mt_got
        $::_client conn clear
        mt_call providers
        mt_answer_to montague.tld http://jabber.org/protocol/disco#info $::mtDisco
        mt_answer_to montague.tld http://jabber.org/protocol/disco#items [mt_items {meet.montague.tld}]
        mt_answer_to meet.montague.tld http://jabber.org/protocol/disco#info \
            {<iq from='x' to='romeo@montague.tld/garden' id='x' type='error'><error type='cancel'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>}
        set b $::mt_got
        $::_client conn clear
        mt_call services
        mt_answer_to montague.tld http://jabber.org/protocol/disco#info \
            {<iq from='montague.tld' to='romeo@montague.tld/garden' id='x' type='error'><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>}
        list $a $b [lindex $::mt_got 0]
    } -result {{ok {jitsi galene}} {ok {{jid montague.tld types {jitsi galene}}}} error}

test meetings-create-asks-the-server-and-answers-the-meeting \
    {create sends the XEP's IQ get (type, id, desc) to the server and answers the result's Meeting: the external URI to join, the initiate URL, type and description} \
    {*}$mt_common -body {
        mt_call create -type jitsi -id my_meeting -desc $DESC
        set iq [lindex [mt_written iq] end]
        mt_answer $::mtResult
        list [xsearch $iq -get @type] [xsearch $iq -get @to] \
            [xsearch $iq query -ns $NS_MEET -get @type] [xsearch $iq query -ns $NS_MEET -get @id] \
            [xsearch $iq query -ns $NS_MEET desc -get body] $::mt_got
    } -result [list get montague.tld jitsi my_meeting $DESC [list ok [list type jitsi url $URL initiate_url $URL desc $DESC]]]

test meetings-create-refused-passes-the-text-and-the-retry \
    {the XEP's quota error reaches -onerror with its text and the retry stamp} \
    {*}$mt_common -body {
        mt_call create -type jitsi
        mt_answer $::mtQuota
        set ::mt_got
    } -result {error {Quota reached. You can only request 5 meetings a day (retry at 2017-12-03T23:42:05Z)}}

test meetings-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, the quota refusal is an error <MethodError> naming the method and the account, never silence} \
    {*}$mt_common -body {
        set ::mt_got NONE
        set me [method_errors {
            tacky meetings create -type jitsi -acc $::acc \
                -command {apply {{r} { set ::mt_got [list ok $r] }}}
            mt_answer $::mtQuota
        }]
        set e [lindex $me 0]
        list $::mt_got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] \
            [string match {Quota reached*} [dict get $e -message]]
    } -result {NONE 1 meetings create romeo@montague.tld 1}

test meetings-create-refuses-a-result-without-a-usable-url \
    {a result whose URL is no https or web+ URL (a javascript: one) answers an error, never the URL} \
    {*}$mt_common -body {
        mt_call create -type jitsi
        mt_answer [string map {https://meet.jit.si/ javascript:alert//} $::mtResult]
        set ::mt_got
    } -result {error {the server answered no meeting}}

test meetings-create-refuses-a-bad-type-before-sending \
    {a type that is no service name is an error and no IQ goes} \
    {*}$mt_common -body {
        mt_call create -type {jitsi galene}
        list [lindex $::mt_got 0] [llength [mt_written iq]]
    } -result {error 0}

test meetings-invite-sends-the-xeps-invitation-with-its-fallbacks \
    {invite writes a chat message with <invite><external uri/><meeting type desc/></invite>, the OOB link and the body, and answers its id} \
    {*}$mt_common -body {
        set id [tacky meetings invite -acc $acc -jid juliet@capulet.example -url $URL -type jitsi -desc $DESC]
        set m [lindex [mt_written message] end]
        list [expr {[xsearch $m -get @id] eq $id}] [xsearch $m -get @to] [xsearch $m -get @type] \
            [xsearch $m invite -ns $NS_CI external -ns $NS_CI -get @uri] \
            [xsearch $m invite -ns $NS_CI meeting -ns $NS_MEET -get @type] \
            [xsearch $m x -ns jabber:x:oob url -get body] [xsearch $m body -get body]
    } -result [list 1 juliet@capulet.example chat $URL jitsi $URL "You are invited to join '$DESC' at $URL"]

test meetings-invite-refuses-a-url-that-is-not-https \
    {an http: or javascript: URL is refused before anything is sent} \
    {*}$mt_common -body {
        set c1 [catch {tacky meetings invite -acc $acc -jid juliet@capulet.example -url http://x/y -type jitsi}]
        set c2 [catch {tacky meetings invite -acc $acc -jid juliet@capulet.example -url javascript:alert(1) -type jitsi}]
        list $c1 $c2 [llength [mt_written message]]
    } -result {1 1 0}

test meetings-answers-to-our-invitation-are-told \
    {juliet's accept, reject and left naming our invitation are <Answered>; one from someone else, or naming an id we never sent, is not} \
    {*}$mt_common -body {
        set id [tacky meetings invite -acc $acc -jid juliet@capulet.example -url $URL -type jitsi]
        foreach {from tag ref} [list juliet@capulet.example/balcony accept $id \
                mallory@evil.example/x reject $id juliet@capulet.example/balcony reject other \
                juliet@capulet.example/balcony reject $id juliet@capulet.example/balcony left $id] {
            $::_client conn feed [j message -type chat -from $from -to romeo@montague.tld/garden {
                j $tag -ns $::NS_CI -id $ref
            }]
        }
        update
        string map [list $id ID] $::mt_events
    } -result {{Answered -jid juliet@capulet.example -id ID -answer accept} {Answered -jid juliet@capulet.example -id ID -answer reject} {Answered -jid juliet@capulet.example -id ID -answer left}}

test meetings-a-received-invitation-is-told-and-stored-as-its-body \
    {the XEP's invitation from juliet is <Invited> with the Meeting, and its row is the body fallback, its OOB link no file; one the server held (a <delay/>) is not told} \
    {*}$mt_common -body {
        foreach {id delayed} {invite_01 0 invite_02 1} {
            $::_client conn feed [j message -type chat -id $id -from juliet@capulet.example/balcony -to romeo@montague.tld/garden {
                j invite -ns $::NS_CI {
                    j external -ns $::NS_CI -uri $::URL
                    j meeting -ns $::NS_MEET -type jitsi -desc $::DESC
                }
                j x -ns jabber:x:oob { j url -body $::URL }
                j body -body "You are invited to join '$::DESC' at $::URL"
                if {$delayed} { j delay -ns urn:xmpp:delay -from capulet.example -stamp 2026-11-01T10:00:00Z }
            }]
        }
        update
        set rows [dict get [$::_client message messagestore get latest juliet@capulet.example] messages]
        set r [lindex $rows 0]
        list $::mt_events [dict get $r content type] [dict get $r content body]
    } -result [list [list [list Invited -jid juliet@capulet.example -id invite_01 \
        -meeting [list type jitsi url $URL desc $DESC initiate_url {}] -encryption {}]] text "You are invited to join '$DESC' at $URL"]

test meetings-accept-answers-with-the-meeting-and-a-retract-is-told \
    {accept of a received invitation sends <accept id/> with its <external/> and <meeting/>; the inviter's retract of it is <Retracted>, anyone else's is not} \
    {*}$mt_common -body {
        $::_client conn feed [j message -type chat -id invite_01 -from juliet@capulet.example/balcony -to romeo@montague.tld/garden {
            j invite -ns $::NS_CI {
                j external -ns $::NS_CI -uri $::URL
                j meeting -ns $::NS_MEET -type jitsi -desc $::DESC
            }
        }]
        update
        tacky meetings accept -acc $acc -jid juliet@capulet.example -id invite_01
        set m [lindex [mt_written message] end]
        foreach from {mallory@evil.example/x juliet@capulet.example/balcony} {
            $::_client conn feed [j message -type chat -from $from -to romeo@montague.tld/garden {
                j retract -ns $::NS_CI -id invite_01
            }]
        }
        update
        list [xsearch $m -get @to] [xsearch $m accept -ns $NS_CI -get @id] \
            [xsearch $m accept -ns $NS_CI external -ns $NS_CI -get @uri] \
            [xsearch $m accept -ns $NS_CI meeting -ns $NS_MEET -get @type] \
            [lrange $::mt_events 1 end]
    } -result [list juliet@capulet.example invite_01 $URL jitsi {{Retracted -jid juliet@capulet.example -id invite_01}}]

proc mt_join_room {} {
    $::_client muc join -jid room@muc.example.com -nick me
    set q ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    $::_client conn feed [j iq -type result -from room@muc.example.com -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0} { j feature -var $f }
        }
    }]
    foreach {nick occ self} {bob occ-bob 0 eve occ-eve 0 me occ-me 1} {
        $::_client conn feed [j presence -from room@muc.example.com/$nick {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                if {$self} { j status -code 110 }
            }
        }]
    }
    update
    $::_client conn clear
}

test meetings-in-a-room-only-the-inviter-retracts \
    {a room occupant's invitation is <Invited>; another occupant's retract of it is not <Retracted>, the inviter's is (audit 2026-11-02 W3-7)} \
    {*}$mt_common -body {
        mt_join_room
        $::_client conn feed [j message -type groupchat -id rinv1 -from room@muc.example.com/bob {
            j invite -ns $::NS_CI {
                j external -ns $::NS_CI -uri $::URL
                j meeting -ns $::NS_MEET -type jitsi
            }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
            j stanza-id -ns urn:xmpp:sid:0 -id s1 -by room@muc.example.com
        }]
        foreach {nick occ sid} {eve occ-eve s2 bob occ-bob s3} {
            $::_client conn feed [j message -type groupchat -id r-$nick -from room@muc.example.com/$nick {
                j retract -ns $::NS_CI -id rinv1
                j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
                j stanza-id -ns urn:xmpp:sid:0 -id $sid -by room@muc.example.com
            }]
            update
            lappend out [lmap e $::mt_events { lindex $e 0 }]
        }
        set out
    } -result {Invited {Invited Retracted}}

test meetings-reject-leave-and-retract-send-their-answers \
    {reject, leave and retract send <reject/>, <left/> and <retract/> naming the invitation} \
    {*}$mt_common -body {
        foreach verb {reject leave retract} {
            tacky meetings $verb -acc $acc -jid juliet@capulet.example -id invite_01
        }
        lmap m [lrange [mt_written message] end-2 end] {
            set c [lindex [dict get $m children] 0]
            list [dict get $c tag] [dict get $c ns] [dict get $c attrs id]
        }
    } -result [list [list reject $NS_CI invite_01] [list left $NS_CI invite_01] [list retract $NS_CI invite_01]]

test meetings-an-encrypted-chat-gets-no-meeting-in-the-clear \
    {with OMEMO on for the chat and no OMEMO device of juliet's to be found, invite, accept, reject, leave and retract write nothing in the clear, the URL being the meeting's bearer secret (each waits for keys that never come, then is withheld); OMEMO off again, the invite goes (interop#1 S1; sealed since 1.3.0, test_meetings_omemo.tcl)} -constraints omemoBuilt \
    {*}$mt_common -body {
        set saved $::tacky_groupcall::SEAL_RETRY_MS
        set ::tacky_groupcall::SEAL_RETRY_MS 1
        $::_client omemo set_enabled -jid juliet@capulet.example -value 1
        set before [llength [mt_written message]]
        set codes {}
        lappend codes [catch {tacky meetings invite -acc $acc -jid juliet@capulet.example -url $URL -type jitsi} e o]
        foreach verb {accept reject leave retract} {
            lappend codes [catch {tacky meetings $verb -acc $acc -jid juliet@capulet.example -id invite_01} e o]
        }
        for {set i 0} {$i < 200} {incr i} { after 2; update }
        set clear 0
        foreach m [lrange [mt_written message] $before end] {
            if {[llength [xsearch $m * -ns $::NS_CI]] || [xsearch $m body -get body] ne ""} { incr clear }
        }
        $::_client omemo set_enabled -jid juliet@capulet.example -value 0
        set ::tacky_groupcall::SEAL_RETRY_MS $saved
        set n [llength [mt_written message]]
        set c3 [catch {tacky meetings invite -acc $acc -jid juliet@capulet.example -url $URL -type jitsi}]
        list $clear $c3 [expr {[llength [mt_written message]] - $n}] \
            [llength [xsearch [lindex [mt_written message] end] invite -ns $::NS_CI]]
    } -result {0 0 1 1}

test meetings-a-muji-call-invite-is-not-a-meeting \
    {an XEP-0482 invite to a Muji room (a group call) is groupcall's: no <Invited>} \
    {*}$mt_common -body {
        $::_client conn feed [j message -type chat -id c1 -from juliet@capulet.example/balcony -to romeo@montague.tld/garden {
            j invite -ns $::NS_CI -video true {
                j muji -ns urn:xmpp:jingle:muji:0 -room call@muc.capulet.example
                j external -ns $::NS_CI -uri $::URL
            }
        }]
        update
        set ::mt_events
    } -result {}

test meetings-we-advertise-receiving-invitations \
    {our disco features name urn:xmpp:http:online-meetings:invite:0, and not initiation (a server's)} \
    {*}$mt_common -body {
        set f [dict get [$::_client caps own] features]
        list [expr {"urn:xmpp:http:online-meetings:invite:0" in $f}] \
            [expr {"urn:xmpp:http:online-meetings:initiate:0" in $f}]
    } -result {1 0}

test meetings-the-wire-answers-a-meeting-object \
    {create's Meeting as tacky::core::wire serialises it} \
    {*}$mt_common -body {
        ::tacky::core::wire::jsonify convert meetings/create [list type jitsi url $URL initiate_url "" desc d] string
    } -result "{\"type\":\"jitsi\",\"url\":\"$URL\",\"initiate_url\":\"\",\"desc\":\"d\"}"

test meetings-the-wire-answers-providers \
    {providers' list as tacky::core::wire serialises it: each a jid and an array of types} \
    {*}$mt_common -body {
        ::tacky::core::wire::jsonify convert meetings/providers \
            [list [list jid montague.tld types {jitsi}] [list jid meet.montague.tld types {bbb jitsi}]] string
    } -result {[{"jid":"montague.tld","types":["jitsi"]},{"jid":"meet.montague.tld","types":["bbb","jitsi"]}]}

test meetings-invitations-outlive-a-restart \
    {the invitations are kept in the account's store: a meetings module made afresh over it (a restart) tells juliet's accept of ours as <Answered>, accepts hers with its meeting, and believes her retract of it} \
    {*}$mt_common -body {
        set id [tacky meetings invite -acc $acc -jid juliet@capulet.example -url $URL -type jitsi]
        $::_client conn feed [j message -type chat -id invite_07 -from juliet@capulet.example/balcony -to romeo@montague.tld/garden {
            j invite -ns $::NS_CI {
                j external -ns $::NS_CI -uri $::URL
                j meeting -ns $::NS_MEET -type jitsi -desc $::DESC
            }
        }]
        update
        set ::mt_events {}
        tacky_meetings create ::mt_again -client $::_client
        ::mt_again Observe juliet@capulet.example [j message -type chat -from juliet@capulet.example/balcony {
            j accept -ns $::NS_CI -id $id
        }] 0 1
        ::mt_again accept -jid juliet@capulet.example -id invite_07
        set m [lindex [mt_written message] end]
        ::mt_again Observe juliet@capulet.example [j message -type chat -from juliet@capulet.example/balcony {
            j retract -ns $::NS_CI -id invite_07
        }] 0 1
        ::mt_again destroy
        tacky_meetings create ::mt_again -client $::_client
        ::mt_again Observe juliet@capulet.example [j message -type chat -from juliet@capulet.example/balcony {
            j retract -ns $::NS_CI -id invite_07
        }] 0 1
        ::mt_again destroy
        list [string map [list $id ID] $::mt_events] \
            [xsearch $m accept -ns $NS_CI external -ns $NS_CI -get @uri]
    } -result [list {{Answered -jid juliet@capulet.example -id ID -answer accept} {Retracted -jid juliet@capulet.example -id invite_07}} $URL]

# The rows of $jid that are invitations: {outgoing meeting status} each.
proc mt_cards {jid} {
    lmap r [dict get [$::_client message messagestore get latest $jid] messages] {
        if {![dict exists $r meeting]} continue
        list [dict get $r is_outgoing] [dict get $r meeting] [dict get $r server_status]
    }
}
proc mt_juliet_invites {id {delayed 0}} {
    $::_client conn feed [j message -type chat -id $id -from juliet@capulet.example/balcony -to romeo@montague.tld/garden {
        j invite -ns $::NS_CI {
            j external -ns $::NS_CI -uri $::URL
            j meeting -ns $::NS_MEET -type jitsi -desc $::DESC
        }
        if {$delayed} { j delay -ns urn:xmpp:delay -from capulet.example -stamp 2026-11-01T10:00:00Z }
    }]
    update
}
proc mt_states {jid} { lmap c [mt_cards $jid] { dict get [lindex $c 1] state } }

test meetings-a-received-invitation-is-a-card \
    {an invitation without a body, held by the server while we were away: a row with its meeting and the fallback's words; accept, leave and juliet's retract move its state, each told as <Edited>, and nothing moves it after} \
    {*}$mt_common -body {
        set ::mt_edits 0
        tacky listen -tag mtedit message <Edited> {apply {{args} { incr ::mt_edits }}}
        mt_juliet_invites invite_40 1
        set row [lindex [dict get [$::_client message messagestore get latest juliet@capulet.example] messages] 0]
        set out [list [mt_cards juliet@capulet.example] [dict get $row content type] [dict get $row content body]]
        foreach verb {accept leave} {
            tacky meetings $verb -acc $acc -jid juliet@capulet.example -id invite_40
            lappend out [mt_states juliet@capulet.example]
        }
        $::_client conn feed [j message -type chat -from juliet@capulet.example/balcony -to romeo@montague.tld/garden {
            j retract -ns $::NS_CI -id invite_40
        }]
        update
        catch {tacky meetings accept -acc $acc -jid juliet@capulet.example -id invite_40}
        tacky unlisten mtedit
        lappend out [mt_states juliet@capulet.example] $::mt_edits
    } -result [list [list [list 0 [list id invite_40 type jitsi url $URL desc $DESC state pending] {}]] \
        text "You are invited to join '$DESC' at $URL" accepted left retracted 3]

test meetings-our-invitation-is-a-row \
    {invite to a contact is a message of the chat, pending with its meeting; juliet's answers move its state, a later one wins over an older read again, and our retract is the last word} \
    {*}$mt_common -body {
        set id [tacky meetings invite -acc $acc -jid juliet@capulet.example -url $URL -type jitsi -desc $DESC]
        set out [string map [list $id ID] [mt_cards juliet@capulet.example]]
        foreach {tag at} {reject 200 accept 100} {
            $::_client meetings Observe juliet@capulet.example [j message -type chat -from juliet@capulet.example/balcony {
                j $tag -ns $::NS_CI -id $id
            }] 0 1 "" [expr {[clock microseconds] + $at * 1000000}]
            lappend out [mt_states juliet@capulet.example]
        }
        $::_client meetings Move juliet@capulet.example $id retracted [expr {[clock microseconds] + 300000000}]
        lappend out [mt_states juliet@capulet.example]
    } -result [list [list 1 [list id ID type jitsi url $URL desc $DESC state pending] pending] rejected rejected retracted]

test meetings-an-answer-of-another-device-of-ours-moves-the-card \
    {what another device of ours answered to juliet's invitation is the state of its row, and no event; its retract of ours too} \
    {*}$mt_common -body {
        mt_juliet_invites invite_41
        set id [tacky meetings invite -acc $acc -jid juliet@capulet.example -url $URL -type jitsi]
        set ::mt_events {}
        foreach {tag ref} [list reject invite_41 retract $id reject $id] {
            $::_client conn feed [j message -type chat -from romeo@montague.tld -to romeo@montague.tld/garden {
                j sent -ns urn:xmpp:carbons:2 {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j message -ns jabber:client -type chat -id c-$tag -from romeo@montague.tld/phone -to juliet@capulet.example {
                            j $tag -ns $::NS_CI -id $ref
                        }
                    }
                }
            }]
            update
        }
        list [mt_states juliet@capulet.example] $::mt_events
    } -result {{rejected retracted} {}}

test meetings-a-card-past-the-kept-invitations-is-answered \
    {an invitation no longer among the 256 kept is answered off its row, with its meeting, the way it came} \
    {*}$mt_common -body {
        mt_juliet_invites invite_42
        $::_client meetings Forget invite_42
        $::_client conn clear
        tacky meetings accept -acc $acc -jid juliet@capulet.example -id invite_42
        set m [lindex [mt_written message] end]
        list [xsearch $m accept -ns $NS_CI external -ns $NS_CI -get @uri] [mt_states juliet@capulet.example]
    } -result [list $URL accepted]

test meetings-a-corrected-invitation-keeps-its-card-while-it-names-the-link \
    {juliet's correction of the words keeps the card while the link is in them, and drops it once it is not} \
    {*}$mt_common -body {
        mt_juliet_invites invite_43
        set out {}
        foreach body [list "Come at five: $URL" "Never mind"] {
            $::_client conn feed [j message -type chat -id e[incr n] -from juliet@capulet.example/balcony -to romeo@montague.tld/garden {
                j body -body $body
                j replace -ns urn:xmpp:message-correct:0 -id invite_43
            }]
            update
            lappend out [llength [mt_cards juliet@capulet.example]]
        }
        set out
    } -result {1 0}

test meetings-the-wire-carries-the-card \
    {a message's meeting as tacky::core::wire serialises it} \
    {*}$mt_common -body {
        mt_juliet_invites invite_44
        set row [lindex [dict get [$::_client message messagestore get latest juliet@capulet.example] messages] 0]
        string match "*\"meeting\":{\"id\":\"invite_44\",\"type\":\"jitsi\",\"url\":\"$URL\",\"desc\":\"$DESC\",\"state\":\"pending\"}*" \
            [::tacky::core::wire::jsonify convert message/<New> [list jid juliet@capulet.example message $row] string]
    } -result 1

test meetings-the-kept-invitations-are-bounded \
    {past 256 invitations the oldest are forgotten, in the store too; an id longer than 128 is not kept} \
    {*}$mt_common -body {
        for {set i 0} {$i < 260} {incr i} {
            $::_client meetings Remember inv-$i juliet@capulet.example in [list type jitsi url $::URL desc ""]
        }
        $::_client meetings Remember [string repeat x 129] juliet@capulet.example in [list type jitsi url $::URL desc ""]
        set keys [dict keys [[$::_client store] module_prefix [$::_client account_id] meetings inv:]]
        list [llength $keys] [expr {"inv:inv-3" in $keys}] [expr {"inv:inv-4" in $keys}] [expr {"inv:inv-259" in $keys}]
    } -result {256 0 1 1}

test meetings-an-answer-to-another-chat-than-the-invitations-is-refused \
    {accept, reject and leave naming juliet's clear invitation with -jid another chat (R13-XEP-3) are refused MEETINGS NOT_FOUND and write nothing, so its meeting URL never reaches that chat; to juliet the accept still goes with it} \
    {*}$mt_common -body {
        $::_client conn feed [j message -type chat -id invite_31 -from juliet@capulet.example/balcony -to romeo@montague.tld/garden {
            j invite -ns $::NS_CI {
                j external -ns $::NS_CI -uri $::URL
                j meeting -ns $::NS_MEET -type jitsi -desc $::DESC
            }
        }]
        update
        $::_client conn clear
        set out {}
        foreach verb {accept reject leave} {
            set c [catch {$::_client meetings $verb -jid benvolio@montague.tld -id invite_31} msg opts]
            lappend out $c [dict getdef $opts -errorcode ""]
        }
        lappend out [llength [mt_written message]]
        tacky meetings accept -acc $acc -jid juliet@capulet.example -id invite_31
        set m [lindex [mt_written message] end]
        lappend out [xsearch $m -get @to] [xsearch $m accept -ns $NS_CI external -ns $NS_CI -get @uri]
    } -result [list 1 {MEETINGS NOT_FOUND} 1 {MEETINGS NOT_FOUND} 1 {MEETINGS NOT_FOUND} 0 juliet@capulet.example $URL]

test meetings-in-a-room-an-answer-naming-the-rooms-stanza-id-is-told \
    {XEP-0482 section 3.1 (R13-XEP-11): our invitation to a room, once the room reflects it with its stanza-id, is answered by that id (<Answered> naming the id invite gave) and our retract names it; a room occupant's invitation is <Invited> by the room's stanza-id, our accept names it, and its retract by either id is told} \
    {*}$mt_common -body {
        mt_join_room
        set id [tacky meetings invite -acc $acc -jid room@muc.example.com -url $URL -type jitsi]
        $::_client conn feed [j message -type groupchat -id $id -from room@muc.example.com/me {
            j invite -ns $::NS_CI {
                j external -ns $::NS_CI -uri $::URL
                j meeting -ns $::NS_MEET -type jitsi
            }
            j origin-id -ns urn:xmpp:sid:0 -id $id
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j stanza-id -ns urn:xmpp:sid:0 -id room-sid-1 -by room@muc.example.com
        }]
        $::_client conn feed [j message -type groupchat -id bob-a1 -from room@muc.example.com/bob {
            j accept -ns $::NS_CI -id room-sid-1
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
            j stanza-id -ns urn:xmpp:sid:0 -id room-sid-2 -by room@muc.example.com
        }]
        update
        $::_client conn clear
        tacky meetings retract -acc $acc -jid room@muc.example.com -id $id
        set ours [lindex [mt_written message] end]
        set out [list [string map [list $id ID] $::mt_events] \
            [xsearch $ours retract -ns $NS_CI -get @id]]
        set ::mt_events {}
        $::_client conn feed [j message -type groupchat -id bob-inv -from room@muc.example.com/bob {
            j invite -ns $::NS_CI {
                j external -ns $::NS_CI -uri $::URL
                j meeting -ns $::NS_MEET -type jitsi
            }
            j origin-id -ns urn:xmpp:sid:0 -id bob-inv
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
            j stanza-id -ns urn:xmpp:sid:0 -id room-sid-3 -by room@muc.example.com
        }]
        update
        $::_client conn clear
        tacky meetings accept -acc $acc -jid room@muc.example.com -id room-sid-3
        set acc1 [lindex [mt_written message] end]
        $::_client conn feed [j message -type groupchat -id bob-r -from room@muc.example.com/bob {
            j retract -ns $::NS_CI -id room-sid-3
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
            j stanza-id -ns urn:xmpp:sid:0 -id room-sid-4 -by room@muc.example.com
        }]
        update
        lappend out [lmap e $::mt_events { lrange $e 0 4 }] [xsearch $acc1 accept -ns $NS_CI -get @id]
    } -result {{{Answered -jid room@muc.example.com?join -id ID -answer accept}} room-sid-1 {{Invited -jid room@muc.example.com?join -id room-sid-3} {Retracted -jid room@muc.example.com?join -id room-sid-3}} room-sid-3}
