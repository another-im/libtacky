# The group, account and call level features reserved in the wire API at
# 0.9.9-alpha6 and not implemented (reserved.tcl): XEP-0449 stickers,
# XEP-0488 MUC token invites, XEP-0401 account invitations, XEP-0469
# bookmark pinning, XEP-0450 automatic trust management, XEP-0501 stories,
# XEP-0503 spaces, XEP-0507 screen sharing and XEP-0012 last activity. Each
# method is on the wire and answers one error through the ordinary error
# path; none sends a stanza or advertises a disco feature.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@example.com

# module method {wire arguments besides acc} reference
set stubs {
    stickers packs               {}                                          XEP-0449
    stickers import_pack         {uri xmpp:pubsub.example.com?;node=stickers} XEP-0449
    stickers remove_pack         {id pack1}                                  XEP-0449
    stickers send                {jid bob@example.com pack_id pack1 sticker_id s1} XEP-0449
    muc      create_invite_link  {jid room@muc.example.com expires 3600 reusable 1} XEP-0488
    muc      revoke_invite_link  {jid room@muc.example.com token t0k}        XEP-0488
    muc      join_by_link        {uri xmpp:room@muc.example.com?join;token=t0k nick me} XEP-0488
    register invite              {}                                          XEP-0401
    bookmarks pin                {jid room@muc.example.com pinned 1}         XEP-0469
    omemo    set_auto_trust      {enabled 1}                                 XEP-0450
    omemo    auto_trust          {}                                          XEP-0450
    omemo    set_mode            {jid bob@example.com mode modern}            XEP-0384
    omemo    mode                {jid bob@example.com}                       XEP-0384
    stories  publish             {path /tmp/story.jpg caption hi expires 60} XEP-0501
    stories  delete              {id s1}                                     XEP-0501
    stories  list                {jid bob@example.com}                       XEP-0501
    stories  mark_viewed         {jid bob@example.com id s1}                 XEP-0501
    spaces   list                {}                                          XEP-0503
    spaces   create              {name Friends}                              XEP-0503
    spaces   join                {jid space@example.com}                     XEP-0503
    spaces   leave               {jid space@example.com}                     XEP-0503
    calls    set_screen_share    {sid tk-1 enabled 1}                        XEP-0507
    roster   last_activity       {jid bob@example.com}                       XEP-0012
}

proc reserved_error {module method ref} {
    return "not implemented: $module $method ($ref; reserved in the API at 0.9.9-alpha6)"
}

# The JSON frame a host sends for a call: every value a string, as the
# wire carries the Tcl side's arguments.
proc stub_frame {module method acc wargs token} {
    set obj [list "\"acc\":\"$acc\""]
    foreach {k v} $wargs { lappend obj "\"$k\":\"$v\"" }
    return "\[\"$module\",\"$method\",{[join $obj ,]},$token\]"
}

# What a stub left behind: the stanzas the account's connection wrote and
# the events emitted, other than the callback replies.
proc stub_traces {} {
    set events [lmap e $::_emitted {
        if {[lindex $e 0] eq "callback"} continue
        set e
    }]
    list [llength [$::_client.conn get_written]] $events
}

set stubs_env [tacky_env -mock conn -account $acc]
# The frame tests read what was emitted. With emit captured, a call's own
# reply (the front end's one-shot callback token, tacky.tcl _callback) is
# captured too, so stub_deliver hands those on as the front end would.
set stubs_captured [tacky_env -mock conn -capture-emit 1 -account $acc \
    -extra-setup {interp alias {} ::tacky::backend {} ::tacky} \
    -extra-cleanup {interp alias {} ::tacky::backend {}}]

proc stub_deliver {keep} {
    set ns [info object namespace ::tacky]
    foreach e $::_emitted {
        if {[lindex $e 0] ne "callback" || [dict get [lrange $e 2 end] -token] eq $keep} continue
        ${ns}::my _callback {*}[lrange $e 1 end]
    }
}

foreach {module method wargs ref} $stubs {
    test stubs-$module-$method-answers-the-reserved-error-on-the-onerror \
        "$module $method raises \"not implemented\" naming $ref, to the caller's -onerror" \
        {*}$stubs_env -body {
            set opts [list -acc $acc]
            foreach {k v} $wargs { lappend opts -$k $v }
            wait_call_error tacky $module $method {*}$opts
        } -result [reserved_error $module $method $ref]

    test stubs-$module-$method-answers-the-reserved-error-on-the-frames-token \
        "a frame calling $module $method gets the reserved error on its token, and nothing is sent or emitted" \
        {*}$stubs_captured -body {
            set before [stub_traces]
            ::tacky::core::wire::dispatch [stub_frame $module $method $acc $wargs 41]
            stub_deliver 41
            set reply [lsearch -inline -exact -index 3 $::_emitted 41]
            list [lrange $reply 1 end] [expr {[stub_traces] eq $before}]
        } -result [list [list <Error> -token 41 -result [reserved_error $module $method $ref]] 1]
}

test stubs-a-stub-called-with-command-alone-reports-a-method-error \
    {without -onerror the reserved error is the <MethodError> every failing request raises, naming the module and method} \
    {*}$stubs_env -body {
        set ev [wait_call_methoderror tacky stickers packs -acc $acc]
        list [dict get $ev -module] [dict get $ev -method] [dict get $ev -message]
    } -result [list stickers packs [reserved_error stickers packs XEP-0449]]

test stubs-no-reserved-feature-is-advertised \
    {our caps carry none of the reserved features' namespaces, so no peer is told we do what we do not} \
    {*}$stubs_env -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        set reserved {
            urn:xmpp:stickers:0 urn:xmpp:emoji:0
            urn:xmpp:muc:token-invite:0 urn:xmpp:invite
            urn:xmpp:bookmarks-pinning:0 urn:xmpp:bookmarks-pinning:0+notify
            urn:xmpp:atm:1 urn:xmpp:tm:1
            urn:xmpp:stories:0 urn:xmpp:stories:0+notify
            urn:xmpp:pubsub-social-feed:1 urn:xmpp:pubsub-social-feed:1+notify
            urn:xmpp:spaces:0 urn:xmpp:spaces:0+notify
            urn:xmpp:jingle:apps:content-category:0 urn:xmpp:jingle:content-category:0
            jabber:iq:last
        }
        set hits [lmap v $vars {
            if {$v in $reserved
                || [regexp {sticker|token-invite|urn:xmpp:invite|pinning|atm|:tm:|stor(y|ies)|social-feed|spaces|category|iq:last} $v]} {
                set v
            } else continue
        }]
        list [expr {[llength $vars] > 0}] $hits
    } -result {1 {}}

test stubs-the-reserved-modules-are-installed-on-every-account \
    {stickers, stories and spaces are modules of the account's client, as the schema's modules are} \
    {*}$stubs_env -body {
        lmap mod {stickers stories spaces} {
            expr {[info commands $::_client.$mod] ne ""}
        }
    } -result {1 1 1}

test stubs-a-contacts-last-seen-is-left-unset \
    {a stored contact's roster row carries no last_seen: the field is reserved, not filled} \
    {*}$stubs_env -body {
        [$::_client store] commit [list [::tacky::core::storage::op_roster_put \
            [$::_client account_id] bob@example.com -name Bob -subscription both \
            -ask "" -groups {} -approved 0]]
        lmap row [tacky roster get -acc $acc] { dict exists $row last_seen }
    } -result {0}
