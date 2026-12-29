# MUX's client module (since 1.3.0, tacky/xmpp/mux/mux.tcl): services,
# rooms and channels discovered; rooms and channels created, changed and
# removed; the native join and leave, subscriptions, members, the summary,
# the nick; permissions, the catalogue, overwrites, hats; invites; the
# space node's notifications, the self-presence's permissions and a link's
# join; against an in-process fake of the service, its stanzas as the
# component's docs/protocol mux-0, mux-perm-0 and mux-policy-0 write them.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set m2_env [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup { fake_reset }]

set NS https://ns.another.im/mux/0
set NS_PERM https://ns.another.im/mux/perm/0
set NS_TOKEN urn:xmpp:muc-token-invite:0
set SVC mux.test.example.com
set ROOM proj@mux.test.example.com
set DEV proj.dev@mux.test.example.com
set CMD_NS http://jabber.org/protocol/commands

# -- the fake service -------------------------------------------------------
#
# ::handlers: TAG -> a lambda {iq payload} answering {result NODE} (NODE ""
# for an empty result) or {error CONDITION ?TEXT? ?EXTRA-NODE?}; TAG is the
# payload's element name (a command's: command:<node>). ::answered: the ids
# answered. ::seen: TAG -> the iqs asked, in order.

proc fake_reset {} {
    set ::end_listens 0
    set ::ROOM proj@mux.test.example.com
    set ::DEV proj.dev@mux.test.example.com
    set ::handlers {}
    set ::answered {}
    set ::seen {}
}

proc on {tag lambda} { dict set ::handlers $tag $lambda }

proc ok {{node ""}} { list result $node }

proc Payload {iq} { lindex [dict get $iq children] 0 }

proc TagOf {iq} {
    set p [Payload $iq]
    if {$p eq ""} { return "" }
    set tag [dict get $p tag]
    if {$tag eq "command"} { return command:[xsearch $p -get @node] }
    if {$tag eq "query"} {
        set node [xsearch $p -get @node]
        set kind [lindex [split [dict get $p ns] #] end]
        return [expr {$node eq "" ? "$kind" : "$kind:$node"}]
    }
    return $tag
}

proc fake_run {} {
    for {set round 0} {$round < 20} {incr round} {
        set todo {}
        foreach st [c.conn get_written] {
            if {[dict get $st tag] ne "iq" || [xsearch $st -get @type] ni {get set}} continue
            set id [xsearch $st -get @id]
            if {$id in $::answered} continue
            lappend ::answered $id
            lappend todo $st
        }
        if {![llength $todo]} return
        foreach st $todo {
            set tag [TagOf $st]
            dict lappend ::seen $tag $st
            if {[dict exists $::handlers $tag]} {
                set a [{*}[dict get $::handlers $tag] $st [Payload $st]]
            } else {
                set a {error feature-not-implemented}
            }
            Reply $st $a
        }
    }
}

proc Reply {iq answer} {
    lassign $answer kind node text extra
    set to [xsearch $iq -get @to]
    set id [xsearch $iq -get @id]
    if {$kind eq "result"} {
        c.conn feed [j iq -type result -from $to -id $id { if {$node ne ""} { j #as-is $node } }]
        return
    }
    set cond $node
    c.conn feed [j iq -type error -from $to -id $id {
        j error -type cancel {
            j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
            if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
            if {$extra ne ""} { j #as-is $extra }
        }
    }]
}

# The last iq asked under TAG.
proc asked {tag} { lindex [dict getdef $::seen $tag {}] end }

proc capture {} {
    set ::got NONE
    set ::err ""
    list -command [list apply {{r} { set ::got $r }}] \
        -onerror [list apply {{e} { set ::err $e }}]
}

proc call {args} {
    if {[catch {c mux {*}$args {*}[capture]} m]} { return "ERROR: $m" }
    fake_run
    if {$::err ne ""} { return "ERROR: $::err" }
    return $::got
}

proc events {name} {
    set ::ev($name) {}
    tacky listen mux <$name> [list apply {{name ev} { lappend ::ev($name) $ev }} $name]
}

proc form {type fields} {
    j x -ns jabber:x:data -type result {
        j field -var FORM_TYPE -type hidden { j value -body $type }
        foreach {var vals} $fields { j field -var $var { foreach v $vals { j value -body $v } } }
    }
}

# A submitted form's values: var -> {value ..}.
proc submitted {node} {
    set out {}
    foreach f [xsearch $node x field] {
        dict set out [xsearch $f -get @var] [xsearch $f value -gather body]
    }
    dict unset out FORM_TYPE
    return $out
}

proc room_disco {{room ""}} {
    if {$room eq ""} { set room $::ROOM }
    on info [list apply {{room iq p} {
        set to [xsearch $iq -get @to]
        if {$to ne $room && $to ne $::DEV} { return {error item-not-found} }
        set isRoom [expr {$to eq $room}]
        ok [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name [expr {$isRoom ? "Project · general" : "Project · dev"}]
            if {$isRoom} { j identity -category pubsub -type service -name Project }
            foreach f [list http://jabber.org/protocol/muc $::NS urn:xmpp:spaces:0 $::NS_TOKEN muc_public] {
                j feature -var $f
            }
            j #as-is [form http://jabber.org/protocol/muc#roominfo {muc#roominfo_description {{Our project}}}]
            if {$isRoom} {
                j #as-is [form ${::NS}#room {join-model invite members 12 online 3 mls 0 invite-create members channels 4}]
            }
            j #as-is [form ${::NS}#channel [list kind text room $room privacy inherit position [expr {$isRoom ? 10 : 20}] category Text mls 0 slow-mode 0]]
        }]
    }} $room]
}

# -- discovery ----------------------------------------------------------------

test mux-services-finds-the-servers-mux-service \
    {services asks the server's disco#items and each item's disco#info, keeps those advertising the MUX namespace with the policy form and the per-requester #create feature} \
    {*}$m2_env -body {
        on items {apply {{iq p} {
            ok [j query -ns http://jabber.org/protocol/disco#items {
                j item -jid $::SVC
                j item -jid upload.test.example.com
            }]
        }}}
        on info {apply {{iq p} {
            if {[xsearch $iq -get @to] ne $::SVC} {
                return [ok [j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category store -type file -name Upload
                }]]
            }
            ok [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name {Multi-User eXchange}
                j feature -var $::NS
                j feature -var ${::NS}#create
                j #as-is [form https://ns.another.im/mux/policy/0 {create {admins local}
                    local-domains test.example.com max-rooms-per-user 10 create-challenge none
                    slug-max-length 32 invite-max-lifetime 2592000 invite-max-uses 0
                    rules-url https://test.example.com/rules}]
            }]
        }}}
        set s [lindex [call services] 0]
        list [llength $::got] [dict get $s jid] [dict get $s name] [dict get $s may_create] \
            [dict get $s policy create] [dict get $s policy max_rooms_per_user] \
            [dict get $s policy slug_max_length] [dict get $s policy rules_url]
    } -result {1 mux.test.example.com {Multi-User eXchange} 1 {admins local} 10 32 https://test.example.com/rules}

test mux-services-a-refusal-reaches-the-onerror \
    {the server's refused disco#items is an error in words} \
    {*}$m2_env -body {
        on items {apply {{iq p} { list error forbidden }}}
        call services
    } -result {ERROR: We may not do that in this room}

test mux-rooms-lists-the-public-rooms-of-its-domain-alone \
    {rooms asks the #rooms node; an item naming another domain is left out} \
    {*}$m2_env -body {
        on items:${NS}#rooms {apply {{iq p} {
            ok [j query -ns http://jabber.org/protocol/disco#items -node ${::NS}#rooms {
                j item -jid $::ROOM -name Project
                j item -jid evil@elsewhere.example -name Evil
            }]
        }}}
        call rooms -service $SVC
    } -result {{jid proj@mux.test.example.com name Project}}

test mux-room-describes-a-room-and-learns-its-channel-row \
    {room reads the #room, #channel and muc#roominfo forms, names the room by its pubsub identity, and keeps the room and kind for the chat row} \
    {*}$m2_env -body {
        room_disco
        set r [call room -jid $ROOM]
        list [dict get $r name] [dict get $r is_room] [dict get $r join_model] [dict get $r members] \
            [dict get $r online] [dict get $r invite_create] [dict get $r channels] [dict get $r public] \
            [dict get $r token_invite] [dict get $r description] [dict get $r channel kind] \
            [dict get $r channel position] [c mux ChannelOf $ROOM] [c mux IsMuxRoom $ROOM]
    } -result {Project 1 invite 12 3 members 4 1 1 {Our project} text 10 {room proj@mux.test.example.com kind text category Text} 1}

test mux-room-tells-our-own-membership-from-our-permissions \
    {room of a room JID also asks our <permissions/> there: their affiliation and hats are member, affiliation and hats; a refusal, or affiliation none, is no member} \
    {*}$m2_env -body {
        room_disco
        on permissions {apply {{iq p} {
            ok [j permissions -ns $::NS_PERM -version p-9 -allow {view send} -affiliation owner {
                j hat -ns urn:xmpp:hats:0 -uri https://ns.another.im/mux/hat/ab -title Helpers
            }]
        }}}
        set a [call room -jid $ROOM]
        on permissions {apply {{iq p} {
            ok [j permissions -ns $::NS_PERM -version p-9 -allow {view} -affiliation none]
        }}}
        set b [call room -jid $ROOM]
        on permissions {apply {{iq p} { list error item-not-found }}}
        set c [call room -jid $ROOM]
        set d [call room -jid $DEV]
        list [dict get $a member] [dict get $a affiliation] [dict get $a hats] \
            [dict get $b member] [dict get $b affiliation] [dict get $c member] [dict get $c affiliation] \
            [dict exists $d member] [llength [dict get $::seen permissions]]
    } -result {1 owner {{uri https://ns.another.im/mux/hat/ab title Helpers}} 0 {} 0 {} 0 3}

test mux-a-knock-is-told-in-our-words-whatever-the-service-says \
    {a join answered registration-required with <approval-required/> is told in mux's own sentence even when the service gives a text of its own, and as <JoinRefused> with both conditions} \
    {*}$m2_env -body {
        on join {apply {{iq p} {
            list error registration-required "Your request to join was filed; an admin will decide" \
                [j approval-required -ns $::NS]
        }}}
        events JoinRefused
        set r [call join -room $ROOM]
        set e [lindex $::ev(JoinRefused) 0]
        list $r [dict get $e -room] [dict get $e -condition] [dict get $e -app] [expr {[dict get $e -text] eq [string range $r 7 end]}]
    } -result {{ERROR: The request to join was sent; the room's admins have to approve it} proj@mux.test.example.com registration-required approval-required 1}

test mux-a-channel-naming-a-room-of-another-domain-is-not-believed \
    {a channel's #channel form naming a room on another domain leaves the row without a MUX room} \
    {*}$m2_env -body {
        room_disco evil@elsewhere.example
        on info {apply {{iq p} {
            ok [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Dev
                j feature -var $::NS
                j #as-is [form ${::NS}#channel {kind text room evil@elsewhere.example}]
            }]
        }}}
        set r [call room -jid $DEV]
        list [dict get $r channel room] [c mux ChannelOf $DEV]
    } -result {evil@elsewhere.example {}}

test mux-channels-reads-the-space-node-in-position-order \
    {channels asks the room's urn:xmpp:spaces:0 items and answers each channel's kind, place and bookmark (a feed's the <pubsub-node/> of https://ns.another.im/mux/pubsub-node-bookmark/0, not of the retired urn:xmpp: name), the avatar item and another domain's left out} \
    {*}$m2_env -body {
        on pubsub {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    j item -id proj.voice@mux.test.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -name Voice {
                            j extensions { j channel -ns $::NS -kind voice -position 30 -category Voice }
                        }
                    }
                    j item -id $::ROOM {
                        j conference -ns urn:xmpp:bookmarks:1 -name general -autojoin true {
                            j extensions { j channel -ns $::NS -kind text -position 10 -category Text -mls 0 }
                        }
                    }
                    j item -id proj.news@mux.test.example.com {
                        j pubsub-node -ns https://ns.another.im/mux/pubsub-node-bookmark/0 -jid proj.news@mux.test.example.com \
                            -node urn:xmpp:pubsub-social-feed:1 {
                            j extensions { j channel -ns $::NS -kind feed -position 20 }
                        }
                    }
                    j item -id proj.old@mux.test.example.com {
                        j pubsub-node -ns urn:xmpp:pubsub-node-bookmark:0 -jid proj.old@mux.test.example.com \
                            -node urn:xmpp:pubsub-social-feed:1 {
                            j extensions { j channel -ns $::NS -kind feed -position 25 }
                        }
                    }
                    j item -id urn:xmpp:spaces:avatar:metadata:0 { j metadata -ns urn:xmpp:avatar:metadata }
                    j item -id x@elsewhere.example { j conference -ns urn:xmpp:bookmarks:1 -name X }
                }
            }]
        }}}
        set out [call channels -room $ROOM]
        list [lmap c $out { list [dict get $c jid] [dict get $c kind] [dict get $c position] }] \
            [dict get [lindex $out 0] autojoin] [dict get [lindex $out 1] node] \
            [xsearch [asked pubsub] -get @to]
    } -result {{{proj@mux.test.example.com text 10} {proj.news@mux.test.example.com feed 20} {proj.voice@mux.test.example.com voice 30}} 1 urn:xmpp:pubsub-social-feed:1 proj@mux.test.example.com}

# -- creating and changing --------------------------------------------------------

test mux-create-sends-the-roomconfig-form-and-answers-the-channels \
    {create sends <create room=slug> with the #roomconfig form of the values given, answers the room and its channels, tells <RoomChanged> and follows the room's space node, as the room's first member} \
    {*}$m2_env -body {
        events RoomChanged
        on create {apply {{iq p} {
            ok [j created -ns $::NS -room $::ROOM {
                j channel -jid $::ROOM -kind text -name general
                j channel -jid proj.voice@mux.test.example.com -kind voice -name Voice
            }]
        }}}
        set r [call create -service $SVC -name {My Project} -slug proj -template team -public 0]
        set p [Payload [asked create]]
        list [xsearch $p -get @room] [xsearch $p x field @var FORM_TYPE value -get body] [submitted $p] \
            [dict get $r room] [lmap c [dict get $r channels] { dict get $c kind }] \
            [llength $::ev(RoomChanged)] [c pubsub subscribedKinds $ROOM urn:xmpp:spaces:0]
    } -result [list proj ${NS}#roomconfig {name {{My Project}} template team public 0} proj@mux.test.example.com {text voice} 1 mux]

test mux-create-a-refusal-is-told-in-words \
    {a conflict without the service's text reads as a taken address; the service's text wins where it gives one} \
    {*}$m2_env -body {
        on create {apply {{iq p} { list error conflict }}}
        set a [call create -service $SVC -name P]
        on create {apply {{iq p} { list error not-allowed "Only local users create rooms" }}}
        list $a [call create -service $SVC -name P]
    } -result {{ERROR: That address is taken or was used before} {ERROR: Only local users create rooms}}

test mux-create-channel-sends-its-fields \
    {create_channel sends <create-channel/> to the room with slug, name, kind, privacy and the hats as a multi-valued field} \
    {*}$m2_env -body {
        events ChannelsChanged
        on create-channel {apply {{iq p} {
            ok [j created -ns $::NS -room $::ROOM { j channel -jid $::DEV -kind text -name dev }]
        }}}
        set r [call create_channel -room $ROOM -slug dev -name Dev -privacy hats -hats {h:a h:b}]
        list [submitted [Payload [asked create-channel]]] [dict get [lindex [dict get $r channels] 0] jid] \
            [dict get [lindex $::ev(ChannelsChanged) 0] -changed]
    } -result {{slug dev name Dev privacy hats hats {h:a h:b}} proj.dev@mux.test.example.com proj.dev@mux.test.example.com}

test mux-a-voice-channel's-options-are-sent \
    {since 1.3.0 (mux-voice-0 3.1): create_channel and update_channel send -voice_max, -voice_video, -voice_screen, -voice_stage, -voice_chat (since 1.3.0-rc9, §12; booleans as 1 or 0) and -voice_e2ee as voice-* fields; those not given are not sent} \
    {*}$m2_env -body {
        on create-channel {apply {{iq p} {
            ok [j created -ns $::NS -room $::ROOM { j channel -jid $::DEV -kind voice -name dev }]
        }}}
        call create_channel -room $ROOM -slug dev -kind voice -voice_stage true -voice_max 12 -voice_e2ee pairwise
        set created [submitted [Payload [asked create-channel]]]
        on update {apply {{iq p} { ok }}}
        call update_channel -jid $DEV -voice_video 0 -voice_screen yes -voice_chat no
        list $created [submitted [Payload [asked update]]]
    } -result {{slug dev kind voice voice-max 12 voice-stage 1 voice-e2ee pairwise} {voice-video 0 voice-screen 1 voice-chat 0}}

test mux-a-voice-channel-is-never-unencrypted \
    {since 1.5.0: create_channel and update_channel refuse -voice_e2ee none (errorcode TACKY MUX MODE), in words, and send nothing; -voice_e2ee pairwise alone turns the encryption of a channel made without it on again, one that carries the clear mark too} \
    {*}$m2_env -body {
        on create-channel {apply {{iq p} { ok [j created -ns $::NS -room $::ROOM] }}}
        on update {apply {{iq p} { ok }}}
        set r {}
        foreach verb [list [list create_channel -room $ROOM -slug dev -kind voice] [list update_channel -jid $DEV -name Dev]] {
            foreach none {none " None"} {
                lappend r [catch {c mux {*}$verb -voice_e2ee $none -command [list apply {{x} {}}] \
                    -onerror [list apply {{x} {}}]} err opts] [dict get $opts -errorcode] [string match "*always encrypted*" $err]
            }
        }
        fake_run
        lappend r [llength [dict getdef $::seen create-channel {}]] [llength [dict getdef $::seen update {}]]
        c mux LearnItem $ROOM [dict create jid $DEV name Dev kind voice position 1 category "" \
            requires https://ns.another.im/mux/clear/0 encryption omemo autojoin 0 node ""]
        call update_channel -jid $DEV -voice_e2ee pairwise
        lappend r [submitted [Payload [asked update]]]
    } -result {1 {TACKY MUX MODE} 1 1 {TACKY MUX MODE} 1 1 {TACKY MUX MODE} 1 1 {TACKY MUX MODE} 1 0 0 {voice-e2ee pairwise}}

test mux-a-megolm-channel's-rotation-periods-are-sent \
    {since 1.3.0-rc11 (megolm-0 5.2, mux-0's megolm-rotation-period-ms and -msgs): create_channel sends -rotation_period_ms and -rotation_period_msgs beside the megolm/0 requirement; update_channel sends them too and the service's refusal (not-acceptable: chosen when a channel is made) is the error in its own words; one not a positive whole number is refused before anything is sent; those not given are not sent} \
    {*}$m2_env -body {
        set MG https://ns.another.im/megolm/0
        on create-channel {apply {{iq p} {
            ok [j created -ns $::NS -room $::ROOM { j channel -jid $::DEV -kind text -name dev }]
        }}}
        call create_channel -room $ROOM -slug dev -requires [list $MG] \
            -rotation_period_ms 3600000 -rotation_period_msgs 50
        set created [submitted [Payload [asked create-channel]]]
        call create_channel -room $ROOM -slug dev2 -requires [list $MG]
        set plain [submitted [Payload [asked create-channel]]]
        on update {apply {{iq p} { list error not-acceptable "The rotation periods are chosen when a channel is made" }}}
        set upd [call update_channel -jid $DEV -rotation_period_msgs 7]
        set sent [submitted [Payload [asked update]]]
        set n [llength [dict getdef $::seen create-channel {}]]
        set bad [catch {c mux create_channel -room $ROOM -slug dev3 -rotation_period_ms soon \
            -command [list apply {{x} {}}] -onerror [list apply {{x} {}}]} err]
        fake_run
        list $created $plain $upd $sent $bad $err [expr {[llength [dict getdef $::seen create-channel {}]] == $n}]
    } -result {{slug dev requires https://ns.another.im/megolm/0 megolm-rotation-period-ms 3600000 megolm-rotation-period-msgs 50} {slug dev2 requires https://ns.another.im/megolm/0} {ERROR: The rotation periods are chosen when a channel is made} {megolm-rotation-period-msgs 7} 1 {mux: -rotation_period_ms is a positive whole number} 1}

test mux-a-channel's-requirements-are-read-sent-and-gate-muc {since 1.3.0-rc1 (mux-0 7.1): a channel item's <requires/> is its rows' requires; create_channel and update_channel send `requires` as a multi-valued field (an empty list clears it; MLS itself is refused since 1.3.0, the next case); such a channel has no XEP-0045 face: muc join refuses it before anything goes out, naming what this client lacks} \
    {*}$m2_env -body {
        set MLS https://ns.another.im/mls/1
        # MLS is not in 1.3: lacked as any other.
        set lack [list $MLS urn:x:feeds]
        on pubsub {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    j item -id $::DEV {
                        j conference -ns urn:xmpp:bookmarks:1 -name dev {
                            j extensions {
                                j channel -ns $::NS -kind text -position 10
                                j requires -ns $::NS { j feature -var https://ns.another.im/mls/1; j feature -var urn:x:feeds }
                            }
                        }
                    }
                    j item -id $::ROOM {
                        j conference -ns urn:xmpp:bookmarks:1 -name general {
                            j extensions { j channel -ns $::NS -kind text -position 1 }
                        }
                    }
                }
            }]
        }}}
        set out [call channels -room $ROOM]
        on create-channel {apply {{iq p} {
            ok [j created -ns $::NS -room $::ROOM { j channel -jid $::DEV -kind text -name dev }]
        }}}
        call create_channel -room $ROOM -slug dev -requires [list urn:x:feeds]
        set created [submitted [Payload [asked create-channel]]]
        on update {apply {{iq p} { ok }}}
        call update_channel -jid $DEV -requires {}
        set cleared [submitted [Payload [asked update]]]
        set ::joinErr ""
        c muc join -jid $DEV -nick me -onerror [list apply {{e} { set ::joinErr $e }}]
        update
        set presences [llength [lmap w [c.conn get_written] { if {[dict get $w tag] ne "presence"} continue; set w }]]
        list [lmap c $out { list [dict get $c jid] [dict get $c requires] [dict exists $c mls] }] \
            $created $cleared [lindex [split $::joinErr \n] 0] [expr {[lrange [split $::joinErr \n] 1 end] eq $lack}] $presences \
            [c mux NoMucFace $ROOM] [c mux NoMucFace $DEV]
    } -result {{{proj@mux.test.example.com {} 0} {proj.dev@mux.test.example.com {https://ns.another.im/mls/1 urn:x:feeds} 0}} {slug dev requires urn:x:feeds} {requires {{}}} no_muc_face 1 0 0 1}

test mux-mls-and-megolm-channels-are-off {since 1.3.0 (the OM round): create_channel or update_channel naming MLS or the retired mux-megolm/0 is refused before anything is sent (megolm/0 is sent, the next cases); a channel whose item drops its requirements (the service migrated it) is an OMEMO channel again, its kept requirements gone; the lobby is no OMEMO channel} \
    {*}$m2_env -body {
        set MLS https://ns.another.im/mls/1
        set MM https://ns.another.im/mux-megolm/0
        set r {}
        foreach req [list [list $MLS] [list urn:x:feeds $MM]] {
            lappend r [catch {c mux create_channel -room $ROOM -slug dev -requires $req \
                -command [list apply {{x} {}}] -onerror [list apply {{x} {}}]} err opts] \
                [lindex [dict get $opts -errorcode] 2]
            lappend r [catch {c mux update_channel -jid $DEV -requires $req \
                -command [list apply {{x} {}}] -onerror [list apply {{x} {}}]}]
        }
        fake_run
        lappend r [llength [dict getdef $::seen create-channel {}]] [llength [dict getdef $::seen update {}]]
        set ::items [list [list $MLS]]
        on pubsub {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    j item -id $::DEV {
                        j conference -ns urn:xmpp:bookmarks:1 -name dev {
                            j extensions {
                                j channel -ns $::NS -kind text -position 10
                                if {[llength [lindex $::items 0]]} {
                                    j requires -ns $::NS { foreach f [lindex $::items 0] { j feature -var $f } }
                                }
                            }
                        }
                    }
                    j item -id $::ROOM {
                        j conference -ns urn:xmpp:bookmarks:1 -name general {
                            j extensions { j channel -ns $::NS -kind text -position 1 }
                        }
                    }
                }
            }]
        }}}
        call channels -room $ROOM
        lappend r [c mux IsOmemoChannel $DEV] [dict exists [c mux ChannelOf $DEV] mls]
        set ::items [list {}]
        call channels -room $ROOM
        lappend r [c mux IsOmemoChannel $DEV] [dict exists [c mux ChannelOf $DEV] requires] \
            [dict exists [c mux ChannelOf $DEV] mls] [c mux IsOmemoChannel $ROOM]
    } -result {1 ENCRYPTION_OFF 1 1 ENCRYPTION_OFF 1 0 0 0 0 1 0 0 0}

test mux-a-megolm-channel-is-a-muc-room-in-megolm-mode \
    {since 1.3.0-rc8 (megolm-0 5.2): create_channel with -requires megolm/0 is sent; an item requiring megolm/0 with <megolm rotation_period_ms rotation_period_msgs/> lists its periods (the defaults when it names none), is a Megolm channel (IsMegolmChannel, MegolmRotation) with its XEP-0045 face (NoMucFace 0), no OMEMO channel; an MLS one keeps no face; the lobby is no Megolm channel} \
    {*}$m2_env -body {
        set MG https://ns.another.im/megolm/0
        set r [list [catch {c mux create_channel -room $ROOM -slug dev -requires [list $MG] \
            -command [list apply {{x} {}}] -onerror [list apply {{x} {}}]}]]
        fake_run
        lappend r [llength [dict getdef $::seen create-channel {}]]
        set ::mgattrs [list -rotation_period_ms 3600000 -rotation_period_msgs 7]
        on pubsub {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    j item -id $::DEV {
                        j conference -ns urn:xmpp:bookmarks:1 -name dev {
                            j extensions {
                                j channel -ns $::NS -kind text -position 10 {
                                    j requires -ns $::NS { j feature -var https://ns.another.im/megolm/0 }
                                    j megolm -ns https://ns.another.im/megolm/0 {*}$::mgattrs
                                }
                            }
                        }
                    }
                    j item -id $::ROOM {
                        j conference -ns urn:xmpp:bookmarks:1 -name general {
                            j extensions { j channel -ns $::NS -kind text -position 1 }
                        }
                    }
                }
            }]
        }}}
        set out [call channels -room $ROOM]
        set d [lindex [lmap c $out { expr {[dict get $c jid] eq $::DEV ? $c : [continue]} }] 0]
        lappend r [dict get $d rotation_period_ms] [dict get $d rotation_period_msgs] \
            [c mux IsMegolmChannel $DEV] [c mux NoMucFace $DEV] [c mux IsOmemoChannel $DEV] \
            [c mux MegolmRotation $DEV] [c mux IsMegolmChannel $ROOM] [c mux MegolmRotation $ROOM]
        set ::mgattrs {}
        call channels -room $ROOM
        lappend r [c mux MegolmRotation $DEV?join]
    } -result {0 1 3600000 7 1 0 0 {ms 3600000 msgs 7} 0 {} {ms 604800000 msgs 100}}

test mux-a-channel's-bare-jid-is-its-megolm-room \
    {since 1.3.0-rc9 (megolm-0 §5, §9): the matrix module's RoomIdOf of a MUX channel's bare JID, a voice channel's that no one joined as a room, is the channel's room id, as of its room?join chat, never a 1:1 chat's with the channel; the room's own JID too; a JID the mux module has not learnt stays a 1:1 chat} \
    {*}$m2_env -body {
        on pubsub {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    j item -id proj.voice@mux.test.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -name Voice {
                            j extensions {
                                j channel -ns $::NS -kind voice -position 30 {
                                    j requires -ns $::NS { j feature -var https://ns.another.im/megolm/0 }
                                }
                            }
                        }
                    }
                    j item -id $::ROOM {
                        j conference -ns urn:xmpp:bookmarks:1 -name general {
                            j extensions { j channel -ns $::NS -kind text -position 1 }
                        }
                    }
                }
            }]
        }}}
        set VOICE proj.voice@mux.test.example.com
        set before [c matrix RoomIdOf $VOICE]
        call channels -room $ROOM
        set G ::tacky::xmpp::megolm
        set other other.voice@mux.test.example.com
        list [expr {$before eq [${G}::dm_room_id [c bare] $VOICE]}] [c mux IsMegolmChannel $VOICE] \
            [expr {[c matrix RoomIdOf $VOICE] eq [${G}::room_id $VOICE]}] \
            [expr {[c matrix RoomIdOf $VOICE] eq [c matrix RoomIdOf $VOICE?join]}] \
            [expr {[c matrix RoomIdOf $ROOM] eq [${G}::room_id $ROOM]}] \
            [expr {[c matrix RoomIdOf $other] eq [${G}::dm_room_id [c bare] $other]}]
    } -result {1 1 1 1 1 1}

test mux-a-refusal-for-missing-features-names-them {the service's not-acceptable with <requires/> (mux-0 7.1) is the word missing_features and each feature it names, a line each; the native join carries our XEP-0115 caps, and a channel whose requirements we lack is not subscribed to} \
    {*}$m2_env -body {
        on pubsub {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    j item -id $::DEV {
                        j conference -ns urn:xmpp:bookmarks:1 -name dev {
                            j extensions { j channel -ns $::NS -kind text; j requires -ns $::NS { j feature -var urn:x:nobody-has-this } }
                        }
                    }
                }
            }]
        }}}
        call channels -room $ROOM
        on join {apply {{iq p} {
            list error not-acceptable "" [j requires -ns $::NS { j feature -var urn:x:nobody-has-this }]
        }}}
        set r [call join -room $ROOM -subscriptions [list $DEV all $ROOM all]]
        set p [Payload [asked join]]
        list $r [xsearch $p subscribe -gather @channel] [llength [xsearch $p c -ns http://jabber.org/protocol/caps]] \
            [c mux Missing $DEV] [c mux Supports $ROOM]
    } -result {{ERROR: missing_features
urn:x:nobody-has-this} proj@mux.test.example.com 1 urn:x:nobody-has-this 1}

test mux-create-channel-forbidden \
    {a member without manage-channels hears it in words} \
    {*}$m2_env -body {
        on create-channel {apply {{iq p} { list error forbidden }}}
        call create_channel -room $ROOM -slug dev
    } -result {ERROR: We may not manage this room's channels}

test mux-update-room-sends-only-what-is-given \
    {update_room sends the fields named alone; with none it is an error and nothing goes out} \
    {*}$m2_env -body {
        on update {apply {{iq p} { ok }}}
        set a [call update_room -room $ROOM -join_model open -description ""]
        set sent [submitted [Payload [asked update]]]
        set n [llength [c.conn get_written]]
        list $a $sent [call update_room -room $ROOM] [expr {[llength [c.conn get_written]] - $n}]
    } -result {{} {description {{}} join-model open} {ERROR: mux update_room: nothing to change} 0}

test mux-update-channel-names-the-channel-name-field \
    {update_channel's name is the form's channel-name, sent to the channel's JID} \
    {*}$m2_env -body {
        on update {apply {{iq p} { ok }}}
        call update_channel -jid $DEV -name Development -position 5
        list [xsearch [asked update] -get @to] [submitted [Payload [asked update]]]
    } -result {proj.dev@mux.test.example.com {channel-name Development position 5}}

test mux-update-channel-hats-alone-send-the-hats-privacy \
    {update_channel with -hats and no -privacy sends privacy hats beside them, which the service needs to take the hats} \
    {*}$m2_env -body {
        on update {apply {{iq p} { ok }}}
        call update_channel -jid $DEV -hats {https://ns.another.im/mux/hat/ab}
        submitted [Payload [asked update]]
    } -result {privacy hats hats https://ns.another.im/mux/hat/ab}

test mux-delete-channel-refuses-the-room-itself \
    {delete_channel asks the JID's disco#info and sends no <destroy/> to a room: there it would end the room; a channel is removed and told as retracted} \
    {*}$m2_env -body {
        room_disco
        events ChannelsChanged
        on destroy {apply {{iq p} { ok }}}
        set a [call delete_channel -jid $ROOM]
        set none [llength [dict getdef $::seen destroy {}]]
        set b [call delete_channel -jid $DEV -reason old]
        list $a $none $b [xsearch [asked destroy] -get @to] [xsearch [Payload [asked destroy]] reason -get body] \
            [dict get [lindex $::ev(ChannelsChanged) end] -removed]
    } -result {{ERROR: That is the room itself; mux destroy removes the room} 0 {} proj.dev@mux.test.example.com old proj.dev@mux.test.example.com}

test mux-destroy-tells-the-room-gone \
    {destroy sends <destroy/> to the room and tells <RoomChanged> gone and <Left> with reason destroyed} \
    {*}$m2_env -body {
        events RoomChanged
        events Left
        on destroy {apply {{iq p} { ok }}}
        call destroy -room $ROOM -reason done
        list [dict get [lindex $::ev(RoomChanged) 0] -gone] [dict get [lindex $::ev(Left) 0] -room] \
            [dict get [lindex $::ev(Left) 0] -reason]
    } -result {1 proj@mux.test.example.com destroyed}

# -- membership ---------------------------------------------------------------------

proc joined_answer {} {
    on join {apply {{iq p} {
        ok [j joined -ns $::NS {
            j nick -ns http://jabber.org/protocol/nick -body Juliet
            j occupant-id -ns urn:xmpp:occupant-id:0 -id dd72603dXh3o
            j permissions -ns $::NS_PERM -version p-4 -allow {view send read-history} -affiliation member {
                j hat -ns urn:xmpp:hats:0 -uri https://ns.another.im/mux/hat/ab -title Helpers
            }
            j subscriptions {
                j subscription -channel $::ROOM -level all
                j subscription -channel $::DEV -level mentions
            }
            j metadata -ns urn:xmpp:mam:2 -channel $::ROOM {
                j start -id a1 -timestamp 2026-11-20T10:00:00Z
                j end -id a9 -timestamp 2026-11-21T10:00:00Z
            }
        }]
    }}}
}

test mux-join-sends-nick-token-and-subscriptions-and-reads-the-answer \
    {join sends <join/> with the nick, the token of a whole link and the subscriptions, answers nick, occupant id, permissions, subscriptions and archive bounds, and tells <Joined> and <PermissionsChanged>} \
    {*}$m2_env -body {
        joined_answer
        events Joined
        events PermissionsChanged
        set r [call join -room $ROOM -nick Juliet -token "xmpp:$ROOM?join;password=Zk3v" \
            -subscriptions [list $DEV mentions]]
        set p [Payload [asked join]]
        list [xsearch $p nick -get body] [xsearch $p token -get body] \
            [xsearch $p subscribe -get {@channel @level}] \
            [dict get $r occupant_id] [dict get $r permissions] [dict get $r subscriptions] \
            [dict get [lindex [dict get $r archives] 0] end_id] \
            [expr {[dict get [lindex [dict get $r archives] 0] end] > 0}] \
            [dict get [lindex $::ev(Joined) 0] -occupant_id] \
            [dict get [lindex $::ev(PermissionsChanged) 0] -allow] \
            [c pubsub subscribed $ROOM urn:xmpp:spaces:0]
    } -result {Juliet Zk3v {proj.dev@mux.test.example.com mentions} dd72603dXh3o {version p-4 allow {read-history send view} until 0 affiliation member hats {{uri https://ns.another.im/mux/hat/ab title Helpers}}} {{channel proj@mux.test.example.com level all origin {} hat {}} {channel proj.dev@mux.test.example.com level mentions origin {} hat {}}} a9 1 dd72603dXh3o {read-history send view} mux}

test mux-join-reads-the-room's-channels-for-the-voice-route \
    {a native join asks the room's space node itself (1.3.0-rc8 did not, and a member who had not listed the channels had groupcall join of a voice channel made a Muji call the channel refuses): while that answer is out, an unknown channel JID of the room is muxvoice's to ask (mux Unlisted, muxvoice Handles), another room's is not; answered, the voice channel is known as one and routed to muxvoice, a text channel and a channel never listed are not; leaving forgets the wait} \
    {*}$m2_env -body {
        joined_answer
        on pubsub {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    j item -id proj.voice@mux.test.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -name Voice {
                            j extensions { j channel -ns $::NS -kind voice -position 30 }
                        }
                    }
                    j item -id $::DEV {
                        j conference -ns urn:xmpp:bookmarks:1 -name dev {
                            j extensions { j channel -ns $::NS -kind text -position 20 }
                        }
                    }
                }
            }]
        }}}
        set V proj.voice@mux.test.example.com
        set route {{jid} { list [c mux Unlisted $jid] [c muxvoice Handles $jid] [lindex [c groupcall Way $jid] end] }}
        set r {}
        lappend r [apply $route $V]
        # The join answered alone: the list is still out.
        c mux join -room $ROOM {*}[capture]
        foreach st [c.conn get_written] {
            if {[dict get $st tag] ne "iq" || [TagOf $st] ne "join"} continue
            lappend ::answered [xsearch $st -get @id]
            Reply $st [{*}[dict get $::handlers join] $st [Payload $st]]
        }
        lappend r [dict get $::got nick] [apply $route $V] [apply $route other.voice@mux.test.example.com] \
            [apply $route $ROOM]
        fake_run
        lappend r [xsearch [asked pubsub] -get @to] [dict get [c mux ChannelOf $V] kind] \
            [apply $route $V] [apply $route $DEV] [apply $route proj.never@mux.test.example.com]
        # A second join whose list is never answered, then a leave.
        on pubsub {apply {{iq p} { list error item-not-found }}}
        on leave {apply {{iq p} { ok }}}
        c mux join -room $ROOM {*}[capture]
        foreach st [c.conn get_written] {
            if {[dict get $st tag] ne "iq" || [TagOf $st] ne "join" || [xsearch $st -get @id] in $::answered} continue
            lappend ::answered [xsearch $st -get @id]
            Reply $st [{*}[dict get $::handlers join] $st [Payload $st]]
        }
        lappend r [c mux Unlisted proj.never@mux.test.example.com]
        call leave -room $ROOM
        lappend r [c mux Unlisted proj.never@mux.test.example.com]
    } -result {{0 0 {}} Juliet {1 1 muxvoice} {0 0 {}} {0 0 {}} proj@mux.test.example.com voice {0 1 muxvoice} {0 0 {}} {0 0 {}} 1 0}

test mux-join-refusals-in-words \
    {a knock's registration-required says the request waits for approval; an expired token says the link expired; a link to another room is refused before anything goes out} \
    {*}$m2_env -body {
        on join {apply {{iq p} { list error registration-required }}}
        set a [call join -room $ROOM]
        on join {apply {{iq p} {
            list error not-authorized "" [j expired-token -ns $::NS_TOKEN]
        }}}
        set b [call join -room $ROOM -token old]
        list $a $b [call join -room $ROOM -token "xmpp:other@mux.test.example.com?join;password=x"]
    } -result {{ERROR: The request to join was sent; the room's admins have to approve it} {ERROR: The invite link has expired} {ERROR: mux join: the link names another room}}

test mux-the-space-node-tells-channels-changed-after-the-join \
    {after a join, an item and a retract of the room's space node (a headline from the room JID) are <ChannelsChanged>; the same from another room or a full JID is not} \
    {*}$m2_env -body {
        joined_answer
        call join -room $ROOM
        events ChannelsChanged
        foreach from [list $ROOM other@mux.test.example.com $ROOM/mallory] {
            c.conn feed [j message -type headline -from $from {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node urn:xmpp:spaces:0 {
                        j item -id $::DEV { j conference -ns urn:xmpp:bookmarks:1 -name dev }
                        j retract -id proj.old@mux.test.example.com
                    }
                }
            }]
        }
        set e [lindex $::ev(ChannelsChanged) 0]
        list [llength $::ev(ChannelsChanged)] [dict get $e -room] [dict get $e -changed] [dict get $e -removed]
    } -result {1 proj@mux.test.example.com proj.dev@mux.test.example.com proj.old@mux.test.example.com}

test mux-a-room-cannot-claim-another-room-or-its-channels \
    {a room's space node listing another room of the service, or a channel known as another room's, is not believed: neither is kept as this room's (its kind and requirements unchanged, the other room still a MUX room), channels leaves them out and a notification names neither in <ChannelsChanged>; the room's own new channel is learnt} \
    {*}$m2_env -body {
        set OTHER other@mux.test.example.com
        set ODEV other.dev@mux.test.example.com
        c mux KeepChannel $OTHER [dict create room $OTHER kind text]
        c mux KeepChannel $ODEV [dict create room $OTHER kind text]
        set claim [list apply {{other odev} {
            j item -id $other {
                j conference -ns urn:xmpp:bookmarks:1 -name lobby {
                    j extensions { j channel -ns $::NS -kind voice -position 1 }
                }
            }
            j item -id $odev {
                j conference -ns urn:xmpp:bookmarks:1 -name dev {
                    j extensions { j channel -ns $::NS -kind text -position 2; j requires -ns $::NS { j feature -var urn:x:feeds } }
                }
            }
        }} $OTHER $ODEV]
        on pubsub [list apply {{claim iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    {*}$claim
                    j item -id $::DEV { j conference -ns urn:xmpp:bookmarks:1 -name dev }
                }
            }]
        }} $claim]
        set listed [lmap ch [call channels -room $ROOM] { dict get $ch jid }]
        joined_answer
        call join -room $ROOM
        events ChannelsChanged
        c.conn feed [j message -type headline -from $ROOM {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:spaces:0 { {*}$claim; j retract -id $ODEV }
            }
        }]
        list $listed [c mux ChannelOf $OTHER] [c mux ChannelOf $ODEV] [c mux IsMuxRoom $OTHER] \
            [c mux ChannelOf $DEV] [lmap e $::ev(ChannelsChanged) { list [dict get $e -changed] [dict get $e -removed] }]
    } -result {proj.dev@mux.test.example.com {room other@mux.test.example.com kind text} {room other@mux.test.example.com kind text} 1 {room proj@mux.test.example.com kind text} {{{} {}}}}

# How many records and modes of channels the store holds.
proc kept_rows {} {
    lmap m {mux_channel mux_mode} {
        expr {[llength [[c store] module_prefix [c account_id] $m proj.c]] / 2}
    }
}

test mux-a-room-lists-no-more-channels-than-are-kept \
    {of a room's list and its later notifications no more than LISTED_MAX channels are taken, a known one always; a channel taken off the list goes with its record and its mode and makes room, unless we have a word of ours or a message there: its mode stays then; leaving the room takes what is left} \
    {*}$m2_env -body {
        set max $::tacky_mux::LISTED_MAX
        set ::tacky_mux::LISTED_MAX 3
        try {
            joined_answer
            on pubsub {apply {{iq p} {
                ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                    j items -node urn:xmpp:spaces:0 {
                        foreach n {1 2 3 4 5} {
                            j item -id proj.c$n@mux.test.example.com { j conference -ns urn:xmpp:bookmarks:1 -name c$n }
                        }
                    }
                }]
            }}}
            call join -room $ROOM
            set out [list [llength [call channels -room $ROOM]] [kept_rows]]
            set tell {{room tag n} {
                c.conn feed [j message -type headline -from $room {
                    j event -ns http://jabber.org/protocol/pubsub#event {
                        j items -node urn:xmpp:spaces:0 {
                            j $tag -id proj.c$n@mux.test.example.com { if {$tag eq "item"} { j conference -ns urn:xmpp:bookmarks:1 -name c$n } }
                        }
                    }
                }]
            }}
            apply $tell $ROOM item 6
            apply $tell $ROOM item 2
            lappend out [kept_rows]
            c message messagestore store [list [dict create timestamp 1000000 \
                chat_jid proj.c1@mux.test.example.com?join from_jid proj.c1@mux.test.example.com/bob \
                body earlier server_id r-1 own_id "" raw_xml ""]]
            apply $tell $ROOM retract 1
            apply $tell $ROOM retract 2
            lappend out [kept_rows] [c mux ModeOf proj.c1@mux.test.example.com] [c mux ModeOf proj.c2@mux.test.example.com]
            apply $tell $ROOM item 6
            lappend out [kept_rows] [c mux ChannelOf proj.c6@mux.test.example.com]
            on leave {apply {{iq p} { ok }}}
            call leave -room $ROOM
            lappend out [kept_rows]
        } finally { set ::tacky_mux::LISTED_MAX $max }
    } -result {3 {3 3} {3 3} {2 2} encrypted {} {3 3} {room proj@mux.test.example.com kind text} {1 1}}

test mux-a-channel's-heading-is-learnt-and-follows-a-move {since 1.3.0-rc4: a channel's heading (category) is kept from the room's list, from a space node item published after the join (a channel moved to another heading) and from its disco#info, and is its chat row's mux_category; a channel listed with no heading is kept too (since 1.3.0, the OM round: it is an OMEMO channel before its first join)} \
    {*}$m2_env -body {
        on pubsub {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    j item -id $::DEV {
                        j conference -ns urn:xmpp:bookmarks:1 -name dev {
                            j extensions { j channel -ns $::NS -kind text -position 20 -category New }
                        }
                    }
                    j item -id proj.plain@mux.test.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -name plain {
                            j extensions { j channel -ns $::NS -kind text -position 30 }
                        }
                    }
                }
            }]
        }}}
        call channels -room $ROOM
        set listed [c mux ChannelOf $DEV]
        set plain [c mux ChannelOf proj.plain@mux.test.example.com]
        joined_answer
        call join -room $ROOM
        c.conn feed [j message -type headline -from $ROOM {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:spaces:0 {
                    j item -id $::DEV {
                        j conference -ns urn:xmpp:bookmarks:1 -name dev {
                            j extensions { j channel -ns $::NS -kind text -position 20 -category Archive }
                        }
                    }
                }
            }
        }]
        set moved [dict getdef [c mux ChannelOf $DEV] category ""]
        c bookmarks Put [dict create jid $DEV name dev autojoin 1 nick "" password "" extensions_xml ""]
        set row [lsearch -inline -glob [lmap e [c chatlist get] {list [dict get $e jid] [dict getdef $e mux_category -]}] "$DEV*"]
        room_disco
        call room -jid $DEV
        list $listed $plain $moved [lindex $row 1] [dict getdef [c mux ChannelOf $DEV] category ""]
    } -result {{room proj@mux.test.example.com kind text category New} {room proj@mux.test.example.com kind text} Archive Archive Text}

test mux-leave-stops-the-notifications \
    {leave sends <leave/>, tells <Left> and forgets the space node: a later notification is not taken} \
    {*}$m2_env -body {
        joined_answer
        call join -room $ROOM
        on leave {apply {{iq p} { ok }}}
        events Left
        events ChannelsChanged
        set r [call leave -room $ROOM]
        c.conn feed [j message -type headline -from $ROOM {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:spaces:0 { j retract -id $::DEV }
            }
        }]
        list $r [llength $::ev(Left)] [llength $::ev(ChannelsChanged)] [c pubsub subscribed $ROOM urn:xmpp:spaces:0]
    } -result {{} 1 0 -}

test mux-and-another-module-follow-the-same-space-node \
    {when another module follows the room's space node too, a notification reaches both, and leave drops only mux's subscription kind} \
    {*}$m2_env -body {
        set ::probe {}
        c pubsub kind probe [list apply {{st} { lappend ::probe [xsearch $st -get @from] }}]
        c pubsub Remember $ROOM urn:xmpp:spaces:0 probe
        joined_answer
        call join -room $ROOM
        events ChannelsChanged
        set kinds [lsort [c pubsub subscribedKinds $ROOM urn:xmpp:spaces:0]]
        set retract [j message -type headline -from $ROOM {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:spaces:0 { j retract -id $::DEV }
            }
        }]
        c.conn feed $retract
        on leave {apply {{iq p} { ok }}}
        call leave -room $ROOM
        c.conn feed $retract
        set r [list $kinds [llength $::ev(ChannelsChanged)] $::probe \
            [c pubsub subscribedKinds $ROOM urn:xmpp:spaces:0]]
        c pubsub kind probe ""
        set r
    } -result {{mux probe} 1 {proj@mux.test.example.com proj@mux.test.example.com} probe}

test mux-leave-as-the-only-owner \
    {the room's only owner hears why it may not leave} \
    {*}$m2_env -body {
        on leave {apply {{iq p} { list error not-allowed }}}
        call leave -room $ROOM
    } -result {ERROR: The room's only owner may not leave it}

test mux-set-subscription \
    {set_subscription sends <update-subscription/> with the channel's level and answers the room's subscriptions; a level that is none of the five is refused} \
    {*}$m2_env -body {
        on update-subscription {apply {{iq p} {
            ok [j subscriptions -ns $::NS { j subscription -channel $::DEV -level none }]
        }}}
        set r [call set_subscription -room $ROOM -channel $DEV -level none]
        list [xsearch [Payload [asked update-subscription]] subscribe -get {@channel @level}] $r \
            [call set_subscription -room $ROOM -channel $DEV -level loud]
    } -result {{proj.dev@mux.test.example.com none} {{channel proj.dev@mux.test.example.com level none origin {} hat {}}} {ERROR: mux set_subscription: -level is all, mentions, none, presence or default}}

test mux-subscriptions-say-their-origin-and-default-resets \
    {subscriptions asks <subscriptions/> at the room and answers each row with its origin and, for a rule's default, the rule's hat; set_subscription -level default sends level default (the rules decide again); an origin the service does not define is read as none, a hat beside an explicit row dropped} \
    {*}$m2_env -body {
        set H https://ns.another.im/mux/hat/3f2a
        on subscriptions {apply {{iq p} {
            ok [j subscriptions -ns $::NS {
                j subscription -channel $::ROOM -level all -origin default
                j subscription -channel $::DEV -level all -origin default -hat https://ns.another.im/mux/hat/3f2a
                j subscription -channel proj.x@mux.test.example.com -level none -origin explicit -hat bogus
                j subscription -channel proj.y@mux.test.example.com -level none -origin weird
            }]
        }}}
        on update-subscription {apply {{iq p} {
            ok [j subscriptions -ns $::NS { j subscription -channel $::DEV -level all -origin default -hat https://ns.another.im/mux/hat/3f2a }]
        }}}
        set r [call subscriptions -room $ROOM]
        set u [call set_subscription -room $ROOM -channel $DEV -level default]
        list [dict get [Payload [asked subscriptions]] ns] \
            [lmap s $r { list [dict get $s level] [dict get $s origin] [dict get $s hat] }] \
            [xsearch [Payload [asked update-subscription]] subscribe -get @level] \
            [expr {[dict get [lindex $u 0] hat] eq $H}]
    } -result {https://ns.another.im/mux/0 {{all default {}} {all default https://ns.another.im/mux/hat/3f2a} {none explicit {}} {none {} {}}} default 1}

test mux-default-subscriptions-are-read-and-replaced \
    {default_subscriptions reads the room's rules with their version; set_default_subscriptions sends the rules in their order (category only where given) with the version and answers the new list; a rule that is no dict with hat and level, or a level of the subscriptions' own, is refused before the wire} \
    {*}$m2_env -body {
        set S https://ns.another.im/mux/hat/3f2a
        set E https://ns.another.im/mux/hat/everyone
        on default-subscriptions {apply {{iq p} {
            if {[xsearch $iq -get @type] eq "get"} {
                ok [j default-subscriptions -ns $::NS -version d-1]
            } else {
                ok [j default-subscriptions -ns $::NS -version d-2 {
                    foreach r [xsearch $p rule] { j #as-is $r }
                    j rule -hat https://ns.another.im/mux/hat/x -level loud
                }]
            }
        }}}
        set g [call default_subscriptions -room $ROOM]
        set s [call set_default_subscriptions -room $ROOM -version d-1 \
            -rules [list [dict create hat $S category Tickets level all] [dict create hat $E level none]]]
        set p [Payload [asked default-subscriptions]]
        list $g [xsearch $p -get @version] [lmap r [xsearch $p rule] { xsearch $r -get {@hat @category @level} }] \
            [dict get $s version] [lmap r [dict get $s rules] { list [dict get $r category] [dict get $r level] }] \
            [call set_default_subscriptions -room $ROOM -rules {{hat x}}] \
            [call set_default_subscriptions -room $ROOM -rules [list [dict create hat $S level presence]]]
    } -result [list {version d-1 rules {}} d-1 [list [list https://ns.another.im/mux/hat/3f2a Tickets all] [list https://ns.another.im/mux/hat/everyone {} none]] d-2 {{Tickets all} {{} none}} {ERROR: mux set_default_subscriptions: a rule is a dict with hat, level and an optional category} {ERROR: mux set_default_subscriptions: a rule's level is all, mentions or none}]

test mux-default-subscriptions-refusals-in-words \
    {a stale version, a hat the room lacks and a member without the permission are refused in the method's words unless the service gives a text} \
    {*}$m2_env -body {
        set out {}
        foreach c {conflict item-not-found forbidden} {
            on default-subscriptions [list apply {{c iq p} { list error $c }} $c]
            lappend out [call set_default_subscriptions -room $ROOM -rules {}]
        }
        set out
    } -result {{ERROR: The default notifications changed meanwhile; read them again} {ERROR: No such hat in this room} {ERROR: We may not change this room's default notifications}}

test mux-subscriptions-changed-from-a-known-room \
    {a headline <subscriptions/> from a room we joined is <SubscriptionsChanged> with the rows (a channel of another domain left out); from a JID we know nothing of, from a room's full JID, or not a headline, nothing} \
    {*}$m2_env -body {
        events SubscriptionsChanged
        on join {apply {{iq p} { ok [j joined -ns $::NS { j nick -ns http://jabber.org/protocol/nick -body Me }] }}}
        call join -room $ROOM
        set sub {
            j subscriptions -ns $::NS {
                j subscription -channel proj.t-1@mux.test.example.com -level all -origin default -hat https://ns.another.im/mux/hat/3f2a
                j subscription -channel evil@other.example -level all -origin default
            }
        }
        c.conn feed [j message -type headline -from $ROOM -to user@test.example.com $sub]
        c.conn feed [j message -type headline -from other@mux.test.example.com -to user@test.example.com $sub]
        c.conn feed [j message -type headline -from $ROOM/nick -to user@test.example.com $sub]
        c.conn feed [j message -type chat -from $ROOM -to user@test.example.com $sub]
        update
        list [llength $::ev(SubscriptionsChanged)] [dict get [lindex $::ev(SubscriptionsChanged) 0] -room] \
            [lmap s [dict get [lindex $::ev(SubscriptionsChanged) 0] -subscriptions] { list [dict get $s channel] [dict get $s level] [dict get $s origin] }]
    } -result {1 proj@mux.test.example.com {{proj.t-1@mux.test.example.com all default}}}

test mux-participants-pages-by-rsm \
    {participants sends the filters and RSM, answers each member with its hats and its JID only where the room gives one, and the page's bounds} \
    {*}$m2_env -body {
        on participants {apply {{iq p} {
            ok [j participants -ns $::NS -version m-7 {
                j participant -occupant-id o1 -nick Romeo -affiliation owner -online 1 -jid romeo@test.example.com {
                    j hat -ns urn:xmpp:hats:0 -uri https://ns.another.im/mux/hat/owner -title Owner
                }
                j participant -occupant-id o2 -nick Juliet -affiliation member -online 0
                j participant -nick NoId
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body o1
                    j last -body o2
                    j count -body 9
                }
            }]
        }}}
        set r [call participants -room $ROOM -max 2 -after o0 -online 1 -query ro]
        set p [Payload [asked participants]]
        list [xsearch $p -get {@online @query}] [xsearch $p set max -get body] [xsearch $p set after -get body] \
            [dict get $r version] [lmap m [dict get $r participants] { dict getdef $m jid - }] \
            [dict get [lindex [dict get $r participants] 0] hats] [dict get $r last] [dict get $r count]
    } -result {{1 ro} 2 o0 m-7 {romeo@test.example.com -} {{uri https://ns.another.im/mux/hat/owner title Owner}} o2 9}

test mux-summary-asks-each-channel-since \
    {summary sends one <channel jid since/> per channel given and answers last, unread and mentions} \
    {*}$m2_env -body {
        on summary {apply {{iq p} {
            ok [j summary -ns $::NS { j channel -jid $::DEV -last a9 -unread 4 -mentions 1 }]
        }}}
        set r [call summary -room $ROOM -since [list $DEV a5]]
        list [xsearch [Payload [asked summary]] channel -get {@jid @since}] $r
    } -result {{proj.dev@mux.test.example.com a5} {{channel proj.dev@mux.test.example.com last a9 unread 4 mentions 1}}}

test mux-set-nick-conflict \
    {set_nick sends <nick/> to the room; another member's nick is told so} \
    {*}$m2_env -body {
        on nick {apply {{iq p} { list error conflict }}}
        list [call set_nick -room $ROOM -nick Romeo] [xsearch [Payload [asked nick]] -get body]
    } -result {{ERROR: Another member has that nick} Romeo}

# -- permissions, overwrites, hats ---------------------------------------------------

test mux-permissions-tell-a-change-once \
    {permissions answers our own set; <PermissionsChanged> is told when the version moved, not again for the same one} \
    {*}$m2_env -body {
        room_disco
        call room -jid $DEV
        events PermissionsChanged
        on permissions {apply {{iq p} { ok [j permissions -ns $::NS_PERM -version p-5 -allow {view read-history}] }}}
        set r [call permissions -jid $DEV]
        call permissions -jid $DEV
        set e [lindex $::ev(PermissionsChanged) 0]
        list $r [llength $::ev(PermissionsChanged)] [dict get $e -room] [dict get $e -channel]
    } -result {{version p-5 allow {read-history view} until 0 affiliation {} hats {}} 1 proj@mux.test.example.com proj.dev@mux.test.example.com}

proc self_presence {from perms {self 1}} {
    c.conn feed [j presence -from $from {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation member -role participant
            if {$self} { j status -code 110 }
        }
        j permissions -ns $::NS_PERM -version [lindex $perms 0] -allow [lindex $perms 1]
    }]
}

test mux-our-presence-carries-our-permissions \
    {our own presence (110) in a channel learnt as MUX tells its permissions; another occupant's, or one from a channel not known as MUX, is not taken} \
    {*}$m2_env -body {
        room_disco
        call room -jid $DEV
        events PermissionsChanged
        self_presence $DEV/Juliet {p-6 {view send}}
        self_presence $DEV/Romeo {p-7 {view send kick}} 0
        self_presence plain@conference.test.example.com/me {p-8 {administrator}}
        lmap e $::ev(PermissionsChanged) { list [dict get $e -channel] [dict get $e -version] [dict get $e -allow] }
    } -result {{proj.dev@mux.test.example.com p-6 {send view}}}

test mux-catalogue-labels \
    {catalogue answers each permission with its scope, kinds and the English label} \
    {*}$m2_env -body {
        on catalogue {apply {{iq p} {
            ok [j catalogue -ns $::NS_PERM {
                j permission -id send -scope channel -kinds text {
                    j label @xml:lang de -body {Nachrichten senden}
                    j label @xml:lang en -body {Send messages}
                }
                j permission -id {bad id}
            }]
        }}}
        call catalogue -room $ROOM
    } -result {{id send scope channel kinds text label {Send messages}}}

test mux-overwrites-read-and-set \
    {overwrites reads the channel's entries; set_overwrites sends the version and each entry by hat or jid with its expiry in whole seconds (a fraction dropped), and answers the new list} \
    {*}$m2_env -body {
        on overwrites {apply {{iq p} {
            ok [j overwrites -ns $::NS_PERM -version p-8 {
                j overwrite -hat https://ns.another.im/mux/hat/everyone -deny view
                j overwrite -jid mallory@test.example.com -deny send -until 2026-11-22T00:00:00Z
            }]
        }}}
        set r [call overwrites -channel $DEV]
        set s [call set_overwrites -channel $DEV -version p-8 -overwrites [list \
            [dict create hat https://ns.another.im/mux/hat/everyone allow {} deny {view}] \
            [dict create jid mallory@test.example.com deny {send} until [expr {[clock scan 2026-11-22T00:00:00Z -format %Y-%m-%dT%H:%M:%SZ -gmt 1] * 1000000 + 654321}]]]]
        set p [Payload [asked overwrites]]
        list [dict get $r version] [lmap o [dict get $r overwrites] { list [dict get $o hat] [dict get $o jid] [dict get $o deny] [expr {[dict get $o until] > 0}] }] \
            [xsearch $p -get @version] [lmap o [xsearch $p overwrite] { xsearch $o -get {@jid @deny @until} }]
    } -result {p-8 {{https://ns.another.im/mux/hat/everyone {} view 0} {{} mallory@test.example.com send 1}} p-8 {{{} view {}} {mallory@test.example.com send 2026-11-22T00:00:00Z}}}

test mux-set-overwrites-refusals \
    {an entry naming both a hat and a jid is refused before anything goes out; a stale version reads as changed meanwhile} \
    {*}$m2_env -body {
        set a [call set_overwrites -channel $DEV -version p-1 -overwrites [list [dict create hat h jid j@test.example.com]]]
        on overwrites {apply {{iq p} { list error conflict }}}
        list $a [call set_overwrites -channel $DEV -version p-1 -overwrites [list [dict create hat h allow view]]]
    } -result {{ERROR: mux set_overwrites: each overwrite names a hat or a jid, not both} {ERROR: The overwrites changed meanwhile; read them again}}

# A two-stage XEP-0317 command: the bare execute answers a form, the
# completed one $result.
proc hat_command {node fields result} {
    on command:$node [list apply {{fields result iq p} {
        if {[xsearch $p x] eq ""} {
            return [ok [j command -ns $::CMD_NS -node [xsearch $p -get @node] -sessionid s1 -status executing {
                j actions -execute complete { j complete }
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:hats:commands }
                    foreach {var type} $fields { j field -var $var -type $type }
                }
            }]]
        }
        set ::hat_submit [submitted $p]
        ok [j command -ns $::CMD_NS -node [xsearch $p -get @node] -sessionid s1 -status completed $result]
    }} $fields $result]
}

test mux-hats-lists-positions-and-permissions \
    {hats runs the list command and reads MUX's position and permissions columns beside XEP-0317's} \
    {*}$m2_env -body {
        on command:urn:xmpp:hats:commands:list {apply {{iq p} {
            ok [j command -ns $::CMD_NS -node urn:xmpp:hats:commands:list -status completed {
                j x -ns jabber:x:data -type result {
                    j reported { j field -var hats#uri ; j field -var hats#title }
                    j item {
                        j field -var hats#uri { j value -body https://ns.another.im/mux/hat/moderator }
                        j field -var hats#title { j value -body Moderator }
                        j field -var hats#hue { j value -body 200 }
                        j field -var mux#hat_position { j value -body 5000 }
                        j field -var mux#hat_permissions { j value -body kick ; j value -body pin }
                    }
                }
            }]
        }}}
        call hats -room $ROOM
    } -result {{uri https://ns.another.im/mux/hat/moderator title Moderator position 5000 permissions {kick pin} hue 200}}

test mux-create-hat-fills-the-mux-fields \
    {create_hat completes the room's create form with the title, the permissions as a list and MUX's position and flags, and answers the hat's URI from the room's result form} \
    {*}$m2_env -body {
        hat_command urn:xmpp:hats:commands:create {hats#title text-single hats#uri text-single
            mux#hat_permissions list-multi mux#hat_position text-single mux#hat_mentionable boolean} \
            {
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:hats:commands }
                    j field -var hats#uri { j value -body https://ns.another.im/mux/hat/0123456789abcdef }
                }
                j note -type info -body {Hat created}
            }
        set r [call create_hat -room $ROOM -title Dev -permissions {send pin} -position 300 -mentionable 1]
        list $r [dict get $::hat_submit hats#title] [dict get $::hat_submit mux#hat_permissions] \
            [dict get $::hat_submit mux#hat_position] [dict get $::hat_submit mux#hat_mentionable]
    } -result {https://ns.another.im/mux/hat/0123456789abcdef Dev {send pin} 300 1}

test mux-create-hat-without-a-result-form-answers-the-uri-asked-for \
    {a room that completes create with a note alone answers the -uri given} \
    {*}$m2_env -body {
        hat_command urn:xmpp:hats:commands:create {hats#title text-single hats#uri text-single} \
            { j note -type info -body {Hat created} }
        call create_hat -room $ROOM -title Ops -uri urn:example:ops
    } -result urn:example:ops

# -- invites -----------------------------------------------------------------------------

test mux-invite-sends-the-extension-and-reads-the-token \
    {invite sends XEP-0488's <request/> with MUX's <invite scope grant label><hat/></invite>, and answers the token, its link and expiry} \
    {*}$m2_env -body {
        on request {apply {{iq p} {
            ok [j token -ns $::NS_TOKEN -delay 604800 -counter 5 -creator user@test.example.com -body Zk3v {
                j invite -ns $::NS -id 9c1e -scope $::DEV -grant member -uses 0 -label team \
                    -expire 2026-11-28T12:00:00Z -uri "xmpp:$::ROOM?join;password=Zk3v" \
                    -landing-url "https://mux.test.example.com/i/#xmpp:$::ROOM?join;password=Zk3v" {
                    j hat -uri h:1
                }
            }]
        }}}
        set r [call invite -room $ROOM -channel $DEV -expire 604800 -uses 5 -label team -hats {h:1}]
        set p [Payload [asked request]]
        list [xsearch $p -get {@delay @counter}] [xsearch $p invite -get {@scope @label}] [xsearch $p invite hat -get @uri] \
            [dict get $r id] [dict get $r token] [dict get $r uri] [expr {[dict get $r expire] > 0}] \
            [dict get $r counter] [dict get $r creator] [dict get $r hats]
    } -result {{604800 5} {proj.dev@mux.test.example.com team} h:1 9c1e Zk3v {xmpp:proj@mux.test.example.com?join;password=Zk3v} 1 5 user@test.example.com h:1}

test mux-invites-and-preview-say-the-hats-a-link-gives \
    {issue #163: invites answers the hats of a link (<invite><hat uri/>), none for one without; preview answers the card's `grant` and `hats`, both empty where the service sends neither} \
    {*}$m2_env -body {
        on tokens {apply {{iq p} {
            ok [j tokens -ns $::NS_TOKEN {
                j token -delay 60 -creator user@test.example.com {
                    j invite -ns $::NS -id c1 -grant member { j hat -uri urn:mod; j hat -uri urn:ops; j hat; j hat -uri urn:mod }
                }
                j token -delay 60 -creator user@test.example.com { j invite -ns $::NS -id c2 -grant admin }
            }]
        }}}
        set out [lmap i [call invites -room $ROOM] { list [dict get $i id] [dict get $i grant] [dict get $i hats] }]
        foreach card {{name P grant member hats {urn:mod urn:ops}} {name P}} {
            on preview [list apply {{card iq p} {
                ok [j preview -ns $::NS { j #as-is [form ${::NS}#room-info $card] }]
            }} $card]
            set r [call preview -room $ROOM -token Zk3v]
            lappend out [dict get $r grant] [dict get $r hats]
        }
        set out
    } -result {{c1 member {urn:mod urn:ops}} {c2 admin {}} member {urn:mod urn:ops} {} {}}

test mux-invites-list-and-revoke-by-id \
    {invites lists the room's tokens without their text, a revoked one marked; revoke_invite sends <revoke><invite id/></revoke>} \
    {*}$m2_env -body {
        on tokens {apply {{iq p} {
            ok [j tokens -ns $::NS_TOKEN {
                j token -delay 60 -creator user@test.example.com { j invite -ns $::NS -id a1 -uses 2 -grant member }
                j token -delay 60 -creator user@test.example.com { j invite -ns $::NS -id a0 -uses 0 -revoked 1 }
            }]
        }}}
        on revoke {apply {{iq p} { ok }}}
        set l [call invites -room $ROOM]
        set r [call revoke_invite -room $ROOM -id a1]
        list [lmap i $l { list [dict get $i id] [dict get $i token] [dict get $i uses] [dict get $i revoked] }] $r \
            [xsearch [Payload [asked revoke]] invite -get @id]
    } -result {{{a1 {} 2 0} {a0 {} 0 1}} {} a1}

test mux-invites-say-the-uses-left \
    {invites answers uses_left from a token's counter (the uses left as the room lists them), 0 for a used-up link and none for an unbounded one, where counter alone reads 0 for both} \
    {*}$m2_env -body {
        on tokens {apply {{iq p} {
            ok [j tokens -ns $::NS_TOKEN {
                j token -delay 60 -counter 4 -creator user@test.example.com { j invite -ns $::NS -id b1 -uses 1 }
                j token -delay 60 -counter 0 -creator user@test.example.com { j invite -ns $::NS -id b2 -uses 1 }
                j token -delay 60 -creator user@test.example.com { j invite -ns $::NS -id b3 -uses 7 }
            }]
        }}}
        lmap i [call invites -room $ROOM] {
            list [dict get $i id] [dict get $i counter] [dict get $i uses] [dict getdef $i uses_left none]
        }
    } -result {{b1 4 1 4} {b2 0 1 0} {b3 0 7 none}}

test mux-preview-reads-the-room-info-card \
    {preview sends the token of a link and answers the #room-info card} \
    {*}$m2_env -body {
        on preview {apply {{iq p} {
            ok [j preview -ns $::NS {
                j #as-is [form ${::NS}#room-info {name Project members 12 online 3 inviter Romeo expire 2026-11-28T12:00:00Z}]
            }]
        }}}
        set r [call preview -room $ROOM -token "xmpp:$ROOM?join;password=Zk3v"]
        list [xsearch [Payload [asked preview]] token -get body] [dict get $r name] [dict get $r members] \
            [dict get $r inviter] [expr {[dict get $r expire] > 0}]
    } -result {Zk3v Project 12 Romeo 1}

# -- guests, the host's side (since 1.3.0-rc1, mux-0 4.1, 8.1, 10) -------------------

test mux-guests-room-policy-and-preview-say-whether-guests-may-come \
    {a room's #room form `guests`, the policy form's `anonymous-users` and the card's `guests` are read: MuxRoom.guests, MuxPolicy.anonymous_users, MuxPreview.guests; absent they are 0 and empty} \
    {*}$m2_env -body {
        on info {apply {{iq p} {
            if {[xsearch $iq -get @to] eq $::SVC} {
                return [ok [j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category conference -type text -name MUX
                    j feature -var $::NS
                    j #as-is [form https://ns.another.im/mux/policy/0 {create local anonymous-users {^[0-9]{16,}$}}]
                }]]
            }
            ok [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Standup
                j feature -var $::NS
                j #as-is [form ${::NS}#room {join-model open guests 1 members 1}]
            }]
        }}}
        on items {apply {{iq p} { ok [j query -ns http://jabber.org/protocol/disco#items { j item -jid $::SVC }] }}}
        on permissions {apply {{iq p} { list error item-not-found }}}
        on preview {apply {{iq p} { ok [j preview -ns $::NS { j #as-is [form ${::NS}#room-info {name Standup guests 1}] }] }}}
        set r [call room -jid $ROOM]
        set s [lindex [call services] 0]
        set v [call preview -room $ROOM -token Zk3v]
        room_disco
        on preview {apply {{iq p} { ok [j preview -ns $::NS { j #as-is [form ${::NS}#room-info {name Project}] }] }}}
        set r0 [call room -jid $ROOM]
        set v0 [call preview -room $ROOM -token Zk3v]
        list [dict get $r guests] [dict get $s policy anonymous_users] [dict get $v guests] \
            [dict get $r0 guests] [dict get $v0 guests]
    } -result {1 {^[0-9]{16,}$} 1 0 0}

test mux-policy-names-the-guests-web-app \
    {the policy form's `web` (the web app whose guest page takes the service's guests) is MuxPolicy.web; absent it is empty} \
    {*}$m2_env -body {
        set web {{url} {
            on info [list apply {{url iq p} {
                ok [j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category conference -type text -name MUX
                    j feature -var $::NS
                    j #as-is [form https://ns.another.im/mux/policy/0 [concat {create local} [expr {$url eq "" ? {} : [list web $url]}]]]
                }]
            }} $url]
            on items {apply {{iq p} { ok [j query -ns http://jabber.org/protocol/disco#items { j item -jid $::SVC }] }}}
        }}
        apply $web https://web.example/
        set a [dict get [lindex [call services] 0] policy web]
        apply $web ""
        set b [dict get [lindex [call services] 0] policy web]
        list $a $b
    } -result {https://web.example/ {}}

test mux-service-reads-one-service-of-any-server \
    {service -jid asks that JID's disco#info and answers a MuxService (its name, may_create, the policy with web); a JID that is no MUX service, a refusal, and a room's JID are errors} \
    {*}$m2_env -body {
        on info {apply {{iq p} {
            ok [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Elsewhere
                j feature -var $::NS
                j #as-is [form https://ns.another.im/mux/policy/0 {create local web https://web.example/}]
            }]
        }}}
        set a [call service -jid $SVC]
        set asked [xsearch [asked info] -get @to]
        on info {apply {{iq p} { ok [j query -ns http://jabber.org/protocol/disco#info { j identity -category conference -type text }] }}}
        set b [call service -jid $SVC]
        on info {apply {{iq p} { list error item-not-found }}}
        set c [call service -jid $SVC]
        set d [call service -jid $ROOM]
        list [dict get $a jid] [dict get $a name] [dict get $a may_create] [dict get $a policy web] $asked \
            [string match "ERROR: *no MUX service" $b] [string match "ERROR: *" $c] [string match "ERROR: *bare JID" $d]
    } -result [list $SVC Elsewhere 0 https://web.example/ $SVC 1 1 1]

test mux-create-a-meeting-sends-guests-and-answers-its-invite-link \
    {create -template meeting -guests 1 sends both in the #roomconfig form; the meeting's <created><invite uri expire/> is MuxCreated.invite with the token out of its link, no id, ours; an invite naming another room is left out} \
    {*}$m2_env -body {
        on create {apply {{iq p} {
            ok [j created -ns $::NS -room $::ROOM {
                j channel -jid $::ROOM -kind text -name general
                j channel -jid proj.voice@mux.test.example.com -kind voice -name Voice
                j invite -ns $::NS -uri "xmpp:$::ROOM?join;password=Zk3vQm9x" -expire 2026-12-23T12:00:00Z
            }]
        }}}
        set r [call create -service $SVC -name Standup -template meeting -guests 1]
        set sent [submitted [Payload [asked create]]]
        set inv [dict get $r invite]
        on create {apply {{iq p} {
            ok [j created -ns $::NS -room $::ROOM {
                j channel -jid $::ROOM -kind text -name general
                j invite -ns $::NS -uri "xmpp:evil@mux.test.example.com?join;password=Zk3v" -expire 2026-12-23T12:00:00Z
            }]
        }}}
        set e [call create -service $SVC -name Standup -template meeting]
        on create {apply {{iq p} { ok [j created -ns $::NS -room $::ROOM { j channel -jid $::ROOM -kind text -name general }] }}}
        set t [call create -service $SVC -name Team -template team]
        list $sent [dict get $inv token] [dict get $inv uri] [expr {[dict get $inv expire] > 0}] \
            [dict get $inv id] [dict get $inv creator] [dict exists $e invite] [dict exists $t invite]
    } -result {{name Standup template meeting guests 1} Zk3vQm9x {xmpp:proj@mux.test.example.com?join;password=Zk3vQm9x} 1 {} user@test.example.com 0 0}

test mux-update-room-sends-guests \
    {update_room -guests 0 sends `guests` 0 alone} \
    {*}$m2_env -body {
        on update {apply {{iq p} { ok }}}
        set a [call update_room -room $ROOM -guests 0]
        list $a [submitted [Payload [asked update]]]
    } -result {{} {guests 0}}

test mux-revoke-invite-by-its-token \
    {revoke_invite -token sends XEP-0488's <revoke>TOKEN</revoke> (a whole link gives its token); neither or both of -id and -token is an error and nothing goes out} \
    {*}$m2_env -body {
        on revoke {apply {{iq p} { ok }}}
        set a [call revoke_invite -room $ROOM -token "xmpp:$ROOM?join;password=Zk3vQm9x"]
        set p [Payload [asked revoke]]
        set n [llength [c.conn get_written]]
        set b [call revoke_invite -room $ROOM]
        set c [call revoke_invite -room $ROOM -id a1 -token Zk3v]
        list $a [dict get $p ns] [string trim [dict get $p body]] [llength [xsearch $p invite]] $b $c \
            [expr {[llength [c.conn get_written]] - $n}]
    } -result {{} urn:xmpp:muc-token-invite:0 Zk3vQm9x 0 {ERROR: mux revoke_invite: one of -id and -token} {ERROR: mux revoke_invite: one of -id and -token} 0}

test mux-a-link-to-a-known-mux-room-joins-natively \
    {muc join_by_link on a room known as MUX redeems the token by the native join, then joins the lobby with the room's nick and no password} \
    {*}$m2_env -body {
        room_disco
        call room -jid $ROOM
        joined_answer
        c muc join_by_link -uri "xmpp:$ROOM?join;password=Zk3v" -nick me {*}[capture]
        fake_run
        set p ""
        foreach st [c.conn get_written] { if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] ne ""} { set p $st } }
        list [xsearch [Payload [asked join]] token -get body] [xsearch $p -get @to] \
            [xsearch $p x -ns http://jabber.org/protocol/muc password -get body]
    } -result {Zk3v proj@mux.test.example.com/Juliet {}}

test mux-a-link-to-a-room-never-seen-asks-its-disco-info-and-joins-natively \
    {muc join_by_link on a room this device knows nothing of asks its disco#info first; the MUX answer leads to the native join with the token and a lobby join without a password} \
    {*}$m2_env -body {
        room_disco
        joined_answer
        set before [c mux IsMuxRoom $ROOM]
        c muc join_by_link -uri "xmpp:$ROOM?join;password=Zk3v" -nick me {*}[capture]
        fake_run
        set p ""
        foreach st [c.conn get_written] { if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] ne ""} { set p $st } }
        set order [lmap st [c.conn get_written] { expr {[dict get $st tag] eq "iq" ? [TagOf $st] : [continue]} }]
        list $before [expr {[lsearch $order info] < [lsearch $order join]}] [xsearch [Payload [asked join]] token -get body] \
            [xsearch $p -get @to] [xsearch $p x -ns http://jabber.org/protocol/muc password -get body]
    } -result {0 1 Zk3v proj@mux.test.example.com/Juliet {}}

# -- the end of a membership (since 1.5.0) --------------------------------------

set NOTES proj.notes@mux.test.example.com

# ROOM known as MUX with its channel DEV, both joined and bookmarked, NOTES
# (known by its shape alone) bookmarked, and a room of another name whose
# bookmark nothing here may touch. ::server: the bookmarks the server has.
proc end_setup {{native 1}} {
    room_disco
    # Our own account: a server with XEP-0402 bookmarks.
    set info [dict get $::handlers info]
    on info [list apply {{info iq p} {
        if {[xsearch $iq -get @to] ni {"" user@test.example.com}} { return [{*}$info $iq $p] }
        ok [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category pubsub -type pep
            foreach f {urn:xmpp:bookmarks:1#compat http://jabber.org/protocol/pubsub#publish-options} { j feature -var $f }
        }]
    }} $info]
    joined_answer
    set ::server {}
    on pubsub {apply {{iq p} {
        if {[xsearch $p retract] ne ""} {
            set ::server [lsearch -all -inline -not -exact $::server [xsearch $p retract item -get @id]]
            return [ok]
        }
        if {[xsearch $p publish] ne ""} { return [ok] }
        if {[xsearch $p items -get @node] ne "urn:xmpp:bookmarks:1"} { return {error item-not-found} }
        ok [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:bookmarks:1 {
                foreach b $::server {
                    j item -id $b { j conference -ns urn:xmpp:bookmarks:1 -autojoin true }
                }
            }
        }]
    }}}
    call room -jid $::DEV
    if {$native} { call join -room $::ROOM }
    foreach b [list $::ROOM $::DEV $::NOTES project@mux.test.example.com] {
        lappend ::server $b
        c bookmarks Put [dict create jid $b name "" autojoin 1 nick me password "" extensions ""]
    }
    # One listener a test, whichever round of it this is.
    if {$::end_listens} { set ::ev(Left) {} } else { events Left; set ::end_listens 1 }
}

proc end_joined {jid {aff member}} {
    c muc join -jid $jid -nick me
    fake_run
    standing $jid/me $aff
}

# Presence of JID (room/nick) with affiliation AFF, CODES and more: ours
# with 110 among the codes.
proc standing {jid aff args} {
    set o [dict merge {codes 110 type "" kid ""} $args]
    c.conn feed [j presence -from $jid {*}[expr {[dict get $o type] eq "" ? {} : [list -type [dict get $o type]]}] {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation $aff -role [expr {[dict get $o type] eq "" ? "participant" : "none"}]
            foreach code [dict get $o codes] { j status -code $code }
            if {[dict get $o kid] ne ""} { j #as-is [dict get $o kid] }
        }
    }]
}

proc end_marks {} { lsort [lmap r [c bookmarks Rows] { jid username [dict get $r jid] }] }
proc end_left {} { lmap e $::ev(Left) { list [jid username [dict get $e -room]] [dict get $e -reason] } }

# The rooms a presence of ours went to since the Nth stanza written.
proc end_presences {n type} {
    lsort -unique [lmap st [lrange [c.conn get_written] $n end] {
        if {[dict get $st tag] ne "presence" || [xsearch $st -get @to] eq ""
                || [xsearch $st -get @type] ne $type} continue
        jid username [jid bare [xsearch $st -get @to]]
    }]
}

# The service's answer to our <permissions/> with affiliation AFF.
proc end_perms {aff} {
    on permissions [list apply {{aff iq p} {
        ok [j permissions -ns $::NS_PERM -version p-9 -allow view -affiliation $aff]
    }} $aff]
}
proc no_such_room {} { j no-such-room -ns $::NS }

# -- every device follows the room's channels (since 1.5.0-rc1) ---------------

# The service's space node of ROOM, holding the channels in ::channels, and
# what it tells of one: published, or retracted.
proc follow_env {} {
    room_disco
    end_perms member
    set ::channels [list $::ROOM $::DEV]
    on pubsub {apply {{iq p} {
        ok [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:spaces:0 {
                foreach c $::channels { j item -id $c { j conference -ns urn:xmpp:bookmarks:1 -name $c } }
            }
        }]
    }}}
    events ChannelsChanged
}
proc follow_tell {tag jid} {
    c.conn feed [j message -type headline -from $::ROOM {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:spaces:0 {
                j $tag -id $jid { if {$tag eq "item"} { j conference -ns urn:xmpp:bookmarks:1 -name x } }
            }
        }
    }]
}
proc follow_told {} { lmap e $::ev(ChannelsChanged) { list [dict get $e -changed] [dict get $e -removed] } }
# The iqs the room was asked since the Nth stanza written, but for our
# <permissions/> there.
proc follow_asked {n} {
    llength [lmap st [lrange [c.conn get_written] $n end] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $::ROOM || [xsearch $st permissions] ne ""} continue
        set st }]
}

test mux-another-device-of-a-member-follows-the-channels \
    {a device that did not join natively (the account joined on another one, or by the service's own word): once the service says we are a member the room's space node is ours, its item and retract are <ChannelsChanged>} \
    {*}$m2_env -body {
        follow_env
        call room -jid $ROOM
        set before [follow_told]
        follow_tell item $NOTES
        follow_tell retract $DEV
        list $before [lrange [follow_told] 1 end]
    } -result [list {{{} {}}} [list [list $NOTES {}] [list {} $DEV]]]

test mux-a-permissions-answer-follows-the-channels-too \
    {mux permissions of the room says member: the same; a second answer tells nothing more} \
    {*}$m2_env -body {
        follow_env
        call permissions -jid $ROOM
        call permissions -jid $ROOM
        follow_tell item $NOTES
        follow_told
    } -result [list {{} {}} [list $NOTES {}]]

test mux-following-loses-no-channel-made-while-it-was-listed \
    {a channel made after the list was read and before the service said we are a member: the host is told to read again, and by then the node is ours} \
    {*}$m2_env -body {
        follow_env
        end_perms none
        call room -jid $ROOM
        set first [llength [call channels -room $ROOM]]
        lappend ::channels $NOTES
        follow_tell item $NOTES
        set unheard [follow_told]
        end_perms member
        set ::ours {}
        tacky listen mux <ChannelsChanged> {apply {{args} { set ::ours [c pubsub subscribedKinds $::ROOM urn:xmpp:spaces:0] }}}
        call permissions -jid $ROOM
        list $first $unheard [follow_told] $::ours [llength [call channels -room $ROOM]]
    } -result {2 {} {{{} {}}} mux 3}

test mux-back-on-a-new-connection-the-channels-are-to-be-read-again \
    {a channel made while the account was offline: after a new connection, once the room says we are still a member, one <ChannelsChanged> with nothing named, and no request for it} \
    {*}$m2_env -body {
        follow_env
        call room -jid $ROOM
        call channels -room $ROOM
        lappend ::channels $NOTES
        set ::ev(ChannelsChanged) {}
        set n [llength [c.conn get_written]]
        c bus publish <Ready>
        fake_run
        list [follow_told] [follow_asked $n] [llength [call channels -room $ROOM]]
    } -result {{{{} {}}} 0 3}

test mux-after-a-lock-on-the-session-the-channels-are-not-read-again \
    {the notes of the session's last client name the room: nothing is told at <Ready>, and they are handed on to the next lock, one before the room answered too; the connection after that is told as ever} \
    {*}$m2_env -body {
        follow_env
        call room -jid $ROOM
        c bus publish <Ready>
        fake_run
        set notes [c mux sessionNotes]
        set ::ev(ChannelsChanged) {}
        c mux sessionTake $notes
        c bus publish <Ready>
        set early [c mux sessionNotes]
        fake_run
        set out [list $notes $early [follow_told] [c mux sessionNotes]]
        c bus publish <Ready>
        fake_run
        lappend out [follow_told]
    } -result [list $ROOM $ROOM {} $ROOM {{{} {}}}]

test mux-a-room-that-does-not-say-member-tells-nothing \
    {after a new connection a room that says we are none, that is gone, that knows us no more or that does not answer as a room tells no <ChannelsChanged>} \
    {*}$m2_env -body {
        lmap how {none gone item-not-found service-unavailable} {
            follow_env
            call room -jid $ROOM
            set ::ev(ChannelsChanged) {}
            if {$how eq "none"} { end_perms none } else {
                on permissions [list apply {{how iq p} { list error $how }} $how]
                on subscriptions {apply {{iq p} { list error forbidden }}}
            }
            c bus publish <Ready>
            fake_run
            follow_told
        }
    } -result {{} {} {} {}}

test mux-a-stranger-follows-nothing \
    {a public room read by one who is no member: its node is not ours, a headline of it is told to nobody} \
    {*}$m2_env -body {
        follow_env
        end_perms none
        call room -jid $ROOM
        follow_tell item $NOTES
        list [follow_told] [c pubsub subscribedKinds $ROOM urn:xmpp:spaces:0]
    } -result {{} {}}

test mux-leave-leaves-the-lobby-and-removes-the-bookmarks \
    {issue #136: after <leave/> in an open room the lobby and the channels are left, their bookmarks removed here and on the server, another room's kept, the history kept, and <Left> told once with reason left, though the lobby said our affiliation is none first} \
    {*}$m2_env -body {
        end_setup
        end_joined $ROOM
        end_joined $DEV
        c.conn feed [j message -from $ROOM/juliet -type groupchat -id h1 { j body -body hello }]
        on leave {apply {{iq p} { standing $::ROOM/me none; ok }}}
        set n [llength [c.conn get_written]]
        set r [call leave -room $ROOM]
        fake_run
        list $r [end_left] [end_marks] $::server [end_presences $n unavailable] \
            [llength [dict get [c message messagestore get latest $ROOM?join] messages]] [c mux MemberState $ROOM]
    } -result {{} {{proj left}} project project@mux.test.example.com {proj proj.dev} 1 {}}

test mux-leave-refused-keeps-everything \
    {the only owner's refused leave keeps the bookmarks, the lobby and the membership's mark} \
    {*}$m2_env -body {
        end_setup
        end_joined $ROOM owner
        on leave {apply {{iq p} { list error not-allowed }}}
        set r [call leave -room $ROOM]
        list $r [end_left] [end_marks] [c muc is_joined -jid $ROOM] [c mux MemberState $ROOM]
    } -result {{ERROR: The room's only owner may not leave it} {} {proj proj.dev proj.notes project} 1 member}

test mux-leave-of-a-room-that-no-longer-knows-us \
    {issue #143: item-not-found or gone answers the leave as done: no error, <Left>, the bookmarks gone} \
    {*}$m2_env -body {
        set out {}
        foreach c {item-not-found gone} {
            end_setup
            on leave [list apply {{c iq p} { list error $c "No such room" }} $c]
            lappend out [call leave -room $ROOM] [end_left] [end_marks]
        }
        set out
    } -result {{} {{proj left}} project {} {{proj destroyed}} project}

test mux-leave-cut-short-is-found-at-the-next-start \
    {issue #136: the app ends after the service took the <leave/> and before its answer: at the next stream no channel is joined before the room has said whether we are a member, none after it said no, the bookmarks go, and <Left> says left} \
    {*}$m2_env -body {
        end_setup
        c mux leave -room $ROOM
        set state [c mux MemberState $ROOM]
        # The answer never comes; the next start.
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "iq" && [TagOf $st] eq "leave"} { lappend ::answered [xsearch $st -get @id] }
        }
        c bus publish <Disconnect>
        set ::ev(Left) {}
        end_perms none
        set hold [dict get $::handlers permissions]
        dict unset ::handlers permissions
        set n [llength [c.conn get_written]]
        c bus publish <Ready>
        # The bookmarks' answer comes first, the room's after it.
        foreach st [lrange [c.conn get_written] $n end] {
            if {[dict get $st tag] ne "iq" || [TagOf $st] ne "pubsub"
                    || [xsearch $st pubsub items -get @node] ne "urn:xmpp:bookmarks:1"} continue
            lappend ::answered [xsearch $st -get @id]
            Reply $st [{*}[dict get $::handlers pubsub] $st [Payload $st]]
        }
        set held [end_presences $n ""]
        dict set ::handlers permissions $hold
        fake_run
        list $state $held [end_presences $n ""] [end_left] [end_marks] $::server
    } -result {leaving {} {} {{proj left}} project project@mux.test.example.com}

# What went to the wire since stanza N, in order: permissions, leave,
# join:<room>, out:<room>.
proc leave_wire {n} {
    set out {}
    foreach st [lrange [c.conn get_written] $n end] {
        if {[dict get $st tag] eq "iq" && [TagOf $st] in {permissions leave}} { lappend out [TagOf $st]; continue }
        if {[dict get $st tag] ne "presence" || [xsearch $st -get @to] eq ""} continue
        lappend out [expr {[xsearch $st -get @type] eq "unavailable" ? "out" : "join"}]:[jid username [jid bare [xsearch $st -get @to]]]
    }
    return $out
}

# fake_run, the iqs of SKIP left unanswered.
proc run_but {skip} {
    set later {}
    foreach round {1 2 3 4 5 6} {
        foreach st [c.conn get_written] {
            set id [xsearch $st -get @id]
            if {[dict get $st tag] ne "iq" || $id in $::answered || [TagOf $st] ni $skip} continue
            lappend ::answered $id
            lappend later $id
        }
        fake_run
    }
    set ::answered [lmap id $::answered { if {$id in $later} continue; set id }]
}

# A new stream, everything answered but the room's <permissions/>: the
# channels' autojoin waits for that. The number of stanzas before it.
proc new_stream_asking {} {
    c bus publish <Disconnect>
    set ::ev(Left) {}
    end_perms member
    set n [llength [c.conn get_written]]
    c bus publish <Ready>
    run_but {permissions leave}
    return $n
}

# A leave whose answer the stream lost.
proc leave_cut_short {} {
    c mux leave -room $::ROOM
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [TagOf $st] eq "leave"} { lappend ::answered [xsearch $st -get @id] }
    }
}

test mux-leave-crossing-the-room's-answer-joins-nothing \
    {a new stream asks the room whether we are a member and holds the channels' autojoin; the user leaves before that answer: the answer (member, from before the leave) joins no channel behind the <leave/>, which in an open room would be a new membership; with no leave it joins what was held} \
    {*}$m2_env -body {
        set out {}
        foreach leave {1 0} {
            end_setup
            on leave {apply {{iq p} { ok }}}
            set n [new_stream_asking]
            lappend out [leave_wire $n]
            if {$leave} { c mux leave -room $ROOM }
            run_but {leave}
            lappend out [leave_wire $n]
            fake_run
            lappend out [leave_wire $n] [end_left] [end_marks] [c mux MemberState $ROOM]
        }
        join $out \n
    } -result {permissions
permissions leave
permissions leave
{proj left}
project

permissions
permissions join:proj.dev join:proj
permissions join:proj.dev join:proj

proj proj.dev proj.notes project
member}

test mux-leave-refused-joins-what-was-held \
    {the same crossing, and the room refuses the leave: the user is in the lobby and the channels again} \
    {*}$m2_env -body {
        end_setup
        on leave {apply {{iq p} { list error not-allowed }}}
        set n [new_stream_asking]
        c mux leave -room $ROOM
        run_but {leave}
        set mid [leave_wire $n]
        fake_run
        list $mid [leave_wire $n] [end_left] [c mux MemberState $ROOM]
    } -result {{permissions leave} {permissions leave join:proj.dev join:proj} {} member}

test mux-leave-cut-short-and-the-room-does-not-say \
    {a leave the last stream never heard answered, and at the next the room's answer is nothing definite: the service may have taken the leave, so no channel is joined and the mark stays} \
    {*}$m2_env -body {
        end_setup
        leave_cut_short
        c bus publish <Disconnect>
        on permissions {apply {{iq p} { list error service-unavailable }}}
        set n [llength [c.conn get_written]]
        c bus publish <Ready>
        fake_run
        list [leave_wire $n] [end_left] [c mux MemberState $ROOM]
    } -result {permissions {} leaving}

test mux-no-join-of-the-library's-own-while-a-leave-is-out \
    {between the <leave/> and its answer nothing joins the room's channels by itself: another device's bookmark, a rejoin after the room put us out, a line's JoinSoon; another room's join is not held; a refusal joins them, the leave taken does not} \
    {*}$m2_env -body {
        set out {}
        foreach answer {result {error not-allowed}} {
            end_setup
            end_perms member
            on leave [list apply {{a iq p} { set a }} $answer]
            c bookmarks Put [dict create jid $DEV name "" autojoin 0 nick me password "" extensions ""]
            set n [llength [c.conn get_written]]
            c mux leave -room $ROOM
            c.conn feed [j message -type headline -from user@test.example.com {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node urn:xmpp:bookmarks:1 {
                        j item -id $DEV { j conference -ns urn:xmpp:bookmarks:1 -autojoin true }
                    }
                }
            }]
            c bookmarks RejoinAfterRemoval $ROOM 332
            c bookmarks JoinSoon $DEV
            run_but {leave}
            lappend out [leave_wire $n] [c mux HoldsJoin project@mux.test.example.com]
            fake_run
            lappend out [leave_wire $n]
        }
        join $out \n
    } -result {leave
0
leave
leave
0
leave join:proj.dev join:proj}

test mux-a-second-leave-refused-asks-what-we-are \
    {the first leave was never answered and the room did not say; the second is refused, by which the room is still marked as being left: it is asked, and its word (member) joins the channels} \
    {*}$m2_env -body {
        end_setup
        leave_cut_short
        c bus publish <Disconnect>
        on permissions {apply {{iq p} { list error service-unavailable }}}
        c bus publish <Ready>
        fake_run
        end_perms member
        on leave {apply {{iq p} { list error not-allowed }}}
        set n [llength [c.conn get_written]]
        c mux leave -room $ROOM
        fake_run
        list [leave_wire $n] [c mux MemberState $ROOM]
    } -result {{leave permissions join:proj.dev join:proj} member}

test mux-a-join-waiting-for-the-room-does-not-go-out-behind-the-leave \
    {a channel's autojoin whose presence waits for the disco#info when the user leaves the room: the answer sends no presence, and a refused leave joins the channel} \
    {*}$m2_env -body {
        set out {}
        foreach answer {result {error not-allowed}} {
            end_setup
            end_perms member
            on leave [list apply {{a iq p} { set a }} $answer]
            set n [llength [c.conn get_written]]
            c bookmarks AutojoinOne $DEV
            c mux leave -room $ROOM
            run_but {leave}
            lappend out [leave_wire $n] [c muc IsJoining $DEV]
            fake_run
            lappend out [leave_wire $n]
        }
        set out
    } -result {leave 0 leave leave 0 {leave join:proj.dev}}

test mux-a-join-asked-after-a-lost-leave-is-a-membership \
    {the leave's answer never comes and the user joins the room again: taken in, we are a member and nothing is held any more} \
    {*}$m2_env -body {
        end_setup
        leave_cut_short
        call join -room $ROOM
        list [c mux MemberState $ROOM] [c mux HoldsJoin $DEV]
    } -result {member 0}

test mux-a-link's-join-answered-after-the-leave-enters-no-lobby \
    {the native join of a link answered once the room was left again: no lobby presence goes behind the <leave/>} \
    {*}$m2_env -body {
        end_setup
        on leave {apply {{iq p} { ok }}}
        set n [llength [c.conn get_written]]
        set ::told {}
        c mux JoinByLink $ROOM tok me {lappend ::told ok} {lappend ::told}
        c mux leave -room $ROOM
        fake_run
        list $::told [leave_wire $n] [c mux MemberState $ROOM]
    } -result {{{The room was left}} leave {}}

test mux-an-invite's-join-answered-after-the-leave-bookmarks-nothing \
    {the native join of an accepted invite (to the room, to its channel) answered once the room was left again: no bookmark with autojoin and no presence behind the <leave/>} \
    {*}$m2_env -body {
        set out {}
        foreach accept {{AcceptRoom $ROOM $ROOM tok list} {AcceptChannel $DEV tok $ROOM list {}}} {
            end_setup
            on leave {apply {{iq p} { ok }}}
            foreach jid [list $ROOM $DEV] { c bookmarks remove -jid $jid -leave 0 }
            set n [llength [c.conn get_written]]
            c.mux.roomway {*}[subst $accept]
            c mux leave -room $ROOM
            run_but {leave}
            lappend out [leave_wire $n] [end_marks]
        }
        set out
    } -result {leave {proj.notes project} leave {proj.notes project}}

test mux-still-a-member-joins-after-the-answer \
    {at a new stream a room that still has us is asked once, its channels join by their bookmarks once it answered, and nothing is told} \
    {*}$m2_env -body {
        end_setup
        end_perms member
        set n [llength [c.conn get_written]]
        c bus publish <Ready>
        fake_run
        list [llength [dict get $::seen permissions]] [end_left] [end_marks] \
            [lsearch -all -inline [lsort [lmap {jid nick} [c muc Occupancies] { jid username $jid }]] proj*]
    } -result {1 {} {proj proj.dev proj.notes project} {proj proj.dev}}

test mux-an-ended-membership-is-found-at-the-next-connection \
    {issue #143: with nothing heard live, the room's answer at the next stream ends it: affiliation none, outcast, gone; a room hidden from us (item-not-found) ends only when our subscriptions there are forbidden too} \
    {*}$m2_env -body {
        set out {}
        foreach {perms subs} {
            {ok none} {}
            {ok outcast} {}
            {error gone} {}
            {error item-not-found} {error forbidden}
        } {
            end_setup
            on permissions [list apply {{a iq p} {
                if {[lindex $a 0] eq "ok"} {
                    return [ok [j permissions -ns $::NS_PERM -version p-9 -allow view -affiliation [lindex $a 1]]]
                }
                set a
            }} $perms]
            on subscriptions [list apply {{a iq p} { set a }} $subs]
            c bus publish <Ready>
            fake_run
            lappend out [list {*}[end_left] [end_marks]]
        }
        set out
    } -result {{{proj removed} project} {{proj banned} project} {{proj destroyed} project} {{proj removed} project}}

test mux-an-unsure-answer-removes-nothing \
    {issue #143: an error that is no definite word (service down, no answer, a rename, a server's forbidden, an item-not-found that is not the service's while our subscriptions answer or fail otherwise, permissions naming no affiliation) keeps the bookmarks and the mark, tells nothing, and the channels join} \
    {*}$m2_env -body {
        set out {}
        foreach {perms subs} {
            {error service-unavailable} {}
            {error remote-server-timeout} {}
            {error remote-server-not-found} {}
            {error redirect} {}
            {error forbidden} {}
            {error not-allowed} {}
            {error item-not-found} {error service-unavailable}
            {error item-not-found} {error item-not-found}
            {error item-not-found} ok
            ok {}
        } {
            end_setup
            on permissions [list apply {{a iq p} {
                if {$a eq "ok"} { return [ok [j permissions -ns $::NS_PERM -version p-9 -allow view]] }
                set a
            }} $perms]
            on subscriptions [list apply {{a iq p} {
                if {$a eq "ok"} { return [ok [j subscriptions -ns $::NS]] }
                set a
            }} $subs]
            c bus publish <Ready>
            fake_run
            lappend out [list [end_left] [llength [end_marks]] [c mux MemberState $ROOM] \
                [expr {$ROOM in [c muc Occupancies]}]]
        }
        lsort -unique $out
    } -result {{{} 4 member 1}}

test mux-a-bookmark-another-device-added-goes-with-the-room \
    {a room found ended before this stream's bookmark list is in: a channel's bookmark only the server had is removed as the list comes, never joined} \
    {*}$m2_env -body {
        end_setup
        end_perms none
        lappend ::server proj.late@mux.test.example.com
        set pubsub [dict get $::handlers pubsub]
        set n [llength [c.conn get_written]]
        c bus publish <Ready>
        foreach st [lrange [c.conn get_written] $n end] {
            if {[dict get $st tag] ne "iq" || [TagOf $st] ne "permissions"} continue
            lappend ::answered [xsearch $st -get @id]
            Reply $st [{*}[dict get $::handlers permissions] $st [Payload $st]]
        }
        fake_run
        list [end_left] [end_marks] $::server [end_presences $n ""]
    } -result {{{proj removed}} project project@mux.test.example.com {}}

test mux-removed-banned-or-destroyed-live \
    {issue #143: the lobby's word about our own occupant (affiliation none in an open room, still present; 321; 301; <destroy/>) ends nothing itself, but has the service asked once, whose answer ends the membership; the bookmarks go, <Left> has the reason, once} \
    {*}$m2_env -body {
        set out {}
        foreach {aff how} [list \
                none {} \
                none {codes {110 321} type unavailable} \
                outcast {codes {110 301} type unavailable} \
                none [list type unavailable kid [j destroy]]] {
            end_setup
            end_perms member
            c bus publish <Ready>
            fake_run
            end_joined $ROOM
            end_joined $DEV
            end_perms none
            if {[string match *destroy* $how]} { on permissions {apply {{iq p} { list error gone }}} }
            set asked [llength [dict getdef $::seen permissions {}]]
            standing $ROOM/me $aff {*}$how
            set before [end_left]
            fake_run
            lappend out $before [expr {[llength [dict get $::seen permissions]] - $asked}]
            lappend out [list {*}[end_left] [end_marks] $::server]
            c bus publish <Disconnect>
            foreach {jid nick} [c muc Occupancies] { standing $jid/me none type unavailable }
        }
        set out
    } -result {{} 1 {{proj removed} project project@mux.test.example.com} {} 1 {{proj removed} project project@mux.test.example.com} {} 1 {{proj banned} project project@mux.test.example.com} {} 1 {{proj destroyed} project project@mux.test.example.com}}

# The room's headline to our account that the membership ended (mux-0 5.1):
# affiliation AFF, KID beside the item, ACTOR its <actor/>'s JID.
proc told_end {aff args} {
    set o [dict merge [dict create kid "" actor "" from $::ROOM] $args]
    c.conn feed [j message -type headline -from [dict get $o from] -to user@test.example.com {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation $aff -role none -jid user@test.example.com {
                if {[dict get $o actor] ne ""} { j actor -jid [dict get $o actor] }
            }
            if {[dict get $o kid] ne ""} { j #as-is [dict get $o kid] }
        }
    }]
}

test mux-the-room-tells-a-device-in-no-channel-of-the-end \
    {the room's headline (affiliation none, outcast, <destroy/>, none with our own JID as the actor: a leave on another device; with somebody else's: a removal) to a device in none of its channels ends nothing itself, but has the room asked once, whose answer ends the membership, <Left> told once with that reason and the bookmarks gone, though the headline comes twice} \
    {*}$m2_env -body {
        set out {}
        foreach {aff how} [list none {} outcast {} none [list kid [j destroy]] \
                none {actor user@test.example.com} none {actor admin@test.example.com}] {
            end_setup
            end_perms member
            c bus publish <Ready>
            fake_run
            end_perms none
            if {[string match *destroy* $how]} { on permissions {apply {{iq p} { list error gone }}} }
            set asked [llength [dict getdef $::seen permissions {}]]
            told_end $aff {*}$how
            told_end $aff {*}$how
            set before [end_left]
            fake_run
            told_end $aff {*}$how
            fake_run
            lappend out [list {*}$before [expr {[llength [dict get $::seen permissions]] - $asked}] \
                {*}[end_left] [end_marks]]
        }
        set out
    } -result {{1 {proj removed} project} {1 {proj banned} project} {1 {proj destroyed} project} {1 {proj left} project} {1 {proj removed} project}}

test mux-the-services-own-headlines-end-a-private-rooms-membership \
    {the stanzas as MUX 0.4 writes them (mux-0 5.1, with id, reason and alternate) to a member of a private room in none of its channels, which then answers <no-such-room/>: <Left> at once with removed, banned and destroyed apart, the bookmarks gone, no message kept; a copy that comes late, after the user is back in, has the room asked and ends nothing} \
    {*}$m2_env -body {
        set ::shown 0
        foreach e {<New> <Blocked>} { tacky listen message $e {apply {{args} { incr ::shown }}} }
        set out {}
        foreach kids {
            {<item affiliation='none' role='none' jid='user@test.example.com'><reason>Moved on</reason></item>}
            {<item affiliation='outcast' role='none' jid='user@test.example.com'><reason>Spam</reason></item>}
            {<item affiliation='none' role='none' jid='user@test.example.com'/><destroy jid='other@mux.test.example.com'><reason>Closing</reason></destroy>}
        } {
            end_setup
            end_perms member
            c bus publish <Ready>
            fake_run
            on permissions {apply {{iq p} { list error item-not-found "No such room" [no_such_room] }}}
            set told "<message xmlns='jabber:client' type='headline' from='$ROOM' to='user@test.example.com' id='ended-0a1b2c3d4e5f'><x xmlns='http://jabber.org/protocol/muc#user'>$kids</x>"
            c.conn feed [::tacky::core::xml::parse $told</message>]
            fake_run
            lappend out {*}[end_left] [end_marks] $::shown
            end_perms member
            c mux NoteMember $ROOM
            set n [llength [dict get $::seen permissions]]
            c.conn feed [::tacky::core::xml::parse "$told<delay xmlns='urn:xmpp:delay' stamp='2026-12-24T10:00:00Z'/></message>"]
            fake_run
            lappend out [expr {[llength [dict get $::seen permissions]] - $n}] [llength [end_left]] [c mux MemberState $ROOM]
        }
        set out
    } -result {{proj removed} project 0 1 1 member {proj banned} project 0 1 1 member {proj destroyed} project 0 1 1 member}

test mux-the-room's-headline-of-a-membership-that-goes-on-ends-nothing \
    {the headline of a removal that is over (the room still says that we are a member), one from another room or an occupant of ours, a normal message of the same content from elsewhere, one about affiliation member: nothing is told or removed, and only the first has the room asked} \
    {*}$m2_env -body {
        end_setup
        end_perms member
        c bus publish <Ready>
        fake_run
        set n [llength [dict get $::seen permissions]]
        told_end none
        fake_run
        set out [list [expr {[llength [dict get $::seen permissions]] - $n}] [end_left] [c mux MemberState $ROOM]]
        end_perms none
        told_end none from proj@evil.example
        told_end outcast from mallory@test.example.com
        told_end none from $ROOM/mallory kid [j destroy]
        told_end none from $DEV
        told_end member
        c.conn feed [j message -from proj@evil.example -to user@test.example.com {
            j x -ns http://jabber.org/protocol/muc#user { j item -affiliation none; j destroy }
        }]
        fake_run
        lappend out [expr {[llength [dict get $::seen permissions]] - $n}] [end_left] [c mux MemberState $ROOM] [end_marks]
    } -result {1 {} member 1 {} member {proj proj.dev proj.notes project}}

test mux-our-own-leave-and-the-room's-headline-are-one-end \
    {the room's headline of our own leave, before its answer (as the service sends it) or after: <Left> once, left, and the room is not asked} \
    {*}$m2_env -body {
        set out {}
        foreach when {before after} {
            end_setup
            end_perms none
            set n [llength [dict getdef $::seen permissions {}]]
            on leave [list apply {{when iq p} {
                if {$when eq "before"} { told_end none actor user@test.example.com }
                ok
            }} $when]
            call leave -room $ROOM
            if {$when eq "after"} { told_end none actor user@test.example.com }
            fake_run
            lappend out [end_left] [expr {[llength [dict getdef $::seen permissions {}]] - $n}] [end_marks]
        }
        set out
    } -result {{{proj left}} 0 project {{proj left}} 0 project}

test mux-nobody-else-removes-us \
    {another occupant's presence (with a forged 110, affiliation none or outcast, a <destroy/>), one from a JID that is no lobby of ours, a `left` event from an occupant or naming us, a kick (307) and a channel's own destroy end nothing} \
    {*}$m2_env -body {
        end_setup
        end_joined $ROOM
        end_joined $DEV
        standing $ROOM/mallory none codes {} type unavailable kid [j destroy]
        end_joined $ROOM
        standing $ROOM/mallory outcast codes {301} type unavailable
        standing $ROOM/mallory none codes {}
        standing proj@evil.example/me none
        standing proj@evil.example/me none type unavailable kid [j destroy]
        foreach from [list $ROOM/mallory proj@evil.example mallory@evil.example/x] {
            c.conn feed [j message -type groupchat -from $from {
                j event -ns $::NS -type left
                j occupant-id -ns urn:xmpp:occupant-id:0 -id dd72603dXh3o
            }]
        }
        standing $DEV/me none type unavailable kid [j destroy]
        standing $ROOM/me member codes {110 307} type unavailable
        fake_run
        set a [list [end_left] [c mux MemberState $ROOM] [expr {"proj" in [end_marks]}]]
        end_joined $ROOM
        standing $ROOM/mallory none codes {110}
        fake_run
        lappend a [end_left] [c mux MemberState $ROOM] [llength [dict getdef $::seen permissions {}]]
    } -result {{} member 1 {} member 0}

test mux-a-channel-that-put-us-out-has-the-room-asked \
    {in a channel but not in the lobby, the channel's 321 with affiliation none does not end the membership by itself: the room is asked, and its answer does; an answer naming us a member does not} \
    {*}$m2_env -body {
        set out {}
        foreach aff {member none} {
            end_setup
            end_perms $aff
            end_joined $DEV
            standing $DEV/me none codes {110 321} type unavailable
            set before [end_left]
            fake_run
            lappend out $before [end_left] [xsearch [asked permissions] -get @to]
        }
        set out
    } -result {{} {} proj@mux.test.example.com {} {{proj removed}} proj@mux.test.example.com}

test mux-a-room-only-joined-by-muc-is-a-membership \
    {the lobby joined as a XEP-0045 room and saying we are a member is kept as a membership, so its end is found later; affiliation none in a room we were never a member of tells nothing} \
    {*}$m2_env -body {
        end_setup 0
        end_joined $ROOM none
        set a [list [c mux MemberState $ROOM] [end_left]]
        standing $ROOM/me member
        lappend a [c mux MemberState $ROOM]
        end_perms none
        standing $ROOM/me none
        fake_run
        lappend a [end_left]
    } -result {{} {} member {{proj removed}}}

test mux-a-late-removal-does-not-end-a-new-membership \
    {the lobby's 321 (or affiliation none) of a removal that is over, let out of a queue after another device joined the room again: the service still has us, so no bookmark goes, nothing is told, and this device is back in the lobby; a mux leave the service refuses is not turned into one by such a presence either} \
    {*}$m2_env -body {
        end_setup
        end_perms member
        c bus publish <Ready>
        fake_run
        end_joined $ROOM
        end_joined $DEV
        standing $ROOM/me none codes {110 321} type unavailable
        set out [list [end_marks]]
        set n [llength [c.conn get_written]]
        fake_run
        lappend out [end_marks] [llength $::server] [end_left] [c mux MemberState $ROOM] [end_presences $n ""]
        end_joined $ROOM owner
        on leave {apply {{iq p} { standing $::ROOM/me none; list error not-allowed }}}
        lappend out [string range [call leave -room $ROOM] 0 5]
        fake_run
        lappend out [end_left] [end_marks]
    } -result {{proj proj.dev proj.notes project} {proj proj.dev proj.notes project} 4 {} member proj ERROR: {} {proj proj.dev proj.notes project}}

test mux-a-removal-the-service-does-not-confirm-is-asked-again \
    {the lobby says we are out and the service gives no answer: nothing is removed or told; the next stream asks again, and its answer ends it, with the reason the lobby gave} \
    {*}$m2_env -body {
        end_setup
        end_joined $ROOM
        on permissions {apply {{iq p} { list error remote-server-timeout }}}
        standing $ROOM/me outcast codes {110 301} type unavailable
        fake_run
        set out [list [end_left] [end_marks] [c mux MemberState $ROOM]]
        end_perms none
        c bus publish <Ready>
        fake_run
        lappend out [end_left] [end_marks]
    } -result {{} {proj proj.dev proj.notes project} member {{proj banned}} project}

foreach how {first second} {
test mux-no-such-room-keeps-the-bookmarks-$how \
    {<no-such-room/>, which a service that lost its store says of every room, found at a new stream (to the first question or, behind a bare item-not-found, the second), with no word from the lobby: the channels are left and <Left> told, but the bookmarks stay here and on the server with autojoin off; when the room is back, its bookmark's autojoin joins it, nothing holding it, and we are its member again} \
    {*}$m2_env -body [string map [list %HOW% $how] {
        set none {apply {{iq p} { list error item-not-found "No such room" [no_such_room] }}}
        set flags {{} { lsort [lmap r [c bookmarks Rows] { list [jid username [dict get $r jid]] [dict get $r autojoin] }] }}
        set out {}
        set how %HOW%
        end_setup
        on permissions [expr {$how eq "first" ? $none : {apply {{iq p} { list error item-not-found }}}}]
        on subscriptions $none
        c bus publish <Ready>
        fake_run
        lappend out [end_left] [apply $flags] [llength $::server]
        end_perms member
        c bookmarks item -jid $ROOM -autojoin 1 -onerror list
        fake_run
        lappend out [c muc IsJoining $ROOM]
        standing $ROOM/[c muc my_nick -jid $ROOM] member
        lappend out [c mux MemberState $ROOM] [llength [end_left]]
        set out
    }] -result "{{proj removed}} {{proj 0} {proj.dev 0} {proj.notes 0} {project 1}} 4 1 member 1"
}

test mux-the-lobby-s-word-and-no-such-room-remove-the-bookmarks \
    {a private room we are removed from or banned from: the lobby says so live and the service answers <no-such-room/>, two words of their own, so the bookmarks are removed here and on the server, and <Left> has the lobby's reason} \
    {*}$m2_env -body {
        set out {}
        foreach {aff code} {none 321 outcast 301} {
            end_setup
            end_perms member
            c bus publish <Ready>
            fake_run
            end_joined $ROOM
            on permissions {apply {{iq p} { list error item-not-found "No such room" [no_such_room] }}}
            standing $ROOM/me $aff codes [list 110 $code] type unavailable
            lappend out [end_left]
            fake_run
            lappend out [end_left] [end_marks] $::server
        }
        set out
    } -result {{} {{proj removed}} project project@mux.test.example.com {} {{proj banned}} project project@mux.test.example.com}

test mux-our-own-leave-removes-the-bookmarks-whatever-is-left-of-the-room \
    {our <leave/> answered <no-such-room/>, or cut short and the room gone from the service at the next start: the user asked, so the bookmarks are removed} \
    {*}$m2_env -body {
        set none {apply {{iq p} { list error item-not-found "No such room" [no_such_room] }}}
        end_setup
        on leave $none
        set out [list [call leave -room $ROOM] [end_left] [end_marks]]
        end_setup
        c mux leave -room $ROOM
        foreach st [c.conn get_written] {
            if {[dict get $st tag] eq "iq" && [TagOf $st] eq "leave"} { lappend ::answered [xsearch $st -get @id] }
        }
        on permissions $none
        c bus publish <Ready>
        fake_run
        lappend out [end_left] [end_marks]
    } -result {{} {{proj left}} project {{proj left}} project}

test mux-an-unknown-channel-is-no-room-of-ours \
    {the permissions of a channel this client has not learnt make no room of its address: it is not asked at the next stream; a room's and a known channel's note the room} \
    {*}$m2_env -body {
        end_setup 0
        end_perms member
        call permissions -jid proj.zzz@mux.test.example.com
        set out [list [c mux MemberState proj.zzz@mux.test.example.com] [c mux MemberState $ROOM]]
        call permissions -jid $DEV
        lappend out [c mux MemberState $DEV] [c mux MemberState $ROOM]
        call permissions -jid other@mux.test.example.com
        lappend out [c mux MemberState other@mux.test.example.com]
    } -result {{} {} {} member member}

test mux-a-dotted-name-elsewhere-is-no-channel \
    {a mux leave of a room on a service that never answered as a MUX one (item-not-found) takes no bookmark but that room's: team.x@d is no channel of team@d there} \
    {*}$m2_env -body {
        end_setup
        foreach b {team@conference.example.org team.x@conference.example.org} {
            c bookmarks Put [dict create jid $b name "" autojoin 1 nick me password "" extensions ""]
        }
        on leave {apply {{iq p} { list error item-not-found }}}
        call leave -room team@conference.example.org
        lsearch -all -inline [end_marks] team*
    } -result team.x


# -- the service's own headlines are no stranger's (since 1.3.0-rc7) ----------------
#
# With messages_from_strangers off, a headline of the service's (a space node
# item, a voice channel's #participants retraction) is no stranger's: the
# room's space node published before <created/> (interop #57, run 094830),
# a channel's retraction after we left its call (runs 100623, 105655).

set m2s_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res -owner ::tacky
} -extra-setup { fake_reset; tacky setting set -key messages_from_strangers -value 0 }]

proc blocked_from {} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne "<Blocked>"} continue
        dict get [lrange $e 2 end] -from
    }
}

proc space_headline {from} {
    j message -type headline -from $from -to user@test.example.com {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:spaces:0 {
                j item -id proj.moderation@mux.test.example.com {
                    j conference -ns urn:xmpp:bookmarks:1 -name moderation
                }
            }
        }
    }
}

test mux-a-new-room's-space-node-before-created-is-no-stranger \
    {the service publishes the new room's space node before it answers <created/>: that headline is not blocked as a stranger's; once the answer is in, a room of another service is judged as anyone, and a headline from a person still is} \
    {*}$m2s_env -body {
        on create {apply {{iq p} {
            c.conn feed [space_headline $::ROOM]
            ok [j created -ns $::NS -room $::ROOM { j channel -jid $::ROOM -kind text -name general }]
        }}}
        call create -service $SVC -name {My Project}
        set during [blocked_from]
        set ::_emitted {}
        c.conn feed [space_headline other@mux.elsewhere.example]
        c.conn feed [space_headline mallory@test.example.com]
        list $during [blocked_from] [llength [dict get [c message messagestore get latest $ROOM] messages]]
    } -result {{} {other@mux.elsewhere.example mallory@test.example.com} 0}

test mux-the-headline-of-a-room-kept-as-ours-is-no-stranger \
    {a room we are a member of by the store alone, neither joined nor listed since the start: its headline that the membership ended is not blocked as a stranger's; the same from a room we are no member of is} \
    {*}$m2s_env -body {
        c mux SetMember $ROOM member
        set ::_emitted {}
        told_end none
        set a [blocked_from]
        told_end none from other@mux.elsewhere.example
        list $a [blocked_from]
    } -result {{} other@mux.elsewhere.example}

test mux-a-refused-create-ends-the-grace \
    {after the service refuses a create, a headline from a room of that service we know nothing of is judged as anyone's} \
    {*}$m2s_env -body {
        on create {apply {{iq p} { list error conflict }}}
        set a [call create -service $SVC -name P]
        c.conn feed [space_headline proj2@mux.test.example.com]
        list $a [blocked_from]
    } -result {{ERROR: That address is taken or was used before} proj2@mux.test.example.com}

test mux-a-left-voice-channel's-retraction-is-no-stranger \
    {after a native join, a channel of the room's service retracting our #participants item (we left its call) is not blocked; a chat with a body from the same JID still is} \
    {*}$m2s_env -body {
        joined_answer
        call join -room $ROOM
        set ::_emitted {}
        c.conn feed [j message -type headline -from proj.lounge@mux.test.example.com -to user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node https://ns.another.im/mux/voice/0#participants { j retract -id dd72603dXh3o }
            }
        }]
        set a [blocked_from]
        c.conn feed [j message -type chat -from proj.lounge@mux.test.example.com -to user@test.example.com {
            j body -body hello
        }]
        list $a [blocked_from]
    } -result {{} proj.lounge@mux.test.example.com}

# -- clear channels (https://ns.another.im/mux/clear/0, since 1.5.0-beta1) ------
#
# The first mode learnt for a channel is kept, and nothing goes in the
# clear to one ever known as encrypted.

set CLEAR https://ns.another.im/mux/clear/0
set MGF https://ns.another.im/megolm/0

# One item of a space node: JID of KIND requiring VARS.
proc clear_item {jid vars {kind text} {ns ""}} {
    j item -id $jid {
        j conference -ns urn:xmpp:bookmarks:1 -name x {
            j extensions {
                j channel -ns $::NS -kind $kind -position 20
                j requires -ns [expr {$ns eq "" ? $::NS : $ns}] { foreach v $vars { j feature -var $v } }
            }
        }
    }
}

# The channel's disco#info as it says it now: ::csay {vars kind room},
# "" for an info with no #channel form.
proc clear_service {{vars {}} {kind text}} {
    set ::csay [list $vars $kind $::ROOM]
    set ::citems [list [clear_item $::DEV $vars $kind]]
    on info {apply {{iq p} {
        set to [xsearch $iq -get @to]
        if {$to eq $::ROOM} {
            return [ok [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name general
                j feature -var $::NS
                j #as-is [form ${::NS}#room {join-model open}]
                j #as-is [form ${::NS}#channel [list kind text room $::ROOM]]
            }]]
        }
        ok [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name dev
            foreach f [list http://jabber.org/protocol/muc $::NS muc_semianonymous] { j feature -var $f }
            if {$::csay ne ""} {
                lassign $::csay vars kind room
                if {$::CLEAR in $vars} { j feature -var $::CLEAR }
                j #as-is [form ${::NS}#channel [list kind $kind room $room requires $vars]]
            }
        }]
    }}}
    on pubsub {apply {{iq p} {
        ok [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:spaces:0 { foreach i $::citems { j #as-is $i } }
        }]
    }}}
}

# item | info: the channel learnt from the room's list or from itself.
proc clear_learn {how {vars -} {kind text}} {
    if {$vars ne "-"} { clear_service $vars $kind }
    if {$how eq "item"} { call channels -room $::ROOM } else { call room -jid $::DEV }
}

# {encryption OMEMO-channel clear MUC-face-missing must-encrypt}
proc clear_state {{jid ""}} {
    if {$jid eq ""} { set jid $::DEV }
    list [c mux EncryptionOf $jid] [c mux IsOmemoChannel $jid] [c mux IsClearChannel $jid] \
        [c mux NoMucFace $jid] [c mux MustEncrypt $jid]
}
proc conflicts {} { lmap e $::ev(ModeConflict) { list [dict get $e -channel] [dict get $e -kept] [dict get $e -claimed] } }
proc mode_row {{jid ""}} {
    [c store] module_get_text [c account_id] mux_mode [list [expr {$jid eq "" ? $::DEV : $jid}]]
}
set CLEARED {none 0 1 0 0}
# A clear channel known from its room's listing or a kept record alone,
# which has never said so itself: kept as clear, and nothing goes there
# until its own disco#info has said what it is (mux ListedOnly).
set LISTED {none 0 1 0 1}
set SEALED {omemo 1 0 0 1}

foreach how {item info} {
    test mux-clear-channel-learnt-from-its-$how \
        {a text channel whose <requires/> names the clear mark is in the clear: listed or described so, no OMEMO channel, joined on its MUC face by a plain presence, nothing missing, kept for the next start; one that is only listed takes nothing until it has said so itself} \
        {*}$m2_env -body {
            events ModeConflict
            set r [clear_learn $how [list $CLEAR]]
            set said [expr {$how eq "item" ? [dict get [lindex $r 0] encryption] : [dict get $r channel encryption]}]
            set n [llength [c.conn get_written]]
            c muc join -jid $DEV -nick me
            list $said [clear_state] [c mux Missing $DEV] [mode_row] [conflicts] \
                [llength [lsearch -all -inline -glob [lmap s [lrange [c.conn get_written] $n end] {
                    if {[dict get $s tag] ne "presence"} continue; xsearch $s -get @to }] $DEV/me]]
        } -result [list none [expr {$how eq "item" ? $LISTED : $CLEARED}] {} clear {} 1]
}

test mux-without-a-doubtless-mark-a-channel-is-encrypted \
    {no requirement, an empty or unknown one, the mark beside Megolm's or one we do not know, in a foreign <requires/>, in another case, on a voice, feed or unknown kind: never in the clear} \
    {*}$m2_env -body {
        set r {}
        set items [list \
            [clear_item proj.a@$SVC {}] [clear_item proj.b@$SVC {{}}] [clear_item proj.c@$SVC urn:x:other] \
            [clear_item proj.d@$SVC [list $CLEAR $MGF]] [clear_item proj.e@$SVC [list $CLEAR urn:x:other]] \
            [clear_item proj.f@$SVC [list $CLEAR] text urn:x:not-mux] \
            [clear_item proj.g@$SVC [string toupper $CLEAR]] [clear_item proj.h@$SVC [list $CLEAR] voice] \
            [clear_item proj.i@$SVC [list $CLEAR] feed] [clear_item proj.j@$SVC [list $CLEAR] stage] \
            [clear_item proj.k@$SVC [list $CLEAR/1]]]
        clear_service
        set ::citems $items
        set out [call channels -room $ROOM]
        lappend r [lsort -unique [lmap ch $out { dict get $ch encryption }]] [llength $out] \
            [lsort -unique [lmap ch $out { expr {$CLEAR in [dict get $ch requires]} }]] \
            [lsort -unique [lmap ch $out { c mux MustEncrypt [dict get $ch jid] }]] \
            [lsort -unique [lmap ch $out { c mux IsClearChannel [dict get $ch jid] }]] \
            [c mux EncryptionOf proj.d@$SVC]
        # The channel's own word the same way.
        foreach {vars kind} [list {} text [list $CLEAR $MGF] text [list $CLEAR urn:x:o] text [list $CLEAR] stage] {
            c mux KeepChannel $DEV ""
            lappend r [dict get [clear_learn info $vars $kind] channel encryption]
        }
        set r
    } -result {{megolm omemo} 11 0 1 0 megolm omemo megolm omemo omemo}

foreach how {item info} {
    test mux-an-encrypted-channel-stays-so-when-its-$how-says-clear \
        {a channel learnt as encrypted that then says it is clear is an OMEMO channel all the same and the host is told once; also after its record went (a disco#info with no #channel form), a deletion, and at the next start} \
        {*}$m2_env -body {
            events ModeConflict
            clear_learn item {}
            clear_learn $how [list $CLEAR]
            clear_learn $how
            set r [list [clear_state] [conflicts] [mode_row]]
            # The record gone: still nothing in the clear.
            clear_service [list $CLEAR]
            set ::csay ""
            call room -jid $DEV
            lappend r [c mux ChannelOf $DEV] [c mux MustEncrypt $DEV] [c omemo IsEnabled $DEV?join]
            clear_learn $how [list $CLEAR]
            lappend r [clear_state]
            # Destroyed and made again under the same JID, in the clear.
            on destroy {apply {{iq p} { ok }}}
            clear_service {}
            call delete_channel -jid $DEV
            lappend r [c mux ChannelOf $DEV]
            clear_learn $how [list $CLEAR]
            lappend r [clear_state]
            # The next start reads the store.
            set m [tacky_mux create %AUTO% -client c]
            lappend r [$m ModeOf $DEV] [$m MustEncrypt $DEV] [$m IsClearChannel $DEV]
            $m destroy
            set r
        } -result [list $SEALED [list [list proj.dev@mux.test.example.com encrypted clear]] encrypted {} 1 1 $SEALED {} $SEALED encrypted 1 0]
}

test mux-a-clear-channel-that-turns-encrypted-stays-encrypted \
    {a channel known as clear that later comes without the mark is encrypted from then on, the host told, and never clear again though it says so} \
    {*}$m2_env -body {
        events ModeConflict
        clear_learn info [list $CLEAR]
        set r [list [clear_state]]
        clear_learn item {}
        lappend r [clear_state] [mode_row]
        clear_learn info [list $CLEAR]
        clear_learn item [list $CLEAR]
        lappend r [clear_state] [conflicts]
    } -result [list $CLEARED $SEALED encrypted $SEALED \
        {{proj.dev@mux.test.example.com clear encrypted} {proj.dev@mux.test.example.com encrypted clear}}]

test mux-a-channel-from-before-its-mode-was-kept \
    {a store of 1.4: a channel's record without a mode is encrypted, one that named the clear mark (a requirement 1.4 lacked) is clear; an unreadable mode is encrypted} \
    {*}$m2_env -body {
        set store [c store]; set a [c account_id]
        foreach {jid ch} [list $DEV [list room $ROOM kind text] \
                proj.old@$SVC [list room $ROOM kind text requires [list $CLEAR]] \
                proj.bad@$SVC [list room $ROOM kind text requires [list $CLEAR]]] {
            $store commit [list [::tacky::core::storage::op_module_put_text $a mux_channel [list $jid] $ch]]
        }
        $store commit [list [::tacky::core::storage::op_module_put_text $a mux_mode [list proj.bad@$SVC] what]]
        set r [list [clear_state proj.old@$SVC] [clear_state proj.bad@$SVC]]
        clear_learn info [list $CLEAR]
        lappend r [clear_state] [mode_row] [mode_row proj.old@$SVC]
    } -result [list $LISTED {omemo 0 0 0 1} {omemo 1 0 0 1} encrypted clear]

test mux-only-the-channel-s-own-service-says-its-mode \
    {an item of another domain, a headline from a room we do not follow, another room listing the channel (known or not), a groupchat or a presence of an occupant carrying the mark: nothing learnt} \
    {*}$m2_env -body {
        events ModeConflict
        set evil evil@$SVC
        clear_service [list $CLEAR]
        set ::citems [list [clear_item dev@elsewhere.example [list $CLEAR]] [clear_item $DEV [list $CLEAR]]]
        # Another room's node, the channel not known here yet.
        set listed [call channels -room $evil]
        set r [list $listed [c mux ChannelOf $DEV] [mode_row] [c mux ChannelOf dev@elsewhere.example]]
        foreach from [list $ROOM $evil $DEV stranger@elsewhere.example] {
            c.conn feed [j message -type headline -from $from {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node urn:xmpp:spaces:0 { j #as-is [clear_item $DEV [list $CLEAR]] }
                }
            }]
        }
        set mark [list j requires -ns $NS "j feature -var $CLEAR"]
        c.conn feed [j message -type groupchat -from $DEV/mallory -id m1 { j body -body hi; {*}$mark
            j channel -ns $::NS -kind text { {*}$mark } }]
        c.conn feed [j presence -from $DEV/mallory { {*}$mark
            j channel -ns $::NS -kind text { {*}$mark } }]
        lappend r [c mux ChannelOf $DEV] [mode_row]
        # Known as encrypted: another room's list does not move it.
        clear_learn item {}
        clear_service [list $CLEAR]
        call channels -room $evil
        lappend r [clear_state] [conflicts]
    } -result [list {} {} {} {} {} {} $SEALED {}]

test mux-a-room-s-own-jid-and-its-channels-do-not-change-places \
    {the lobby claimed as a clear channel by another room is not taken; an encrypted channel that says it is a room of its own (whose lobby is in the clear) takes nothing in the clear, and the host is told} \
    {*}$m2_env -body {
        events ModeConflict
        clear_service
        set ::citems [list [clear_item $ROOM [list $CLEAR]]]
        set r [list [call channels -room evil@$SVC] [c mux ChannelOf $ROOM]]
        call room -jid $ROOM
        lappend r [c mux EncryptionOf $ROOM] [mode_row $ROOM]
        clear_learn info {}
        set ::csay [list {} text $DEV]
        call room -jid $DEV
        lappend r [c mux MustEncrypt $DEV] [c mux EncryptionOf $DEV] [c omemo IsEnabled $DEV?join] [conflicts]
    } -result {{} {} none clear 1 omemo 1 {{proj.dev@mux.test.example.com encrypted clear}}}

test mux-a-channel-s-address-not-learnt-yet-takes-nothing-in-the-clear \
    {room.chan@service of a service known as a MUX one, joined by MUC before anything said what it is: encrypted until its own disco#info says clear; so is a room's own address there (since 1.5.0-rc1); a dotted room elsewhere is as any room: one never heard here takes nothing in the clear either, until it says what it is (test_room_unheard.tcl), and no dot makes it a channel} \
    {*}$m2_env -body {
        clear_learn item {}
        set new proj.new@$SVC
        set r [list [c mux MustEncrypt $new?join] [c mux ChannelOf $new] [c omemo IsEnabled $new?join] \
            [c mux MustEncrypt team.x@conference.example.org?join] [c mux MustEncrypt other@$SVC?join]]
        clear_service [list $CLEAR]
        call room -jid $new
        lappend r [clear_state $new]
        lappend r [c mux ChannelOf team.x@conference.example.org] [c mux EncryptionOf team.x@conference.example.org?join]
    } -result {1 {} 1 1 1 {none 0 1 0 0} {} {}}

test mux-a-chat-encrypted-before-it-was-known-as-a-channel \
    {OMEMO switched on for the room, or a message that came encrypted, before mux knew the channel: its first word that it is clear is not taken; a line only waiting to go says nothing} \
    {*}$m2_env -body {
        events ModeConflict
        set a proj.a@$SVC; set b proj.b@$SVC; set w proj.w@$SVC
        c setting set -key omemo.enabled.$a -value 1
        foreach {jid status own} [list $b "" "" $w pending o1] {
            c message messagestore store [list [dict create timestamp 1700000000000000 chat_jid $jid?join \
                from_jid $jid from_resource x body hi server_id [expr {$own eq "" ? "s1" : ""}] own_id $own raw_xml "" \
                server_status $status encryption omemo]]
        }
        clear_service
        set ::citems [list [clear_item $a [list $CLEAR]] [clear_item $b [list $CLEAR]] [clear_item $w [list $CLEAR]]]
        call channels -room $ROOM
        list [clear_state $a] [clear_state $b] [clear_state $w] [llength [conflicts]]
    } -result [list $SEALED $SEALED $LISTED 2]

test mux-a-store-that-cannot-say-is-no-word-for-clear \
    {a channel's first word that it is clear, and the message store fails to say whether its chat was encrypted before: it is kept as encrypted; one asked about while the store answers is clear} \
    {*}$m2_env -body {
        set a proj.a@$SVC; set b proj.b@$SVC
        clear_service
        mock_rename ::tacky_messagestore wasEncrypted wasEncrypted.real
        mock_proc ::tacky_messagestore wasEncrypted {chatJid} { error "database is locked" }
        set ::citems [list [clear_item $a [list $CLEAR]]]
        call channels -room $ROOM
        mock_rename ::tacky_messagestore wasEncrypted {}
        mock_rename ::tacky_messagestore wasEncrypted.real wasEncrypted
        set ::citems [list [clear_item $a [list $CLEAR]] [clear_item $b [list $CLEAR]]]
        call channels -room $ROOM
        list [clear_state $a] [clear_state $b]
    } -result [list $SEALED $LISTED]

test mux-a-renamed-encrypted-channel-stays-encrypted \
    {an encrypted channel renamed, by us (update_channel -slug) or by the service (its old address redirecting), is encrypted under its new address whatever that says; another domain's address is not taken} \
    {*}$m2_env -body {
        clear_learn item {}
        on update {apply {{iq p} { ok }}}
        call update_channel -jid $DEV -slug Fresh
        set r [list [mode_row proj.fresh@$SVC]]
        foreach to [list proj.moved@$SVC proj.moved@elsewhere.example] {
            c mux LearnInfo $DEV [j iq -type error -from $DEV {
                j error -type modify { j redirect -ns urn:ietf:params:xml:ns:xmpp-stanzas -body xmpp:$to?join }
            }]
            lappend r [mode_row $to]
        }
        clear_service [list $CLEAR]
        call room -jid proj.moved@$SVC
        lappend r [clear_state proj.moved@$SVC]
    } -result [list encrypted encrypted {} $SEALED]

test mux-the-host-sees-the-mode-before-the-first-message \
    {the chat entry of a clear channel, of an encrypted one and of the lobby say their encryption once the room's list was read, and a change of it is published} \
    {*}$m2_env -body {
        clear_service
        set ::citems [list [clear_item $ROOM {}] [clear_item $DEV [list $CLEAR]] [clear_item proj.b@$SVC {}] [clear_item proj.m@$SVC [list $MGF]]]
        foreach jid [list $ROOM $DEV proj.b@$SVC proj.m@$SVC room@muc.example.org] {
            c bookmarks Put [dict create jid $jid name x autojoin 1 nick "" password "" extensions_xml ""]
        }
        set ::told {}
        c bus subscribe ::clear_test mux:<Channel> {apply {{args} { lappend ::told [dict get $args -jid] }}}
        set rows [lmap ch [call channels -room $ROOM] { dict get $ch encryption }]
        c bus unsubscribe ::clear_test
        set modes {}
        foreach e [c chatlist get] { dict set modes [jid username [dict get $e jid]] [dict getdef $e mux_encryption -] }
        list $rows [lmap k {proj proj.dev proj.b proj.m room} { dict get $modes $k }] [expr {$DEV in $::told}]
    } -result {{none none omemo megolm} {none none omemo megolm -} 1}

# The service making the channel asked for, its disco#info then as VARS says.
proc clear_makes {vars {kind text}} {
    clear_service $vars $kind
    on create-channel {apply {{iq p} {
        ok [j created -ns $::NS -room $::ROOM { j channel -jid $::DEV -kind text -name dev }]
    }}}
}

test mux-create-a-clear-channel-is-verified \
    {create_channel -encryption none sends the mark and answers once the channel itself says it is clear, its encryption filled in; -encryption omemo the same the other way; without -encryption nothing more is asked} \
    {*}$m2_env -body {
        clear_makes [list $CLEAR]
        set r [call create_channel -room $ROOM -slug dev -encryption none]
        set out [list [submitted [Payload [asked create-channel]]] [dict get [lindex [dict get $r channels] 0] encryption] \
            [llength [dict get $::seen info]] [clear_state]]
        set ::DEV proj.two@$SVC
        clear_makes {}
        set r [call create_channel -room $ROOM -slug two -encryption omemo]
        lappend out [submitted [Payload [asked create-channel]]] [dict get [lindex [dict get $r channels] 0] encryption]
        set n [llength [dict get $::seen info]]
        set r [call create_channel -room $ROOM -slug three]
        lappend out [expr {[llength [dict get $::seen info]] - $n}] [dict exists [lindex [dict get $r channels] 0] encryption]
    } \
      -result [list [list slug dev requires $CLEAR] none 1 $CLEARED {slug two} omemo 0 0]

test mux-create-a-channel-made-otherwise-is-a-mismatch \
    {the service makes another mode than asked: an error naming the channel and what it is; asked for as encrypted it stays encrypted here; a channel that does not say is unknown} \
    {*}$m2_env -body {
        clear_makes {}
        set r [list [call create_channel -room $ROOM -slug dev -encryption none] [clear_state]]
        set ::DEV proj.two@$SVC
        clear_makes [list $CLEAR]
        lappend r [call create_channel -room $ROOM -slug two -encryption omemo] [clear_state]
        set ::DEV proj.three@$SVC
        clear_makes {}
        on info {apply {{iq p} { list error service-unavailable }}}
        lappend r [call create_channel -room $ROOM -slug three -encryption none] [c mux MustEncrypt $::DEV?join]
    } \
      -result [list "ERROR: mode_mismatch\nproj.dev@mux.test.example.com\nomemo" $SEALED \
          "ERROR: mode_mismatch\nproj.two@mux.test.example.com\nnone" $SEALED \
          "ERROR: mode_mismatch\nproj.three@mux.test.example.com\nunknown" 1]

test mux-create-a-clear-channel-refused \
    {-encryption none with a kind but text, or beside a requirement, and omemo with another mode's, are refused before anything is sent; a service of before clear channels is said in words; its own text otherwise} \
    {*}$m2_env -body {
        clear_makes [list $CLEAR]
        set r {}
        foreach args [list {-kind voice -encryption none} {-kind feed -encryption none} \
                [list -kind voice -requires $CLEAR] [list -requires $MGF -encryption none] \
                {-requires urn:x:o -encryption none} [list -requires $CLEAR -encryption omemo] \
                [list -requires $MGF -encryption omemo] {-encryption plain}] {
            lappend r [catch {c mux create_channel -room $ROOM -slug dev {*}$args {*}[capture]} e o] [dict get $o -errorcode]
        }
        fake_run
        set r [list [lsort -unique $r] [llength [dict getdef $::seen create-channel {}]]]
        on create-channel {apply {{iq p} { list error bad-request "requires: unknown" }}}
        lappend r [call create_channel -room $ROOM -slug dev -encryption none]
        on create-channel {apply {{iq p} { list error not-acceptable "Not in this room" }}}
        lappend r [call create_channel -room $ROOM -slug dev -encryption none]
        # The mark among the requirements is the same wish.
        clear_makes {}
        lappend r [call create_channel -room $ROOM -slug dev -requires [list $CLEAR]]
    } -result [list {1 {TACKY MUX MODE}} 0 {ERROR: This service makes no unencrypted channels} {ERROR: Not in this room} \
        "ERROR: mode_mismatch\nproj.dev@mux.test.example.com\nomemo"]

test mux-a-channel-s-mode-is-not-updated \
    {update_channel -requires that would add or take the clear mark is refused before anything is sent; keeping it is sent} \
    {*}$m2_env -body {
        on update {apply {{iq p} { ok }}}
        set r {}
        clear_learn item {}
        lappend r [call update_channel -jid $DEV -requires [list $CLEAR]]
        set ::DEV proj.two@$SVC
        clear_learn item [list $CLEAR]
        lappend r [call update_channel -jid $::DEV -requires {}] [llength [dict getdef $::seen update {}]] \
            [call update_channel -jid $::DEV -requires [list $CLEAR]] [llength [dict getdef $::seen update {}]]
    } -result {{ERROR: mux update_channel: a channel's encryption is chosen when it is made} {ERROR: mux update_channel: a channel's encryption is chosen when it is made} 0 {} 1}

test mux-we-say-that-we-know-clear-channels \
    {our caps name the clear mark, so the <c/> of the native join does; a client without it has another ver} \
    {*}$m2_env -body {
        joined_answer
        call join -room $ROOM
        set ver [xsearch [Payload [asked join]] c -get @ver]
        set in [expr {$CLEAR in [dict get [c caps own] features]}]
        c caps removeFeature $CLEAR
        call join -room $ROOM
        list $in [expr {$ver ne ""}] [expr {$ver ne [xsearch [Payload [asked join]] c -get @ver]}]
    } -result {1 1 1}

test mux-a-clear-channel-is-a-plain-room \
    {a clear channel with no native side at all (every MUX iq refused): joined by a plain MUC presence, a line and one in a thread go as in any room, in the clear; Megolm is refused there} \
    {*}$m2_env -body {
        clear_learn info [list $CLEAR]
        foreach t {join permissions pubsub} { dict unset ::handlers $t }
        c muc join -jid $DEV -nick me
        fake_run
        set occ {{nick self} {
            c.conn feed [j presence -from $::DEV/$nick {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -affiliation member -role participant
                    if {$self} { j status -code 110 }
                }
            }]
        }}
        apply $occ bob 0
        apply $occ me 1
        fake_run
        set n [llength [c.conn get_written]]
        c message send -chat $DEV?join -body one
        c message send -chat $DEV?join -body two -thread t1
        update
        set lines [lmap s [lrange [c.conn get_written] $n end] {
            if {[dict get $s tag] ne "message" || [xsearch $s body] eq ""} continue; set s }]
        set shapes [lmap s $lines { list [xsearch $s -get @type] [xsearch $s body -get body] \
            [xsearch $s thread -get body] [llength [xsearch $s encrypted]] }]
        list [c muc is_joined -jid $DEV] $shapes [c message OutgoingEncMode $DEV?join groupchat] \
            [catch {c omemo set_enabled -jid $DEV -value 1} e o] [dict get $o -errorcode] \
            [dict get [c matrix NativeFacts $DEV?join] reason]
    } -match glob -result {1 {{groupchat one {} 0} {groupchat two t1 0}} {} 1 {OMEMO ROOM_NOT_ELIGIBLE*clear_channel*} clear_channel}

test mux-an-accounts-modes-go-with-it \
    {account remove takes the kept modes with the account's store} \
    {*}$m2_env -body {
        clear_learn item {}
        set s [c store]; set a [c account_id]
        set before [mode_row]
        $s commit [list [::tacky::core::storage::op_account_remove $a]]
        list $before [$s module_get_text $a mux_mode [list $DEV]]
    } -result {encrypted {}}

test mux-a-restored-store-knows-its-mux-services \
    {a store with a kept mode and no channel's record (a restored one), its service not heard of yet: another channel's address there takes nothing in the clear, before it is learnt; a room elsewhere is pending only as any room never heard is, and not once something says what it is} \
    {*}$m2_env -body {
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] mux_mode [list $DEV] encrypted]]
        list [c mux MustEncrypt $DEV] [c mux MustEncrypt proj.new@$SVC?join] [c omemo IsEnabled proj.new@$SVC?join] \
            [c mux MustEncrypt proj.new@elsewhere.example?join] \
            [c muc KeepFeatures proj.new@elsewhere.example {muc_open}] [c mux MustEncrypt proj.new@elsewhere.example?join]
    } -result {1 1 1 1 - 0}

# The store takes no mode (1), or does again (0).
proc modes_unwritable {on} {
    if {!$on} {
        rename ::tacky::core::storage::op_module_put_text {}
        rename ::tacky::core::storage::op_module_put_text.real ::tacky::core::storage::op_module_put_text
        return
    }
    rename ::tacky::core::storage::op_module_put_text ::tacky::core::storage::op_module_put_text.real
    proc ::tacky::core::storage::op_module_put_text {account module key value} {
        if {$module eq "mux_mode"} { error "disk full" }
        ::tacky::core::storage::op_module_put_text.real $account $module $key $value
    }
}

test mux-a-mode-the-store-did-not-take-is-not-lost \
    {the write of a channel's mode fails: its record is not deleted while that is so, so the next start still knows it as encrypted; the mode is written at the next look, and the record may go then; a clear channel that turned encrypted the same} \
    {*}$m2_env -body {
        modes_unwritable 1
        try {
            clear_learn item {}
            clear_service [list $CLEAR]
            set ::csay ""
            call room -jid $DEV
            set r [list [mode_row] [expr {[c mux ChannelOf $DEV] ne ""}]]
            # The next start, the store still as it is: the clear claim is
            # not the first word.
            set m [tacky_mux create %AUTO% -client c]
            $m KeepChannel $DEV [dict create room $ROOM kind text requires [list $CLEAR]]
            lappend r [$m MustEncrypt $DEV] [$m IsClearChannel $DEV]
            $m destroy
        } finally {
            modes_unwritable 0
        }
        lappend r [c mux ModeOf $DEV] [mode_row]
        call room -jid $DEV
        lappend r [c mux ChannelOf $DEV] [c mux MustEncrypt $DEV]
        set two proj.two@$SVC
        c mux KeepChannel $two [dict create room $ROOM kind text requires [list $CLEAR]]
        modes_unwritable 1
        try { c mux KeepChannel $two [dict create room $ROOM kind text] } finally { modes_unwritable 0 }
        set m [tacky_mux create %AUTO% -client c]
        lappend r [mode_row $two] [$m MustEncrypt $two] [mode_row $two]
        $m destroy
        set r
    } -result {{} 1 1 0 encrypted encrypted {} 1 clear 1 encrypted}

test mux-an-old-record-is-kept-as-its-mode-says \
    {a 1.4 record naming the clear mark, of a chat OMEMO was on in: encrypted, and its requirements no longer name the mark, in the chat entry and in the store too} \
    {*}$m2_env -body {
        set store [c store]; set a [c account_id]
        $store commit [list [::tacky::core::storage::op_module_put_text $a mux_channel [list $DEV] \
            [list room $ROOM kind text requires [list $CLEAR]]]]
        c setting set -key omemo.enabled.$DEV -value 1
        c bookmarks Put [dict create jid $DEV name x autojoin 1 nick "" password "" extensions_xml ""]
        set e [lsearch -inline -glob [c chatlist get] "*$DEV*"]
        list [dict get $e mux_encryption] [dict get $e requires] [clear_state] \
            [$store module_get_text $a mux_channel [list $DEV]] [mode_row]
    } -result [list omemo {} $SEALED [list room $ROOM kind text] encrypted]

test mux-a-clear-channel-whose-record-went-says-so \
    {a clear channel whose disco#info no longer describes a channel still says none, in its chat entry too, while its lines go in the clear} \
    {*}$m2_env -body {
        clear_learn info [list $CLEAR]
        c bookmarks Put [dict create jid $DEV name x autojoin 1 nick "" password "" extensions_xml ""]
        set ::csay ""
        call room -jid $DEV
        set e [lsearch -inline -glob [c chatlist get] "*$DEV*"]
        list [c mux ChannelOf $DEV] [c mux EncryptionOf $DEV] [dict getdef $e mux_encryption -] [c mux MustEncrypt $DEV]
    } -result {{} none none 0}

# -- an encrypted lobby (mux-0 §6.4, since 1.5.0-rc1) -------------------------

# The service with the room R (its lobby saying ENC: "" for no field), and
# nothing else. MUX 0: R answers as a plain MUC room, and so does the domain.
proc lobby_service {enc {room ""} {mux 1} {feats {muc_membersonly muc_nonanonymous}}} {
    set ::lsay [list $enc [expr {$room eq "" ? $::ROOM : $room}] $mux $feats]
    on info {apply {{iq p} {
        lassign $::lsay enc room mux feats
        set to [xsearch $iq -get @to]
        if {$to ni [list $room $::SVC]} { return {error item-not-found} }
        ok [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name general
            foreach f [list http://jabber.org/protocol/muc {*}$feats] { j feature -var $f }
            if {$mux || ($to eq $::SVC && $::svc_mux)} { j feature -var $::NS }
            if {$mux && $to eq $room} {
                j #as-is [form ${::NS}#room {join-model invite}]
                j #as-is [form ${::NS}#channel [list kind text room $room {*}[expr {$enc eq "" ? "" : [list encryption $enc]}]]]
            }
        }]
    }}}
    set ::svc_mux 1
    on pubsub {apply {{iq p} {
        lassign $::lsay enc room
        ok [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:spaces:0 { j #as-is [lobby_item $room $enc] }
        }]
    }}}
    on create {apply {{iq p} {
        lassign $::lsay enc room
        ok [j created -ns $::NS -room $room {*}[expr {$enc eq "" ? "" : [list -encryption $enc]}] {
            j channel -jid $room -kind text -name general
        }]
    }}}
    on join {apply {{iq p} {
        lassign $::lsay enc
        ok [j joined -ns $::NS {*}[expr {$enc eq "" ? "" : [list -encryption $enc]}] {
            j nick -ns http://jabber.org/protocol/nick -body me
        }]
    }}}
}
proc lobby_item {jid enc} {
    j item -id $jid {
        j conference -ns urn:xmpp:bookmarks:1 -name general {
            j extensions { j channel -ns $::NS -kind text -position 10 {*}[expr {$enc eq "" ? "" : [list -encryption $enc]}] }
        }
    }
}
# The lobby's mode learnt from HOW: info, item, created or joined.
proc lobby_learn {how {jid ""}} {
    if {$jid eq ""} { set jid $::ROOM }
    switch -- $how {
        info { call room -jid $jid }
        item { call channels -room $jid }
        created { call create -service $::SVC -name x }
        joined { dict unset ::handlers pubsub; call join -room $jid }
    }
}
# {encryption must-encrypt pending unwritable OMEMO-channel kept}
proc lobby_state {{jid ""}} {
    if {$jid eq ""} { set jid $::ROOM }
    list [c mux EncryptionOf $jid?join] [c mux MustEncrypt $jid?join] [c mux ModePending $jid?join] [c mux Unwritable $jid] \
        [c mux IsOmemoChannel $jid] [mode_row $jid]
}
proc settled {} {
    set ::settled {}
    catch {c bus unsubscribe ::settled_test}
    c bus subscribe ::settled_test mux:<ModeSettled> {apply {{args} {
        lappend ::settled [list [dict get $args -jid] [dict get $args -encryption]]
    }}}
}
set LSEALED {omemo 1 0 0 1 encrypted}
set LCLEAR {none 0 0 0 0 clear}
set LODD {unsupported 1 0 1 0 unsupported}
set LPENDING {unknown 1 1 0 0 {}}

foreach how {info item created joined} {
    test mux-a-lobby-s-mode-is-learnt-from-its-$how \
        {the room's own word: omemo encrypted, none or nothing clear, any other word encrypted and unwritable; kept for the next start, told to nobody} \
        {*}$m2_env -body {
            events ModeConflict
            set r {}
            foreach {n enc} {a omemo b none c "" d OMEMO e mls} {
                set jid $n@$SVC
                lobby_service $enc $jid
                lobby_learn $how $jid
                set m [tacky_mux create %AUTO% -client c]
                lappend r [lobby_state $jid] [$m MustEncrypt $jid] [$m EncryptionOf $jid]
                $m destroy
            }
            lappend r [conflicts]
        } -result [list $LSEALED 1 omemo $LCLEAR 0 none $LCLEAR 0 none $LODD 1 unsupported $LODD 1 unsupported {}]

    test mux-an-encrypted-lobby-is-so-for-good-whatever-its-$how-says \
        {known as omemo, a later answer without the mark changes nothing and the host is told once, over the record's end and the next start; an unknown word neither; known as clear, omemo is taken without a word} \
        {*}$m2_env -body {
            events ModeConflict
            lobby_service omemo; lobby_learn info
            lobby_service ""; lobby_learn $how; lobby_learn $how
            set r [list [lobby_state] [conflicts]]
            lobby_service new; lobby_learn $how
            lappend r [lobby_state]
            c mux KeepChannel $ROOM ""
            lappend r [c mux ChannelOf $ROOM] [c mux MustEncrypt $ROOM] [c omemo IsEnabled $ROOM?join]
            set m [tacky_mux create %AUTO% -client c]
            lappend r [$m MustEncrypt $ROOM]
            $m destroy
            # Another room: clear, then omemo; then clear is a contradiction.
            set ::ev(ModeConflict) {}
            set two two@$SVC
            lobby_service none $two; lobby_learn info $two
            lobby_service omemo $two; lobby_learn $how $two
            lappend r [lobby_state $two] [conflicts]
            lobby_service "" $two; lobby_learn $how $two
            lappend r [lobby_state $two] [conflicts]
        } -result [list $LSEALED [list [list $ROOM encrypted clear]] $LSEALED {} 1 1 1 \
            $LSEALED {} $LSEALED [list [list two@$SVC encrypted clear]]]
}

test mux-a-lobby-of-an-unknown-mode-turns-omemo-alone \
    {encrypted in a way not known here, a lobby is not clear again, and is OMEMO's once it says so} \
    {*}$m2_env -body {
        events ModeConflict
        lobby_service v2; lobby_learn info
        lobby_service none; lobby_learn info
        set r [list [lobby_state] [conflicts]]
        lobby_service omemo; lobby_learn info
        lappend r [lobby_state]
    } -result [list $LODD [list [list $ROOM encrypted clear]] $LSEALED]

test mux-a-room-on-a-mux-service-is-pending-until-it-says \
    {an address on a service known as MUX, with a dot or not, never learnt: nothing in the clear, its encryption unknown, at the next start too; its own answer settles it, told once on the bus with the mode; a room elsewhere, never heard, is pending too but its encryption is no MUX room's `unknown`, and one heard before is not pending} \
    {*}$m2_env -body {
        lobby_service none
        call service -jid $SVC
        settled
        c muc KeepFeatures y@conference.example.org {muc_open}
        set r [list [lobby_state] [lobby_state a.b@$SVC] [c mux ModePending $ROOM?join] \
            [list [c mux ModePending x@conference.example.org?join] [c mux EncryptionOf x@conference.example.org?join] \
                [c mux ModePending y@conference.example.org?join]] [c mux ModePending $SVC]]
        set m [tacky_mux create %AUTO% -client c]
        lappend r [$m ModePending $ROOM?join] [c omemo IsEnabled $ROOM?join]
        $m destroy
        lobby_learn info; lobby_learn info
        lappend r [lobby_state] $::settled
        lobby_service omemo a.b@$SVC
        lobby_learn info a.b@$SVC
        lappend r [lobby_state a.b@$SVC] [c mux RoomOf a.b@$SVC] $::settled
    } -result [list $LPENDING $LPENDING 1 {1 {} 0} 0 1 1 $LCLEAR [list [list $ROOM none]] \
        $LSEALED a.b@$SVC [list [list $ROOM none] [list a.b@$SVC omemo]]]

test mux-a-person-on-a-mux-service-s-domain-is-no-room \
    {a gateway whose domain holds MUX rooms and people: a contact's bare JID there, a dot in it or not, is not pending, takes a line in the clear and is no room to OMEMO; an address something here knows as a room is one, bare too} \
    {*}$m2_env -body {
        c mux NoteService $ROOM
        set r {}
        foreach who [list bob@$SVC bob.smith@$SVC] {
            lappend r [c mux ModePending $who] [c mux MustEncrypt $who] [c mux EncryptionOf $who] [c omemo IsRoom $who] \
                [c message MustEncrypt $who] [c message MustEncrypt $who?join]
        }
        c bookmarks Put [dict create jid team@$SVC name x autojoin 1 nick me password "" extensions_xml ""]
        lappend r [c mux ModePending team@$SVC]
    } -result {0 0 {} 0 0 1 0 0 {} 0 0 1 1}

test mux-a-lobby-from-before-its-mode-was-kept-is-pending \
    {a store of 1.4.2 or beta1: the lobby's record with no mode; its disco#info, without the field on a service of before, settles it as clear} \
    {*}$m2_env -body {
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] mux_channel [list $ROOM] \
            [list room $ROOM kind text]]]
        settled
        set r [list [lobby_state]]
        lobby_service ""
        lobby_learn info
        lappend r [lobby_state] $::settled
    } -result [list $LPENDING $LCLEAR [list [list $ROOM none]]]

test mux-a-locked-room-has-no-mode-yet \
    {a room its maker has not finished answers its disco#info without MUX's feature: no mode is learnt, the service still says it is one, asked once; unlocked, it says its mode} \
    {*}$m2_env -body {
        lobby_service omemo $ROOM 0
        c mux NoteService $ROOM
        lobby_learn info; lobby_learn info
        set asked [llength [lsearch -all [lmap i [dict get $::seen info] { xsearch $i -get @to }] $SVC]]
        set r [list [lobby_state] [c mux ChannelOf $ROOM] $asked]
        lobby_service omemo
        lobby_learn info
        lappend r [lobby_state]
    } -result [list $LPENDING {} 1 $LSEALED]

test mux-a-service-that-is-mux-no-more-lets-its-rooms-go \
    {a plain MUC service under the domain of a former MUX one: a room there never learnt is pending until the domain itself says it is none, then a plain room, at the next start too; one known as encrypted stays so} \
    {*}$m2_env -body {
        lobby_service omemo two@$SVC
        lobby_learn info two@$SVC
        settled
        lobby_service "" $ROOM 0
        set ::svc_mux 0
        set r [list [c mux ModePending $ROOM?join]]
        lobby_learn info
        set m [tacky_mux create %AUTO% -client c]
        lappend r [lobby_state] $::settled [$m ModePending $ROOM?join] [$m MustEncrypt two@$SVC]
        $m destroy
        lobby_service none; lobby_learn info
        lappend r [lobby_state] [c mux ModePending other@$SVC?join]
    } -result [list 1 {{} 0 0 0 0 {}} [list [list $ROOM {}]] 0 1 $LCLEAR 1]

test mux-only-the-room-s-own-service-says-a-lobby-s-mode \
    {another room's list, a groupchat or a presence carrying the mark, a headline of a stranger: nothing learnt of the lobby} \
    {*}$m2_env -body {
        c mux NoteService $ROOM
        lobby_service omemo evil@$SVC
        on pubsub {apply {{iq p} {
            ok [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 { j #as-is [lobby_item $::ROOM none] }
            }]
        }}}
        call channels -room evil@$SVC
        # Listed by another room as if it were its channel: encrypted at most.
        set r [list [c mux MustEncrypt $ROOM?join]]
        foreach from [list stranger@elsewhere.example evil@$SVC] {
            c.conn feed [j message -type headline -from $from {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node urn:xmpp:spaces:0 { j #as-is [lobby_item $::ROOM none] }
                }
            }]
        }
        c.conn feed [j message -type groupchat -from $ROOM/mallory -id m1 { j body -body hi; j joined -ns $::NS -encryption none }]
        c.conn feed [j presence -from $ROOM/mallory { j channel -ns $::NS -encryption none }]
        lappend r [c mux MustEncrypt $ROOM?join]
    } -result {1 1}

test mux-a-converted-room-with-a-dot-is-a-room \
    {a room a.b@service beside a room a (mux-0 §4.4): joined natively it is a room of ours; when a ends, a.b stays bookmarked whether it had said what it is or not, and what waited is joined; a's own channel goes} \
    {*}$m2_env -body {
        end_setup
        set info [dict get $::handlers info]
        on info [list apply {{info iq p} {
            set to [xsearch $iq -get @to]
            if {$to ni {proj.own@mux.test.example.com proj.apart@mux.test.example.com}} { return [{*}$info $iq $p] }
            ok [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name x
                j feature -var $::NS
                j #as-is [form ${::NS}#room {join-model invite}]
                j #as-is [form ${::NS}#channel [list kind text room $to]]
            }]
        }} $info]
        foreach b {proj.own proj.apart} {
            c bookmarks Put [dict create jid $b@$SVC name "" autojoin 1 nick me password "" extensions ""]
            lappend ::server $b@$SVC
        }
        call join -room proj.own@$SVC
        set r [list [c mux MemberState proj.own@$SVC]]
        on permissions {apply {{iq p} {
            ok [j permissions -ns $::NS_PERM -version p-9 -allow view -affiliation \
                [expr {[xsearch $iq -get @to] eq $::ROOM ? "none" : "member"}]]
        }}}
        c bus publish <Ready>
        fake_run
        lappend r [end_left] [end_marks] [expr {"proj.apart@$SVC" in [c muc Occupancies]}] \
            [expr {"proj.notes@$SVC" in [c muc Occupancies]}]
    } -result {member {{proj removed}} {proj.apart proj.own project} 1 0}

# A plain MUC room ROOM (members-only, non-anonymous) this device is in,
# known for what it is, before its service became MUX.
proc was_muc {{feats {muc_membersonly muc_nonanonymous}} {room ""}} {
    if {$room eq ""} { set room $::ROOM }
    lobby_service "" $room 0 $feats
    set ::svc_mux 0
    c muc join -jid $room -nick me
    fake_run
    standing $room/me member
    fake_run
}
# The room converted: its disco#info read again, as at the next join.
proc converted {{enc ""} {feats {muc_membersonly muc_nonanonymous}}} {
    lobby_service $enc $::ROOM 1 $feats
    c muc FetchRoomInfo $::ROOM
    fake_run
}
proc had_message {encryption {status ""}} {
    c message messagestore store [list [dict create timestamp 1700000000000000 chat_jid $::ROOM?join \
        from_jid $::ROOM from_resource x body hi server_id s1 own_id "" raw_xml "" \
        server_status $status encryption $encryption]]
}
proc choices {} { lmap e $::ev(LobbyChoice) { dict get $e -state } }
proc lobby_row {} {
    c bookmarks Put [dict create jid $::ROOM name x autojoin 1 nick me password "" extensions_xml ""]
    set e [lsearch -inline -glob [c chatlist get] "*jid $::ROOM*"]
    list [dict getdef $e mux_encryption -] [dict getdef $e mux_lobby_choice -]
}

test mux-a-group-that-encrypted-in-part-goes-on-and-may-be-asked \
    {mux-0 6.4 rule 4: a plain MUC room with an encrypted message, converted without the mark: OMEMO stays on, the host is told once that it may ask, the row says so; dismissed, it is not asked again, at the next start neither} \
    {*}$m2_env -body {
        events LobbyChoice
        was_muc
        had_message omemo
        converted
        converted
        set r [list [choices] [lobby_row] [c omemo IsEnabled $ROOM?join] [c mux MustEncrypt $ROOM]]
        lappend r [call lobby_choice -room $ROOM -choice dismiss] [choices] [lobby_row] \
            [c omemo ExplicitChoice $ROOM] [c omemo IsEnabled $ROOM?join]
        set m [tacky_mux create %AUTO% -client c]
        lappend r [$m LobbyChoice $ROOM]
        $m destroy
        converted
        lappend r [choices]
    } -result {ask {none ask} 1 0 {} {ask {}} {none -} {} 1 {} {ask {}}}

test mux-the-answer-is-the-chat-s-omemo-switch \
    {write unencrypted switches OMEMO off there, keep encrypting on; the switch itself answers the question; a room with no question has none to answer} \
    {*}$m2_env -body {
        events LobbyChoice
        set r {}
        foreach {how} {clear encrypt switch} {
            set ::ROOM $how@$SVC
            set ::ev(LobbyChoice) {}
            was_muc
            had_message omemo
            converted
            if {$how eq "switch"} { c omemo set_enabled -jid $ROOM?join -value 0; fake_run } else {
                call lobby_choice -room $ROOM -choice $how
            }
            lappend r [choices] [c omemo ExplicitChoice $ROOM] [c omemo IsEnabled $ROOM?join] [c mux LobbyChoice $ROOM]
        }
        # Switched on again later: not a new question.
        c omemo set_enabled -jid $ROOM?join -value 1
        lappend r [c mux LobbyChoice $ROOM] [call lobby_choice -room other@$SVC -choice clear] \
            [call lobby_choice -room $ROOM -choice maybe]
    } -result {{ask {}} 0 0 {} {ask {}} 1 1 {} {ask {}} 0 0 {} {} {ERROR: mux lobby_choice: there is nothing to choose in other@mux.test.example.com} {ERROR: mux lobby_choice: -choice is encrypt, clear or dismiss}}

test mux-the-question-is-asked-once-per-account \
    {"keep encrypting" is an entry of the verified sync tier: another device with OMEMO switched on there, which learns of the change after it, does not ask, and one that asks already stops; without the entry the switch alone is no answer, and a dismissal writes none} \
    {*}$m2_env -body {
        events LobbyChoice
        set T [c sync tier verified]
        set r {}
        foreach how {late asking none dismissed} {
            set ::ROOM $how@$SVC
            set ::ev(LobbyChoice) {}
            was_muc
            c setting set -key omemo.enabled.$ROOM -value 1
            if {$how eq "late"} { $T own_set mux-lobby/$ROOM {{"choice":"encrypt"}} }
            converted
            if {$how eq "asking"} {
                c mux AnswerSynced mux-lobby/$ROOM {value {{"choice":"encrypt"}} ts 1 dev 2 del 0} 1
            }
            if {$how eq "dismissed"} { call lobby_choice -room $ROOM -choice dismiss }
            lappend r [choices] [c mux LobbyChoice $ROOM]
        }
        lappend r [$T own_get mux-lobby/$ROOM]
        set ::ROOM none@$SVC
        call lobby_choice -room $ROOM -choice encrypt
        lappend r [dict get [$T own_get mux-lobby/$ROOM] value]
    } -result {{} {} {ask {}} {} ask ask {ask {}} {} {} {{"choice":"encrypt"}}}

test mux-where-omemo-is-not-possible-any-more-nothing-goes-before-the-choice \
    {the operator made the room semi-anonymous at the conversion: required, nothing in the clear, dismissed or not, until the user chose to write unencrypted} \
    {*}$m2_env -body {
        events LobbyChoice
        was_muc
        c setting set -key omemo.enabled.$ROOM -value 1
        converted "" {muc_membersonly muc_semianonymous}
        set r [list [lindex [choices] end] [c mux MustEncrypt $ROOM] [c mux EncryptionOf $ROOM] [lobby_row]]
        lappend r [call lobby_choice -room $ROOM -choice dismiss] [c mux MustEncrypt $ROOM] \
            [call lobby_choice -room $ROOM -choice encrypt] [c mux MustEncrypt $ROOM]
        lappend r [call lobby_choice -room $ROOM -choice clear] [c mux MustEncrypt $ROOM] \
            [c omemo IsEnabled $ROOM?join] [lindex [choices] end]
    } -result {required 1 none {none required} required 1 required 1 {} 0 0 {}}

test mux-no-question-where-nothing-was-encrypted \
    {a room written to in the clear, one with an encrypted line that never went out, one the user switched OMEMO off in, one that was not private, one never known as a MUC, an encrypted lobby: nobody is asked} \
    {*}$m2_env -body {
        events LobbyChoice
        set r {}
        foreach {n feats enc status sw to} {
            a {muc_membersonly muc_nonanonymous} "" "" "" ""
            b {muc_membersonly muc_nonanonymous} omemo failed "" ""
            c {muc_membersonly muc_nonanonymous} omemo "" 0 ""
            d {muc_open muc_nonanonymous} omemo "" "" ""
            e {muc_membersonly muc_nonanonymous} omemo "" "" omemo
        } {
            set ::ROOM $n@$SVC
            was_muc $feats
            had_message $enc $status
            if {$sw ne ""} { c setting set -key omemo.enabled.$ROOM -value $sw }
            converted $to $feats
            lappend r [c mux LobbyChoice $ROOM]
        }
        set ::ROOM f@$SVC
        had_message omemo
        lobby_service ""
        lobby_learn info
        lappend r [c mux LobbyChoice $ROOM] [choices]
    } -result {{} {} {} {} {} {} {}}

test mux-a-lobby-that-turns-encrypted-ends-the-question \
    {asked about a clear lobby, which then says omemo: nothing to ask} \
    {*}$m2_env -body {
        events LobbyChoice
        was_muc
        had_message omemo
        converted
        converted omemo
        list [choices] [lobby_row]
    } -result {{ask {}} {omemo -}}

# The service's policy form with VARS.
proc policy_service {enc args} {
    lobby_service $enc
    set ::policy $args
    set info [dict get $::handlers info]
    on info [list apply {{info iq p} {
        if {[xsearch $iq -get @to] ne $::SVC} { return [{*}$info $iq $p] }
        ok [j query -ns http://jabber.org/protocol/disco#info {
            j feature -var $::NS
            j #as-is [form https://ns.another.im/mux/policy/0 [list create local {*}$::policy]]
        }]
    }} $info]
}

test mux-the-policy-says-what-lobbies-and-rooms-can-be-made \
    {encrypted-lobby and create-by-presence of the policy form; false where the service does not say} \
    {*}$m2_env -body {
        policy_service "" encrypted-lobby 1 create-by-presence 1
        set p [dict get [call service -jid $SVC] policy]
        policy_service ""
        set q [dict get [call service -jid $SVC] policy]
        lmap d [list $p $q] { list [dict get $d encrypted_lobby] [dict get $d create_by_presence] }
    } -result {{1 1} {0 0}}

test mux-create-with-an-encrypted-lobby \
    {create -encryption omemo asks the policy, sends the field, and answers the room with its lobby's encryption, which is kept; none the same; without it nothing is asked and the answer says what the service chose} \
    {*}$m2_env -body {
        set r {}
        set nth 0
        foreach {ask enc} {omemo omemo none none none "" "" omemo} {
            set ::ROOM r[incr nth]@$SVC
            policy_service $enc encrypted-lobby 1
            dict unset ::seen info
            set m [call create -service $SVC -name x {*}[expr {$ask eq "" ? "" : [list -encryption $ask]}]]
            lappend r [dict getdef [submitted [Payload [asked create]]] encryption -] [llength [dict getdef $::seen info {}]] \
                [dict get $m encryption] [dict get [lindex [dict get $m channels] 0] encryption] [c mux EncryptionOf $ROOM]
        }
        set r
    } \
      -result {encrypted 1 omemo omemo omemo none 1 none none none none 1 none none none - 0 omemo omemo omemo}

test mux-create-an-encrypted-lobby-refused-or-made-otherwise \
    {a service without encrypted lobbies: omemo is refused before anything is made, none is made without the field; a room made otherwise than asked is an error naming it and what it is; a word of no meaning is refused at once} \
    {*}$m2_env -body {
        policy_service ""
        set r [list [call create -service $SVC -name x -encryption omemo] [llength [dict getdef $::seen create {}]]]
        lappend r [dict get [call create -service $SVC -name x -encryption none] encryption] \
            [submitted [Payload [asked create]]]
        set ::ROOM two@$SVC
        policy_service none encrypted-lobby 1
        lappend r [call create -service $SVC -name x -encryption omemo] [c mux EncryptionOf $ROOM]
        set ::ROOM three@$SVC
        policy_service omemo encrypted-lobby 1
        lappend r [call create -service $SVC -name x -encryption none] [c mux EncryptionOf $ROOM]
        lappend r [catch {c mux create -service $SVC -name x -encryption maybe} e o] [dict get $o -errorcode]
    } \
      -result [list {ERROR: This service makes no encrypted rooms} 0 none {name x} \
          "ERROR: mode_mismatch\ntwo@$SVC\nnone" none "ERROR: mode_mismatch\nthree@$SVC\nomemo" omemo 1 {TACKY MUX MODE}]

test mux-a-lobby-s-encryption-is-in-what-the-host-reads \
    {room, channels, a join's answer and an invite's card say it, an old service's card none; the chat's row too} \
    {*}$m2_env -body {
        lobby_service omemo
        set r [list [dict get [call room -jid $ROOM] channel encryption] \
            [dict get [lindex [call channels -room $ROOM] 0] encryption] [dict get [call join -room $ROOM] encryption]]
        foreach f {{encryption omemo} {}} {
            on preview [list apply {{f iq p} {
                ok [j preview -ns $::NS { j #as-is [form ${::NS}#room-info [list name x {*}$f]] }]
            }} $f]
            lappend r [dict get [call preview -room $ROOM -token t] encryption]
        }
        lappend r [lobby_row]
    } -result {omemo omemo omemo omemo none {omemo -}}

# -- the subscription of a converted room (mux-0 §8, since 1.5.0-rc1) ----------

# The lobby's subscription as the service has it: ATTRS of its row.
proc level_service {args} {
    set ::sub $args
    on subscriptions {apply {{iq p} {
        ok [j subscriptions -ns $::NS { j subscription -channel $::ROOM {*}$::sub }]
    }}}
    on update-subscription {apply {{iq p} {
        set ::sub [list -level [xsearch $p subscribe -get @level] -origin explicit]
        ok [j subscriptions -ns $::NS { j subscription -channel $::ROOM {*}$::sub }]
    }}}
}
proc levels_set {} {
    lmap iq [dict getdef $::seen update-subscription {}] { xsearch [Payload $iq] subscribe -get @level }
}

test mux-a-converted-room-s-subscription-follows-its-alerts \
    {level none, origin default, no hat: set once to what the chat alerts by here; mentions are all where the lobby is encrypted; silenced it stays none; a mute for a time counts as what is under it} \
    {*}$m2_env -body {
        set r {}
        foreach {n policy enc} [list \
            a {} "" b {} omemo c {-muted 0} "" d {-muted 1 -mentions 0} "" e {-muted 1 -mentions 0} omemo \
            f {-muted 0 -quiet 1} "" g {all timed} "" h {none timed} "" i {{} timed} "" j {{} timed} omemo] {
            set ::ROOM $n@$SVC
            set ::seen {}
            was_muc
            if {[lindex $policy 1] eq "timed"} {
                switch -- [lindex $policy 0] {
                    all { c notify set -chat $ROOM?join -muted 0 }
                    none { c notify set -chat $ROOM?join -muted 1 -mentions 0 }
                }
                c chats mute -jid $ROOM?join -until 3600
            } elseif {[llength $policy]} { c notify set -chat $ROOM?join {*}$policy }
            level_service -level none -origin default
            converted $enc
            standing $ROOM/me member
            fake_run
            # Never twice.
            level_service -level none -origin default
            converted $enc
            standing $ROOM/me member
            fake_run
            lappend r $n [levels_set] [llength [dict getdef $::seen subscriptions {}]]
        }
        set r
    } \
      -result {a mentions 1 b all 1 c all 1 d {} 1 e {} 1 f all 1 g all 1 h {} 1 i mentions 1 j all 1}

test mux-a-converted-room-at-mentions-by-default-follows-its-alerts \
    {a service whose default is mentions (MUX 0.4.0-rc2): a chat that alerted for everything, or an encrypted lobby, is set to all once; one at mentions, or silenced, is as it should be; mentions chosen, or by a rule, stay} \
    {*}$m2_env -body {
        set r {}
        foreach {n policy enc sub} {
            a {-muted 0} "" {-origin default} b {} omemo {-origin default} c {} "" {-origin default}
            d {-muted 1 -mentions 0} "" {-origin default} e {-muted 0} "" {-origin explicit}
            f {-muted 0} "" {-origin default -hat https://ns.another.im/mux/hat/1}
        } {
            set ::ROOM $n@$SVC
            set ::seen {}
            was_muc
            if {[llength $policy]} { c notify set -chat $ROOM?join {*}$policy }
            level_service -level mentions {*}$sub
            converted $enc
            standing $ROOM/me member
            fake_run
            lappend r $n [levels_set]
        }
        set r
    } -result {a all b all c {} d {} e {} f {}}

test mux-a-level-somebody-chose-is-left-alone \
    {explicit, even none; a rule's none with its hat; any level but none; a room that was a MUX one already; one never known as a MUC: nothing is set} \
    {*}$m2_env -body {
        foreach {n sub} {
            a {-level none -origin explicit} b {-level none -origin default -hat https://ns.another.im/mux/hat/1}
            c {-level mentions -origin default} d {-level none}
        } {
            set ::ROOM $n@$SVC
            was_muc
            level_service {*}$sub
            converted
            standing $ROOM/me member
            fake_run
        }
        set r [list [levels_set] [llength [dict get $::seen subscriptions]]]
        level_service -level none -origin default
        [c store] commit [list [::tacky::core::storage::op_module_put_text [c account_id] mux_channel [list old@$SVC] \
            [list room old@$SVC kind text]]]
        foreach n {old new} {
            set ::ROOM $n@$SVC
            if {$n eq "old"} { c muc KeepFeatures $ROOM muc_membersonly }
            lobby_service ""
            c muc join -jid $ROOM -nick me
            fake_run
            standing $ROOM/me member
            fake_run
        }
        lappend r [levels_set] [llength [dict get $::seen subscriptions]]
    } -result {{} 4 {} 4}

test mux-a-converted-room-s-level-is-set-when-the-room-answers \
    {no answer about our subscriptions, then a new start: asked again when the room says we are a member, then never} \
    {*}$m2_env -body {
        was_muc
        level_service -level none -origin default
        on subscriptions {apply {{iq p} { list error remote-server-timeout }}}
        converted
        set r [list [levels_set] [llength [dict get $::seen subscriptions]]]
        level_service -level none -origin default
        set m [tacky_mux create %AUTO% -client c]
        $m NoteMember $ROOM
        fake_run
        lappend r [levels_set]
        $m NoteMember $ROOM
        fake_run
        $m destroy
        set m [tacky_mux create %AUTO% -client c]
        $m NoteMember $ROOM
        fake_run
        $m destroy
        lappend r [levels_set] [llength [dict get $::seen subscriptions]]
    } -result {{} 1 mentions mentions 2}

# -- a mention's copy (mux-0 §8, since 1.5.0) -------------------------------------------

# What the service sends a member subscribed at `mentions` for a message that
# names it, from channel CH, stanza-id SID (component/mucsub.tcl MentionCopy).
proc mention_copy {ch sid {more ""} {stamp 2026-12-24T17:00:00Z}} {
    ::tacky::core::xml::parse "<message xmlns='jabber:client' from='$ch' to='user@test.example.com' id='mucsub-0a1b2c3d4e5f-1'><mentions xmlns='urn:xmpp:mmn:0'><forwarded xmlns='urn:xmpp:forward:0'><delay xmlns='urn:xmpp:delay' stamp='$stamp'/><message xmlns='jabber:client' type='groupchat' from='$ch/Juliet' to='$ch' id='m-$sid'><body>Bob: yes</body><mention xmlns='urn:xmpp:mentions:0' occupantid='dd72603dXh3o'/><occupant-id xmlns='urn:xmpp:occupant-id:0' id='occ-juliet'/><nick xmlns='http://jabber.org/protocol/nick'>Juliet</nick><stanza-id xmlns='urn:xmpp:sid:0' by='$ch' id='$sid'/><x xmlns='http://jabber.org/protocol/muc#user'><item jid='juliet@example.org'/></x></message></forwarded></mentions>$more</message>"
}
# A member of the room, ::channels what it lists; what is told in ::told.
proc mention_env {} {
    follow_env
    # (the room vouches for its stanza-ids and occupant ids, as the service does)
    on info [list apply {{was iq p} {
        set a [{*}$was $iq $p]
        if {[lindex $a 0] ne "result"} { return $a }
        set q [lindex $a 1]
        foreach f {urn:xmpp:sid:0 urn:xmpp:occupant-id:0} { dict lappend q children [j feature -var $f] }
        list result $q
    }} [dict get $::handlers info]]
    call room -jid $::ROOM
    c mux NoteMember $::ROOM
    fake_run
    set ::seen {}
    set ::told {}
    foreach {e k} {<New> -message <Mentioned> -body <Blocked> -from} {
        tacky listen message $e [list apply {{e k a} { lappend ::told [list $e [dict getdef $a $k ""]] }} $e $k]
    }
}
proc mention_run {} { for {set i 0} {$i < 5} {incr i} { fake_run; update } }
# {CHAT BODY MENTIONS_ME SERVER_ID} of each <New>, any other event as told.
proc mention_told {} {
    set t $::told
    set ::told {}
    concat {*}[lmap e $t {
        if {[lindex $e 0] ne "<New>"} { list $e } else {
            set m [lindex $e 1]
            list [list [dict get $m chat_jid] [dict get $m content body] [dict get $m mentions_me] [dict get $m server_id]]
        }
    }]
}

foreach {how asks what} {
    listed   0 {that this device has in the room's list}
    followed 0 {followed over MUC/Sub}
    unknown  1 {this device has never heard of, for which the room is asked once}
} {
    test mux-a-mention's-copy-is-filed-and-told-as-a-message-$how \
        "the copy from a channel of our room $what: a <New> of the channel's chat that names us, by the room's stanza-id, no <Mentioned> beside it; the same copy again is nothing" \
        {*}$m2_env -body {
            mention_env
            if {$how ne "unknown"} { c mux KeepChannel $DEV [list room $ROOM kind text] }
            if {$how eq "followed"} { c mucsub Put $DEV me messages }
            set known [expr {[c mux ChannelOf $DEV] ne ""}]
            c.conn feed [mention_copy $DEV s-1]
            mention_run
            set out [list $known [llength [dict getdef $::seen pubsub {}]] [mention_told]]
            c.conn feed [mention_copy $DEV s-1]
            mention_run
            lappend out [mention_told]
        } -result [list [expr {$how ne "unknown"}] $asks [list [list $DEV?join {Bob: yes} 1 s-1]] {}]
}

test mux-a-mention's-copy-from-elsewhere-files-nothing \
    {a copy from a channel the room does not list (asked once, not again within the minute), from a channel of a room we are no member of, from another service, and one whose forwarded message is another channel's: nothing filed or told} \
    {*}$m2_env -body {
        mention_env
        set out {}
        foreach ch [list proj.ghost@$SVC proj.ghost@$SVC other.dev@$SVC proj.dev@evil.example] {
            c.conn feed [mention_copy $ch s-1]
            mention_run
            lappend out [llength [dict getdef $::seen pubsub {}]] [mention_told]
        }
        set st [mention_copy $DEV s-2]
        c.conn feed [::tacky::core::xml::parse [string map [list "from=\"$DEV/Juliet\"" "from=\"proj.notes@$SVC/Juliet\"" "from='$DEV/Juliet'" "from='proj.notes@$SVC/Juliet'"] \
            [::tacky::core::xml::write $st]]]
        mention_run
        lappend out [mention_told]
        c mux SetMember $ROOM ""
        c.conn feed [mention_copy $DEV s-3]
        mention_run
        lappend out [mention_told]
    } -result {1 {} 1 {} 1 {} 1 {} {} {}}

proc mention_stamp {us {form %Y-%m-%dT%H:%M:%SZ}} { clock format [expr {$us / 1000000}] -format $form -gmt 1 }
# The bodies' stanza-ids of the channel's rows by time, and the times.
proc mention_rows {} {
    set db [[c store] db]
    $db eval {SELECT server_id, timestamp FROM chat_message WHERE chat_jid=$::DEV||'?join' AND kind='message' ORDER BY timestamp}
}

test mux-a-late-mention's-copy-is-filed-at-its-time \
    {a copy that waited for us is filed at the stamp of its <forwarded/>, on our clock (the server's two minutes behind), under a newer row that was there, two of one second in the order they came; one held while the room is asked for its channels too; one stamped later than now is filed as it arrives} \
    {*}$m2_env -body {
        mention_env
        tacky_kept_server_offset -120000000 c
        set now [clock microseconds]
        set hour [expr {$now - 3600000000}]
        # on the server's clock
        set stamp [mention_stamp [expr {$hour - 120000000}]]
        set out {}
        c.conn feed [mention_copy $DEV s-now "" [mention_stamp [expr {$now - 120000000}]]]
        mention_run
        c.conn feed [mention_copy $DEV s-early "" $stamp]
        c.conn feed [mention_copy $DEV s-early2 "" $stamp]
        c.conn feed [mention_copy $DEV s-later "" [mention_stamp [expr {$now + 3600000000}]]]
        mention_run
        set second [expr {$hour / 1000000}]
        foreach {sid ts} [mention_rows] {
            lappend out $sid [expr {$ts / 1000000 == $second ? "then" : abs($ts - $now) < 60000000 ? "now" : $ts - $now}]
        }
        set out
    } -result {s-early then s-early2 then s-now now s-later now}

test mux-mentions-stand-in-the-order-they-were-said \
    {a copy given 8 s late and one said 4 s after it but given 13 s late stand in the order they were said; an invitation to a call in a copy 8 s old is told as one that rings, in one 12 s old it is not} \
    {*}$m2_env -body {
        tacky::clock freeze
        try {
            mention_env
            set ::invited 0
            tacky listen meetings <Invited> {apply {{args} { incr ::invited }}}
            set now [tacky::clock microseconds]
            c.conn feed [mention_copy $DEV s-a "" [mention_stamp [expr {$now - 8000000}]]]
            mention_run
            tacky::clock advance 9000
            c.conn feed [mention_copy $DEV s-b "" [mention_stamp [expr {$now - 4000000}]]]
            mention_run
            set out [list [dict keys [mention_rows]]]
            foreach age {8 12} {
                set st [::tacky::core::xml::write [mention_copy $DEV s-c$age "" \
                    [mention_stamp [expr {[tacky::clock microseconds] - $age * 1000000}]]]]
                regsub {<body} $st "<invite xmlns='urn:xmpp:call-invites:0' id='inv$age'><external uri='https://meet.example/x'/></invite><body" st
                c.conn feed [::tacky::core::xml::parse $st]
                mention_run
                lappend out $::invited
            }
        } finally { tacky::clock thaw }
        set out
    } -result {{s-a s-b} 1 1}

test mux-a-mention's-copy-keeps-its-time-and-its-mark-through-decrypting \
    {the message as OMEMO's own PlainOf makes it, with neither the copy's stamp nor its mark: filed an hour ago, naming us; the copy of a message of our own half an hour ago, naming nobody} \
    {*}$m2_env -body {
        mention_env
        c mux KeepChannel $DEV [list room $ROOM kind text]
        set cmd [lindex [info commands ::c.omemo] 0]
        rename $cmd ::real_omemo
        proc $cmd {args} {
            if {[lindex $args 0] ne "decryptRoomMessage"} { tailcall ::real_omemo {*}$args }
            set st [lindex $args 2]
            set n [::real_omemo PlainOf $st [dict create kind plaintext body "opened words" fp "" p v2 dev 7 \
                reason "" content {} status ok sender juliet@example.org]]
            lappend ::opened [dict exists $st room_stamp] [dict exists $n room_stamp] [dict exists $n mentions_us]
            return $n
        }
        set ::opened {}
        set out {}
        try {
            set now [clock microseconds]
            foreach {sid more age} {
                s-late {} 3600
                s-own {<no-push xmlns='https://ns.another.im/hints/0' kind='own'/>} 1800
            } {
                c.conn feed [mention_copy $DEV $sid $more [mention_stamp [expr {$now - $age * 1000000}]]]
                mention_run
                lassign [lindex [mention_told] 0] - body me
                lappend out $body $me [expr {abs([dict get [mention_rows] $sid] - $now + $age * 1000000) < 2000000}]
            }
        } finally {
            rename $cmd {}
            rename ::real_omemo $cmd
        }
        lappend out $::opened
    } -result {{opened words} 1 1 {opened words} 0 1 {1 0 0 1 0 0}}

test mux-a-mention's-copy-that-waits-is-not-lost \
    {a channel the room did not list a moment ago: the next copy from it waits for the minute to end, is asked for again and filed; when the room refuses its list, a copy is asked for once more after a minute, and told as <Mentioned> when that is refused too; a new session asks at once for what the last one left} \
    {*}$m2_env -body {
        tacky::clock freeze
        try {
            mention_env
            set out {}
            set asked {{} { llength [dict getdef $::seen pubsub {}] }}
            set new proj.new@$SVC
            c.conn feed [mention_copy proj.ghost@$SVC s-0]
            mention_run
            lappend ::channels $new
            c.conn feed [mention_copy $new s-1]
            mention_run
            lappend out [apply $asked] [mention_told]
            tacky::clock advance 60000
            mention_run
            lappend out [apply $asked] [mention_told]
            # refused, twice
            set list [dict get $::handlers pubsub]
            on pubsub {apply {{iq p} { list error internal-server-error }}}
            tacky::clock advance 60000
            c.conn feed [mention_copy proj.other@$SVC s-2]
            mention_run
            lappend out [apply $asked] [mention_told]
            tacky::clock advance 60000
            mention_run
            lappend out [apply $asked] [mention_told]
            # left by a session, taken up by the next
            tacky::clock advance 60000
            c.conn feed [mention_copy proj.other@$SVC s-3]
            mention_run
            on pubsub $list
            lappend ::channels proj.other@$SVC
            c bus publish <Ready>
            mention_run
            lappend out [mention_told]
        } finally { tacky::clock thaw }
        set out
    } -result [list 1 {} 2 [list [list proj.new@$SVC?join {Bob: yes} 1 s-1]] 3 {} 4 {{<Mentioned> {Bob: yes}}} \
        [list [list proj.other@$SVC?join {Bob: yes} 1 s-3]]]

test mux-our-own-mention's-copy-does-not-name-us \
    {the copy of a message of our own that names us (the service marks it <no-push kind='own'/>) is filed and counts as no mention} \
    {*}$m2_env -body {
        mention_env
        c.conn feed [mention_copy $DEV s-1 "<no-push xmlns='https://ns.another.im/hints/0' kind='own'/>"]
        mention_run
        mention_told
    } -result [list [list $DEV?join {Bob: yes} 0 s-1]]

# A page of the account's archive with STANZAS, as a catch-up after an absence
# files it; FIRST 1: a new device's first reading.
proc mention_page {first args} { mention_page_at $first [expr {[clock microseconds] - 60000000}] {*}$args }
proc mention_page_at {first us args} {
    set var [lindex [c message accountwalk info vars FirstWalkRun] 0]
    set was [set $var]
    set $var [expr {$first ? "run" : ""}]
    set n 0
    c message CatchupPage [dict create messages [lmap st $args {
        j result -ns urn:xmpp:mam:2 -id acc[incr n] {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp [FormatTimestampISO $us]
                j #as-is $st
            }
        }
    }]] ""
    set $var $was
    mention_run
}

test mux-a-mention's-copy-from-the-account's-archive \
    {away while two mentions came, one in a channel this device has never heard of: the catch-up brings the copies the service had kept, each a <New> of its channel that names us, at the time it was said, the room asked once; the same copy live and in the next page is nothing; one from a channel of no room of ours is not taken} \
    {*}$m2_env -body {
        mention_env
        c mux KeepChannel $DEV [list room $ROOM kind text]
        set now [clock microseconds]
        set at [expr {$now - 7200000000}]
        lappend ::channels proj.new@$SVC
        set one [mention_copy $DEV s-1 "" [mention_stamp $at]]
        set two [mention_copy proj.new@$SVC s-2 "" [mention_stamp $at]]
        mention_page 0 $one $two [mention_copy other.dev@$SVC s-3]
        set out [list [lsort [mention_told]] [llength [dict getdef $::seen pubsub {}]]]
        lappend out [expr {abs([dict get [mention_rows] s-1] - $at) < 2000000}]
        c.conn feed $one
        mention_page 0 $one $two
        lappend out [mention_told] [dict keys [mention_rows]]
    } -result [list [lsort [list [list $DEV?join {Bob: yes} 1 s-1] [list proj.new@$SVC?join {Bob: yes} 1 s-2]]] 1 1 {} s-1]

test mux-a-mention's-copy-at-a-new-device's-first-reading \
    {the copies of the last weeks at the first sign-in of a new device stand in their channel, naming us, and are told as nothing new} \
    {*}$m2_env -body {
        mention_env
        c mux KeepChannel $DEV [list room $ROOM kind text]
        mention_page 1 [mention_copy $DEV s-1 "" [mention_stamp [expr {[clock microseconds] - 86400000000}]]]
        set row [lindex [c message messagestore rows $DEV?join] end]
        list [mention_told] [dict keys [mention_rows]] [dict get $row body] [dict get $row mentions_me]
    } -result {{} s-1 {Bob: yes} 1}

test mux-a-mention's-copy-read-before-the-rooms-are-known \
    {a new device reads the archive before it has heard of any room: the copies wait beside, and as the account's membership of the room is learnt they are filed in their channels, known or asked for, told as nothing new; one from a room that never proves ours is filed nowhere} \
    {*}$m2_env -body {
        mention_env
        c mux SetMember $ROOM ""
        lappend ::channels proj.new@$SVC
        set at [mention_stamp [expr {[clock microseconds] - 86400000000}]]
        mention_page 1 [mention_copy $DEV s-1 "" $at] [mention_copy proj.new@$SVC s-2 "" $at] [mention_copy other.dev@$SVC s-3 "" $at]
        set count {apply {{} { lmap ch [list $::DEV proj.new@$::SVC other.dev@$::SVC] { llength [c message messagestore rows $ch?join] } }}}
        set out [list [mention_told] [{*}$count]]
        c mux NoteMember $ROOM
        mention_run
        lappend out [mention_told] [{*}$count]
    } -result {{} {0 0 0} {} {1 1 0}}

foreach {name joined want} {in-the-room 1 {1 0} not-in-the-room 0 {0 0}} {
    test mux-an-archived-line-read-before-the-channels-join-$name \
        "a channel's archive read before we are in the channel ($name): a line that names us by our occupant id counts as a mention where the room has told us our nick and id, one that names another does not" \
        {*}$m2_env -body [string map [list @JOINED@ $joined] {
            mention_env
            c mux KeepChannel $DEV [list room $ROOM kind text]
            c muc KeepFeatures $DEV {urn:xmpp:sid:0 urn:xmpp:occupant-id:0 muc_nonanonymous}
            if {@JOINED@} { dict set [c mux info vars Joined] $ROOM [dict create nick Bob occupant_id dd72603dXh3o] }
            lmap {sid occ} {s-1 dd72603dXh3o s-2 other} {
                set line [lindex [xsearch [mention_copy $DEV $sid] mentions forwarded message] 0]
                dict set line children [lmap k [dict get $line children] {
                    if {[dict get $k tag] eq "mention"} { dict set k attrs occupantid $occ }
                    set k
                }]
                lassign [c message IngestMamBatch $DEV?join [dict create messages [list [j result -ns urn:xmpp:mam:2 -id $sid {
                    j forwarded -ns urn:xmpp:forward:0 { j delay -ns urn:xmpp:delay -stamp 2026-12-24T17:00:00Z; j #as-is $line }
                }]]]] _ msgs
                dict get [lindex $msgs 0] mentions_me
            }
        }] -result $want
}

# Finding 105: an account whose archive holds nothing walks its first reading
# again at every session. What the lost network kept from it is news.
foreach {name what first page want} {
    after-the-loss "said while the link was down, in a channel never opened, read by a first reading made again" 1 {$copy} {1 1}
    walk-on "the same, read by a walk that goes on from a row" 0 {$copy} {1 1}
    both-ways "the archive's page brings the copy twice, and it comes live too" 1 {$copy $copy} {1 1}
    row-first "the channel's own archive brought the line first, naming nobody" 1 {$copy} {1 1}
    read-elsewhere "read on another device meanwhile" 1 {$copy} {0 1}
    of-old "from before this device first came up" 1 {$old} {0 1}
    points-late "the other devices' read points come after the page, and do not name it" 1 {$copy} {1 1}
    points-late-read "the other devices' read points come after the page: read there" 1 {$copy} {0 1}
} {
    test mux-a-mention-after-a-lost-network-rings-once-$name \
        "$what: how often it rings, and that it is filed and counted as naming us" \
        {*}$m2_env -body [string map [list @FIRST@ $first @PAGE@ $page @NAME@ $name] {
            mention_env
            c mux KeepChannel $DEV [list room $ROOM kind text]
            c.conn configure -bound-jid user@test.example.com/res
            c.conn fire_ready 0
            mention_run
            c.conn fire_disconnect "no network"
            after 5
            set now [clock microseconds]
            set stamp [FormatTimestampISO $now]
            set copy [mention_copy $DEV s-1 "" $stamp]
            set old [mention_copy $DEV s-1 "" [mention_stamp [expr {$now - 86400000000}]]]
            after 5
            set ::rung 0
            tacky listen notify <Notify> {apply {{ev} { if {[dict get $ev -mention]} { incr ::rung } }}}
            c.conn fire_ready 0
            if {"@NAME@" eq "row-first"} {
                set line [lindex [xsearch $copy mentions forwarded message] 0]
                dict set line children [lmap k [dict get $line children] { if {[dict get $k tag] in {mention reference}} continue; set k }]
                c message IngestMamBatch $DEV?join [set batch [dict create messages [list [j result -ns urn:xmpp:mam:2 -id s-1 {
                    j forwarded -ns urn:xmpp:forward:0 { j delay -ns urn:xmpp:delay -stamp $stamp; j #as-is $line }
                }]]]]
                c message messagestore store [lindex [c message IngestMamBatch $DEV?join $batch] 1]
            }
            if {[string match points-late* "@NAME@"]} {
                mock_rename tacky_message ReadPointsPending PointsReal
                mock_proc tacky_message ReadPointsPending {} { return 1 }
            }
            mention_page_at @FIRST@ [expr {"@NAME@" eq "of-old" ? $now - 86400000000 : $now}] @PAGE@
            if {"@NAME@" eq "both-ways"} { c.conn feed $copy; mention_run }
            if {[string match points-late* "@NAME@"]} {
                after 550
                mention_run
                mock_rename tacky_message ReadPointsPending {}
                mock_rename tacky_message PointsReal ReadPointsPending
            }
            if {"@NAME@" in {read-elsewhere points-late-read}} {
                c message messagestore markOwnRead $DEV?join [clock microseconds]
            }
            c notify ReleaseHeld
            # (a live alert's delay)
            after 550
            mention_run
            list $::rung [llength [lmap r [c message messagestore rows $DEV?join] { if {![dict getdef $r mentions_me 0]} continue; set r }]]
        }] -result $want
}

cleanupTests
