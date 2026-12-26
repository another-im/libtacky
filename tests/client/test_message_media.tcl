# The media browser's query side: the media-kinds set a
# stored row gets, `message media` paging and kinds with the file module's
# facts folded in, `message media_counts`, and the body's links.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set mm_common [tacky_env -mock conn -account $acc]

proc mm_att {url mime args} {
    dict merge [dict create url $url path "" type file name [file tail $url] size 4 \
        mime $mime thumb "" thumb_width 0 thumb_height 0 kind "" duration 0] $args
}

proc mm_msg {ts args} {
    dict merge [dict create timestamp $ts chat_jid alice@example.com \
        from_jid alice@example.com/phone body "" server_id "s$ts" own_id "" raw_xml ""] $args
}

proc mm_store {msgs} { $::_client message messagestore store $msgs }

proc mm_stamps {rows} { lmap r $rows { dict get $r timestamp } }

proc mm_seed {} {
    mm_store [list \
        [mm_msg 1000000 attachments [list [mm_att https://x/a.jpg image/jpeg]]] \
        [mm_msg 2000000 body "just words"] \
        [mm_msg 3000000 attachments [list [mm_att https://x/b.mp4 video/mp4]]] \
        [mm_msg 4000000 body "read https://example.org/page, then" \
            attachments [list [mm_att https://x/c.pdf application/pdf]]] \
        [mm_msg 5000000 attachments [list [mm_att https://x/d.ogg audio/ogg kind voice]]] \
        [mm_msg 6000000 body "https://x/e.png" attachments [list [mm_att https://x/e.png image/png]]] \
        [mm_msg 7000000 body "see https://one.example and https://two.example."]]
    mm_store [list [mm_msg 3500000 chat_jid bob@example.com from_jid bob@example.com/pc \
        attachments [list [mm_att https://x/f.png image/png]]]]
}

# --- media_kinds -------------------------------------------------------------

test media-kinds-by-mime-kind-and-body \
    {each attachment classifies by mime, then kind, then type; the body adds link} -body {
    list [media_kinds [list [mm_att https://x/a.jpg image/jpeg]] ""] \
         [media_kinds [list [mm_att https://x/b.mp4 video/mp4]] ""] \
         [media_kinds [list [mm_att https://x/b.bin "" kind video_note]] ""] \
         [media_kinds [list [mm_att https://x/v.bin "" kind voice]] ""] \
         [media_kinds [list [mm_att https://x/d.ogg audio/ogg]] ""] \
         [media_kinds [list [mm_att https://x/c.pdf application/pdf]] ""] \
         [media_kinds [list [mm_att https://x/x "" type image]] ""] \
         [media_kinds {} "see https://example.org now"] \
         [media_kinds {} "no links here"]
} -result {image video video audio audio file image link {}}

test media-kinds-is-an-ordered-set \
    {several attachments and a link fold into one ordered, deduplicated set} -body {
    media_kinds [list [mm_att https://x/c.pdf application/pdf] [mm_att https://x/a.jpg image/jpeg] \
        [mm_att https://x/z.jpg image/jpeg]] "https://elsewhere.example"
} -result {image file link}

test media-kinds-own-url-is-no-link \
    {a body that is the share's own url (the OOB duplicate) is not a link; another url is} -body {
    list [media_kinds [list [mm_att https://x/a.jpg image/jpeg]] "https://x/a.jpg"] \
         [media_kinds [list [mm_att https://x/a.jpg image/jpeg]] "https://x/a.jpg and https://other.example"]
} -result {image {image link}}

test body-links-extracts-and-trims \
    {http(s) urls in order, trailing punctuation dropped, duplicates folded} -body {
    body_links "see https://one.example/p?q=1, then (http://two.example). again https://one.example/p?q=1"
} -result {https://one.example/p?q=1 http://two.example}

test body-links-keep-a-bracket-the-link-opened \
    {a closing bracket the url opened stays; one it did not goes, with the punctuation after it} -body {
    body_links "https://x/a_(b) (see https://x/c). https://x/d\[1\]: or {https://x/e}"
} -result {https://x/a_(b) https://x/c {https://x/d[1]} https://x/e}

test body-links-mailto-and-geo \
    {mailto: and geo: urls are links; other schemes stay text} -body {
    body_links "write mailto:a@example.com, or go geo:37.8,-122.4. not xmpp:a@example.com or ftp://x"
} -result {mailto:a@example.com geo:37.8,-122.4}

test body-links-scheme-only-is-no-link \
    {a scheme with nothing after it is not a link} -body {
    body_links "https:// and mailto:. and geo:)"
} -result {}

# --- the stored column ------------------------------------------------------

test media-store-derives-the-column \
    {store fills `media` from the row's attachments and body when the caller gave none} \
    {*}$mm_common -body {
        mm_seed
        lmap ts {1000000 2000000 4000000 5000000 6000000 7000000} {
            dict get [$::_client message messagestore rowAt alice@example.com $ts] media
        }
    } -result {image {} {file link} audio image link}

test media-store-believes-a-caller \
    {a row stored with `media` already computed keeps it} \
    {*}$mm_common -body {
        mm_store [list [mm_msg 1000000 media "video" attachments [list [mm_att https://x/a.jpg image/jpeg]]]]
        dict get [$::_client message messagestore rowAt alice@example.com 1000000] media
    } -result video

test media-markuploaded-derives-the-column \
    {an upload that completes classifies the row from its attachments, its url body being no link} \
    {*}$mm_common -body {
        mm_store [list [mm_msg 1000000 own_id o1 server_id "" server_status uploading \
            attachments [list [mm_att "" image/jpeg path /tmp/none.jpg]]]]
        set before [dict get [$::_client message messagestore rowAt alice@example.com 1000000] media]
        $::_client message messagestore markUploaded alice@example.com o1 https://x/up.jpg "" \
            [list [mm_att https://x/up.jpg image/jpeg]] ""
        set row [$::_client message messagestore rowAt alice@example.com 1000000]
        list $before [dict get $row media] [dict get $row server_status]
    } -result {image image pending}

# --- message media ----------------------------------------------------------

test media-page-newest-first-any-kind \
    {message media lists the chat's media rows newest first, text left out} \
    {*}$mm_common -body {
        mm_seed
        mm_stamps [tacky message media -acc $acc -chat alice@example.com]
    } -result {7000000 6000000 5000000 4000000 3000000 1000000}

test media-page-by-kind \
    {-kind media is image or video; another kind is a whole-word match on the set} \
    {*}$mm_common -body {
        mm_seed
        list [mm_stamps [tacky message media -acc $acc -chat alice@example.com -kind media]] \
             [mm_stamps [tacky message media -acc $acc -chat alice@example.com -kind image]] \
             [mm_stamps [tacky message media -acc $acc -chat alice@example.com -kind video]] \
             [mm_stamps [tacky message media -acc $acc -chat alice@example.com -kind audio]] \
             [mm_stamps [tacky message media -acc $acc -chat alice@example.com -kind file]] \
             [mm_stamps [tacky message media -acc $acc -chat alice@example.com -kind link]]
    } -result {{6000000 3000000 1000000} {6000000 1000000} 3000000 5000000 4000000 {7000000 4000000}}

test media-page-limit-and-before \
    {-limit caps a page and -before pages back from a stamp, exclusive} \
    {*}$mm_common -body {
        mm_seed
        list [mm_stamps [tacky message media -acc $acc -chat alice@example.com -limit 2]] \
             [mm_stamps [tacky message media -acc $acc -chat alice@example.com -before 4000000]]
    } -result {{7000000 6000000} {3000000 1000000}}

test media-page-spans-the-account \
    {-chat "" lists every chat's media, newest first} \
    {*}$mm_common -body {
        mm_seed
        lmap r [tacky message media -acc $acc -chat "" -kind image] {
            list [dict get $r timestamp] [dict get $r chat_jid]
        }
    } -result {{6000000 alice@example.com} {3500000 bob@example.com} {1000000 alice@example.com}}

test media-page-leaves-a-retracted-row \
    {a retracted share is a tombstone and leaves the browser} \
    {*}$mm_common -body {
        mm_seed
        $::_client message messagestore applyRetract alice@example.com s3000000
        mm_stamps [tacky message media -acc $acc -chat alice@example.com -kind media]
    } -result {6000000 1000000}

test media-retraction-keeps-the-downloaded-file-and-its-key \
    {a retraction from the sender keeps the attachment's downloaded copy and its key row (a message is never deleted), and its revisions name the file} \
    {*}$mm_common -body {
        mm_seed
        set fs [list $::_client file]
        foreach url {https://x/b.mp4 https://x/a.jpg} {
            set full [{*}$fs AttachPath $url]
            file mkdir [file dirname $full]
            close [open $full w]
            {*}$fs StoreAttachKey [{*}$fs UrlHash $url] [string repeat \x01 12] [string repeat \x02 32]
        }
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id r1 {
            j retract -ns urn:xmpp:message-retract:1 -id s3000000
        }]
        set ts [$::_client message messagestore resolveTargetTs alice@example.com s3000000]
        list [lmap url {https://x/b.mp4 https://x/a.jpg} {
            list [file exists [{*}$fs AttachPath $url]] [llength [{*}$fs AttachKeyRow [{*}$fs UrlHash $url]]]
        }] [lmap r [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]] {
            list [dict get $r kind] [lmap a [dict get $r attachments] { dict get $a url }]
        }]
    } -result {{{1 2} {1 2}} {{original https://x/b.mp4} {retract {}}}}

# Downloaded copies of b.mp4 (row 3000000) and a.jpg (row 1000000), each
# with its OMEMO key row; answers the {exists keyrows} pair of each.
proc mm_fake_downloads {} {
    set fs [list $::_client file]
    foreach url {https://x/b.mp4 https://x/a.jpg} {
        set full [{*}$fs AttachPath $url]
        file mkdir [file dirname $full]
        close [open $full w]
        {*}$fs StoreAttachKey [{*}$fs UrlHash $url] [string repeat \x01 12] [string repeat \x02 32]
    }
}
proc mm_download_state {} {
    set fs [list $::_client file]
    lmap url {https://x/b.mp4 https://x/a.jpg} {
        list [file exists [{*}$fs AttachPath $url]] [llength [{*}$fs AttachKeyRow [{*}$fs UrlHash $url]]]
    }
}

test media-retraction-with-history-off-drops-the-downloaded-file-and-its-key \
    {preserve_history 0: a retraction from the sender deletes the attachment's downloaded copy and its key row, keeps no form; another row's download stays} \
    {*}$mm_common -body {
        tacky setting set -key preserve_history -value 0
        mm_seed
        mm_fake_downloads
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id r1 {
            j retract -ns urn:xmpp:message-retract:1 -id s3000000
        }]
        set ts [$::_client message messagestore resolveTargetTs alice@example.com s3000000]
        list [mm_download_state] [tacky message revisions -acc $acc -chat alice@example.com -id [row_id $acc alice@example.com $ts]]
    } -result {{{0 0} {1 2}} {}}

test media-history-turned-off-drops-the-kept-files \
    {a retracted message's file kept while preserve_history was on goes when it is turned off; a live row's stays} \
    {*}$mm_common -body {
        mm_seed
        mm_fake_downloads
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id r1 {
            j retract -ns urn:xmpp:message-retract:1 -id s3000000
        }]
        set before [mm_download_state]
        tacky setting set -key preserve_history -value 0
        list $before [mm_download_state]
    } -result {{{1 2} {1 2}} {{0 0} {1 2}}}

test media-history-purge-keeps-a-file-a-live-row-shows \
    {the purge leaves a retracted row's file that another, live row still carries} \
    {*}$mm_common -body {
        mm_seed
        mm_store [list [mm_msg 9000000 attachments [list [mm_att https://x/b.mp4 video/mp4]]]]
        mm_fake_downloads
        $::_client message messagestore applyRetract alice@example.com s3000000
        tacky setting set -key preserve_history -value 0
        mm_download_state
    } -result {{1 2} {1 2}}

# AUDIT 2026-10-25 #22: what the purge collects and what it leaves.
proc mm_fake_download {url} {
    set fs [list $::_client file]
    set full [{*}$fs AttachPath $url]
    file mkdir [file dirname $full]
    close [open $full w]
    {*}$fs StoreAttachKey [{*}$fs UrlHash $url] [string repeat \x01 12] [string repeat \x02 32]
}
proc mm_has {url} {
    set fs [list $::_client file]
    list [file exists [{*}$fs AttachPath $url]] [llength [{*}$fs AttachKeyRow [{*}$fs UrlHash $url]]]
}

test media-history-purge-drops-an-archived-rows-file \
    {AUDIT 2026-10-25 #22: a chat cleared while preserve_history was on keeps its rows in the archive with their files; turning it off drops those files too} \
    {*}$mm_common -body {
        mm_seed
        mm_fake_downloads
        tacky message clear_history -acc $acc -chat alice@example.com
        set before [mm_download_state]
        tacky setting set -key preserve_history -value 0
        list $before [mm_download_state]
    } -result {{{1 2} {1 2}} {{0 0} {0 0}}}

test media-history-purge-drops-a-file-only-an-earlier-form-named \
    {AUDIT 2026-10-25 #22: a file only a kept earlier form of a live row names goes with the purge; the file the row shows now stays} \
    {*}$mm_common -body {
        mm_seed
        mm_fake_downloads
        mm_fake_download https://x/old.jpg
        $::_client message messagestore KeepRevision alice@example.com 1000000 edit 1500000 "" \
            [list [mm_att https://x/old.jpg image/jpeg]] ""
        tacky setting set -key preserve_history -value 0
        list [mm_has https://x/old.jpg] [mm_has https://x/a.jpg]
    } -result {{0 0} {1 2}}

test media-history-purge-keeps-a-file-another-account-holds \
    {AUDIT 2026-10-25 #22: the downloaded file is the installation's: one another account holds a key row for is left by this account's purge} \
    {*}$mm_common -body {
        mm_seed
        mm_fake_downloads
        $::_client message messagestore applyRetract alice@example.com s3000000
        set h [$::_client file UrlHash https://x/b.mp4]
        mock_rename ::tacky_file_atrest OtherAccountRows OtherAccountRows.real
        mock_proc ::tacky_file_atrest OtherAccountRows {hash} {
            if {$hash eq $::mm_shared} { return [list other@example.com [list iv key]] }
            return {}
        }
        set ::mm_shared $h
        try {
            tacky setting set -key preserve_history -value 0
        } finally {
            mock_rename ::tacky_file_atrest OtherAccountRows {}
            mock_rename ::tacky_file_atrest OtherAccountRows.real OtherAccountRows
        }
        file exists [$::_client file AttachPath https://x/b.mp4]
    } -result 1

test media-clearing-every-chat-goes-chat-by-chat \
    {AUDIT 2026-10-25 #24: clear_history of every chat archives each chat in a transaction of its own, never the account's whole history at once; every row is archived and none left} \
    {*}$mm_common -body {
        mm_seed
        set db [[$::_client store] db]
        set ::mm_commits 0
        $db commit_hook {expr {[incr ::mm_commits] < 0}}
        try {
            set n [$::_client message messagestore clearChat ""]
        } finally {
            $db commit_hook {}
        }
        list $n [expr {$::mm_commits >= 2}] \
            [$db eval {SELECT count(*) FROM chat_message}] \
            [$db eval {SELECT count(DISTINCT chat_jid) FROM message_archive}]
    } -result {8 1 0 2}

test media-page-rows-are-message-dicts-with-facts \
    {each row is the message dict a bubble draws, its attachments carrying the file module's facts and the body's links} \
    {*}$mm_common -body {
        mm_seed
        set rows [tacky message media -acc $acc -chat alice@example.com -kind link]
        set r4 [lindex $rows 1]
        set att [lindex [dict get $r4 content attachments] 0]
        list [dict get $r4 content type] [dict get $r4 links] \
             [dict get [lindex $rows 0] links] \
             [lmap k {hash downloaded localpath encrypted} {dict exists $att $k}] \
             [lmap k {thumbpath hasthumb} {dict exists $att $k}] \
             [dict get $att downloaded] [dict get $att url]
    } -result {media https://example.org/page {https://one.example https://two.example} {1 1 1 1} {0 0} 0 https://x/c.pdf}

test media-page-says-which-files-are-here \
    {an attachment by a path that is a file reads downloaded, at that path; one by its address alone has the file module's hash of it; one with neither has empty facts} \
    {*}$mm_common -body {
        set here [file join [::tcltest::configure -tmpdir] mm-[pid].jpg]
        close [open $here w]
        mm_store [list [mm_msg 1000000 media image attachments [list \
            [mm_att "" image/jpeg path $here] [mm_att https://x/a.jpg image/jpeg] [mm_att "" image/jpeg]]]]
        set url [$::_client file describe -url https://x/a.jpg]
        set row [lindex [tacky message media -acc $acc -chat alice@example.com] 0]
        set out [lmap file [dict get $row content attachments] {
            list [dict get $file downloaded] [expr {[dict get $file localpath] eq $here}] \
                [dict get $file verified] [expr {[dict get $file hash] eq [dict get $url hash]}] \
                [expr {[dict get $file hash] eq ""}]
        }]
        file delete $here
        set out
    } -result {{1 1 1 0 0} {0 0 0 1 0} {0 0 0 0 1}}

test media-counts \
    {media_counts reports every kind, 0 when none, and media as the image-or-video union} \
    {*}$mm_common -body {
        mm_seed
        set c [tacky message media_counts -acc $acc -chat alice@example.com]
        list [dict get $c image] [dict get $c video] [dict get $c audio] [dict get $c file] \
             [dict get $c link] [dict get $c media] \
             [dict get [tacky message media_counts -acc $acc -chat ""] image]
    } -result {2 1 1 1 2 3 3}

test media-page-leaves-a-sticker-out \
    {a sticker row (sticker 1, its media image from the mime) is in no page of message media, of any kind or of the account (anotherim-js #37)} \
    {*}$mm_common -body {
        mm_seed
        mm_store [list [mm_msg 8000000 sticker 1 sticker_pack pk1 \
            attachments [list [mm_att https://x/s.webp image/webp]]]]
        set row [$::_client message messagestore rowAt alice@example.com 8000000]
        list [dict get $row media] [dict get $row sticker] \
             [mm_stamps [tacky message media -acc $acc -chat alice@example.com]] \
             [mm_stamps [tacky message media -acc $acc -chat alice@example.com -kind image]] \
             [mm_stamps [tacky message media -acc $acc -chat alice@example.com -kind media]] \
             [mm_stamps [tacky message media -acc $acc -chat "" -kind image]]
    } -result {image 1 {7000000 6000000 5000000 4000000 3000000 1000000} {6000000 1000000} {6000000 3000000 1000000} {6000000 3500000 1000000}}

test media-counts-leave-a-sticker-out \
    {media_counts counts no sticker row, in the chat or over the account (anotherim-js #37)} \
    {*}$mm_common -body {
        mm_seed
        mm_store [list [mm_msg 8000000 sticker 1 sticker_pack pk1 \
            attachments [list [mm_att https://x/s.webp image/webp]]]]
        set c [tacky message media_counts -acc $acc -chat alice@example.com]
        list [dict get $c image] [dict get $c media] \
             [dict get [tacky message media_counts -acc $acc -chat ""] image]
    } -result {2 3 3}


test media-two-direct-offers-in-one-second-are-two-rows \
    {insert_p2p_offer twice from one sender in one second stores both offers, each its own row} \
    {*}$mm_common -body {
        set t1 [$::_client message insert_p2p_offer -chat bob@example.com -from bob@example.com/pc \
            -att [dict create url "" name a.txt size 3 p2p 1 p2p_sid s1]]
        set t2 [$::_client message insert_p2p_offer -chat bob@example.com -from bob@example.com/pc \
            -att [dict create url "" name b.txt size 4 p2p 1 p2p_sid s2]]
        list [expr {$t1 ne $t2}] [$::_client message messagestore count bob@example.com message]
    } -result {1 2}
