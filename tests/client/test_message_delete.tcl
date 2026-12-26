# `message delete`: chosen messages deleted from this device's history, one
# or several, beside `message clear_history`. The rows leave every read and
# the chat's preview; with `preserve_history` on (the default) they move to
# the store's archive with what they kept, off they go with their files; and
# unlike a cleared chat's rows they never come back, from the archive, a
# carbon or a room's reflection.
# `message delete_files` takes some files of one message, the rest kept.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set del_common [tacky_env -mock conn -account $acc -capture-emit 1]

proc del_msg {ts args} {
    dict merge [dict create timestamp $ts chat_jid alice@example.com \
        from_jid alice@example.com/phone body "m$ts" server_id "s$ts" own_id "" \
        origin_id "" raw_xml ""] $args
}

proc del_store {msgs} { $::_client message messagestore store $msgs }

proc del_rows {{chat alice@example.com}} {
    dict get [$::_client message messagestore get latest $chat 50] messages
}

proc del_bodies {{chat alice@example.com}} {
    lmap r [del_rows $chat] { dict get $r content body }
}

# The id (Message.id) of the row with stanza-id $sid.
proc del_id {sid {chat alice@example.com}} {
    set ms [list $::_client message messagestore]
    {*}$ms idAt $chat [{*}$ms serverIdTs $chat $sid]
}

proc del_emitted {module event} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq $module && [lindex $e 1] eq $event} {
            lappend out [dict remove [lrange $e 2 end] -acc]
        }
    }
    return $out
}

proc del_seed {} {
    del_store [list [del_msg 1000000] [del_msg 2000000] [del_msg 3000000]]
}

# A catch-up run on the wire whose walk brings $results (helpers.tcl).
proc del_catchup {results} {
    tacky_catchup_run [dict create complete 1 messages $results]
}

proc del_mam {id from body args} {
    set o [dict merge {stamp 2024-01-01T00:00:00Z origin_id "" to ""} $args]
    set attrs [list -from $from]
    if {[dict get $o to] ne ""} { lappend attrs -to [dict get $o to] }
    if {[dict get $o origin_id] ne ""} { lappend attrs -id [dict get $o origin_id] }
    j result -ns urn:xmpp:mam:2 -id $id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [dict get $o stamp]
            j message -type chat {*}$attrs {
                if {[dict get $o origin_id] ne ""} {
                    j origin-id -ns urn:xmpp:sid:0 -id [dict get $o origin_id]
                }
                j body -body $body
            }
        }
    }
}

proc del_att {url} {
    dict create url $url path "" type file name [file tail $url] size 4 \
        mime image/jpeg thumb "" thumb_width 0 thumb_height 0 kind "" duration 0
}

# A downloaded file for $url, as file.tcl keeps one (test_message_media.tcl).
proc del_fake_download {url} {
    set fs [list $::_client file]
    set full [{*}$fs AttachPath $url]
    file mkdir [file dirname $full]
    close [open $full w]
    {*}$fs StoreAttachKey [{*}$fs UrlHash $url] [string repeat \x01 12] [string repeat \x02 32]
}

proc del_has_file {url} {
    set fs [list $::_client file]
    list [file exists [{*}$fs AttachPath $url]] [llength [{*}$fs AttachKeyRow [{*}$fs UrlHash $url]]]
}

test message-delete-one \
    {deleting one message takes its row out of the chat, archives it and tells <Deleted> once with its id} \
    {*}$del_common -body {
        del_seed
        set id [del_id s2000000]
        set n [tacky message delete -acc $acc -chat alice@example.com -ids [list $id]]
        list $n [del_bodies] [expr {[del_emitted message <Deleted>] eq [list [list -jid alice@example.com -ids [list $id]]]}] \
            [lmap r [$::_client message messagestore archived alice@example.com] { dict get $r body }]
    } -result {1 {m1000000 m3000000} 1 m2000000}

test message-delete-several \
    {deleting several messages at once takes each out, answers their count and tells one <Deleted> naming them all} \
    {*}$del_common -body {
        del_seed
        set ids [list [del_id s1000000] [del_id s3000000] [del_id s1000000]]
        set n [tacky message delete -acc $acc -chat alice@example.com -ids $ids]
        set ev [del_emitted message <Deleted>]
        list $n [del_bodies] [llength $ev] \
            [expr {[dict get [lindex $ev 0] -ids] eq [lrange $ids 0 1]}]
    } -result {2 m2000000 1 1}

test message-delete-newest-moves-the-preview \
    {deleting the chat's newest message makes the one before it the chat's preview, the chat list re-emitting its row} \
    {*}$del_common -body {
        del_seed
        set ::_emitted {}
        tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id s3000000]]
        set items [lmap e [del_emitted chatlist <Item>] {
            if {[dict get $e -jid] ne "alice@example.com"} continue
            dict get $e -item last_message content body
        }]
        list [dict get [$::_client message messagestore lastMessage alice@example.com] content body] \
            [lindex $items end]
    } -result {m2000000 m2000000}

test message-delete-recounts-unread \
    {a deleted unread message no longer counts as unread; the read watermark stays where it was} \
    {*}$del_common -body {
        del_seed
        tacky message mark_own_read -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com 1000000]
        set before [$::_client message messagestore unreadCount alice@example.com]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id s3000000]]
        list $before [$::_client message messagestore unreadCount alice@example.com] \
            [dict get [tacky message own_read -acc $acc -chat alice@example.com] timestamp]
    } -result {2 1 1000000}

test message-delete-preserving-keeps-revisions-and-files \
    {with preserve_history on a deleted message moves to the archive with its revisions and its downloaded file kept} \
    {*}$del_common -body {
        del_store [list [del_msg 1000000 attachments [list [del_att https://x/a.jpg]]]]
        del_fake_download https://x/a.jpg
        $::_client message messagestore KeepRevision alice@example.com 1000000 edit 1500000 "earlier" {} ""
        set kept [llength [$::_client message messagestore revisions alice@example.com 1000000]]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id s1000000]]
        list [llength [del_rows]] \
            [lmap r [$::_client message messagestore archived alice@example.com] { dict get $r server_id }] \
            [expr {$kept > 0 && [llength [$::_client message messagestore revisions alice@example.com 1000000]] == $kept}] \
            [del_has_file https://x/a.jpg] \
            [llength [tacky message media -acc $acc -chat alice@example.com -kind image]]
    } -result {0 s1000000 1 {1 2} 0}

test message-delete-not-preserving-deletes-files \
    {with preserve_history off a deleted message is gone with its revisions and its downloaded file, nothing archived} \
    {*}$del_common -body {
        tacky setting set -key preserve_history -value 0
        del_store [list [del_msg 1000000 attachments [list [del_att https://x/a.jpg]]] [del_msg 2000000]]
        del_fake_download https://x/a.jpg
        $::_client message messagestore KeepRevision alice@example.com 1000000 edit 1500000 "earlier" {} ""
        set n [tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id s1000000]]]
        list $n [del_bodies] [$::_client message messagestore archived] \
            [llength [$::_client message messagestore revisions alice@example.com 1000000]] \
            [del_has_file https://x/a.jpg]
    } -result {1 m2000000 {} 0 {0 0}}

test message-delete-keeps-a-file-another-row-shows \
    {with preserve_history off a deleted message's file another message still shows stays} \
    {*}$del_common -body {
        tacky setting set -key preserve_history -value 0
        del_store [list [del_msg 1000000 attachments [list [del_att https://x/a.jpg]]] \
            [del_msg 2000000 attachments [list [del_att https://x/a.jpg]]]]
        del_fake_download https://x/a.jpg
        tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id s1000000]]
        del_has_file https://x/a.jpg
    } -result {1 2}

test message-delete-search-no-longer-finds-it \
    {a deleted message is out of the chat's search} \
    {*}$del_common -body {
        del_store [list [del_msg 1000000 body "needle here"] [del_msg 2000000 body "needle there"]]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id s1000000]]
        lmap r [$::_client message messagestore search alice@example.com needle] {
            dict get $r content body
        }
    } -result {{needle there}}

foreach {preserve label} {1 on 0 off} {
    test message-delete-not-back-from-the-archive-$label \
        "with preserve_history $label a deleted message the archive pages again is not stored again" \
        {*}$del_common -body {
            tacky setting set -key preserve_history -value $preserve
            del_catchup [list [del_mam real-1 alice@example.com/phone one origin_id m1] \
                [del_mam real-2 alice@example.com/phone two origin_id m2 stamp 2024-01-01T00:01:00Z]]
            tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id real-1]]
            del_catchup [list [del_mam real-1 alice@example.com/phone one origin_id m1] \
                [del_mam real-2 alice@example.com/phone two origin_id m2 stamp 2024-01-01T00:01:00Z]]
            del_bodies
        } -result two
}

test message-delete-cleared-rows-still-come-back \
    {a cleared chat's rows, unlike deleted ones, are stored again from the archive} \
    {*}$del_common -body {
        del_catchup [list [del_mam real-1 alice@example.com/phone one origin_id m1] \
            [del_mam real-2 alice@example.com/phone two origin_id m2 stamp 2024-01-01T00:01:00Z]]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id real-1]]
        tacky message clear_history -acc $acc -chat alice@example.com
        del_catchup [list [del_mam real-1 alice@example.com/phone one origin_id m1] \
            [del_mam real-2 alice@example.com/phone two origin_id m2 stamp 2024-01-01T00:01:00Z]]
        del_bodies
    } -result two

test message-delete-live-row-not-back-by-its-origin-id \
    {a message stored live without a stanza-id and deleted is not stored again by the archive's copy, which has one, nor by a carbon of it} \
    {*}$del_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j body -body "live"
        }]
        set row [lindex [del_rows] 0]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [dict get $row id]]
        del_catchup [list [del_mam real-9 alice@example.com/phone live origin_id m1]]
        $::_client conn feed [j message -from $::acc {
            j received -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id m1 -from alice@example.com/phone -to $::acc/other {
                        j origin-id -ns urn:xmpp:sid:0 -id m1
                        j body -body "live"
                    }
                }
            }
        }]
        llength [del_rows]
    } -result 0

test message-delete-same-message-from-another-resource-is-known \
    {in a 1:1 chat the deleted message replayed from another resource of its sender, with the same origin-id and the same text and no stanza-id (a fresh session's resource), is dropped as the duplicate check would take it} \
    {*}$del_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j body -body "live"
        }]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [dict get [lindex [del_rows] 0] id]]
        $::_client conn feed [j message -type chat -from alice@example.com/tag.a1b2c3 -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j body -body "live"
        }]
        llength [del_rows]
    } -result 0

test message-delete-another-author-same-origin-id-is-stored \
    {an origin-id is its author's: another sender's message with the deleted one's origin-id is stored} \
    {*}$del_common -body {
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j body -body "live"
        }]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [dict get [lindex [del_rows] 0] id]]
        $::_client conn feed [j message -type chat -from alice@example.com/laptop -id m1 {
            j origin-id -ns urn:xmpp:sid:0 -id m1
            j body -body "other"
        }]
        del_bodies
    } -result other

test message-delete-own-send-not-back-from-the-archive \
    {our own message deleted here is not stored again when our archive or a carbon brings its copy} \
    {*}$del_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        tacky message send -acc $acc -chat alice@example.com -body "mine"
        set row [lindex [del_rows] 0]
        set own [dict get $row own_id]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [dict get $row id]]
        del_catchup [list [del_mam arch-7 $acc mine origin_id $own to alice@example.com]]
        $::_client conn feed [j message -from $::acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id $own -from $::acc/other -to alice@example.com {
                        j origin-id -ns urn:xmpp:sid:0 -id $own
                        j body -body "mine"
                    }
                }
            }
        }]
        llength [del_rows]
    } -result 0

test message-delete-late-correction-is-dropped \
    {a correction naming a deleted message is dropped, not held for it} \
    {*}$del_common -body {
        del_catchup [list [del_mam real-1 alice@example.com/phone one origin_id m1]]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id real-1]]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id m5 {
            j replace -ns urn:xmpp:message-correct:0 -id m1
            j body -body "one, corrected"
        }]
        list [llength [del_rows]] [$::_client message messagestore pendingPatchCount alice@example.com]
    } -result {0 0}

test message-delete-takes-the-folded-caption \
    {deleting a file takes the caption folded into it, both ids told} \
    {*}$del_common -body {
        del_store [list [del_msg 1000000 attachments [list [del_att https://x/a.jpg]]] \
            [del_msg 1000500 body "its caption"] [del_msg 2000000]]
        $::_client message messagestore foldCaption alice@example.com 1000500 1000000
        set ids [list [del_id s1000000] [del_id s1000500]]
        set n [tacky message delete -acc $acc -chat alice@example.com -ids [lrange $ids 0 0]]
        list $n [del_bodies] [expr {[dict get [lindex [del_emitted message <Deleted>] 0] -ids] eq $ids}]
    } -result {2 m2000000 1}

test message-delete-unknown-id-is-gone-already \
    {an id no message of the chat has is a row gone already: skipped, the others deleted, no error} \
    {*}$del_common -body {
        del_seed
        set first [del_id s1000000]
        set n [tacky message delete -acc $acc -chat alice@example.com -ids [list $first no-such-id]]
        list $n [llength [del_rows]] [expr {[dict get [lindex [del_emitted message <Deleted>] 0] -ids] eq [list $first]}]
    } -result {1 2 1}

test message-delete-only-unknown-ids-deletes-nothing \
    {ids no message of the chat has, a delete said twice among them: 0, no <Deleted>, no error} \
    {*}$del_common -body {
        del_seed
        set first [del_id s1000000]
        set once [tacky message delete -acc $acc -chat alice@example.com -ids [list $first]]
        set ::_emitted {}
        set again [tacky message delete -acc $acc -chat alice@example.com -ids [list $first no-such-id]]
        list $once $again [llength [del_rows]] [del_emitted message <Deleted>]
    } -result {1 0 2 {}}

test message-delete-another-chats-id-deletes-nothing \
    {an id of another chat's message is no message of this chat: nothing of either chat goes} \
    {*}$del_common -body {
        del_seed
        del_store [list [del_msg 4000000 chat_jid bob@example.com from_jid bob@example.com/pc]]
        set n [tacky message delete -acc $acc -chat alice@example.com \
            -ids [list [del_id s4000000 bob@example.com]]]
        list $n [llength [del_rows bob@example.com]] [llength [del_rows]]
    } -result {0 1 3}

test message-delete-an-empty-list-is-an-error \
    {naming no message is refused} \
    {*}$del_common -body {
        del_seed
        list [catch {tacky message delete -acc $acc -chat alice@example.com -ids {}}] \
            [llength [del_rows]] [del_emitted message <Deleted>]
    } -result {1 3 {}}

test message-delete-has-no-cap \
    {1500 messages deleted in one call all go, told by one <Deleted> naming every one} \
    {*}$del_common -body {
        set batch {}
        for {set i 1} {$i <= 1500} {incr i} {
            lappend batch [del_msg [expr {$i * 1000}]]
        }
        del_store $batch
        set ms [list $::_client message messagestore]
        set ids [lmap r [{*}$ms rows alice@example.com] { dict get $r id }]
        set n [tacky message delete -acc $acc -chat alice@example.com -ids $ids]
        set ev [del_emitted message <Deleted>]
        list [llength $ids] $n [{*}$ms count alice@example.com] [llength $ev] \
            [expr {[lsort [dict get [lindex $ev 0] -ids]] eq [lsort $ids]}] \
            [llength [{*}$ms archived alice@example.com]]
    } -result {1500 1500 0 1 1 1500}

# --- A send of ours still on its way (the review of 2026-11-07, H1) ----------

# Our own row in $state carrying a file, as send_file leaves it.
proc del_own_file {ts state {chat bob@example.com}} {
    set att [dict create url "" path /outbox/pic$ts.png type image name pic$ts.png size 4 \
        mime image/png kind "" duration 0]
    dict create timestamp $ts chat_jid $chat from_jid $::acc from_resource res \
        body "" server_id "" own_id own$ts origin_id own$ts raw_xml "" encryption "" \
        attachments [list $att] server_status $state
}

proc del_messages_written {} {
    llength [lmap s [$::_client conn get_written] {
        if {[dict get $s tag] ne "message"} continue
        set s
    }]
}

# Run $script with `file cancel` recording its -id in ::del_cancelled.
proc del_with_cancel_recorded {script} {
    set ::del_cancelled {}
    mock_rename ::tacky_file cancel cancel.real
    mock_proc ::tacky_file cancel {args} {
        lappend ::del_cancelled [dict getdef $args -id ""]
    }
    try {
        uplevel 1 $script
    } finally {
        mock_rename ::tacky_file cancel {}
        mock_rename ::tacky_file cancel.real cancel
    }
}

foreach enc {"" omemo} {
    test message-delete-uploading-file-is-cancelled-and-never-sent-[expr {$enc eq "" ? "plain" : $enc}] \
        "a file of ours deleted while it uploads has its upload cancelled, and an upload finishing anyway sends nothing (encryption '$enc')" \
        {*}$del_common -body {
            $::_client omemo set_enabled -jid bob@example.com -value [expr {$enc eq "omemo"}]
            set row [del_own_file 1000000 uploading]
            dict set row encryption $enc
            del_store [list $row]
            set id [$::_client message messagestore idAt bob@example.com 1000000]
            del_with_cancel_recorded {
                tacky message delete -acc $acc -chat bob@example.com -ids [list $id]
            }
            $::_client conn clear
            set att [lindex [dict get $row attachments] 0]
            $::_client message OnUploaded bob@example.com own1000000 1000000 $att $enc \
                https://up.example/pic.png
            list $::del_cancelled [del_messages_written] [llength [del_rows bob@example.com]]
        } -result {1000000 0 0}
}

test message-delete-pending-send-is-never-sent \
    {a pending send of ours deleted before it left is not sent by a later retry, and no longer holds the chat's later sends} \
    {*}$del_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set row [dict merge [del_own_file 1000000 pending] {attachments {} body "oops"}]
        del_store [list $row]
        $::_client message Hold bob@example.com own1000000 1000000
        tacky message delete -acc $acc -chat bob@example.com \
            -ids [list [$::_client message messagestore idAt bob@example.com 1000000]]
        $::_client conn clear
        $::_client message RetrySend [dict create chat_jid bob@example.com body oops \
            own_id own1000000 encryption "" reply_id "" reply_to "" timestamp 1000000]
        list [del_messages_written] [$::_client message HeldBefore bob@example.com 2000000]
    } -result {0 0}

test message-delete-album-uploading-is-cancelled-and-never-sent \
    {an album of ours deleted while its files upload has the upload cancelled, and a file finishing anyway sends nothing} \
    {*}$del_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set row [del_own_file 1000000 uploading]
        dict set row attachments [list {*}[dict get $row attachments] {*}[dict get $row attachments]]
        dict set row attach [dict create form album state wait]
        del_store [list $row]
        del_with_cancel_recorded {
            tacky message delete -acc $acc -chat bob@example.com \
                -ids [list [$::_client message messagestore idAt bob@example.com 1000000]]
        }
        $::_client conn clear
        $::_client message OnAlbumUploaded bob@example.com own1000000 1000000 0 https://up.example/a.png
        $::_client message AlbumSend bob@example.com own1000000 1000000
        list $::del_cancelled [del_messages_written]
    } -result {1000000 0}

test message-delete-direct-send-is-never-announced \
    {a file of ours deleted while it goes direct is cancelled, and a transfer finishing anyway announces nothing and fails no row} \
    {*}$del_common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set row [del_own_file 1000000 uploading]
        del_store [list $row]
        del_with_cancel_recorded {
            tacky message delete -acc $acc -chat bob@example.com \
                -ids [list [$::_client message messagestore idAt bob@example.com 1000000]]
        }
        $::_client conn clear
        set ::_emitted {}
        set att [lindex [dict get $row attachments] 0]
        $::_client message OnP2pOutcome bob@example.com own1000000 1000000 $att "" "" "" \
            ok p2p:abc sid1 bob@example.com/phone
        $::_client message OnP2pOutcome bob@example.com own1000000 1000000 $att "" "" "" cancelled
        list $::del_cancelled [del_messages_written] [del_emitted message <Status>]
    } -result {1000000 0 {}}

# --- Late reactions and votes (the review of 2026-11-07, M1) -----------------

proc del_reaction_rows {} {
    [[$::_client store] db] eval {SELECT count(*) FROM message_reaction}
}

foreach {preserve label} {1 on 0 off} {
    test message-delete-late-reaction-is-dropped-$label \
        "with preserve_history $label a reaction arriving for a deleted message is dropped, not kept as an orphan" \
        {*}$del_common -body {
            tacky setting set -key preserve_history -value $preserve
            $::_client omemo set_enabled -jid alice@example.com -value 0
            del_catchup [list [del_mam real-1 alice@example.com/phone one origin_id m1]]
            tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id real-1]]
            $::_client conn feed [j message -type chat -from alice@example.com/phone -id r1 {
                j reactions -ns urn:xmpp:reactions:0 -id m1 { j reaction -body 👍 }
            }]
            list [del_reaction_rows] [del_emitted message <Reactions>]
        } -result {0 {}}
}

test message-delete-late-poll-vote-is-dropped \
    {a vote arriving for a deleted poll is dropped, not kept as an orphan} \
    {*}$del_common -body {
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn feed [j message -type chat -id p1 -from alice@example.com/phone {
            j origin-id -ns urn:xmpp:sid:0 -id p1
            j body -body "📊 Poll: Lunch?"
            j poll -ns urn:fluux:poll:0 {
                j title -body Lunch?
                j option -emoji 1️⃣ -body Pizza
                j option -emoji 2️⃣ -body Sushi
            }
            j fallback -ns urn:xmpp:fallback:0 -for urn:fluux:poll:0 { j body }
        }]
        set row [lindex [del_rows] 0]
        set kind [dict get $row content type]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [dict get $row id]]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id v1 {
            j reactions -ns urn:xmpp:reactions:0 -id p1 { j reaction -body 1️⃣ }
        }]
        list $kind [del_reaction_rows]
    } -result {poll 0}

# --- A large delete in a large chat (the review of 2026-11-07, M2) -----------
# 1,500 of a 30,000-row chat's rows, one in twenty with a file, deleted in
# one call. Counted in what the store does and not by the clock, which a
# loaded machine slows three times and more: SQLite's own instructions, 1.1
# million with preserve_history on and 1.3 million off. Each row's caption
# looked for through the whole chat, as it once was, makes them hundreds of
# millions.

# $n rows in alice's chat, written straight to the table (the store's own
# path takes seconds for so many); every $every-th carries a file.
proc del_bulk_rows {n every} {
    set db [[$::_client store] db]
    set account [$::_client message messagestore cget -account]
    $db transaction {
        for {set i 1} {$i <= $n} {incr i} {
            set ts [expr {$i * 1000}]
            set atts ""
            if {$i % $every == 0} { set atts [list [del_att https://x/f$i.jpg]] }
            set id [::tacky::core::storage::new_message_id $db]
            $db eval {INSERT INTO chat_message (account_id, chat_jid, timestamp, from_jid,
                    from_resource, body, server_id, kind, attachments, id)
                VALUES ($account, 'alice@example.com', $ts, 'alice@example.com', 'phone',
                    'row', 's' || $i, 'message', $atts, $id)}
        }
    }
}

# What SCRIPT makes the store do, in thousands of SQLite's own instructions.
proc del_work {script} {
    set db [[$::_client store] db]
    set ::del_steps 0
    $db progress 1000 {incr ::del_steps; expr 0}
    try { uplevel 1 $script } finally { $db progress 0 {} }
    return $::del_steps
}

foreach {preserve label} {1 on 0 off} {
    test message-delete-many-of-a-large-chat-is-quick-$label \
        "with preserve_history $label 1,500 rows of a 30,000-row chat, each with a file, go in one call that reads no whole chat for each" \
        {*}$del_common -body {
            tacky setting set -key preserve_history -value $preserve
            del_bulk_rows 30000 20
            set ids [[[$::_client store] db] eval {SELECT id FROM chat_message
                WHERE attachments != '' ORDER BY timestamp}]
            set work [del_work {set n [tacky message delete -acc $acc -chat alice@example.com -ids $ids]}]
            if {$work >= 4000} { puts "message-delete-many: $work thousand instructions" }
            list [llength $ids] $n [$::_client message messagestore count alice@example.com] \
                [expr {$work < 4000}]
        } -result {1500 1500 28500 1}
}

test message-delete-many-files-keeps-those-still-shown \
    {with preserve_history off, of many deleted files the one another message still shows stays and the rest go} \
    {*}$del_common -body {
        tacky setting set -key preserve_history -value 0
        set batch {}
        for {set i 1} {$i <= 12} {incr i} {
            lappend batch [del_msg [expr {$i * 1000000}] attachments [list [del_att https://x/m$i.jpg]]]
        }
        lappend batch [del_msg 20000000 attachments [list [del_att https://x/m5.jpg]]]
        del_store $batch
        for {set i 1} {$i <= 12} {incr i} { del_fake_download https://x/m$i.jpg }
        set ids [lmap i [lsearch -all [lrepeat 12 x] x] { del_id s[expr {($i + 1) * 1000000}] }]
        tacky message delete -acc $acc -chat alice@example.com -ids $ids
        list [del_has_file https://x/m5.jpg] [del_has_file https://x/m4.jpg] [del_has_file https://x/m12.jpg]
    } -result {{1 2} {0 0} {0 0}}

# --- Rooms (the review of 2026-11-07, L1) ------------------------------------

set ROOM room@muc.example.com
set RCHAT room@muc.example.com?join

# Join $ROOM as `me` (test_polls.tcl's pl_join): the room's disco#info with
# $features, and our self-presence carrying occupant id $myOcc ("" none).
proc del_join {features myOcc} {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client muc join -jid $::ROOM -nick me
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::ROOM
                && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    $::_client conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            foreach f $features { j feature -var $f }
        }
    }]
    $::_client conn feed [j presence -from $::ROOM/me {
        if {$myOcc ne ""} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $myOcc }
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member -jid user@test.example.com/res
            j status -code 110
        }
    }]
    $::_client omemo set_enabled -jid $::ROOM -value 0
}

# The room's reflection of the last message we wrote to it.
proc del_reflect {sid occ} {
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "message" && [xsearch $st -get @to] eq $::ROOM} { set last $st }
    }
    dict set last attrs from $::ROOM/me
    dict unset last attrs to
    if {$occ ne ""} { dict lappend last children [j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ] }
    dict lappend last children [j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::ROOM]
    $::_client conn feed $last
}

foreach {label features myOcc} {
    vouched {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0} occ-me
    unvouched {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0} ""
    no-occupant-ids {http://jabber.org/protocol/muc urn:xmpp:sid:0} ""
} {
    test message-delete-own-room-message-not-back-by-its-reflection-$label \
        "our own room message deleted before the room reflects it is not stored by the reflection ($label)" \
        {*}$del_common -body {
            del_join $features $myOcc
            tacky message send -acc $acc -chat $RCHAT -body "oops"
            set row [lindex [del_rows $RCHAT] 0]
            tacky message delete -acc $acc -chat $RCHAT -ids [list [dict get $row id]]
            del_reflect rs-1 occ-me
            llength [del_rows $RCHAT]
        } -result 0
}

test message-delete-room-row-not-back-from-the-room-archive \
    {an occupant's room message deleted here is not stored again by a page of the room's archive} \
    {*}$del_common -body {
        del_join {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0} occ-me
        $::_client conn feed [j message -type groupchat -id m1 -from $ROOM/bob {
            j body -body "theirs"
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
            j stanza-id -ns urn:xmpp:sid:0 -id rs-9 -by $ROOM
        }]
        set row [lindex [del_rows $RCHAT] 0]
        tacky message delete -acc $acc -chat $RCHAT -ids [list [dict get $row id]]
        set page [list [j result -ns urn:xmpp:mam:2 -id rs-9 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:00Z
                j message -type groupchat -id m1 -from $ROOM/bob {
                    j body -body "theirs"
                    j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
                }
            }
        }]]
        lassign [$::_client message IngestMamBatch $RCHAT [dict create messages $page]] parsed toStore
        if {[llength $toStore]} { del_store $toStore }
        list [dict get $row content body] [llength [del_rows $RCHAT]]
    } -result {theirs 0}

# --- A WebXDC app's state (the review of 2026-11-07, L3) ---------------------

proc del_webxdc_rows {} {
    set db [[$::_client store] db]
    list [$db onecolumn {SELECT count(*) FROM webxdc_instance}] \
        [$db onecolumn {SELECT count(*) FROM webxdc_update}]
}

# A widget row of instance $app in alice's chat at $ts, and one update of it.
proc del_webxdc_app {ts {app app1}} {
    set att [dict merge [del_att https://x/game.xdc] {name game.xdc mime application/webxdc+zip}]
    del_store [list [del_msg $ts thread $app attachments [list $att]]]
    set db [[$::_client store] db]
    set account [$::_client message messagestore cget -account]
    $db eval {INSERT INTO webxdc_instance (account_id, chat_jid, instance, max_serial)
              VALUES ($account, 'alice@example.com', $app, 1)}
    $db eval {INSERT INTO webxdc_update (account_id, chat_jid, instance, serial, payload)
              VALUES ($account, 'alice@example.com', $app, 1, '{}')}
}

test message-delete-webxdc-app-state-goes-with-it \
    {with preserve_history off a deleted WebXDC app's state goes with its row; on, it stays with the archived row} \
    {*}$del_common -body {
        del_webxdc_app 1000000
        set media [dict get [$::_client message messagestore rowAt alice@example.com 1000000] media]
        tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id s1000000]]
        set kept [del_webxdc_rows]
        tacky setting set -key preserve_history -value 0
        del_webxdc_app 2000000 app2
        tacky message delete -acc $acc -chat alice@example.com -ids [list [del_id s2000000]]
        list [expr {"webxdc" in $media}] $kept [del_webxdc_rows]
    } -result {1 {1 1} {1 1}}

test message-delete-expired-webxdc-app-state-goes-with-it \
    {with preserve_history off a WebXDC app whose XEP-0466 time is up goes with its state} \
    {*}$del_common -body {
        tacky setting set -key preserve_history -value 0
        del_webxdc_app 1000000
        $::_client message messagestore expireRow alice@example.com 1000000
        del_webxdc_rows
    } -result {0 0}

# `message delete_files` (since 1.3.0-rc1, anotherim-js #144 item 3): some
# files of one message leave it on this device; the message stays with the
# rest, nothing goes on the wire.
proc del_album {{ts 1000000} {body https://x/a.jpg}} {
    set atts [list [del_att https://x/a.jpg] [del_att https://x/b.jpg] \
        [dict replace [del_att https://x/c.pdf] mime application/pdf]]
    del_store [list [del_msg $ts body $body attachments $atts]]
}
proc del_urls {{chat alice@example.com}} {
    lmap r [del_rows $chat] { lmap a [dict get $r content attachments] { dict get $a url } }
}

test message-delete-files-takes-only-the-chosen \
    {delete_files {1} takes the second file off the message, which keeps its id and the other two, comes again as <Edited>, is not <Deleted>, and nothing goes on the wire} \
    {*}$del_common -body {
        del_album
        set id [del_id s1000000]
        $::_client conn clear
        set ::_emitted {}
        set n [tacky message delete_files -acc $acc -chat alice@example.com -id $id -files {1}]
        set ed [del_emitted message <Edited>]
        list $n [del_urls] [expr {[dict get [lindex $ed 0] -message id] eq $id}] \
            [lmap a [dict get [lindex $ed 0] -message content attachments] { dict get $a url }] \
            [del_emitted message <Deleted>] [llength [$::_client conn get_written]] \
            [llength [$::_client message messagestore archived alice@example.com]]
    } -result {1 {{https://x/a.jpg https://x/c.pdf}} 1 {https://x/a.jpg https://x/c.pdf} {} 0 0}

test message-delete-files-drops-the-downloaded-copies \
    {the chosen files' downloaded copies go, preserve_history on or not; the kept file's stays, and so does a gone one another message still shows} \
    {*}$del_common -body {
        del_album
        del_store [list [del_msg 2000000 attachments [list [del_att https://x/b.jpg]]]]
        foreach u {https://x/a.jpg https://x/b.jpg https://x/c.pdf} { del_fake_download $u }
        tacky message delete_files -acc $acc -chat alice@example.com -id [del_id s1000000] -files {1 2}
        list [del_has_file https://x/a.jpg] [del_has_file https://x/b.jpg] [del_has_file https://x/c.pdf]
    } -result {{1 2} {1 2} {0 0}}

test message-delete-files-body-falls-to-a-kept-file \
    {a message whose body was the gone file's url reads with no caption after it: the body is the first kept file's url; media lists lose the gone kinds} \
    {*}$del_common -body {
        del_album
        set before [llength [tacky message media -acc $acc -chat alice@example.com -kind image]]
        tacky message delete_files -acc $acc -chat alice@example.com -id [del_id s1000000] -files {0 1}
        set r [lindex [del_rows] 0]
        list $before [dict get $r content caption] \
            [dict get [$::_client message messagestore rowAt alice@example.com 1000000] body] \
            [llength [tacky message media -acc $acc -chat alice@example.com -kind image]] \
            [llength [tacky message media -acc $acc -chat alice@example.com -kind file]]
    } -result {1 {} https://x/c.pdf 0 1}

test message-delete-files-keeps-the-words \
    {a caption in the body stays when files go; a folded caption stays folded} \
    {*}$del_common -body {
        del_album 1000000 "look at these"
        del_album 3000000
        del_store [list [del_msg 3000500 body "folded words"]]
        $::_client message messagestore foldCaption alice@example.com 3000500 3000000
        tacky message delete_files -acc $acc -chat alice@example.com -id [del_id s1000000] -files {2}
        tacky message delete_files -acc $acc -chat alice@example.com -id [del_id s3000000] -files {0}
        lmap r [del_rows] { list [dict get $r content caption] [llength [dict get $r content attachments]] }
    } -result {{{look at these} 2} {{folded words} 2}}

test message-delete-files-every-file-deletes-the-message \
    {choosing every file deletes the message as delete does: <Deleted> with its id, its caption with it} \
    {*}$del_common -body {
        del_album
        del_store [list [del_msg 1000500 body "words"] [del_msg 2000000]]
        $::_client message messagestore foldCaption alice@example.com 1000500 1000000
        set ids [list [del_id s1000000] [del_id s1000500]]
        set n [tacky message delete_files -acc $acc -chat alice@example.com -id [lindex $ids 0] -files {2 0 1 1}]
        list $n [del_bodies] [expr {[dict get [lindex [del_emitted message <Deleted>] 0] -ids] eq $ids}]
    } -result {3 m2000000 1}

test message-delete-files-moves-the-preview \
    {the chat list's preview of the message loses the gone files} \
    {*}$del_common -body {
        del_album
        set ::_emitted {}
        tacky message delete_files -acc $acc -chat alice@example.com -id [del_id s1000000] -files {0 2}
        set items [lmap e [del_emitted chatlist <Item>] {
            if {[dict get $e -jid] ne "alice@example.com"} continue
            lmap a [dict get $e -item last_message content attachments] { dict get $a url }
        }]
        list [lindex $items end] [lmap a [dict get [$::_client message messagestore lastMessage alice@example.com] content attachments] {
            dict get $a url }]
    } -result {https://x/b.jpg https://x/b.jpg}

test message-delete-files-not-back-from-the-archive \
    {the archive's copy of the message a catch-up brings again does not bring the gone file back} \
    {*}$del_common -body {
        del_album
        tacky message delete_files -acc $acc -chat alice@example.com -id [del_id s1000000] -files {1}
        del_catchup [list [del_mam s1000000 alice@example.com/phone https://x/a.jpg]]
        del_urls
    } -result {{https://x/a.jpg https://x/c.pdf}}

test message-delete-files-bad-places-are-errors \
    {no files, a place out of range or negative: the call fails; an unknown id (a row gone already) deletes nothing and answers 0; the message keeps every file} \
    {*}$del_common -body {
        del_album
        set id [del_id s1000000]
        set out {}
        foreach {i files} [list $id {} $id {3} $id {-1} $id {0 nine} no-such-id {0}] {
            lappend out [catch {tacky message delete_files -acc $acc -chat alice@example.com -id $i -files $files} r] $r
        }
        list [lmap {c r} $out {set c}] [lindex $out end] [del_urls] [del_emitted message <Edited>]
    } -result {{1 1 1 1 0} 0 {{https://x/a.jpg https://x/b.jpg https://x/c.pdf}} {}}

test message-delete-files-own-send-on-its-way-is-refused \
    {some files of our own message still uploading are refused; the send keeps them} \
    {*}$del_common -body {
        set row [del_own_file 1000000 uploading]
        dict lappend row attachments [dict replace [lindex [dict get $row attachments] 0] path /outbox/two.png]
        del_store [list $row]
        set id [$::_client message messagestore idAt bob@example.com 1000000]
        list [catch {tacky message delete_files -acc $acc -chat bob@example.com -id $id -files {1}} err] \
            [string match "*still being sent*" $err] \
            [llength [dict get [lindex [del_rows bob@example.com] 0] content attachments]]
    } -result {1 1 2}

test message-delete-files-survives-a-restart \
    {the gone files stay gone for a fresh client on the same store} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create dfstore} \
        -extra-cleanup {catch {d2 destroy}; catch {d1 destroy}; dfstore destroy}] \
    -body {
        tacky_client create d1 -store dfstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        d1 configure -jid user@test.example.com/res
        d1 message messagestore store [list [del_msg 1000000 \
            attachments [list [del_att https://x/a.jpg] [del_att https://x/b.jpg]]]]
        set id [d1 message messagestore idAt alice@example.com 1000000]
        d1 message delete_files -chat alice@example.com -id $id -files {0}
        d1 destroy
        tacky_client create d2 -store dfstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        d2 configure -jid user@test.example.com/res
        set r [lindex [dict get [d2 message messagestore get latest alice@example.com 50] messages] 0]
        list [expr {[dict get $r id] eq $id}] [lmap a [dict get $r content attachments] { dict get $a url }]
    } -result {1 https://x/b.jpg}
